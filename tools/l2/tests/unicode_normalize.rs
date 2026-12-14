//! libpdx-unicode-tables normalize.pdx against unicode-normalization (UAX #15), on
//! the declared scope: Latin-1 / Latin Ext-A precomposed, fullwidth ASCII, ASCII.
use proptest::prelude::*;
use unicode_normalization::UnicodeNormalization;

extern "sysv64" {
    fn _norm_nfd(src: *const u8, len: u64, out: *mut u8, cap: u64) -> u64;
    fn _norm_nfc(src: *const u8, len: u64, out: *mut u8, cap: u64) -> u64;
    fn _norm_nfkd(src: *const u8, len: u64, out: *mut u8, cap: u64) -> u64;
    fn _norm_nfkc(src: *const u8, len: u64, out: *mut u8, cap: u64) -> u64;
    fn _ipc_nfc_apply(src: *const u8, len: u64, out: *mut u8, cap: u64) -> u64;
    fn _ipc_nfc_check(src: *const u8, len: u64) -> u64;
}

type NormFn = unsafe extern "sysv64" fn(*const u8, u64, *mut u8, u64) -> u64;

// normalize.pdx works in global scratch storage; the harness runs tests on threads.
static LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

fn run(f: NormFn, s: &str) -> String {
    let _g = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let mut out = vec![0u8; s.len() * 4 + 16];
    let r = unsafe { f(s.as_ptr(), s.len() as u64, out.as_mut_ptr(), out.len() as u64) };
    assert_eq!(r & 0xFFFF_FFFF, 0, "status {:#x} for {:?}", r & 0xFFFF_FFFF, s);
    out.truncate((r >> 32) as usize);
    String::from_utf8(out).expect("output is UTF-8")
}

/// `_ipc_nfc_check`'s verdict: true means "already NFC".
fn ipc_says_nfc(s: &str) -> bool {
    let r = unsafe { _ipc_nfc_check(s.as_ptr(), s.len() as u64) };
    assert_eq!(r & 0xFFFF_FFFF, 0, "check status for {:?}", s);
    r >> 32 == 1
}

fn in_scope() -> impl Strategy<Value = String> {
    let ch = prop_oneof![
        (0x20u32..0x7F).prop_map(|c| char::from_u32(c).unwrap()),
        (0xC0u32..0x180).prop_map(|c| char::from_u32(c).unwrap()),
        (0xFF01u32..0xFF5F).prop_map(|c| char::from_u32(c).unwrap()),
    ];
    prop::collection::vec(ch, 0..16).prop_map(|v| v.into_iter().collect())
}

/// Ext-A compatibility decompositions are outside normalize.pdx's declared compat scope
/// (fullwidth ASCII only).
const EXT_A_COMPAT: &[char] = &['\u{132}', '\u{133}', '\u{13F}', '\u{140}', '\u{149}', '\u{17F}'];

fn compat_scope() -> impl Strategy<Value = String> {
    in_scope().prop_map(|s| s.chars().filter(|c| !EXT_A_COMPAT.contains(c)).collect())
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(2048))]

    #[test]
    fn nfd_matches(s in in_scope()) {
        prop_assert_eq!(run(_norm_nfd, &s), s.nfd().collect::<String>(), "{:?}", s);
    }

    #[test]
    fn nfkd_matches(s in compat_scope()) {
        prop_assert_eq!(run(_norm_nfkd, &s), s.nfkd().collect::<String>(), "{:?}", s);
    }

    #[test]
    fn nfc_matches(s in in_scope()) {
        prop_assert_eq!(run(_norm_nfc, &s), s.nfc().collect::<String>(), "{:?}", s);
        let d: String = s.nfd().collect();
        prop_assert_eq!(run(_norm_nfc, &d), d.nfc().collect::<String>(), "nfd form {:?}", d);
    }

    #[test]
    fn nfkc_matches(s in compat_scope()) {
        prop_assert_eq!(run(_norm_nfkc, &s), s.nfkc().collect::<String>(), "{:?}", s);
    }

    // The IPC fast check may over-report "not NFC" but never under-report it.
    #[test]
    fn ipc_check_is_sound(s in in_scope()) {
        let d: String = s.nfd().collect();
        for t in [&s, &d] {
            if ipc_says_nfc(t) {
                prop_assert_eq!(t.nfc().collect::<String>(), t.clone(), "check said NFC: {:?}", t);
            }
        }
    }

    #[test]
    fn ipc_apply_is_nfc(s in in_scope()) {
        let d: String = s.nfd().collect();
        prop_assert_eq!(run(_ipc_nfc_apply, &d), d.nfc().collect::<String>(), "{:?}", d);
    }
}
