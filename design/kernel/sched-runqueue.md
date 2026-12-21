---
issue: 2761
history: "#773 per-CPU lists, #1883 affinity wake, #1888 stealing; #2761 made them safe under concurrent access; #2766 reap and kicks"
subsystem: 10 -- Scheduler
touching:
  - src/kernel/core/sched/runqueue.pdx       (claim word, inbox, drain, sweep, release, steal)
  - src/kernel/core/sched/pick_next.pdx      (drain and sweep before select; the on_cpu guard)
  - src/kernel/core/sched/switch.pdx         (on_cpu, Percpu current, per-CPU TSS RSP0)
  - src/kernel/core/sched/wake_block.pdx     (sched_enqueue_woken placement and kick, sched_kick_cpu)
  - src/kernel/core/smp/percpu.pdx           (the online mask placement reads)
  - src/kernel/core/sched/idle.pdx           (the idle task takes kicks)
  - src/kernel/core/syscall/handlers/sys_kill.pdx, sys_exit.pdx, sys_wait.pdx
  - tests/kernel/sched/runq_inbox.pdx, tools/l2/tests/sched_wait_model.rs
---

# Per-CPU runqueues

## 1. Ownership

CPU c's list (Percpu head/tail, TCB `runq_next`/`runq_prev`) has one mutator: c, with interrupts
masked. Any other CPU hands c a task through c's inbox (`_runq_inbox`, one cache line per CPU). The
inbox is a lock-free LIFO: a push is a CAS on its head. At its next pick, c takes the whole chain with
one `xchg` and reverses it into arrival order. Nothing but push and take-all touches an inbox, so a
reused head cannot corrupt it (no ABA).

Precedent: Linux's remote-wakeup list (`ttwu_queue_wakelist`, drained by `sched_ttwu_pending`, over
`llist_add`/`llist_del_all` in include/linux/llist.h). The push is Treiber's stack (R. K. Treiber,
IBM Research Report RJ 5118, 1986).

## 2. The claim word

`TASK_OFF_RQ` names the one queue that holds a task (its declaration gives the encoding).

- **Claim:** anyone enqueues by CAS from 0, so a second enqueue is a no-op.
- **Clear:** only the holder clears the word.
- **Reap:** `sys_wait_body` reaps a zombie only once its `on_cpu` (§3) is 0, and then by CAS from
  0 to `RQ_REAPED`. The CAS fails while a queue still holds the zombie, and a resumer that claims
  later fails in turn, so nothing links the slab until `task_new` zeroes it. A resumer stalled
  across a whole reuse is not covered. Nothing wakes the parent when a zombie settles, so
  `dispatch_wait4` sleeps one tick (`sched_wait_tick`) and scans again.

A queue may hold a parked task for a while:

- A SIGSTOP from another CPU leaves the task where it is.
- A resume that loses a race with commit can queue a task that then parks.

Before it selects, the owner removes such tasks (`runq_drain`, `runq_sweep`) and calls `runq_release`.
That function `xchg`s the word to 0, re-reads the state, and enqueues the task if it became RUNNABLE.
A resumer does its state CAS and then its claim CAS. All three are locked, so one of two things
happens: the claim sees 0, or the release's re-read sees RUNNABLE (store buffering, as in
sched-wait.md §2).

## 3. On-CPU handshake

`TASK_OFF_ON_CPU` names the CPU that runs a task. `sched_switch_r15` sets it before it loads the task
and clears it once the outgoing task is saved and its stack is no longer in use. This is Linux's
`p->on_cpu`.

- **The guard.** `sched_pick_select` skips a task whose `on_cpu` names another CPU. A resumer reads
  `on_cpu` before its claim, and by the time of the claim the task may have run elsewhere and dequeued
  itself in commit. The late queue then holds a task that is still on a CPU, and the guard makes that
  queue wait until the task is saved. Linux spins instead, with
  `smp_cond_load_acquire(&p->on_cpu, !VAL)` in `try_to_wake_up`. The L2 model found this race; without
  the guard it reports "dispatched while still switching out".
- **Keeping the guard rare.** `sched_enqueue_woken` sends a task whose `on_cpu` is set back to that
  CPU's inbox, and `sched_try_steal` leaves such a task where it is.

The switch also mirrors the current task into Percpu `current_tcb`, and writes RSP0 into the CPU's own
TSS (Percpu `tss_ptr`, or `_tss` on the BSP).

## 4. Placement and kicks

`sched_enqueue_woken` picks the CPU in this order:

1. the CPU in `on_cpu`;
2. this CPU, if `cpu_mask` allows it;
3. the lowest CPU the mask names;
4. this CPU.

Steps 1 and 3 take only a CPU in `Percpu._cpu_online_mask`. A CPU that never came up (absent, refused at
INIT, or never listed) would hold the task in its inbox forever, since nothing drains it and its kick is skipped.
Online means started, not schedulable: APs run no tasks yet (§6), and pick skips a task step 4 queued here
when its mask excludes this CPU. The check only keeps the task out of a dead inbox and the index in bounds.

A remote enqueue logs `sched cross-cpu wake ok` and kicks that CPU with a reschedule IPI
(`sched_kick_cpu`). Its row is `sched`, so every resumer kicks, syscall bodies included (SIGCONT,
`sys_exit`'s parent wake). The IPI sets the target's Percpu `preempt_needed`. The idle task checks
that flag before each `hlt` and picks (`idle_kick_pick`). A busy CPU still waits for its next pick.
A kick the ICR refuses (an APIC id above `Ipi.lapic_dest_max`) logs `sched kick refused` and is dropped:
the task is already in that CPU's inbox, so it waits for the CPU's next pick, as on a busy CPU.
An interrupt handler may kick while the code it interrupted is kicking. `Ipi.lapic_icr_send` writes the
two xAPIC ICR halves with interrupts off, so the handler's kick cannot take the other one's destination.

A task that is already queued when its mask changes stays where it is, as before:
`sys_sched_setaffinity` does not requeue.

## 5. Stealing

An idle CPU (`_runq_count` 0) takes up to half of the fullest sibling's inbox, oldest first. It skips
tasks that are still on a CPU and tasks whose mask excludes it, and pushes the rest back. It never
steals a listed task, because a list has one mutator.

`_runq_count` counts a CPU's inbox and list together. It is only a hint, updated with `lock xadd`.

## 6. AP dispatch

APs still park in `cli; hlt`. `ap_sched_init` makes each AP's idle task its current task. The queues,
claims and handshake already run on the BSP and in `boot_r69_smp_dispatch`. The blockers left are
global state on every dispatch path, outside the scheduler:

- `_current_tcb`, about 120 sites (tests included). Percpu `current_tcb` mirrors it.
- The syscall trampoline slots (`_saved_user_rsp`, `_saved_user_rax`, `_saved_syscall_ret_rax`,
  `_execve_*`) and `_isr_scratch_rax`.
- `handle_timer`'s BSP-only work (`_tick_count`, TCP retransmit, vblank, `sched_wait_ns_sweep`). The
  timer tail reads the global `_preempt_needed`. Only the idle task reads Percpu `preempt_needed`.
- Allocators and klog, which take no locks.

Kicks reach an AP only once it runs its idle task. Its boot park loop keeps interrupts masked: the IPI
entry shares `_isr_scratch_rax` with the BSP, and MSI-X vectors already target APs. Once the blockers
above are per-CPU or locked, an AP switches to its idle task and arms its LAPIC timer.

## 7. Verification

- **L1**, `tests/kernel/sched/runq_inbox.pdx`. Each case runs the racing steps as separate calls on
  simulated CPUs: inbox order, foreign dequeue, remote SIGSTOP and sweep, SIGCONT inside the sweep
  window, handoff and kick, stealing, the select guard, `runq_init`, the reap's wait and claim, a
  SIGCONT kick that the idle task picks up, and placement around CPUs that never came up.
  `tests/kernel/smp/ap_boot_l1.pdx` checks that each AP sets its online bit and an absent one does not.
  `tests/kernel/apic/ipi_l1.pdx` sends the kick to the Percpu APIC id and checks that a refused one
  writes nothing and logs once.
- **L2**, `tools/l2/tests/sched_wait_model.rs`. Both modes are clean, with and without an exit and
  reap. Every mechanism above has a mutant that the model catches.
