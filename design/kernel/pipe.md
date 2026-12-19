---
issue: 2772
history: "#2471 landed the ring; #2770 made empty reads block and counted the ends; #2772 made full writes block"
subsystem: 11 — VFS abstract layer
touching:
  - src/kernel/core/fs/pipe_backend.pdx            (ring, lock, read/write/close, pipe_release_task)
  - src/kernel/core/syscall/handlers/sys_pipe.pdx   (the two end vnodes)
  - src/kernel/core/syscall/handlers/sys_exit.pdx   (closes the dying task's pipe ends)
  - src/kernel/core/syscall/handlers/sys_write.pdx  (a backend's -errno passes through)
  - src/kernel/core/syscall/dispatch.pdx            (the write bounce on the writer's kernel stack)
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
its readers' wait, and a dead reader its writers' wait, which makes this release necessary. A
general close-all at exit would also fire the tty and file-system close hooks, whose refcount
balance at exit has not been audited.

## 3. Read

`pipe_read` returns at least one byte. It returns 0 only for `len` 0, or when the pipe is drained
and `PIPE_OFF_WRITE_OPEN` is 0 (EOF). If the pipe is empty and the write end is open, the reader
waits on (`SCHED_WAIT_PIPE`, pipe index) using the prepare / re-check / commit protocol of
sched-wait.md. It re-checks the count and the write end after prepare. Wakes come from
`pipe_write`, once it has published at least one byte, and from the write end's close. The wakers'
barrier is the `mfence` in `sched_wake_kind`. Every reader parked on the pipe is woken, and each
one re-checks. Once a read has freed space, it wakes the writers parked on the pipe (§4).

`PIPE_OFF_PARKED` counts the readers and the writers that have registered a wait and not yet ended
it. A waiter adds itself under the lock before prepare, and removes itself only after its commit or
cancel returns. So the count never falls below the number of tasks actually waiting. A waker reads
the count under the lock that publishes its condition. When the count for the other side is 0, it
skips `sched_wake_kind`, whose scan of every task slab would find nobody. The lock orders the
waker's read after the registration of any waiter that missed the condition.

fd entries carry no flags apart from close-on-exec, so there is no non-blocking mode. A pipe read
never returns -EAGAIN.

## 4. Write

`pipe_write` returns `len` once every byte is in the ring, `PIPE_ERR_EPIPE` when no read end is
left, and 0 for `len` 0. A write of at most `PIPE_RING_BYTES` waits until it fits and goes in
whole, so it never interleaves with another writer's bytes (POSIX `PIPE_BUF` atomicity, with
`PIPE_BUF` = `PIPE_RING_BYTES`). A longer write copies whatever space there is, wakes the readers,
and waits for more, so it streams through the ring.

A writer waits on (`SCHED_WAIT_PIPE`, idx | `PIPE_END_WRITE`), so readers and writers of one pipe
never wake each other's waits. It uses the protocol of §3 and re-checks the free space and
`PIPE_OFF_READ_OPEN` after prepare. Wakes come from `pipe_read` once it has freed space, and from
the read end's close. A writer woken by the close returns `PIPE_ERR_EPIPE`. Any bytes a streaming
write took before then are lost with the readers, so it reports none of them.

A task that holds both ends and writes more than the free space parks forever, as in POSIX. No
other reader exists to free space, and the task's own read end keeps `PIPE_OFF_READ_OPEN` set. So
a pipeline stage's output must never be written before its consumer exists. A builtin stage runs in
its own forked child, and the shell forks both stages before it waits on either
(design/shell/pipeline-stage-runtime.md). So a producer that parks is woken once the consumer runs.

The source buffer has to survive the park. `dispatch_write_body` copies the user bytes into a
`DISPATCH_IO_MAX` bounce on the writer's own kernel stack (`KSTACK_BYTES_PER_TASK`), never into a
shared buffer. The other choice was to copy from user pages after each wake. That needs the user
VA below `vfs_write`, which changes the kernel-buffer contract of every backend, the witnesses and
the L1 tests; the bounce changes only the dispatcher. A user write is capped at `DISPATCH_IO_MAX`,
so it always goes in whole. Writers still loop on short counts, because other backends return them.
`sys_write_body` passes any return above `len` through as an errno and does not advance the fd
offset.

`sys_pipe`'s rollback closes any end vnode it made with `vfs_close`, so a failed call frees the
descriptor through `_pipe_close_adapter`. It uses `pipe_free` only while no end vnode exists yet.
