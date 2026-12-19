//! Shared by the boundary-frame tests: the codec's ABI, an independent Rust encoder written from
//! design/terminal/wire-format.md §1.1 (single-segment Cap'n Proto, canonical pre-order layout), and a
//! buffer whose end faults.
#![allow(dead_code)]
use proptest::prelude::*;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Desc {
    pub schema_id: u64,
    pub version: u32,
    pub cap_count: u32,
    pub payload: *const u8,
    pub payload_len: u64,
    pub caps: *const u8,
    pub meta: *const u8,
    pub meta_len: u64,
    pub flags: u64,
}

impl Desc {
    pub fn zeroed() -> Self {
        Desc {
            schema_id: 0, version: 0, cap_count: 0, payload: std::ptr::null(), payload_len: 0,
            caps: std::ptr::null(), meta: std::ptr::null(), meta_len: 0, flags: 0,
        }
    }
}

extern "sysv64" {
    pub fn _prt_encode(desc: *const Desc, out: *mut u8, out_cap: u64) -> u64;
    pub fn _prt_decode(wire: *const u8, len: u64, desc: *mut Desc) -> u64;
}

pub const ERR_BAND: std::ops::RangeInclusive<u64> = 0x7211..=0x721D;

#[derive(Clone, Debug, PartialEq)]
pub struct Rec {
    pub schema_id: u64,
    pub version: u32,
    pub payload: Vec<u8>,
    pub caps: Vec<[u8; 16]>,
    pub meta: Vec<u8>,
}

pub fn attestation(kind: u32, rights: u16, flags: u16, id: u64) -> [u8; 16] {
    let mut a = [0u8; 16];
    a[0..4].copy_from_slice(&kind.to_le_bytes());
    a[4..6].copy_from_slice(&rights.to_le_bytes());
    a[6..8].copy_from_slice(&flags.to_le_bytes());
    a[8..16].copy_from_slice(&id.to_le_bytes());
    a
}

/// The LAM word for n attestations whose rights union is `rights`, check field included.
pub fn lam_seal(n: u64, rights: u64) -> u64 {
    let attest = n * 16;
    let check = 0xA5A5 ^ ((1 + n + rights + attest) & 0xFFFF);
    1 | (n << 8) | (rights << 16) | (attest << 32) | (check << 48)
}

pub fn lam_word(caps: &[[u8; 16]]) -> u64 {
    lam_seal(caps.len() as u64, caps.iter().fold(0u64, |acc, a| acc | u16::from_le_bytes([a[4], a[5]]) as u64))
}

pub fn list_ptr(offset: usize, elem_size: u64, count: usize) -> u64 {
    1 | ((offset as u64) << 2) | (elem_size << 32) | ((count as u64) << 35)
}

/// Segment word of the capability list's tag: root pointer, 2 data and 3 pointer words, then the
/// (LAM word +) payload words.
pub fn cap_tag_word(r: &Rec) -> usize {
    6 + (if r.caps.is_empty() { 0 } else { 8 } + r.payload.len()).div_ceil(8)
}

pub fn reference_encode(r: &Rec) -> Vec<u8> {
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

extern "C" {
    fn mmap(addr: *mut u8, len: usize, prot: i32, flags: i32, fd: i32, off: i64) -> *mut u8;
    fn mprotect(addr: *mut u8, len: usize, prot: i32) -> i32;
    fn munmap(addr: *mut u8, len: usize) -> i32;
}

/// A copy of some bytes that ends at a PROT_NONE page, so a read past the end faults the test.
pub struct Guarded {
    base: *mut u8,
    len: usize,
    pub ptr: *const u8,
}

impl Guarded {
    pub fn new(bytes: &[u8]) -> Self {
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

pub fn cap() -> impl Strategy<Value = [u8; 16]> {
    (any::<u32>(), any::<u16>(), any::<u16>(), any::<u64>()).prop_map(|(k, r, f, i)| attestation(k, r, f, i))
}

pub fn rec_with(payload: std::ops::Range<usize>) -> impl Strategy<Value = Rec> {
    (
        1u64..,
        any::<u32>(),
        prop::collection::vec(any::<u8>(), payload),
        prop::collection::vec(cap(), 0..=8),
        prop::collection::vec(any::<u8>(), 0..64),
    )
        .prop_map(|(schema_id, version, payload, caps, meta)| Rec { schema_id, version, payload, caps, meta })
}

pub fn rec() -> impl Strategy<Value = Rec> {
    rec_with(0..200)
}
