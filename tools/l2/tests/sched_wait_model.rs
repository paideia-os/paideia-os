//! Exhaustive interleaving model of the wait/wake protocol over per-CPU runqueues
//! (design/kernel/sched-wait.md, design/kernel/sched-runqueue.md). One task T, up to two wakers, one
//! signaller (SIGSTOP/SIGCONT), one dispatcher per CPU. Each step is one atomic operation of the .pdx
//! function named in its comment; keep them in sync. x86-TSO: a waker's condition store sits in a
//! store buffer until a fence or a nondeterministic drain; every other shared access is a locked op,
//! or a load after one on the same CPU, so it is sequentially consistent.
//!
//! `Single` is the kernel as booted today (only the BSP dispatches): every actor is on CPU 0, the
//! signaller runs only while T is outside the kernel wait path, and wakers are same-CPU ISRs that
//! cannot run inside commit or a pick (IF masked). `Concurrent` puts the wakers, the signaller and a
//! second dispatcher (which also steals) on CPU 1; T runs on either CPU, so it races CPU 1's actors
//! from CPU 0 and shares IF-masked exclusion with them on CPU 1. Both must find nothing; each mutant
//! below removes one mechanism and must be caught. In the reap scenarios T may exit once its wait
//! ends, and its parent, a task on the actors' CPU, reaps it (sys_wait_body).
use std::collections::{BTreeSet, HashSet};

const R: u8 = 0; // TASK_STATE_RUNNABLE
const P: u8 = 1; // TASK_STATE_PREPARED
const W: u8 = 2; // TASK_STATE_WAITING
const S: u8 = 3; // TASK_STATE_STOPPED
const Z: u8 = 4; // TASK_STATE_ZOMBIE
const REAPED: u8 = 0xFF; // RQ_REAPED

fn parked(st: u8) -> bool { st == W || st == S || st == Z }
// TASK_OFF_RQ: 0 on no queue, 1 + 2c in CPU c's inbox (or held by its drain), 2 + 2c on c's list.
fn inbox_of(c: u8) -> u8 { 1 + 2 * c }
fn list_of(c: u8) -> u8 { 2 + 2 * c }

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
enum Mode { Single, Concurrent }

#[derive(Clone, Copy, PartialEq, Eq)]
enum Mutant {
    None, NoRecheck, CommitPlain, NoFence, CancelNoop,
    ReleaseNoRecheck, EnqueueNoClaim, SelectIgnoresOnCpu, DequeueNoCheck, NoSweep,
    ReapIgnoresClaim, ReapIgnoresOnCpu, ReapNoLock,
}

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
struct St {
    st: u8,
    rq: u8,
    lists: [u8; 2],           // copies of T linked on each CPU's list
    inbox: [u8; 2],           // copies of T pushed on each CPU's inbox
    cond: u8,                 // the waited-for condition, globally visible
    on: u8,                   // TASK_OFF_ON_CPU: 0, or 1 + the CPU running T or still saving it
    wpc: u8,                  // T's program counter
    wk: [(u8, u8, u8); 2],    // waker (pc, store buffer holds cond=1, enqueue target)
    kpc: u8,
    kold: u8,
    kidx: u8,
    ktgt: u8,
    dpc: [u8; 2],             // dispatcher pc per CPU
    dret: [u8; 2],            // where a dispatcher resumes after a release
    dtgt: [u8; 2],
    park: u8,                 // 1 + the CPU whose pick is T's own park
    reaped: u8,
}

fn copies(s: &St) -> u8 { s.lists[0] + s.lists[1] + s.inbox[0] + s.inbox[1] }

// sched_enqueue_woken: a CPU still holding T gets it back; otherwise the resuming CPU (cpu_mask 0).
// The read can be stale by the claim, so correctness rests on the select guard, not on this choice.
fn target(s: &St, me: u8) -> u8 {
    if s.on != 0 { s.on - 1 } else { me }
}

// runq_enqueue (tgt == me) / runq_enqueue_remote: claim TASK_OFF_RQ from 0 by CAS, then link or push.
fn enqueue(n: &mut St, me: u8, tgt: u8, m: Mutant, who: &'static str, viol: &mut BTreeSet<&'static str>) {
    if n.rq != 0 && m != Mutant::EnqueueNoClaim { return; }
    if copies(n) != 0 { viol.insert(who); }
    if n.reaped != 0 { viol.insert("queued after reap"); }
    if tgt == me { n.rq = list_of(me); n.lists[me as usize] = (n.lists[me as usize] + 1).min(2); }
    else { n.rq = inbox_of(tgt); n.inbox[tgt as usize] = (n.inbox[tgt as usize] + 1).min(2); }
}

fn run(mode: Mode, m: Mutant, nwk: usize, script: &[char], exits: bool) -> BTreeSet<&'static str> {
    let single = mode == Mode::Single;
    let ncpu: u8 = if single { 1 } else { 2 };
    let rc: u8 = if single { 0 } else { 1 }; // the CPU wakers and the signaller run on
    let init = St {
        st: R, rq: list_of(0), lists: [1, 0], inbox: [0, 0], cond: 0, on: 1, wpc: 0,
        wk: [(0, 0, 0); 2], kpc: 0, kold: 0, kidx: 0, ktgt: 0, dpc: [0; 2], dret: [0; 2], dtgt: [0; 2], park: 0,
        reaped: 0,
    };
    let mut seen: HashSet<St> = HashSet::new();
    let mut q = vec![init];
    seen.insert(init);
    let mut viol: BTreeSet<&'static str> = BTreeSet::new();
    let stopped_final = script.last() == Some(&'S');
    while let Some(s) = q.pop() {
        let mut next: Vec<St> = Vec::new();
        // Exclusion on the actors' CPU: sys_kill and a pick run with IF masked, and so do commit and
        // the park while T runs there; wakers are ISRs that fire outside those.
        let t_on_rc = s.on == 1 + rc && s.wpc != 9;
        let kbusy = s.kpc != 0;
        let in_commit = (3..=8).contains(&s.wpc) || matches!(s.wpc, 20 | 21 | 60);
        let rc_busy = s.dpc[rc as usize] != 0;
        let wk_idle = s.wk[..nwk].iter().all(|&(p, b, _)| (p == 0 || p == 8) && b == 0);

        // ---- T
        if !(kbusy && t_on_rc) {
            let mut n = s;
            let c = s.on.wrapping_sub(1); // T's CPU while it runs
            match s.wpc {
                0 => { // sched_wait_prepare: lock cmpxchg RUNNABLE->PREPARED; STOPPED is left; else kassert_fail
                    if s.st == R { n.st = P; n.wpc = 1; next.push(n) }
                    else if s.st == S { n.wpc = 1; next.push(n) }
                    else { viol.insert("prepare saw non-RUNNABLE (kassert)"); }
                }
                1 => { // the caller's condition re-check after prepare
                    n.wpc = if m == Mutant::NoRecheck || s.cond == 0 { 3 } else { 2 };
                    next.push(n)
                }
                2 => { // sched_wait_cancel: lock cmpxchg PREPARED->RUNNABLE
                    if m != Mutant::CancelNoop && s.st == P { n.st = R }
                    n.wpc = 11; next.push(n)
                }
                3 => { // sched_wait_commit: read the state under sched_irq_save
                    n.wpc = if s.st == S { 6 } else if s.st == P { 4 } else { 11 };
                    next.push(n)
                }
                4 => { // sched_wait_commit -> runq_dequeue: unlink only if TASK_OFF_RQ names our list
                    if s.rq == list_of(c) || m == Mutant::DequeueNoCheck {
                        if s.lists[c as usize] == 0 { viol.insert("dequeue of unlinked task"); }
                        else { n.lists[c as usize] -= 1 }
                        n.rq = 0;
                    }
                    n.wpc = 5; next.push(n)
                }
                5 => { // sched_wait_commit: lock cmpxchg PREPARED->WAITING
                    if m == Mutant::CommitPlain || s.st == P { n.st = W; n.wpc = 6 }
                    else if s.st == S { n.wpc = 6 }     // stopped during the unlink: park
                    else { n.wpc = 7 }                  // woken during the unlink
                    next.push(n)
                }
                7 => { // sched_wait_commit -> runq_enqueue (woken during the unlink)
                    enqueue(&mut n, c, c, m, "double enqueue (commit re-enqueue)", &mut viol);
                    n.wpc = 11; next.push(n)
                }
                6 => { // swc_park: sched_pick_next_r15 on T's CPU
                    if s.dpc[c as usize] == 0 { n.dpc[c as usize] = 1; n.park = 1 + c; n.wpc = 60; next.push(n) }
                }
                8 => { // sched_switch_r15: T is saved, so its on_cpu is cleared
                    n.on = 0; n.wpc = if s.st == Z { 30 } else { 9 }; next.push(n)
                }
                11 => { // the wait ended; the caller loops while the condition is clear
                    if s.cond == 0 { n.wpc = 0; next.push(n) }
                    else if exits { n.wpc = 20; next.push(n) }
                }
                20 => { // sys_exit_body: a plain store of ZOMBIE
                    n.st = Z; n.wpc = 21; next.push(n)
                }
                21 => { // dispatch_exit -> runq_dequeue, then its pick and switch (6, 60, 8)
                    if s.rq == list_of(c) {
                        if s.lists[c as usize] == 0 { viol.insert("dequeue of unlinked task"); }
                        else { n.lists[c as usize] -= 1 }
                        n.rq = 0;
                    }
                    n.wpc = 6; next.push(n)
                }
                _ => {} // 9 parked, 30 gone, 60 inside its own pick: other actors move T on
            }
        }

        // ---- dispatchers: sched_pick_next_r15 = runq_drain, runq_sweep, sched_pick_select
        for x in 0..ncpu {
            let xi = x as usize;
            let mut n = s;
            match s.dpc[xi] {
                0 => {
                    let free = s.on != 1 + x && !(x == rc && (kbusy || !wk_idle));
                    if free && (s.inbox[xi] > 0 || s.lists[xi] > 0) {
                        n.dpc[xi] = 1; next.push(n)
                    } else if free && !single && s.inbox[xi] == 0 && s.lists[xi] == 0 && s.inbox[1 - xi] > 0
                        && s.on == 0
                    { // sched_try_steal: take the sibling's inbox, leaving a task still on a CPU
                        n.inbox[1 - xi] -= 1; n.inbox[xi] += 1; n.rq = inbox_of(x); next.push(n)
                    }
                }
                1 => { // runq_drain: a task parked since its push is released, the rest are linked
                    if s.inbox[xi] > 0 {
                        n.inbox[xi] -= 1;
                        if parked(s.st) { n.dret[xi] = 2; n.dpc[xi] = 10 }
                        else { n.lists[xi] += 1; n.rq = list_of(x); n.dpc[xi] = 2 }
                    } else { n.dpc[xi] = 2 }
                    next.push(n)
                }
                2 => { // runq_sweep: unlink a parked task before selecting
                    if s.lists[xi] > 0 && parked(s.st) && m != Mutant::NoSweep {
                        n.lists[xi] -= 1; n.dret[xi] = 3; n.dpc[xi] = 10;
                    } else { n.dpc[xi] = 3 }
                    next.push(n)
                }
                3 => { // sched_pick_select (not parked, on_cpu 0 or this CPU), then sched_switch_r15
                    let on_ok = s.on == 0 || s.on == 1 + x || m == Mutant::SelectIgnoresOnCpu;
                    if s.lists[xi] > 0 && (!parked(s.st) || m == Mutant::NoSweep) && on_ok {
                        if parked(s.st) { viol.insert("parked task dispatched"); }
                        if s.on != 0 && s.on != 1 + x {
                            viol.insert("dispatched while still switching out");
                        } else if s.park == 1 + x {
                            n.wpc = 11; n.dpc[xi] = 0; n.park = 0; next.push(n) // picked itself: no switch
                        } else if s.wpc == 9 {
                            n.wpc = 11; n.on = 1 + x; n.dpc[xi] = 0; next.push(n)
                        } else {
                            viol.insert("dispatched while running elsewhere");
                        }
                    } else {
                        if s.park == 1 + x { n.wpc = 8; n.park = 0 }
                        n.dpc[xi] = 0; next.push(n)
                    }
                }
                10 => { // runq_release: xchg TASK_OFF_RQ <- 0
                    n.rq = 0; n.dpc[xi] = 11; next.push(n)
                }
                11 => { // runq_release: re-check, since a resume that found T still held did not enqueue it
                    if parked(s.st) || m == Mutant::ReleaseNoRecheck { n.dpc[xi] = s.dret[xi] }
                    else { n.dtgt[xi] = target(&s, x); n.dpc[xi] = 12 }
                    next.push(n)
                }
                12 => { // runq_release -> sched_enqueue_woken
                    enqueue(&mut n, x, s.dtgt[xi], m, "double enqueue (release)", &mut viol);
                    n.dpc[xi] = s.dret[xi]; next.push(n)
                }
                _ => {}
            }
        }

        // ---- wakers
        if !kbusy && !(t_on_rc && in_commit) && !rc_busy {
            for i in 0..nwk {
                let (pc, buf, tgt) = s.wk[i];
                let mut n = s;
                if buf == 1 { // the store buffer drains
                    n.wk[i] = (pc, 0, tgt); n.cond = 1; next.push(n);
                }
                let mut n = s;
                match pc {
                    0 => { // publish the condition (plain store, buffered)
                        n.wk[i] = (if m == Mutant::NoFence { 2 } else { 1 }, 1, 0); next.push(n)
                    }
                    1 => { // mfence in sched_wake_cas / sched_wake_kind, or the xchg slot take
                        if buf == 0 { n.wk[i].0 = 2; next.push(n) }
                    }
                    2 => { // sched_wake_cas: load the state word
                        n.wk[i].0 = if s.st == P { 3 } else if s.st == W { 4 } else { 8 }; next.push(n)
                    }
                    3 => { // sched_wake_cas: lock cmpxchg PREPARED->RUNNABLE (still queued: no enqueue)
                        if s.st == P { n.st = R; n.wk[i].0 = 8 } else { n.wk[i].0 = 2 }
                        next.push(n)
                    }
                    4 => { // sched_wake_cas: lock cmpxchg WAITING->RUNNABLE
                        if s.st == W { n.st = R; n.wk[i].0 = 5 } else { n.wk[i].0 = 2 }
                        next.push(n)
                    }
                    5 => { // sched_enqueue_woken: read on_cpu, pick the CPU
                        n.wk[i] = (6, buf, target(&s, rc)); next.push(n)
                    }
                    6 => { // runq_enqueue / runq_enqueue_remote
                        enqueue(&mut n, rc, tgt, m, "double enqueue (waker)", &mut viol);
                        n.wk[i].0 = 8; next.push(n)
                    }
                    _ => {}
                }
            }
        }

        // ---- signaller (sys_kill_body)
        // Sharing T's CPU, the signaller is T itself or runs while T is preempted outside the wait path.
        let k_may_start = wk_idle && (!t_on_rc || matches!(s.wpc, 0 | 1 | 2 | 11));
        if (s.kidx as usize) < script.len() && (s.kpc != 0 || k_may_start) && !rc_busy {
            let op = script[s.kidx as usize];
            let mut n = s;
            let done = |n: &mut St| { n.kpc = 0; n.kidx += 1; };
            match (op, s.kpc) {
                ('S', 0) => { // kill_do_sigstop: load the state; a ZOMBIE is never stopped
                    if s.st == S || s.st == Z { n.kidx += 1 } else { n.kold = s.st; n.kpc = 1 }
                    next.push(n)
                }
                ('S', 1) => { // lock cmpxchg old->STOPPED; a WAITING task is on no queue
                    if s.st == s.kold {
                        n.st = S;
                        if s.kold == W { done(&mut n) } else { n.kpc = 2 }
                    } else { n.kpc = 0 }
                    next.push(n)
                }
                ('S', 2) => { // runq_unlink_parked: only a task on this CPU's own list
                    if s.rq == list_of(rc) {
                        if s.lists[rc as usize] == 0 { viol.insert("SIGSTOP dequeue of unlinked task"); }
                        else { n.lists[rc as usize] -= 1 }
                        n.kpc = 3;
                    } else { done(&mut n) }
                    next.push(n)
                }
                ('S', 3) => { // runq_release: xchg TASK_OFF_RQ <- 0
                    n.rq = 0; n.kpc = 4; next.push(n)
                }
                ('S', 4) => { // runq_release: re-check
                    if parked(s.st) || m == Mutant::ReleaseNoRecheck { done(&mut n) }
                    else { n.ktgt = target(&s, rc); n.kpc = 5 }
                    next.push(n)
                }
                ('S', 5) => {
                    enqueue(&mut n, rc, s.ktgt, m, "double enqueue (release)", &mut viol);
                    done(&mut n); next.push(n)
                }
                ('C', 0) => { // kill_do_sigcont: lock cmpxchg STOPPED->RUNNABLE
                    if s.st == S { n.st = R; n.kpc = 6 } else { n.kidx += 1 }
                    next.push(n)
                }
                ('C', 6) => { // sched_enqueue_woken: read on_cpu
                    n.ktgt = target(&s, rc); n.kpc = 7; next.push(n)
                }
                ('C', 7) => {
                    enqueue(&mut n, rc, s.ktgt, m, "double enqueue (SIGCONT)", &mut viol);
                    done(&mut n); next.push(n)
                }
                _ => {}
            }
        }

        // ---- the parent's wait4 (sys_wait_body), a task on the actors' CPU
        if exits && s.reaped == 0 && s.st == Z && !t_on_rc && !kbusy && !rc_busy && wk_idle {
            let off_cpu = s.on == 0 || m == Mutant::ReapIgnoresOnCpu;
            let unclaimed = s.rq == 0 || m == Mutant::ReapIgnoresClaim;
            if off_cpu && unclaimed { // otherwise it sleeps a tick and scans again
                let mut n = s;
                if s.on != 0 { viol.insert("reaped while still on a CPU"); }
                if s.rq != 0 || copies(&s) != 0 { viol.insert("reaped while queued"); }
                if s.rq == 0 && m != Mutant::ReapNoLock { n.rq = REAPED }
                n.reaped = 1; next.push(n)
            }
        }

        // ---- terminal state
        if next.is_empty() {
            let alldone = s.wk[..nwk].iter().all(|&(p, _, _)| p == 8) && s.kidx as usize >= script.len();
            if s.wpc == 9 {
                if s.st == R && copies(&s) == 0 {
                    viol.insert("runnable task on no queue");
                } else if !(s.st == S && stopped_final) {
                    viol.insert("lost wake: waiter parked with the condition set");
                }
            } else if s.wpc == 11 && alldone {
                // A running task is on exactly one queue (any CPU's: a late resumer may have put it on
                // another), and TASK_OFF_RQ names that queue.
                let one = (0..2u8).any(|c| {
                    let ci = c as usize;
                    (s.lists[ci] == 1 && s.rq == list_of(c)) || (s.inbox[ci] == 1 && s.rq == inbox_of(c))
                });
                let queued = copies(&s) == 1 && one;
                let off_queue = copies(&s) == 0 && s.rq == 0;
                // A task stopped while running keeps running to its stop point, linked or not.
                if !(s.st == R && queued) && !(s.st == S && (queued || off_queue)) {
                    viol.insert("bad final state");
                }
            } else if s.wpc == 30 {
                if s.reaped == 0 { viol.insert("zombie never reaped"); }
            } else if s.wpc != 9 && s.wpc != 11 { viol.insert("stuck mid-wait"); }
        }
        for n in next { if seen.insert(n) { q.push(n); } }
    }
    viol
}

const SCRIPTS: [&[char]; 5] = [&[], &['S'], &['S', 'C'], &['S', 'C', 'S', 'C'], &['S', 'C']];
// (wakers, script): every scenario has a waker, so a parked waiter with the condition set is a real hang.
const SCENARIOS: [(usize, usize); 6] = [(1, 0), (2, 0), (1, 1), (1, 2), (2, 4), (1, 3)];
// The same, with T exiting once its wait ends and its parent reaping it.
const REAP_SCENARIOS: [(usize, usize); 3] = [(1, 0), (1, 2), (2, 4)];

fn union(mode: Mode, m: Mutant) -> BTreeSet<&'static str> {
    let mut all = BTreeSet::new();
    for &(n, s) in SCENARIOS.iter() { all.extend(run(mode, m, n, SCRIPTS[s], false)); }
    for &(n, s) in REAP_SCENARIOS.iter() { all.extend(run(mode, m, n, SCRIPTS[s], true)); }
    all
}

#[test]
fn single_dispatcher_protocol_is_clean() {
    assert_eq!(union(Mode::Single, Mutant::None), BTreeSet::new());
}

/// The cross-CPU hazards of design/kernel/sched-wait.md §5 are closed (design/kernel/sched-runqueue.md).
#[test]
fn concurrent_dispatch_is_clean() {
    assert_eq!(union(Mode::Concurrent, Mutant::None), BTreeSet::new());
}

#[test]
fn model_kills_each_mutant() {
    for (m, kind) in [
        (Mutant::NoRecheck, "lost wake: waiter parked with the condition set"),
        (Mutant::CommitPlain, "lost wake: waiter parked with the condition set"),
        (Mutant::NoFence, "lost wake: waiter parked with the condition set"),
        (Mutant::CancelNoop, "bad final state"),
        (Mutant::ReleaseNoRecheck, "runnable task on no queue"),
        (Mutant::EnqueueNoClaim, "double enqueue (SIGCONT)"),
        (Mutant::SelectIgnoresOnCpu, "dispatched while still switching out"),
        (Mutant::DequeueNoCheck, "dequeue of unlinked task"),
        (Mutant::NoSweep, "parked task dispatched"),
        (Mutant::ReapIgnoresClaim, "reaped while queued"),
        (Mutant::ReapIgnoresOnCpu, "reaped while still on a CPU"),
        (Mutant::ReapNoLock, "queued after reap"),
    ] {
        assert!(union(Mode::Concurrent, m).contains(kind), "mutant not killed: {kind}");
    }
    // The clean single-dispatcher result is only meaningful if that mode can fail too.
    assert!(union(Mode::Single, Mutant::NoRecheck).contains("lost wake: waiter parked with the condition set"));
    assert!(union(Mode::Single, Mutant::CancelNoop).contains("bad final state"));
}
