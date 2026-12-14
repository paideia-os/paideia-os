//! libpdx-unicode-tables utf8.pdx against Rust's std UTF-8 (RFC 3629).
use proptest::prelude::*;

extern "sysv64" {
    fn utf8_decode_cp(src: *const u8, len: u64) -> u64;
    fn utf8_encode_cp(cp: u64, dst: *mut u8, cap: u64) -> u64;
    fn utf8_is_valid(src: *const u8, len: u64) -> u64;
    fn utf8_count_cp(src: *const u8, len: u64) -> u64;
}

/// Error band 0xFFFFE700..=0xFFFFE704; success has bytes_consumed (1..=4) in bits 31:24.
fn decode(b: &[u8]) -> Result<(u32, usize), u64> {
    let r = unsafe { utf8_decode_cp(b.as_ptr(), b.len() as u64) };
    let n = (r >> 24) & 0xFF;
    if (1..=4).contains(&n) { Ok(((r >> 32) as u32, n as usize)) } else { Err(r) }
}

/// std's decoding of the first scalar, or None if the prefix is ill-formed.
fn std_first(b: &[u8]) -> Option<(u32, usize)> {
    let valid = match std::str::from_utf8(b) {
        Ok(s) => s,
        Err(e) => std::str::from_utf8(&b[..e.valid_up_to()]).unwrap(),
    };
    valid.chars().next().map(|c| (c as u32, c.len_utf8()))
}

fn bytes() -> impl Strategy<Value = Vec<u8>> {
    // Bias toward lead/continuation bytes so multi-byte paths are exercised.
    prop::collection::vec(prop_oneof![any::<u8>(), 0x80u8..0xC0, 0xC0u8..0xF8], 0..12)
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(4096))]

    #[test]
    fn is_valid_matches_std(b in bytes()) {
        let got = unsafe { utf8_is_valid(b.as_ptr(), b.len() as u64) };
        prop_assert_eq!(got == 1, std::str::from_utf8(&b).is_ok(), "{:02x?}", b);
    }

    #[test]
    fn decode_matches_std(b in bytes()) {
        prop_assert_eq!(decode(&b).ok(), std_first(&b), "{:02x?}", b);
    }

    #[test]
    fn decode_errors_are_in_band(b in bytes()) {
        if let Err(code) = decode(&b) {
            prop_assert!((0xFFFF_E700..=0xFFFF_E704).contains(&code), "{:#x} for {:02x?}", code, b);
        }
    }

    #[test]
    fn count_matches_std(s in ".*") {
        let n = unsafe { utf8_count_cp(s.as_ptr(), s.len() as u64) };
        prop_assert_eq!(n, s.chars().count() as u64);
    }

    #[test]
    fn encode_matches_std(c in any::<char>(), cap in 0u64..6) {
        let mut buf = [0u8; 8];
        let r = unsafe { utf8_encode_cp(c as u64, buf.as_mut_ptr(), cap) };
        let want = c.len_utf8() as u64;
        if cap < want {
            prop_assert_eq!(r, 0xFFFF_E704);
        } else {
            prop_assert_eq!(r, want);
            let mut tmp = [0u8; 4];
            prop_assert_eq!(&buf[..want as usize], c.encode_utf8(&mut tmp).as_bytes());
        }
    }

    #[test]
    fn encode_rejects_non_scalars(cp in prop_oneof![0xD800u64..0xE000, 0x11_0000u64..0x20_0000]) {
        let mut buf = [0u8; 8];
        prop_assert_eq!(unsafe { utf8_encode_cp(cp, buf.as_mut_ptr(), 8) }, 0xFFFF_E703);
    }
}
