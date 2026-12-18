//! libpdx-pipeline-rt boundary_codec.pdx against an independent Rust encoder written from
//! design/terminal/wire-format.md §1.1 (single-segment Cap'n Proto, canonical pre-order layout).
use proptest::prelude::*;
use std::time::Instant;

#[repr(C)]
#[derive(Clone, Copy)]
struct Desc {
    schema_id: u64,
    version: u32,
    cap_count: u32,
    payload: *const u8,
    payload_len: u64,
    caps: *const u8,
    meta: *const u8,
    meta_len: u64,
    flags: u64,
}

extern "sysv64" {
    fn _prt_encode(desc: *const Desc, out: *mut u8, out_cap: u64) -> u64;
    fn _prt_decode(wire: *const u8, len: u64, desc: *mut Desc) -> u64;
}

const ERR_BAND: std::ops::RangeInclusive<u64> = 0x7211..=0x721D;

#[derive(Clone, Debug, PartialEq)]
struct Rec {
    schema_id: u64,
    version: u32,
    payload: Vec<u8>,
    caps: Vec<[u8; 16]>,
    meta: Vec<u8>,
}

fn attestation(kind: u32, rights: u16, flags: u16, id: u64) -> [u8; 16] {
    let mut a = [0u8; 16];
    a[0..4].copy_from_slice(&kind.to_le_bytes());
    a[4..6].copy_from_slice(&rights.to_le_bytes());
    a[6..8].copy_from_slice(&flags.to_le_bytes());
    a[8..16].copy_from_slice(&id.to_le_bytes());
    a
}

fn lam_word(caps: &[[u8; 16]]) -> u64 {
    let n = caps.len() as u64;
    let rights = caps.iter().fold(0u64, |acc, a| acc | u16::from_le_bytes([a[4], a[5]]) as u64);
    let attest = n * 16;
    let check = 0xA5A5 ^ ((1 + n + rights + attest) & 0xFFFF);
    1 | (n << 8) | (rights << 16) | (attest << 32) | (check << 48)
}

fn list_ptr(offset: usize, elem_size: u64, count: usize) -> u64 {
    1 | ((offset as u64) << 2) | (elem_size << 32) | ((count as u64) << 35)
}

fn reference_encode(r: &Rec) -> Vec<u8> {
    let n = r.caps.len();
    let mut data = Vec::new();
    if n > 0 {
        data.extend_from_slice(&lam_word(&r.caps).to_le_bytes());
    }
    data.extend_from_slice(&r.payload);
    let (pw, cw, mw) = (data.len().div_ceil(8), if n > 0 { 1 + 2 * n } else { 0 }, r.meta.len().div_ceil(8));
    let words = 6 + pw + cw + mw;
    let mut seg = vec![0u8; words * 8];
    let mut put = |word: usize, v: u64| seg[word * 8..word * 8 + 8].copy_from_slice(&v.to_le_bytes());
    put(0, (3 << 48) | (2 << 32));
    put(1, r.schema_id);
    put(2, r.version as u64 | ((n > 0) as u64) << 32);
    if !data.is_empty() {
        put(3, list_ptr(2, 2, data.len()));
    }
    let tc = 6 + pw;
    if n > 0 {
        put(4, list_ptr(tc - 5, 7, 2 * n));
        put(tc, (2 << 32) | ((n as u64) << 2));
    }
    let tm = tc + cw;
    if !r.meta.is_empty() {
        put(5, list_ptr(tm - 6, 2, r.meta.len()));
    }
    seg[48..48 + data.len()].copy_from_slice(&data);
    for (i, a) in r.caps.iter().enumerate() {
        let at = (tc + 1 + 2 * i) * 8;
        seg[at..at + 16].copy_from_slice(a);
    }
    seg[tm * 8..tm * 8 + r.meta.len()].copy_from_slice(&r.meta);
    let mut out = Vec::with_capacity(8 + seg.len());
    out.extend_from_slice(&0u32.to_le_bytes());
    out.extend_from_slice(&(words as u32).to_le_bytes());
    out.extend_from_slice(&seg);
    out
}

fn pdx_encode(r: &Rec) -> Result<Vec<u8>, u64> {
    let caps: Vec<u8> = r.caps.concat();
    let d = Desc {
        schema_id: r.schema_id,
        version: r.version,
        cap_count: r.caps.len() as u32,
        payload: r.payload.as_ptr(),
        payload_len: r.payload.len() as u64,
        caps: caps.as_ptr(),
        meta: r.meta.as_ptr(),
        meta_len: r.meta.len() as u64,
        flags: 0,
    };
    let mut out = vec![0u8; 8192];
    let st = unsafe { _prt_encode(&d, out.as_mut_ptr(), out.len() as u64) };
    if st & 0xFFFF_FFFF != 0 {
        return Err(st);
    }
    out.truncate((st >> 32) as usize);
    Ok(out)
}

/// Decodes from a copy that ends at a PROT_NONE page, so a read past the frame faults the test.
fn pdx_decode(wire: &[u8]) -> Result<Rec, u64> {
    let g = Guarded::new(wire);
    let mut d = Desc {
        schema_id: 0, version: 0, cap_count: 0, payload: std::ptr::null(), payload_len: 0,
        caps: std::ptr::null(), meta: std::ptr::null(), meta_len: 0, flags: 0,
    };
    let st = unsafe { _prt_decode(g.ptr, wire.len() as u64, &mut d) };
    if st != 0 {
        return Err(st);
    }
    let slice = |p: *const u8, n: u64| if n == 0 { Vec::new() } else { unsafe { std::slice::from_raw_parts(p, n as usize) }.to_vec() };
    let caps = slice(d.caps, d.cap_count as u64 * 16).chunks(16).map(|c| c.try_into().unwrap()).collect();
    Ok(Rec { schema_id: d.schema_id, version: d.version, payload: slice(d.payload, d.payload_len), caps, meta: slice(d.meta, d.meta_len) })
}

extern "C" {
    fn mmap(addr: *mut u8, len: usize, prot: i32, flags: i32, fd: i32, off: i64) -> *mut u8;
    fn mprotect(addr: *mut u8, len: usize, prot: i32) -> i32;
    fn munmap(addr: *mut u8, len: usize) -> i32;
}

struct Guarded {
    base: *mut u8,
    len: usize,
    ptr: *const u8,
}

impl Guarded {
    fn new(bytes: &[u8]) -> Self {
        const PAGE: usize = 4096;
        let data_pages = bytes.len().div_ceil(PAGE).max(1);
        let len = (data_pages + 1) * PAGE;
        unsafe {
            let base = mmap(std::ptr::null_mut(), len, 3, 0x22, -1, 0); // RW, MAP_PRIVATE | MAP_ANONYMOUS
            assert!(!base.is_null() && base as isize != -1, "mmap failed");
            assert_eq!(mprotect(base.add(data_pages * PAGE), PAGE, 0), 0);
            let ptr = base.add(data_pages * PAGE - bytes.len());
            std::ptr::copy_nonoverlapping(bytes.as_ptr(), ptr, bytes.len());
            Guarded { base, len, ptr }
        }
    }
}

impl Drop for Guarded {
    fn drop(&mut self) {
        unsafe { munmap(self.base, self.len) };
    }
}

fn rec() -> impl Strategy<Value = Rec> {
    let cap = (any::<u32>(), any::<u16>(), any::<u16>(), any::<u64>()).prop_map(|(k, r, f, i)| attestation(k, r, f, i));
    (
        1u64..,
        any::<u32>(),
        prop::collection::vec(any::<u8>(), 0..200),
        prop::collection::vec(cap, 0..=8),
        prop::collection::vec(any::<u8>(), 0..64),
    )
        .prop_map(|(schema_id, version, payload, caps, meta)| Rec { schema_id, version, payload, caps, meta })
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(2048))]

    #[test]
    fn encode_matches_reference(r in rec()) {
        prop_assert_eq!(pdx_encode(&r), Ok(reference_encode(&r)));
    }

    #[test]
    fn decode_inverts_reference(r in rec()) {
        prop_assert_eq!(pdx_decode(&reference_encode(&r)), Ok(r));
    }

    /// Damaged frames are refused in band or decode to a record that re-encodes canonically.
    #[test]
    fn damaged_frames_stay_in_bounds(r in rec(), at in any::<prop::sample::Index>(), v in any::<u64>(), cut in 0usize..16) {
        let mut w = reference_encode(&r);
        let i = at.index(w.len() / 8) * 8;
        w[i..i + 8].copy_from_slice(&v.to_le_bytes());
        w.truncate(w.len() - cut.min(w.len()));
        match pdx_decode(&w) {
            Ok(d) => prop_assert_eq!(pdx_decode(&reference_encode(&d)), Ok(d)),
            Err(e) => prop_assert!(ERR_BAND.contains(&e), "{:#x}", e),
        }
    }
}

fn sample() -> Rec {
    Rec { schema_id: 7, version: 3, payload: (0..40).collect(), caps: vec![attestation(1, 3, 0, 9), attestation(2, 4, 1, 0)], meta: vec![1, 2, 3] }
}

/// Every proper prefix, every longer frame and every segment-count word is refused in band.
#[test]
fn truncation_and_segment_table_refused() {
    let w = reference_encode(&sample());
    for n in 0..w.len() {
        let e = pdx_decode(&w[..n]).expect_err("prefix accepted");
        assert!(ERR_BAND.contains(&e), "len {n}: {e:#x}");
    }
    let mut longer = w.clone();
    longer.extend_from_slice(&[0; 8]);
    assert!(pdx_decode(&longer).is_err());
    for k in (1u32..300).chain([0xFFFF_FFFF, 0x8000_0000]) {
        let mut m = w.clone();
        m[0..4].copy_from_slice(&k.to_le_bytes());
        assert_eq!(pdx_decode(&m), Err(0x7216), "segment count {k}");
    }
}

/// Far, capability and struct pointers, wrong element sizes, and offsets or counts that leave the
/// segment, planted in each pointer slot of the root.
#[test]
fn hostile_pointers_refused() {
    let base = sample();
    let w = reference_encode(&base);
    let words = (w.len() - 8) / 8;
    let mut vals = vec![2u64, 3, 0xFFFF_FFFF_FFFF_FFFF, 0x8000_0000_0000_0000, 1 | (1 << 35)];
    for es in 0..8u64 {
        for count in [0usize, 1, 3, 40, words, words * 8, (1 << 29) - 1] {
            for off in [-1i64, 0, 1, 2, words as i64, -(words as i64), (1 << 29) - 1, -(1 << 29)] {
                vals.push(1 | (((off as u64) & 0x3FFF_FFFF) << 2) | (es << 32) | ((count as u64) << 35));
            }
        }
    }
    for off in [-2i64, -1, 0, 3, 1 << 20] {
        vals.push((((off as u64) & 0x3FFF_FFFF) << 2) | (2 << 32) | (3 << 48)); // struct pointers
    }
    for slot in [0usize, 3, 4, 5] {
        for v in &vals {
            let mut m = w.clone();
            let at = 8 + slot * 8;
            m[at..at + 8].copy_from_slice(&v.to_le_bytes());
            match pdx_decode(&m) {
                Ok(d) => assert_eq!(pdx_decode(&reference_encode(&d)), Ok(d.clone()), "slot {slot} value {v:#x}"),
                Err(e) => assert!(ERR_BAND.contains(&e), "slot {slot} value {v:#x}: {e:#x}"),
            }
        }
        for v in [2u64, 3, 0x8000_0000_0000_0000] {
            let mut m = w.clone();
            m[8 + slot * 8..16 + slot * 8].copy_from_slice(&v.to_le_bytes());
            assert!(pdx_decode(&m).is_err(), "slot {slot} far/cap pointer {v:#x} accepted");
        }
    }
    // Composite tag word: any element shape other than 2 data words and no pointers, any count.
    let tag_at = 8 + (6 + (8 + 40usize).div_ceil(8)) * 8; // LAM word + payload, then the tag
    assert_eq!(u64::from_le_bytes(w[tag_at..tag_at + 8].try_into().unwrap()), (2 << 32) | (2 << 2));
    for t in [0u64, 1, (1 << 32), (3 << 32), (2 << 32) | (1 << 48), (2 << 32) | (1 << 2), (2 << 32) | (3 << 2), (2 << 32) | (1000 << 2), 1 | (2 << 32)] {
        let mut m = w.clone();
        m[tag_at..tag_at + 8].copy_from_slice(&t.to_le_bytes());
        match pdx_decode(&m) {
            Ok(d) => assert_eq!(pdx_decode(&reference_encode(&d)), Ok(d), "tag {t:#x}"),
            Err(e) => assert!(ERR_BAND.contains(&e), "tag {t:#x}: {e:#x}"),
        }
    }
}

/// R121.M3 budget: 10k cross-process records round-trip in under 10 ms (best of three runs).
#[test]
fn ten_thousand_records_within_budget() {
    let caps: Vec<u8> = (0..3u32).flat_map(|i| attestation(0x1F0 + i, 1 << i, 0, i as u64)).collect();
    let body: Vec<u8> = (0..24u8).collect();
    let meta = [0x6Du8; 4];
    let descs: Vec<Desc> = (0..10_000u64)
        .map(|i| Desc {
            schema_id: i + 1,
            version: 1,
            cap_count: if i % 4 == 0 { (i % 3 + 1) as u32 } else { 0 },
            payload: body.as_ptr(),
            payload_len: i % 24 + 1,
            caps: caps.as_ptr(),
            meta: meta.as_ptr(),
            meta_len: i % 5,
            flags: 0,
        })
        .collect();
    let mut wire = vec![0u8; 1024];
    let mut d = descs[0];
    let (mut best, mut lam) = (u128::MAX, 0);
    for _ in 0..3 {
        lam = 0;
        let t = Instant::now();
        for src in &descs {
            let st = unsafe { _prt_encode(src, wire.as_mut_ptr(), wire.len() as u64) };
            assert_eq!(st & 0xFFFF_FFFF, 0);
            assert_eq!(unsafe { _prt_decode(wire.as_ptr(), st >> 32, &mut d) }, 0);
            assert_eq!((d.schema_id, d.payload_len, d.cap_count), (src.schema_id, src.payload_len, src.cap_count));
            lam += (d.flags & 1) as usize;
        }
        best = best.min(t.elapsed().as_micros());
    }
    assert_eq!(lam, 2500);
    eprintln!("10k round trips: best {best} us");
    assert!(best < 10_000, "best 10k round trip took {best} us");
}
