//! Transfer state machines (design/capabilities/per-task-cspace.md step 4) against Rust models: an endpoint's one
//! slot and its transit words (ipc/endpoint_table.pdx), and cap_grant's offer, address, withdraw and take
//! (cap/cap_grant.pdx). Owner keys come from the model's pids and generations through the stubs below.
use proptest::prelude::*;
use std::cell::{Cell, RefCell};

const EAGAIN: u64 = -11i64 as u64;
const ENOENT: u64 = -2i64 as u64;
const ESRCH: u64 = -3i64 as u64;
const EINVAL: u64 = -22i64 as u64;
const EPERM: u64 = -1i64 as u64;
const BADMSG: u64 = 0xFFFF_FFFF_FFFF_FFB6;
const OPEN: u64 = 1; // CAP_OFFER_OPEN
const GEN_MASK: u64 = 0xFFFF_FFFF_FFFF;
const EPS: [u64; 2] = [40, 41];
const ROWS: [u64; 4] = [210, 211, 212, 213];
const PIDS: [u64; 3] = [3, 4, 5];

#[allow(non_upper_case_globals)]
extern "sysv64" {
    fn endpoint_alloc_at(id: u64) -> u64;
    fn endpoint_free(id: u64);
    fn endpoint_write_pending_x(id: u64, hdr: u64, payload: u64, len: u64, transit: u64) -> u64;
    fn endpoint_take_pending(id: u64, hdr: u64, payload: u64, max: u64) -> u64;
    fn endpoint_transit(id: u64) -> u64;
    fn endpoint_alloc_fresh() -> u64;
    fn endpoint_root_set(id: u64, row: u64);
    fn endpoint_root_row(id: u64) -> u64;
    fn endpoint_root_clear(id: u64);
    fn cap_mint_write(slot: u64, kind: u64, rights: u64, target: u64);
    fn cspace_row_rights(row: u64) -> u64;
    fn cap_grant(op: u64, a: u64, b: u64) -> u64;
    static mut cap_owner: [u64; 256];
    static mut cap_offer_to: [u64; 256];
}

thread_local! {
    static CUR: Cell<u64> = const { Cell::new(0) };
    static GEN: RefCell<[u64; 64]> = const { RefCell::new([0; 64]) };
}

fn key(pid: u64) -> u64 {
    let g = GEN.with(|g| g.borrow()[pid as usize]) & GEN_MASK;
    if pid == 0 || pid >= 64 || g == 0 { 0 } else { g << 16 | pid }
}

fn live(k: u64) -> u64 {
    if k == 0 || k == u64::MAX { return k; }
    if key(k & 0xFFFF) == k { k } else { 0 }
}

// cap/mint.pdx's cap_mint allocates through the slab; this test mints by slot and never calls it.
#[no_mangle]
pub extern "sysv64" fn slab_alloc() -> u64 {
    256
}
#[no_mangle]
pub extern "sysv64" fn cap_owner_key_of_pid(pid: u64) -> u64 {
    key(pid)
}
#[no_mangle]
pub extern "sysv64" fn cap_owner_caller_key() -> u64 {
    key(CUR.with(|c| c.get()))
}
#[no_mangle]
pub extern "sysv64" fn cap_owner_live_key(row: u64) -> u64 {
    if row >= 256 { 0 } else { live(unsafe { (*std::ptr::addr_of!(cap_owner))[row as usize] }) }
}
#[no_mangle]
pub extern "sysv64" fn pipe_edge_grant_quota(_slot: u64, _key: u64) -> u64 {
    0
}
#[no_mangle]
pub extern "sysv64" fn pipe_edge_grant_charge(_slot: u64, _key: u64) {}

fn transit(id: u64) -> [u64; 8] {
    let p = unsafe { endpoint_transit(id) } as *const u64;
    std::array::from_fn(|i| unsafe { *p.add(i) })
}

#[derive(Debug, Clone)]
enum EpOp {
    Publish(usize, u64, Option<[u64; 3]>),
    BadLen(usize, bool),
    Take(usize, u64),
    Spend(usize),
    Recycle(usize),
    Fresh(u64),
}

fn ep_op() -> impl Strategy<Value = EpOp> {
    let e = 0..EPS.len();
    prop_oneof![
        (e.clone(), 0u64..64, prop::option::of(any::<[u64; 3]>())).prop_map(|(e, l, t)| EpOp::Publish(e, l, t)),
        (e.clone(), any::<bool>()).prop_map(|(e, b)| EpOp::BadLen(e, b)),
        (e.clone(), 0u64..80).prop_map(|(e, m)| EpOp::Take(e, m)),
        e.clone().prop_map(EpOp::Spend),
        e.clone().prop_map(EpOp::Recycle),
        (1u64..255).prop_map(EpOp::Fresh),
    ]
}

#[derive(Default, Clone)]
struct Ep {
    msg: Option<(u64, Vec<u8>, [u64; 3])>,
    taken: [u64; 3],
}

proptest! {
    #[test]
    fn endpoint_slot_and_transit_follow_the_model(ops in prop::collection::vec(ep_op(), 1..64)) {
        for id in EPS { unsafe { endpoint_free(id); prop_assert_eq!(endpoint_alloc_at(id), 0); } }
        let mut m = vec![Ep::default(); EPS.len()];
        for o in ops {
            match o {
                EpOp::Publish(e, len, t) => {
                    let src: Vec<u8> = (0..len).map(|i| (i as u8) ^ 0x5A).collect();
                    let hdr = len << 32 | 0x211;
                    let tp = t.as_ref().map_or(0, |a| a.as_ptr() as u64);
                    let got = unsafe { endpoint_write_pending_x(EPS[e], hdr, src.as_ptr() as u64, len, tp) };
                    let want = if m[e].msg.is_some() { 1 } else {
                        m[e].msg = Some((hdr, src.clone(), t.unwrap_or([0; 3])));
                        0
                    };
                    prop_assert_eq!(got, want);
                }
                EpOp::BadLen(e, over) => {
                    let (len, hdr) = if over { (4089, 4089u64 << 32 | 0x211) } else { (8, 9u64 << 32 | 0x211) };
                    let src = [0u8; 4096];
                    let got = unsafe { endpoint_write_pending_x(EPS[e], hdr, src.as_ptr() as u64, len, 0) };
                    prop_assert_eq!(got, if over { 3 } else { BADMSG });
                }
                EpOp::Take(e, max) => {
                    let mut hdr = 0u64;
                    let mut dst = vec![0xA5u8; 80];
                    let got = unsafe {
                        endpoint_take_pending(EPS[e], &mut hdr as *mut u64 as u64, dst.as_mut_ptr() as u64, max)
                    };
                    match m[e].msg.take() {
                        None => prop_assert_eq!(got, u64::MAX),
                        Some((h, p, t)) => {
                            prop_assert_eq!(got, p.len() as u64);
                            prop_assert_eq!(hdr, h);
                            let n = p.len().min(max as usize);
                            prop_assert_eq!(&dst[..n], &p[..n]);
                            prop_assert!(dst[n..].iter().all(|&b| b == 0xA5));
                            m[e].taken = t;
                        }
                    }
                }
                EpOp::Spend(e) => {
                    let p = unsafe { endpoint_transit(EPS[e]) } as *mut u64;
                    for i in 4..7 { unsafe { *p.add(i) = 0 }; }
                    m[e].taken = [0; 3];
                }
                EpOp::Recycle(e) => {
                    unsafe { endpoint_free(EPS[e]); prop_assert_eq!(endpoint_alloc_at(EPS[e]), 0); }
                    m[e] = Ep::default();
                }
                EpOp::Fresh(row) => {
                    let id = unsafe { endpoint_alloc_fresh() };
                    prop_assert!((64..128).contains(&id));
                    unsafe { endpoint_root_set(id, row) };
                    prop_assert_eq!(unsafe { endpoint_root_row(id) }, row);
                    unsafe { endpoint_root_clear(id) };
                    prop_assert_eq!(unsafe { endpoint_root_row(id) }, u64::MAX);
                    unsafe { endpoint_root_set(id, row); endpoint_free(id) };
                    prop_assert_eq!(unsafe { endpoint_root_row(id) }, u64::MAX);
                }
            }
            for (e, ep) in m.iter().enumerate() {
                let t = transit(EPS[e]);
                let queued = ep.msg.as_ref().map_or([0; 3], |x| x.2);
                prop_assert_eq!(&t[0..3], &queued[..], "queued, endpoint {}", EPS[e]);
                prop_assert_eq!(&t[4..7], &ep.taken[..], "taken, endpoint {}", EPS[e]);
            }
        }
    }
}

#[derive(Debug, Clone)]
enum GrantOp {
    Mint(usize, usize),
    Offer(usize, usize, u64),
    Address(usize, usize, usize),
    Withdraw(usize, usize),
    Take(usize, usize, u64),
    Reuse(usize),
}

fn grant_op() -> impl Strategy<Value = GrantOp> {
    let r = 0..ROWS.len();
    let p = 0..PIDS.len();
    prop_oneof![
        (r.clone(), p.clone()).prop_map(|(r, p)| GrantOp::Mint(r, p)),
        (p.clone(), r.clone(), 0u64..0x14).prop_map(|(p, r, x)| GrantOp::Offer(p, r, x)),
        (p.clone(), r.clone(), p.clone()).prop_map(|(p, r, t)| GrantOp::Address(p, r, t)),
        (p.clone(), r.clone()).prop_map(|(p, r)| GrantOp::Withdraw(p, r)),
        (p.clone(), p.clone(), prop_oneof![Just(0u64), Just(0x16u64), Just(0x17u64)])
            .prop_map(|(p, o, k)| GrantOp::Take(p, o, k)),
        p.clone().prop_map(GrantOp::Reuse),
    ]
}

#[derive(Clone, Copy, Default)]
struct Row {
    owner: u64,
    rights: u64,
    offer: u64,
}

proptest! {
    #[test]
    fn cap_grant_follows_the_model(ops in prop::collection::vec(grant_op(), 1..96)) {
        GEN.with(|g| { let mut g = g.borrow_mut(); for p in PIDS { g[p as usize] = 1; } });
        let mut m = [Row::default(); 4];
        for (i, row) in ROWS.iter().enumerate() {
            unsafe {
                cap_mint_write(*row, 0x16, 0xF, 0);
                (*std::ptr::addr_of_mut!(cap_owner))[*row as usize] = 0;
            }
            m[i] = Row { owner: 0, rights: 0xF, offer: 0 };
        }
        for o in ops {
            match o {
                GrantOp::Mint(r, p) => {
                    unsafe {
                        cap_mint_write(ROWS[r], 0x16, 0xF, 0);
                        (*std::ptr::addr_of_mut!(cap_owner))[ROWS[r] as usize] = key(PIDS[p]);
                    }
                    m[r] = Row { owner: key(PIDS[p]), rights: 0xF, offer: 0 };
                }
                GrantOp::Offer(p, r, rights) => {
                    CUR.with(|c| c.set(PIDS[p]));
                    let got = unsafe { cap_grant(1, ROWS[r], rights) };
                    let me = key(PIDS[p]);
                    let want = if me == 0 || live(m[r].owner) != me { EPERM }
                        else if rights == 0 || rights & !m[r].rights != 0 { EINVAL }
                        else { m[r].rights = rights; m[r].offer = OPEN; 0 };
                    prop_assert_eq!(got, want);
                }
                GrantOp::Address(p, r, t) => {
                    CUR.with(|c| c.set(PIDS[p]));
                    let got = unsafe { cap_grant(4, ROWS[r], PIDS[t]) };
                    let me = key(PIDS[p]);
                    let want = if me == 0 || live(m[r].owner) != me { EPERM }
                        else if key(PIDS[t]) == 0 { ESRCH }
                        else if m[r].offer == 0 { ENOENT }
                        else { m[r].offer = key(PIDS[t]); 0 };
                    prop_assert_eq!(got, want);
                }
                GrantOp::Withdraw(p, r) => {
                    CUR.with(|c| c.set(PIDS[p]));
                    let got = unsafe { cap_grant(3, ROWS[r], 0) };
                    let me = key(PIDS[p]);
                    let want = if me == 0 || live(m[r].owner) != me { EPERM }
                        else if m[r].offer == 0 { ENOENT }
                        else { m[r].offer = 0; 0 };
                    prop_assert_eq!(got, want);
                }
                GrantOp::Take(p, from, kind) => {
                    CUR.with(|c| c.set(PIDS[p]));
                    let got = unsafe { cap_grant(2, PIDS[from], kind) };
                    let (me, them) = (key(PIDS[p]), key(PIDS[from]));
                    let mut want = ENOENT;
                    if them == 0 { want = ESRCH; } else if me != 0 {
                        let mut open = false;
                        let mut hit = None;
                        for (i, row) in m.iter().enumerate() {
                            if row.offer != me && row.offer != OPEN { continue; }
                            if live(row.owner) != them { continue; }
                            if kind != 0 && kind != 0x16 { continue; }
                            if row.offer == me { hit = Some(i); break; }
                            open = true;
                        }
                        want = match hit {
                            Some(i) => { m[i].offer = 0; m[i].owner = me; ROWS[i] }
                            None if open => EAGAIN,
                            None => ENOENT,
                        };
                    }
                    prop_assert_eq!(got, want);
                }
                GrantOp::Reuse(p) => {
                    GEN.with(|g| g.borrow_mut()[PIDS[p] as usize] += 1);
                }
            }
            for (i, row) in ROWS.iter().enumerate() {
                let (owner, offer) = unsafe {
                    ((*std::ptr::addr_of!(cap_owner))[*row as usize], (*std::ptr::addr_of!(cap_offer_to))[*row as usize])
                };
                prop_assert_eq!(owner, m[i].owner, "owner, row {}", row);
                prop_assert_eq!(offer, m[i].offer, "offer, row {}", row);
                prop_assert_eq!(unsafe { cspace_row_rights(*row) }, m[i].rights, "rights, row {}", row);
            }
        }
    }
}
