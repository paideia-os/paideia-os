//! libpdx-unicode-tables grapheme.pdx against unicode-segmentation (UAX #29), over the
//! alphabet grapheme.pdx's reduced property table classifies exactly.
use proptest::prelude::*;
use unicode_segmentation::UnicodeSegmentation;

extern "sysv64" {
    fn _gc_next(ptr: u64, len: u64, cursor: u64) -> u64;
    fn _gc_count(ptr: u64, len: u64) -> u64;
}

const GC_OK: u64 = 0;
const GC_EOF: u64 = 1;

/// Cluster end offsets from repeated `_gc_next`.
fn pdx_breaks(s: &str) -> Vec<usize> {
    let (p, n) = (s.as_ptr() as u64, s.len() as u64);
    let mut out = Vec::new();
    let mut cur = 0u64;
    loop {
        let r = unsafe { _gc_next(p, n, cur) };
        let (next, status) = (r >> 32, r & 0xFFFF_FFFF);
        match status {
            GC_OK if next > cur => { out.push(next as usize); cur = next; }
            GC_EOF => return out,
            _ => panic!("_gc_next({s:?}, {cur}) -> {r:#x}"),
        }
    }
}

fn ref_breaks(s: &str) -> Vec<usize> {
    s.grapheme_indices(true).map(|(i, g)| i + g.len()).collect()
}

fn alphabet() -> impl Strategy<Value = char> {
    prop_oneof![
        prop::char::range('a', 'z'),
        Just('\r'), Just('\n'), Just('\t'), Just('\u{7f}'), Just('\u{85}'),
        prop::char::range('\u{300}', '\u{36f}'),
        Just('\u{200d}'),
        prop::char::range('\u{1f1e6}', '\u{1f1ff}'),
        prop::sample::select(vec!['\u{1f300}', '\u{1f30d}', '\u{1f44d}', '\u{1f468}', '\u{1f469}', '\u{1f525}', '\u{1f600}', '\u{1f9d1}']),
    ]
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(4096))]
    #[test]
    fn cluster_boundaries_match(v in prop::collection::vec(alphabet(), 0..24)) {
        let s: String = v.into_iter().collect();
        prop_assert_eq!(pdx_breaks(&s), ref_breaks(&s), "{:?}", s);
    }

    #[test]
    fn count_matches(v in prop::collection::vec(alphabet(), 0..24)) {
        let s: String = v.into_iter().collect();
        let c = unsafe { _gc_count(s.as_ptr() as u64, s.len() as u64) };
        prop_assert_eq!(c as usize, s.graphemes(true).count(), "{:?}", s);
    }
}

#[test]
fn zwj_family_is_one_cluster() {
    let s = "\u{1f468}\u{200d}\u{1f469}\u{200d}\u{1f467}";
    assert_eq!(pdx_breaks(s), vec![s.len()]);
}
