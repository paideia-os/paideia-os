//! libpdx-unicode-tables width.pdx against unicode-width (UAX #11), on the ranges
//! width.pdx declares exact. The emoji range is declared approximate and skipped.
use unicode_width::UnicodeWidthChar;

extern "sysv64" {
    fn _width_char(cp: u64) -> u64;
}

const ZERO: &[(u32, u32)] = &[(0x0000, 0x001F), (0x007F, 0x009F), (0x0300, 0x036F), (0x200D, 0x200D), (0xFE00, 0xFE0F)];
const WIDE: &[(u32, u32)] = &[
    (0x3000, 0x303E), (0x3041, 0x30FF), (0x3400, 0x4DBF), (0x4E00, 0x9FFF),
    (0xAC00, 0xD7A3), (0xF900, 0xFAFF), (0xFF01, 0xFF60), (0xFFE0, 0xFFE6),
];

fn pdx(c: char) -> u64 {
    unsafe { _width_char(c as u64) }
}

fn mismatches(ranges: &[(u32, u32)]) -> Vec<(char, u64, Option<usize>)> {
    ranges.iter()
        .flat_map(|&(lo, hi)| (lo..=hi).filter_map(char::from_u32))
        .filter(|&c| Some(pdx(c) as usize) != c.width().or(Some(0)))
        .map(|c| (c, pdx(c), c.width()))
        .collect()
}

#[test]
fn declared_zero_width_ranges_match() {
    let m = mismatches(ZERO);
    assert!(m.is_empty(), "{} mismatches, first: {:x?}", m.len(), &m);
}

#[test]
fn declared_wide_ranges_match() {
    let m = mismatches(WIDE);
    assert!(m.is_empty(), "{} mismatches, first: {:x?}", m.len(), &m);
}

#[test]
fn printable_ascii_is_narrow() {
    assert!(mismatches(&[(0x20, 0x7E)]).is_empty());
}

#[test]
fn every_scalar_is_0_1_or_2() {
    let bad: Vec<_> = (0..=0x10FFFFu32).filter_map(char::from_u32).filter(|&c| pdx(c) > 2).take(8).collect();
    assert!(bad.is_empty(), "{bad:x?}");
}
