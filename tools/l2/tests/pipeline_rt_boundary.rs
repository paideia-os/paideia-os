//! libpdx-pipeline-rt boundary_codec.pdx against the independent Rust encoder in common/prt_ref.rs.
#[path = "common/prt_ref.rs"]
mod prt_ref;

use proptest::prelude::*;
use prt_ref::*;
use std::time::Instant;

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
    let mut d = Desc::zeroed();
    let st = unsafe { _prt_decode(g.ptr, wire.len() as u64, &mut d) };
    if st != 0 {
        return Err(st);
    }
    let slice = |p: *const u8, n: u64| if n == 0 { Vec::new() } else { unsafe { std::slice::from_raw_parts(p, n as usize) }.to_vec() };
    let caps = slice(d.caps, d.cap_count as u64 * 16).chunks(16).map(|c| c.try_into().unwrap()).collect();
    Ok(Rec { schema_id: d.schema_id, version: d.version, payload: slice(d.payload, d.payload_len), caps, meta: slice(d.meta, d.meta_len) })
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
