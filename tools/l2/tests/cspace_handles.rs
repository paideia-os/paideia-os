//! CS_PRIVATE handle arrays (design/capabilities/per-task-cspace.md step 3): cap/cspace_handles.pdx against a Rust
//! model of a cspace over the global rows. A handle resolves only while its row is live at the handle's
//! generation; install takes the lowest free index; put never overwrites; copy carries one flag, never a linear
//! kind under H_INHERIT.
use proptest::prelude::*;

const SLOTS: usize = 256; // CAP_SLOT_MAX
const CS: usize = 128; // CSPACE_SLOTS
const CLAIMED: u64 = 0xC1A1ED; // CAP_KIND_CLAIMED
const EBADF: u64 = -9i64 as u64;
const EEXIST: u64 = -17i64 as u64;
const ENOSPC: u64 = -28i64 as u64;
const ROWS: [u64; 4] = [200, 201, 202, 203];
const KINDS: [u64; 5] = [5, 0x1F0, 0x196, 0, CLAIMED]; // an endpoint, two linear kinds, empty, claimed

extern "sysv64" {
    fn cap_mint_write(slot: u64, kind: u64, rights: u64, target: u64);
    fn cap_row_gen_bump(slot: u64);
    fn cap_row_gen_get(slot: u64) -> u64;
    fn cspace_row_kind(row: u64) -> u64;
    fn cspace_handle_make(row: u64, flags: u64) -> u64;
    fn cspace_handle_row(cs: u64, index: u64) -> u64;
    fn cspace_handle_get(cs: u64, index: u64) -> u64;
    fn cspace_handle_put(cs: u64, index: u64, handle: u64) -> u64;
    fn cspace_handle_swap(cs: u64, index: u64, old: u64, new: u64) -> u64;
    fn cspace_handle_install(cs: u64, handle: u64) -> u64;
    fn cspace_handle_take(cs: u64, index: u64) -> u64;
    fn cspace_handle_find(cs: u64, row: u64) -> u64;
    fn cspace_handles_copy(src: u64, dst: u64, flag: u64) -> u64;
}

// cap/mint.pdx's cap_mint allocates through the slab; this test mints by slot and never calls it.
#[no_mangle]
pub extern "sysv64" fn slab_alloc() -> u64 {
    SLOTS as u64
}

struct Model {
    gen: Vec<u64>,
    kind: Vec<u64>,
    cs: Vec<u64>,
}

impl Model {
    fn live(&self, h: u64) -> u64 {
        let row = (h & 0xFFFF) as usize;
        if h == 0 || row >= SLOTS || (self.gen[row] & 0xFFFF_FFFF) != (h >> 16) & 0xFFFF_FFFF {
            return EBADF;
        }
        if self.kind[row] == 0 || self.kind[row] == CLAIMED { EBADF } else { row as u64 }
    }
    fn make(&self, row: u64, flags: u64) -> u64 {
        row | (self.gen[row as usize] & 0xFFFF_FFFF) << 16 | (flags & 0xFF) << 48
    }
}

#[derive(Debug, Clone)]
enum Op {
    Mint(usize, usize),
    Bump(usize),
    Install(usize, u64),
    Fill(usize),
    Put(u64, usize, u64),
    PutRaw(u64, u64),
    Take(u64),
    Resolve(u64),
    Find(usize),
    Swap(u64, bool, u64),
    Copy(u64),
}

fn op() -> impl Strategy<Value = Op> {
    let r = 0..ROWS.len();
    prop_oneof![
        (r.clone(), 0..KINDS.len()).prop_map(|(a, b)| Op::Mint(a, b)),
        r.clone().prop_map(Op::Bump),
        (r.clone(), 0u64..4).prop_map(|(a, f)| Op::Install(a, f)),
        r.clone().prop_map(Op::Fill),
        (0u64..CS as u64 + 4, r.clone(), 0u64..4).prop_map(|(i, a, f)| Op::Put(i, a, f)),
        (0u64..CS as u64, any::<u64>()).prop_map(|(i, h)| Op::PutRaw(i, h)),
        (0u64..CS as u64 + 4).prop_map(Op::Take),
        (0u64..CS as u64 + 4).prop_map(Op::Resolve),
        r.clone().prop_map(Op::Find),
        (0u64..8, any::<bool>(), 0u64..4).prop_map(|(i, b, f)| Op::Swap(i, b, f)),
        prop_oneof![Just(1u64), Just(2u64)].prop_map(Op::Copy),
    ]
}

proptest! {
    #[test]
    fn cspace_follows_the_model(ops in prop::collection::vec(op(), 1..96)) {
        let mut cs = vec![0u64; CS];
        let mut dst = vec![0xDEADu64; CS];
        let base = cs.as_mut_ptr() as u64;
        let mut m = Model {
            gen: (0..SLOTS as u64).map(|s| unsafe { cap_row_gen_get(s) }).collect(),
            kind: (0..SLOTS as u64).map(|s| unsafe { cspace_row_kind(s) }).collect(),
            cs: vec![0; CS],
        };
        for o in ops {
            match o {
                Op::Mint(r, k) => {
                    let row = ROWS[r];
                    unsafe { cap_mint_write(row, KINDS[k], 1, 0xA1) };
                    m.gen[row as usize] += 1;
                    m.kind[row as usize] = KINDS[k];
                }
                Op::Bump(r) => {
                    unsafe { cap_row_gen_bump(ROWS[r]) };
                    m.gen[ROWS[r] as usize] += 1;
                }
                Op::Install(r, f) => {
                    let h = unsafe { cspace_handle_make(ROWS[r], f) };
                    prop_assert_eq!(h, m.make(ROWS[r], f));
                    let got = unsafe { cspace_handle_install(base, h) };
                    let want = match m.cs.iter().position(|&x| x == 0) {
                        _ if h == 0 => EBADF,
                        Some(i) => { m.cs[i] = h; i as u64 }
                        None => ENOSPC,
                    };
                    prop_assert_eq!(got, want);
                }
                Op::Fill(r) => {
                    let h = m.make(ROWS[r], 0);
                    loop {
                        let got = unsafe { cspace_handle_install(base, h) };
                        match m.cs.iter().position(|&x| x == 0) {
                            Some(i) => { prop_assert_eq!(got, i as u64); m.cs[i] = h; }
                            None => { prop_assert_eq!(got, ENOSPC); break; }
                        }
                    }
                }
                Op::Put(i, r, f) => {
                    let h = m.make(ROWS[r], f);
                    let got = unsafe { cspace_handle_put(base, i, h) };
                    let want = if i as usize >= CS || h == 0 { EBADF }
                        else if m.cs[i as usize] != 0 { EEXIST }
                        else { m.cs[i as usize] = h; 0 };
                    prop_assert_eq!(got, want);
                }
                Op::PutRaw(i, h) => {
                    let got = unsafe { cspace_handle_put(base, i, h) };
                    let want = if h == 0 { EBADF } else if m.cs[i as usize] != 0 { EEXIST }
                        else { m.cs[i as usize] = h; 0 };
                    prop_assert_eq!(got, want);
                }
                Op::Take(i) => {
                    let got = unsafe { cspace_handle_take(base, i) };
                    let want = if (i as usize) < CS { std::mem::take(&mut m.cs[i as usize]) } else { 0 };
                    prop_assert_eq!(got, want);
                }
                Op::Resolve(i) => {
                    let got = unsafe { cspace_handle_row(base, i) };
                    let want = if (i as usize) < CS { m.live(m.cs[i as usize]) } else { EBADF };
                    prop_assert_eq!(got, want);
                    prop_assert_eq!(unsafe { cspace_handle_get(base, i) }, if (i as usize) < CS { m.cs[i as usize] } else { 0 });
                }
                Op::Find(r) => {
                    let row = ROWS[r];
                    let got = unsafe { cspace_handle_find(base, row) };
                    let want = m.cs.iter().position(|&h| h & 0xFFFF == row && m.live(h) == row)
                        .map_or(EBADF, |i| i as u64);
                    prop_assert_eq!(got, want);
                }
                Op::Swap(i, right, f) => {
                    let cur = m.cs[i as usize];
                    let old = if right { cur } else { cur ^ 1 };
                    let new = (cur & 0xFFFF_FFFF_FFFF) | f << 48;
                    let got = unsafe { cspace_handle_swap(base, i, old, new) };
                    let want = if old == cur { m.cs[i as usize] = new; 0 } else { EBADF };
                    prop_assert_eq!(got, want);
                }
                Op::Copy(flag) => {
                    let n = unsafe { cspace_handles_copy(base, dst.as_mut_ptr() as u64, flag) };
                    let mut copied = 0u64;
                    for i in 0..CS {
                        let h = m.cs[i];
                        let row = m.live(h);
                        let linear = row < SLOTS as u64 && matches!(m.kind[row as usize], 0x1F0 | 0x196);
                        let keep = (h >> 48) & flag != 0 && row < SLOTS as u64 && !(flag == 1 && linear);
                        prop_assert_eq!(dst[i], if keep { h } else { 0 }, "index {}", i);
                        copied += keep as u64;
                    }
                    prop_assert_eq!(n, copied);
                }
            }
        }
        prop_assert_eq!(&cs, &m.cs);
    }
}
