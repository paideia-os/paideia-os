---
issue: 2770
history: "#2471 landed the ring, whose empty reads returned 0; #2770 made them block and counted the ends"
subsystem: 11 — VFS abstract layer
touching:
  - src/kernel/core/fs/pipe_backend.pdx            (ring, lock, read/write/close, pipe_release_task)
  - src/kernel/core/syscall/handlers/sys_pipe.pdx   (the two end vnodes)
  - src/kernel/core/syscall/handlers/sys_exit.pdx   (closes the dying task's pipe ends)
  - src/kernel/core/syscall/handlers/sys_write.pdx  (a backend's -errno passes through)
  - tests/kernel/fs/pipe_block_l1.pdx
---

# Byte pipes (sys_pipe)

## 1. Shape

A pipe is a ring of `PIPE_RING_BYTES` and a descriptor (`PIPE_OFF_*`). Its two ends are vnodes
whose ops table is `_pipe_vops`. Each vnode's backend_ptr holds the pipe index, and the write end
also has `PIPE_END_WRITE` set. A read of the write end, or a write to the read end, gets the VOPS
error sentinel, which `sys_read` and `sys_write` report as -EIO. Every ring and descriptor update
happens under the descriptor's spin word (`PIPE_OFF_LOCK`). Readers and writers on different CPUs
share the count field, so the update has to be atomic. Callers run in syscall context with
interrupts masked, so the lock is never contended on its own CPU.

## 2. End counts

The count of an end is its vnode's refcount. `sys_pipe` sets it to 1. `fd_inherit_hold` (fork)
and `sys_dup2` add one per fd slot. `sys_close`, `fd_cloexec`, the slot that `sys_dup2`
overwrites, and `pipe_release_task` (from `sys_exit_body`) each drop one. The descriptor does not
keep a second count. When the refcount reaches 0, `vfs_close` calls `_pipe_close_adapter`. The
adapter clears `PIPE_OFF_WRITE_OPEN` or `PIPE_OFF_READ_OPEN` and frees the vnode. Once both ends
are closed, it also frees the descriptor, so `PIPE_MAX_PIPES` bounds the pipes open at once.

Exit closes only pipe ends; other backends' fds stay referenced after exit. A dead writer must end
its readers' wait, which makes this release necessary. A general close-all at exit would also fire
the tty and file-system close hooks, whose refcount balance at exit has not been audited.

## 3. Read

`pipe_read` returns at least one byte. It returns 0 only for `len` 0, or when the pipe is drained
and `PIPE_OFF_WRITE_OPEN` is 0 (EOF). If the pipe is empty and the write end is open, the reader
waits on (`SCHED_WAIT_PIPE`, pipe index) using the prepare / re-check / commit protocol of
sched-wait.md. It re-checks the count and the write end after prepare. Wakes come from
`pipe_write`, once it has published at least one byte, and from the write end's close. The wakers'
barrier is the `mfence` in `sched_wake_kind`. Every reader parked on the pipe is woken, and each
one re-checks.

fd entries carry no flags apart from close-on-exec, so there is no non-blocking mode. A pipe read
never returns -EAGAIN.

## 4. Write

`pipe_write` never parks. It copies as much as fits, and its return is the whole contract a writer
sees:

| Return | Meaning | The writer |
|---|---|---|
| 1..`len` | that many bytes were taken | writes the rest again; a short count is normal |
| 0 (`len` > 0) | the pipe is full, and a read end is open | tries again later |
| `PIPE_ERR_EPIPE` | no read end is left | stops |

A call that took at least one byte never returns 0. A writer that drops a short count loses data
once more than `PIPE_RING_BYTES` are in flight.

Writes do not park because the source buffer is the dispatcher's single `_dispatch_write_buf_scratch`,
and another task's write would overwrite it while this one slept. A blocking write needs a per-task
bounce buffer or a copy straight from user memory after the wake. `sys_write_body` passes any
return above `len` through as an errno and does not advance the fd offset.

`sys_pipe`'s rollback closes any end vnode it made with `vfs_close`, so a failed call frees the
descriptor through `_pipe_close_adapter`. It uses `pipe_free` only while no end vnode exists yet.
