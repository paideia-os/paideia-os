//! The kernel's boundary-frame validator (src/kernel/core/cap/pipeline_edge_boundary.pdx) against
//! libpdx-pipeline-rt's _prt_decode, whose rules it copies: on a frame of at most PEB_FRAME_MAX bytes
//! both return the same status.
#[path = "common/prt_ref.rs"]
mod prt_ref;

use proptest::prelude::*;
use proptest::sample::Index;
use proptest::test_runner::TestRunner;
use prt_ref::*;
use std::cell::RefCell;
use std::collections::BTreeMap;

extern "sysv64" {
    fn peb_frame_check(frame: *const u8, len: u64) -> u64;
    // The kernel's and the codec's own constants, so each is written once.
    static PEB_FRAME_MAX: u64;
    static PRT_MIN_FRAME: u64;
    static PRT_ERR_BAD_DESC: u64;
    static PRT_ERR_TOO_LARGE: u64;
    static PRT_ERR_OUT_TOO_SMALL: u64;
}

// The ring and row half of pipeline_edge_boundary.pdx links against these; peb_frame_check calls none.
macro_rules! unreachable_kernel_fns {
    ($($f:ident),* $(,)?) => {$(
        #[no_mangle]
        extern "sysv64" fn $f() -> u64 {
            panic!(concat!(stringify!($f), " reached from the frame validator"))
        }
    )*};
}
unreachable_kernel_fns!(
    pe_row_role, pe_row_valid, pet_ring_free, pet_ring_mode, pet_ring_pop, pet_ring_push, pet_ring_set_mode,
    pet_ring_valid, pet_row_read_ring_id, phys_free, pipe_edge_bind_byrow, pipeline_edge_free,
    pipeline_edge_row_of_slot, sched_wake_kind, slot_cap_ring_reset, endpoint_torn_wake,
);
#[no_mangle]
#[allow(non_upper_case_globals)]
static _pet_ring_in_use: [u64; 16] = [0; 16];

/// (kernel, codec) statuses over one copy of `w` that ends at a PROT_NONE page.
fn check(w: &[u8]) -> (u64, u64) {
    let g = Guarded::new(w);
    let mut d = Desc::zeroed();
    unsafe { (peb_frame_check(g.ptr, w.len() as u64), _prt_decode(g.ptr, w.len() as u64, &mut d)) }
}

// Oracle exceptions:
// past PEB_FRAME_MAX the kernel refuses TOO_LARGE without reading, where _prt_decode has no size bound;
// a null frame is BAD_DESC for both at any length (null_frame_refused_at_any_length);
// _prt_decode's null-descriptor refusal has no kernel counterpart (its descriptor is stack scratch);
// the descriptor _prt_decode fills is not compared: the kernel keeps only the status.
fn kernel_expected(len: usize, codec: u64) -> u64 {
    if len as u64 > unsafe { PEB_FRAME_MAX } { unsafe { PRT_ERR_TOO_LARGE } } else { codec }
}

#[derive(Clone, Copy, Debug)]
enum Word {
    Table,
    Seg(usize),
    Tag,
    Lam,
    Attest,
}

#[derive(Clone, Copy, Debug)]
enum Val {
    Random(u64),
    Delta(i8),
    Zero,
    Ones,
}

#[derive(Clone, Debug)]
enum Mutation {
    None,
    Truncate(Index),
    Extend(Vec<u8>),
    TrailingWords(Vec<u64>), // counted in the segment table, so the frame stays valid
    ShrinkWords(Index),      // whole words cut, segment table to match
    Field { word: Word, lo: u32, width: u32, val: Val, pick: Index },
    ToggleLam,
    LamResealed(u16), // rights union replaced, check field recomputed
    OverCaps(Vec<[u8; 16]>),
    Flips(Vec<(Index, u8)>),
    Overwrite(Index, u64),
}

/// Each word either validator reads, with its bit fields as (low bit, width). The top of the flags
/// word is read by neither.
fn words() -> Vec<(Word, Vec<(u32, u32)>)> {
    let list = vec![(0, 2), (2, 30), (32, 3), (35, 29)];
    vec![
        (Word::Table, vec![(0, 32), (32, 32)]),
        (Word::Seg(0), vec![(0, 2), (2, 30), (32, 16), (48, 16)]),
        (Word::Seg(1), vec![(0, 64)]),
        (Word::Seg(2), vec![(0, 32), (32, 16), (48, 16)]),
        (Word::Seg(3), list.clone()),
        (Word::Seg(4), list.clone()),
        (Word::Seg(5), list),
        (Word::Tag, vec![(0, 2), (2, 30), (32, 16), (48, 16)]),
        (Word::Lam, vec![(0, 8), (8, 8), (16, 16), (32, 16), (48, 16)]),
        (Word::Attest, vec![(32, 16)]),
    ]
}

/// Frame offset of segment word i.
fn seg(i: usize) -> usize {
    8 + 8 * i
}

fn frame(r: &Rec, m: &Mutation) -> Vec<u8> {
    if let Mutation::OverCaps(caps) = m {
        return reference_encode(&Rec { caps: caps.clone(), ..r.clone() });
    }
    let mut w = reference_encode(r);
    let n = r.caps.len();
    let tag = seg(cap_tag_word(r));
    let get = |w: &[u8], at: usize| u64::from_le_bytes(w[at..at + 8].try_into().unwrap());
    let put = |w: &mut [u8], at: usize, v: u64| w[at..at + 8].copy_from_slice(&v.to_le_bytes());
    match m {
        Mutation::None | Mutation::OverCaps(_) => {}
        Mutation::Truncate(at) => w.truncate(at.index(w.len())),
        Mutation::Extend(tail) => w.extend_from_slice(tail),
        Mutation::TrailingWords(extra) => {
            extra.iter().for_each(|v| w.extend_from_slice(&v.to_le_bytes()));
            let words = (w.len() as u64 - 8) / 8;
            put(&mut w, 0, words << 32);
        }
        Mutation::ShrinkWords(at) => {
            let words = at.index((w.len() - 8) / 8);
            w.truncate(seg(words));
            put(&mut w, 0, (words as u64) << 32);
        }
        Mutation::Field { word, lo, width, val, pick } => {
            let at = match word {
                Word::Table => Some(0),
                Word::Seg(i) => Some(seg(*i)),
                Word::Tag => (n > 0).then_some(tag),
                Word::Lam => (n > 0).then_some(seg(6)),
                Word::Attest => (n > 0).then(|| tag + 8 + 16 * pick.index(n)),
            };
            if let Some(at) = at {
                let mask = if *width == 64 { u64::MAX } else { (1 << width) - 1 };
                let old = get(&w, at);
                let v = match val {
                    Val::Random(x) => *x,
                    Val::Delta(d) => ((old >> lo) & mask).wrapping_add(*d as u64),
                    Val::Zero => 0,
                    Val::Ones => u64::MAX,
                } & mask;
                put(&mut w, at, (old & !(mask << lo)) | (v << lo));
            }
        }
        Mutation::ToggleLam => {
            let flags = get(&w, seg(2));
            put(&mut w, seg(2), flags ^ (1 << 32));
        }
        Mutation::LamResealed(rights) => {
            if n > 0 {
                put(&mut w, seg(6), lam_seal(n as u64, *rights as u64));
            }
        }
        Mutation::Flips(flips) => {
            let len = w.len();
            flips.iter().for_each(|(at, bit)| w[at.index(len)] ^= 1 << bit);
        }
        Mutation::Overwrite(at, v) => {
            let i = at.index(w.len() / 8) * 8;
            put(&mut w, i, *v);
        }
    }
    w
}

fn mutation() -> impl Strategy<Value = Mutation> {
    let val = prop_oneof![
        2 => any::<u64>().prop_map(Val::Random),
        2 => (-3i8..=3).prop_map(Val::Delta),
        2 => Just(Val::Zero),
        1 => Just(Val::Ones),
    ];
    let field = (prop::sample::select(words()), any::<Index>(), val, any::<Index>()).prop_map(
        |((word, fs), f, val, pick)| {
            let (lo, width) = fs[f.index(fs.len())];
            Mutation::Field { word, lo, width, val, pick }
        },
    );
    prop_oneof![
        1 => Just(Mutation::None),
        1 => any::<Index>().prop_map(Mutation::Truncate),
        1 => prop::collection::vec(any::<u8>(), 1..24).prop_map(Mutation::Extend),
        1 => prop::collection::vec(any::<u64>(), 1..8).prop_map(Mutation::TrailingWords),
        1 => any::<Index>().prop_map(Mutation::ShrinkWords),
        12 => field,
        1 => Just(Mutation::ToggleLam),
        1 => any::<u16>().prop_map(Mutation::LamResealed),
        1 => prop::collection::vec(cap(), 9..=16).prop_map(Mutation::OverCaps),
        1 => prop::collection::vec((any::<Index>(), 0u8..8), 1..=4).prop_map(Mutation::Flips),
        1 => (any::<Index>(), any::<u64>()).prop_map(|(at, v)| Mutation::Overwrite(at, v)),
    ]
}

/// Valid and mutated frames on both sides of PEB_FRAME_MAX. Statuses are counted so the run fails
/// if any refusal class is never reached.
#[test]
fn kernel_matches_prt_decode() {
    let config = ProptestConfig { cases: 4096, failure_persistence: None, ..ProptestConfig::default() };
    let max = unsafe { PEB_FRAME_MAX } as usize;
    let recs = prop_oneof![7 => rec(), 1 => rec_with(max - 100..max + 12)]; // the second straddles the bound
    let hits = RefCell::new(BTreeMap::<u64, u32>::new());
    let result = TestRunner::new(config).run(&(recs, mutation()), |(r, m)| {
        let w = frame(&r, &m);
        let (kernel, codec) = check(&w);
        *hits.borrow_mut().entry(kernel).or_default() += 1;
        prop_assert_eq!(kernel, kernel_expected(w.len(), codec), "len {} codec {:#x}", w.len(), codec);
        Ok(())
    });
    if let Err(e) = result {
        panic!("{e}");
    }
    let hits = hits.into_inner();
    eprintln!("kernel statuses: {}", hits.iter().map(|(s, n)| format!("{s:#x}={n}")).collect::<Vec<_>>().join(" "));
    // BAD_DESC needs a null frame and OUT_TOO_SMALL is the encoder's.
    let (desc, small) = unsafe { (PRT_ERR_BAD_DESC, PRT_ERR_OUT_TOO_SMALL) };
    for s in std::iter::once(0).chain(ERR_BAND).filter(|&s| s != desc && s != small) {
        assert!(hits.contains_key(&s), "status {s:#x} never reached");
    }
}

/// Every prefix, every whole-word cut with a matching segment table, and every single-bit flip, of a
/// frame with metadata and of one whose capability list ends the segment.
#[test]
fn every_cut_and_bit_flip_agrees() {
    for meta in [vec![1, 2, 3], vec![]] {
        let caps = vec![attestation(1, 3, 0, 9), attestation(2, 4, 1, 0)];
        let w = reference_encode(&Rec { schema_id: 7, version: 3, payload: (0..40).collect(), caps, meta });
        let mut cases: Vec<(String, Vec<u8>)> = (0..=w.len()).map(|n| (format!("prefix {n}"), w[..n].to_vec())).collect();
        for words in 0..(w.len() - 8) / 8 {
            let mut m = w[..seg(words)].to_vec();
            m[4..8].copy_from_slice(&(words as u32).to_le_bytes());
            cases.push((format!("{words} words"), m));
        }
        for bit in 0..w.len() * 8 {
            let mut m = w.clone();
            m[bit / 8] ^= 1 << (bit % 8);
            cases.push((format!("bit {bit}"), m));
        }
        for (what, m) in cases {
            let (kernel, codec) = check(&m);
            assert_eq!(kernel, codec, "{}-byte frame, {what}", w.len());
        }
    }
}

#[test]
fn null_frame_refused_at_any_length() {
    let mut d = Desc::zeroed();
    let (min, max) = unsafe { (PRT_MIN_FRAME, PEB_FRAME_MAX) };
    for len in [0, min - 1, min, max, max + 1, u64::MAX] {
        unsafe {
            assert_eq!(peb_frame_check(std::ptr::null(), len), PRT_ERR_BAD_DESC, "len {len}");
            assert_eq!(_prt_decode(std::ptr::null(), len, &mut d), PRT_ERR_BAD_DESC, "len {len}");
        }
    }
}

/// A frame of exactly PEB_FRAME_MAX bytes passes; one word more is refused before any byte is read.
#[test]
fn frame_max_boundary() {
    let (min, max) = unsafe { (PRT_MIN_FRAME as usize, PEB_FRAME_MAX as usize) };
    let rec = |payload: usize| Rec { schema_id: 1, version: 0, payload: vec![0x5A; payload], caps: vec![], meta: vec![] };
    let at_max = reference_encode(&rec(max - min));
    assert_eq!(at_max.len(), max);
    assert_eq!(check(&at_max), (0, 0));
    let over = reference_encode(&rec(max - min + 1));
    assert_eq!(over.len(), max + 8);
    assert_eq!(check(&over), (unsafe { PRT_ERR_TOO_LARGE }, 0));
    let unreadable = Guarded::new(&[]);
    for len in [max as u64 + 1, u64::MAX] {
        assert_eq!(unsafe { peb_frame_check(unreadable.ptr, len) }, unsafe { PRT_ERR_TOO_LARGE }, "len {len}");
    }
}
