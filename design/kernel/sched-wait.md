---
issue: 2759
history: "#2117 (R90-XREPO.011.M1-001) landed the (kind, obj) key; #2759 replaced sched_wait/sched_block with prepare/commit"
subsystem: 10 -- Scheduler
touching:
  - src/kernel/core/sched/sched_wait.pdx      (prepare, cancel, commit, waiter-slot clear, sched_wake_kind)
  - src/kernel/core/sched/wake_block.pdx      (sched_wake_cas, sched_wake)
  - src/kernel/core/syscall/handlers/sys_kill.pdx (SIGSTOP / SIGCONT by CAS)
  - src/kernel/core/sched/sched_wait_ns.pdx   (timed prepare and the tick sweep)
  - tests/kernel/sched/wait_wake_protocol.pdx (L1: wakes injected between every two steps)
---

# Scheduler wait protocol

## 1. Protocol

A wait is three calls, so the condition is re-checked after the waiter is visible to wakers:

```
register (wait key, or a subsystem waiter slot)
sched_wait_prepare(kind, obj)          RUNNABLE -> PREPARED, still on its runqueue
if condition: sched_wait_cancel()      PREPARED -> RUNNABLE
else:         sched_wait_commit()      unlink, PREPARED -> WAITING, switch away
loop: re-check the condition (a wait may end spuriously)
```

Wakers publish the condition, then end the wait with `sched_wake(t)` (directly, after taking a
waiter slot, or through `sched_wake_kind(kind, obj)`). Every transition is a `lock cmpxchg` on the
task's state word (TCB +8):

| From      | To        | By                          | Runqueue                          |
|-----------|-----------|-----------------------------|-----------------------------------|
| RUNNABLE  | PREPARED  | prepare                     | stays linked                      |
| PREPARED  | RUNNABLE  | cancel, or a wake           | stays linked; nobody enqueues     |
| PREPARED  | WAITING   | commit, after its unlink    | unlinked                          |
| WAITING   | RUNNABLE  | a wake                      | the CAS winner enqueues it        |

Invariants: a PREPARED task is logically on a runqueue, a WAITING task never is, and exactly one
party enqueues a task leaving WAITING. If a wake wins while commit is unlinking, commit's CAS fails
and it re-links itself. Commit masks interrupts from its state check to the switch, so a same-CPU
ISR cannot touch the runqueue mid-unlink; other CPUs are ordered by the CAS alone.

Wakers never write the waiter's key; the waiter clears its own on the way out.

Precedent: Linux `prepare_to_wait`/`finish_wait` with `try_to_wake_up` (Documentation/memory-barriers.txt,
"SLEEP AND WAKE-UP FUNCTIONS"), with the wait-queue lock replaced by a per-task CAS state word. Eventcounts
(Reed and Kanodia, "Synchronization with Eventcounts and Sequencers", CACM 22(2), 1979) were the other
lock-free candidate. They need a counter in every wait object, and the objects here are rings, endpoints,
slots and pids. The state word needs no per-object storage. As with futexes (Franke, Russell and
Kirkwood, OLS 2002), the waiter re-checks after it becomes visible instead of holding a lock across the check.

## 2. Ordering

The waiter stores its registration, then does a locked CAS (a full barrier on x86), then loads the
condition. The waker stores the condition, then executes a full barrier, then loads the waiter's state
or slot. Either the waiter's re-check sees the condition, or the waker sees PREPARED or WAITING.
Both cannot miss each other: this is the store-buffering litmus test, which is forbidden once both
sides are fenced (x86-TSO: Sewell et al., CACM 53(7), 2010).

On the waker side, the barrier is the `xchg` that takes a waiter slot, the `mfence` at the top of
`sched_wake_kind` and `sched_wake_cas`, or the `mfence` in `sys_exit_body` before it reads the
parent's state. `sys_pipe_edge_recv_body` fences between minting a credit and reading the parked count.

## 3. Waiter slots

A subsystem that wakes one known task keeps a slot instead of a wait key: the UART RX waiter, the
endpoint `waiter_tcb`, the TCP recv and accept tables, and `_poll_waiter_tcb`.

- **Register:** the waiter writes its TCB into the slot. Single-waiter slots register with
  `lock cmpxchg` against 0; a second waiter gets `-EAGAIN`.
- **Take:** the waker takes the slot with `xchg`, so two wakers cannot both wake one registration.
- **Unregister:** the waiter drops its own registration with `sched_waiter_clear`, a compare-and-clear
  against its own TCB, so it cannot erase a newer one.

Kinds for the `(kind, obj)` key (TCB +448/+456; 0 is refused by `sched_wake_kind`):

| Kind | Symbol                          | Woken by                       |
|-----:|---------------------------------|--------------------------------|
| 0    | `SCHED_WAIT_NONE`               | (anonymous: slot waits, wait4) |
| 1    | `SCHED_WAIT_ELEVATE_CHANNEL_RX` | `sched_wake_kind`              |
| 2    | `SCHED_WAIT_PAGE_FLIP`          | `pgfl_deliver_vblank`          |
| 3    | `SCHED_WAIT_TIMER_NS`           | `sched_wait_ns_sweep` (+480 deadline) |
| 4    | `SCHED_WAIT_SLOT_CAP`           | the slot-cap consumer's recv   |

## 4. Job control

STOPPED (5) is off every runqueue. SIGSTOP moves a task to STOPPED by CAS, and unlinks it if it was
RUNNABLE or PREPARED. A wake never ends a stop: `sched_wake_cas` ends only PREPARED and WAITING.
SIGCONT moves STOPPED to WAITING by CAS and calls `sched_wake`, so the usual exactly-once enqueue
applies.

A task stopped while it is running reaches commit still STOPPED. Prepare leaves it STOPPED, and
commit parks it without an unlink. SIGCONT brings it back as a spurious wake, and the caller loops.

## 5. Residual obligations for per-CPU dispatch (#2738)

These are safe today because only the BSP dispatches and the APs park in `cli; hlt`. They must land
before any AP runs tasks:

- **Per-CPU runqueue locks.** `runq_enqueue`, `runq_enqueue_remote` and `runq_dequeue` are plain
  pointer updates, and a remote wake can race the owner's pick.
- **An on-CPU handshake.** A woken task must not run elsewhere until its switch-out finishes. This is
  Linux's `smp_cond_load_acquire(&p->on_cpu, !VAL)` in `try_to_wake_up`. The same handshake covers
  `wait4` reaping a child that is still switching out.
- **Remote dequeue for SIGSTOP.** `sys_kill` unlinks from the calling CPU's runqueue only.
  Commit's unlink and SIGSTOP's unlink of the same PREPARED task need the runqueue lock.
- **SIGSTOP in a waker's CAS-to-enqueue window.** A wake's CAS W->R and its enqueue are two steps. A
  SIGSTOP between them sees RUNNABLE and calls `runq_dequeue` on an unlinked task (next = prev = 0), which
  writes CB.head = 0 and empties the queue; the waker then enqueues a STOPPED task.
- **`prepare` under a cross-CPU SIGCONT.** A task stopped while running can have SIGCONT move it
  S->WAITING before its `prepare` CAS; the CAS sees WAITING and `kassert_fail` panics.

Both are exhibited by `tools/l2/tests/sched_wait_model.rs`, which must be updated when they are fixed.

## 6. Fingerprints

`sched wait ok -- kind=<n>` is emitted by prepare for keyed waits (kind not 0 or 3).
`sched wake ok -- kind=<n>` is emitted by `sched_wake_kind` when it ended at least one wait. Neither
is pinned by a golden yet (`tools/gates/rules/fingerprint-allowlist.tsv`).
