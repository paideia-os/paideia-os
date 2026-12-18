//! Exhaustive interleaving model of the scheduler wait/wake protocol (design/kernel/sched-wait.md).
//! One waiter, up to two wakers, one signaller (SIGSTOP/SIGCONT). Each step is one atomic operation of
//! the .pdx function named in its comment; keep them in sync. x86-TSO: a waker's condition store sits
//! in a store buffer until a fence or a nondeterministic drain; locked ops are sequentially consistent.
//!
//! `Single` is today's kernel (only the BSP dispatches): the signaller runs only while the waiter is
//! outside the kernel wait path, and wakers are same-CPU ISRs that cannot run inside `commit` (IF masked).
//! It must find nothing. `Concurrent` lets every actor interleave freely, the SMP-dispatch future (#2738);
//! its counterexamples are pinned in `CONCURRENT_EXPECTED`, mapped to design/kernel/sched-wait.md §5.
//! When AP dispatch fixes one, this test fails: update the set deliberately.
use std::collections::{BTreeSet, HashSet};

const R: u8 = 0; // TASK_STATE_RUNNABLE
const P: u8 = 1; // TASK_STATE_PREPARED
const W: u8 = 2; // TASK_STATE_WAITING
const S: u8 = 3; // TASK_STATE_STOPPED

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
enum Mode { Single, Concurrent }

#[derive(Clone, Copy, PartialEq, Eq)]
enum Mutant { None, NoRecheck, CommitPlain, NoFence, CancelNoop, ContRunnable }

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
struct St {
    st: u8,        // task state word, TCB +8
    inq: u8,       // linked on a runqueue
    cond: u8,      // the waited-for condition, globally visible
    pk: u8,        // 0 running, 1 switching out (state WAITING, context not yet saved), 2 switched out
    wpc: u8,       // waiter program counter
    wk: [(u8, u8); 2], // waker (pc, store buffer holds cond=1)
    kpc: u8,
    kold: u8,
    kidx: u8,
}

fn run(mode: Mode, mutant: Mutant, nwk: usize, script: &[char]) -> BTreeSet<&'static str> {
    let init = St { st: R, inq: 1, cond: 0, pk: 0, wpc: 0, wk: [(0, 0); 2], kpc: 0, kold: 0, kidx: 0 };
    let mut seen: HashSet<St> = HashSet::new();
    let mut q = vec![init];
    seen.insert(init);
    let mut viol: BTreeSet<&'static str> = BTreeSet::new();
    let stopped_final = script.last() == Some(&'S');
    while let Some(s) = q.pop() {
        let mut next: Vec<St> = Vec::new();
        let single = mode == Mode::Single;
        // Single: while the signaller is mid-operation nothing else runs (same CPU, IF masked).
        let kbusy = single && s.kpc != 0;
        let in_commit = (3..=6).contains(&s.wpc);
        if s.st == S && s.inq == 1 && s.kpc != 2 { viol.insert("STOPPED task on runqueue"); }

        // ---- waiter
        if !kbusy {
            let mut n = s;
            match s.wpc {
                0 => { // sched_wait_prepare: lock cmpxchg RUNNABLE->PREPARED; STOPPED is left; else kassert_fail
                    if s.st == R { n.st = P; n.wpc = 1; next.push(n) }
                    else if s.st == S { n.wpc = 1; next.push(n) }
                    else { viol.insert("prepare saw non-RUNNABLE (kassert)"); }
                }
                1 => { // caller's condition re-check after prepare
                    n.wpc = if mutant == Mutant::NoRecheck { 3 } else if s.cond == 1 { 2 } else { 3 };
                    next.push(n)
                }
                2 => { // sched_wait_cancel: lock cmpxchg PREPARED->RUNNABLE (failure leaves a wake or stop)
                    if mutant != Mutant::CancelNoop && s.st == P { n.st = R }
                    n.wpc = 11; next.push(n)
                }
                3 => { // sched_wait_commit: read the state under sched_irq_save
                    if s.st == S { n.pk = 2; n.wpc = 9 } // swc_park: stopped, already unlinked by sys_kill
                    else if s.st == P { n.wpc = 4 } else { n.wpc = 11 } // else woken: swc_woken
                    next.push(n)
                }
                4 => { // sched_wait_commit: call runq_dequeue
                    if s.inq == 0 { viol.insert("commit dequeue of unlinked task"); }
                    n.inq = 0; n.wpc = 5; next.push(n)
                }
                5 => { // sched_wait_commit: lock cmpxchg PREPARED->WAITING
                    if mutant == Mutant::CommitPlain { n.st = W; n.pk = 1; n.wpc = 6 }
                    else if s.st == P { n.st = W; n.pk = 1; n.wpc = 6 }
                    else if s.st == S { n.pk = 1; n.wpc = 6 }  // stopped during the unlink: park
                    else { n.wpc = 7 }                         // woken during the unlink
                    next.push(n)
                }
                6 => { // sched_pick_next_r15 + sched_switch_r15 save the context
                    n.pk = 2; n.wpc = 9; next.push(n)
                }
                7 => { // sched_wait_commit: call runq_enqueue (woken during the unlink)
                    if s.inq == 1 { viol.insert("double enqueue (commit re-enqueue)"); }
                    n.inq = 1; n.wpc = 11; next.push(n)
                }
                9 => { // dispatcher resumes the task once RUNNABLE, queued and switched out
                    if s.st == R && s.inq == 1 && s.pk == 2 { n.pk = 0; n.wpc = 11; next.push(n) }
                }
                11 => { // wait ended; the caller loops while the condition is clear
                    if s.cond == 0 && s.st == R { n.wpc = 0; next.push(n) }
                }
                _ => {}
            }
        }
        // ---- wakers
        if !kbusy && !(single && in_commit) {
            for i in 0..nwk {
                let (pc, buf) = s.wk[i];
                let mut n = s;
                if buf == 1 { // store buffer drains
                    n.wk[i] = (pc, 0); n.cond = 1; next.push(n);
                }
                let mut n = s;
                match pc {
                    0 => { // publish the condition (plain store, buffered)
                        n.wk[i] = (if mutant == Mutant::NoFence { 2 } else { 1 }, 1); next.push(n)
                    }
                    1 => { // mfence in sched_wake_cas / sched_wake_kind, or the xchg slot take
                        if buf == 0 { n.wk[i] = (2, 0); next.push(n) }
                    }
                    2 => { // sched_wake_cas: load the state word
                        n.wk[i].0 = if s.st == P { 3 } else if s.st == W { 4 } else { 8 }; next.push(n)
                    }
                    3 => { // sched_wake_cas: lock cmpxchg PREPARED->RUNNABLE (returns 1, no enqueue)
                        if s.st == P { n.st = R; n.wk[i].0 = 8 } else { n.wk[i].0 = 2 }
                        next.push(n)
                    }
                    4 => { // sched_wake_cas: lock cmpxchg WAITING->RUNNABLE (returns 2)
                        if s.st == W { n.st = R; n.wk[i].0 = 5 } else { n.wk[i].0 = 2 }
                        next.push(n)
                    }
                    5 => { // sched_wake -> sched_enqueue_woken -> runq_enqueue(_remote)
                        if s.inq == 1 { viol.insert("double enqueue (waker)"); }
                        if s.pk == 1 { viol.insert("enqueue while waiter still switching out"); }
                        n.inq = 1; n.wk[i].0 = 8; next.push(n)
                    }
                    _ => {}
                }
            }
        }
        // ---- signaller (sys_kill_body)
        let k_may_start = !single
            || (matches!(s.wpc, 0 | 1 | 2 | 9 | 11) && s.wk[..nwk].iter().all(|&(p, b)| (p == 0 || p == 8) && b == 0));
        if (s.kidx as usize) < script.len() && (s.kpc != 0 || k_may_start) {
            let op = script[s.kidx as usize];
            let mut n = s;
            match (op, s.kpc) {
                ('S', 0) => { // kill_do_sigstop: load the state
                    if s.st == S { n.kidx += 1 } else { n.kold = s.st; n.kpc = 1 }
                    next.push(n)
                }
                ('S', 1) => { // lock cmpxchg old->STOPPED
                    if s.st == s.kold {
                        n.st = S;
                        if s.kold == R || s.kold == P { n.kpc = 2 } else { n.kpc = 0; n.kidx += 1 }
                    } else { n.kpc = 0 }
                    next.push(n)
                }
                ('S', 2) => { // kill_sigstop_unlink: call runq_dequeue (calling CPU's queue)
                    if s.inq == 0 { viol.insert("SIGSTOP dequeue of unlinked task (empties the queue)"); }
                    n.inq = 0; n.kpc = 0; n.kidx += 1; next.push(n)
                }
                ('C', 0) => { // kill_do_sigcont: lock cmpxchg STOPPED->WAITING
                    if s.st == S {
                        if mutant == Mutant::ContRunnable { n.st = R; n.kidx += 1 } else { n.st = W; n.kpc = 3 }
                    } else { n.kidx += 1 }
                    next.push(n)
                }
                ('C', 3) => { // sched_wake: sched_wake_cas loads the state
                    if s.st == P { n.kpc = 4 } else if s.st == W { n.kpc = 5 } else { n.kpc = 0; n.kidx += 1 }
                    next.push(n)
                }
                ('C', 4) => { // PREPARED->RUNNABLE
                    if s.st == P { n.st = R; n.kpc = 0; n.kidx += 1 } else { n.kpc = 3 }
                    next.push(n)
                }
                ('C', 5) => { // WAITING->RUNNABLE
                    if s.st == W { n.st = R; n.kpc = 6 } else { n.kpc = 3 }
                    next.push(n)
                }
                ('C', 6) => { // sched_enqueue_woken
                    if s.inq == 1 { viol.insert("double enqueue (SIGCONT)"); }
                    if s.pk == 1 { viol.insert("enqueue while waiter still switching out"); }
                    n.inq = 1; n.kpc = 0; n.kidx += 1; next.push(n)
                }
                _ => {}
            }
        }
        // ---- terminal state
        if next.is_empty() {
            let alldone = s.wk[..nwk].iter().all(|&(p, _)| p == 8) && s.kidx as usize >= script.len();
            if s.wpc == 9 && !(s.st == S && stopped_final) {
                viol.insert("lost wake: waiter parked with the condition set");
            } else if s.wpc == 11 && alldone {
                if !(s.st == R && s.inq == 1) && !(s.st == S && s.inq == 0) { viol.insert("bad final state"); }
            } else if s.wpc != 9 && s.wpc != 11 { viol.insert("stuck mid-wait"); }
        }
        for n in next { if seen.insert(n) { q.push(n); } }
    }
    viol
}

const SCRIPTS: [&[char]; 5] = [&[], &['S'], &['S', 'C'], &['S', 'C', 'S', 'C'], &['S', 'C']];
// (wakers, script): every scenario has a waker, so a parked waiter with the condition set is a real hang.
const SCENARIOS: [(usize, usize); 6] = [(1, 0), (2, 0), (1, 1), (1, 2), (2, 4), (1, 3)];

fn union(mode: Mode, mutant: Mutant) -> BTreeSet<&'static str> {
    let mut all = BTreeSet::new();
    for &(n, s) in SCENARIOS.iter() { all.extend(run(mode, mutant, n, SCRIPTS[s])); }
    all
}

/// Cross-CPU hazards; the numbers refer to the §5 list of design/kernel/sched-wait.md.
const CONCURRENT_EXPECTED: [&str; 8] = [
    "STOPPED task on runqueue",                                  // hazard 2
    "SIGSTOP dequeue of unlinked task (empties the queue)",      // hazard 2
    "commit dequeue of unlinked task",                           // runqueue locks / remote dequeue
    "double enqueue (SIGCONT)",                                  // runqueue locks / remote dequeue
    "double enqueue (commit re-enqueue)",                        // runqueue locks / remote dequeue
    "double enqueue (waker)",                                    // runqueue locks / remote dequeue
    "enqueue while waiter still switching out",                  // on-CPU handshake
    "prepare saw non-RUNNABLE (kassert)",                        // hazard 3
];
// "bad final state" also appears concurrently (a STOPPED task left queued); it is hazard 2's aftermath.

#[test]
fn single_dispatcher_protocol_is_clean() {
    assert_eq!(union(Mode::Single, Mutant::None), BTreeSet::new());
}

#[test]
fn concurrent_counterexamples_are_exactly_the_documented_ones() {
    let mut want: BTreeSet<&str> = CONCURRENT_EXPECTED.iter().copied().collect();
    want.insert("bad final state");
    assert_eq!(union(Mode::Concurrent, Mutant::None), want);
}

#[test]
fn model_kills_each_mutant() {
    for (m, kind) in [
        (Mutant::NoRecheck, "lost wake: waiter parked with the condition set"),
        (Mutant::CommitPlain, "lost wake: waiter parked with the condition set"),
        (Mutant::NoFence, "lost wake: waiter parked with the condition set"),
        (Mutant::CancelNoop, "bad final state"),
        (Mutant::ContRunnable, "bad final state"),
    ] {
        assert!(union(Mode::Concurrent, m).contains(kind), "mutant not killed: {kind}");
    }
    // The clean single-dispatcher result is only meaningful if that mode can fail too.
    assert!(union(Mode::Single, Mutant::NoRecheck).contains("lost wake: waiter parked with the condition set"));
    assert!(union(Mode::Single, Mutant::ContRunnable).contains("bad final state"));
}
