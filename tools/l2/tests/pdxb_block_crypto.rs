//! PDXB-BLK-v1 (design/pdxfs/block-crypto-contract.md §1): libpdx-volume's key derivation, nonce,
//! seal and open, and the kernel's block_crypt.pdx, against an independent Rust reference over
//! RustCrypto `chacha20poly1305` and `hmac`/`sha2`. The thunks below stand in for the satellite
//! runtime's and keep its contract (output written only on success); the runtime's own primitives
//! are pinned by the L1 KATs.
use chacha20poly1305::aead::{AeadInPlace, KeyInit};
use chacha20poly1305::{ChaCha20Poly1305, Key, Nonce, Tag};
use hmac::{Hmac, Mac};
use proptest::prelude::*;
use sha2::Sha256;
use std::sync::Mutex;

const OK: u64 = 0;
const TAG_MISMATCH: u64 = 0x0904;
const BAD_KEY: u64 = 0x0905;
const LBA_EXHAUSTED: u64 = 0x0908;
const GEN_RANGE: u64 = 0x0909;
const STALE: u64 = 0x090A;
const NULL_PTR: u64 = 0x090B;
const FIELD: u64 = 1 << 48;
const LABEL: &[u8; 16] = b"PDXB-block-key-1";

extern "sysv64" {
    fn pdxb_block_key_derive(dek: *const u8, uuid: *const u8, epoch: u64, out: *mut u8) -> u64;
    fn pdxb_block_nonce(lba: u64, gen: u64, out: *mut u8) -> u64;
    fn pdxb_block_encrypt(key: *const u8, block: *mut u8, lba: u64, gen: u64, rec: *mut u8) -> u64;
    fn pdxb_block_decrypt(key: *const u8, block: *mut u8, lba: u64, gen: u64, rec: *const u8) -> u64;
    // The kernel's copy, which the encrypted-volume block path runs (block-crypto-contract.md §6.1).
    fn pbc_seal(key: *const u8, block: *mut u8, lba: u64, gen: u64, rec: *mut u8) -> u64;
    fn pbc_open(key: *const u8, block: *mut u8, lba: u64, gen: u64, rec: *const u8) -> u64;
    fn pbc_record_gen(rec: *const u8) -> u64;
    static PBC_TAG_MISMATCH: u64;
    static PBC_STALE: u64;
    static PBC_GEN_RANGE: u64;
    static PBC_LBA_RANGE: u64;
    static PBC_BAD_KEY: u64;
}

#[repr(C)]
pub struct AeadParamsC { key: *const u8, nonce: *const u8, aad: *const u8, aad_len: usize }
#[repr(C)]
pub struct HkdfParamsC { salt: *const u8, salt_len: usize, ikm: *const u8, ikm_len: usize, info: *const u8, info_len: usize }

unsafe fn bytes<'a>(p: *const u8, n: usize) -> &'a [u8] {
    if n == 0 { &[] } else { std::slice::from_raw_parts(p, n) }
}

unsafe fn cipher(p: &AeadParamsC) -> (ChaCha20Poly1305, Nonce, &[u8]) {
    let key = Key::clone_from_slice(bytes(p.key, 32));
    (ChaCha20Poly1305::new(&key), Nonce::clone_from_slice(bytes(p.nonce, 12)), bytes(p.aad, p.aad_len))
}

#[no_mangle]
pub unsafe extern "C" fn paideia_crypto_chacha20_poly1305_seal(
    p: *const AeadParamsC, pt: *const u8, pt_len: usize, out: *mut u8, cap: usize, written: *mut usize,
) -> i64 {
    if cap < pt_len + 16 { return -5; }
    let (c, n, aad) = cipher(&*p);
    let mut buf = bytes(pt, pt_len).to_vec();
    let Ok(tag) = c.encrypt_in_place_detached(&n, aad, &mut buf) else { return -4 };
    buf.extend_from_slice(&tag);
    std::ptr::copy_nonoverlapping(buf.as_ptr(), out, buf.len());
    *written = buf.len();
    0
}

#[no_mangle]
pub unsafe extern "C" fn paideia_crypto_chacha20_poly1305_open(
    p: *const AeadParamsC, sealed: *const u8, len: usize, out: *mut u8, cap: usize, written: *mut usize,
) -> i64 {
    if len < 16 { return -2; }
    if cap < len - 16 { return -5; }
    let (c, n, aad) = cipher(&*p);
    let s = bytes(sealed, len);
    let mut buf = s[..len - 16].to_vec();
    if c.decrypt_in_place_detached(&n, aad, &mut buf, Tag::from_slice(&s[len - 16..])).is_err() {
        return -3;
    }
    std::ptr::copy_nonoverlapping(buf.as_ptr(), out, buf.len());
    *written = buf.len();
    0
}

#[no_mangle]
pub unsafe extern "C" fn paideia_crypto_hkdf_sha256(p: *const HkdfParamsC, mode: i64, out: *mut u8, len: usize) -> i64 {
    if mode != 2 { return -1; }
    let p = &*p;
    let okm = hkdf(bytes(p.salt, p.salt_len), bytes(p.ikm, p.ikm_len), bytes(p.info, p.info_len), len);
    std::ptr::copy_nonoverlapping(okm.as_ptr(), out, len);
    0
}

// libpdx-volume 1.6.0 derives the KEK into a caller arena; these tests never reach the KDF.
#[no_mangle]
pub extern "C" fn paideia_crypto_argon2id_derive_arena(
    _: *const u8, _: *mut u8, _: usize, _: *mut u8, _: usize,
) -> i64 {
    -4
}

fn hmac(key: &[u8], parts: &[&[u8]]) -> [u8; 32] {
    let mut m = <Hmac<Sha256> as Mac>::new_from_slice(key).unwrap();
    for x in parts { m.update(x); }
    m.finalize().into_bytes().into()
}

/// RFC 5869 extract-then-expand.
fn hkdf(salt: &[u8], ikm: &[u8], info: &[u8], len: usize) -> Vec<u8> {
    let prk = hmac(salt, &[ikm]);
    let (mut okm, mut t) = (Vec::new(), Vec::new());
    for i in 1..=len.div_ceil(32) as u8 {
        t = hmac(&prk, &[&t, info, &[i]]).to_vec();
        okm.extend_from_slice(&t);
    }
    okm.truncate(len);
    okm
}

fn ref_key(dek: &[u8; 32], uuid: &[u8; 16], epoch: u64) -> [u8; 32] {
    let info = [&LABEL[..], &epoch.to_le_bytes()].concat();
    hkdf(uuid, dek, &info, 32).try_into().unwrap()
}

fn ref_nonce(lba: u64, gen: u64) -> [u8; 12] {
    let mut n = [0u8; 12];
    n[..6].copy_from_slice(&lba.to_le_bytes()[..6]);
    n[6..].copy_from_slice(&gen.to_le_bytes()[..6]);
    n
}

/// Ciphertext and the 32-byte record (nonce, tag, flags 0, reserved 0).
fn ref_seal(key: &[u8; 32], lba: u64, gen: u64, pt: &[u8]) -> (Vec<u8>, [u8; 32]) {
    let n = ref_nonce(lba, gen);
    let mut ct = pt.to_vec();
    let tag = ChaCha20Poly1305::new(key.into()).encrypt_in_place_detached(&n.into(), b"", &mut ct).unwrap();
    let mut rec = [0u8; 32];
    rec[..12].copy_from_slice(&n);
    rec[12..28].copy_from_slice(&tag);
    (ct, rec)
}

// The library stages every call in module .bss.
static PDX: Mutex<()> = Mutex::new(());

fn derive(dek: &[u8; 32], uuid: &[u8; 16], epoch: u64) -> (u64, [u8; 32]) {
    let mut k = [0xAAu8; 32];
    let rc = unsafe { pdxb_block_key_derive(dek.as_ptr(), uuid.as_ptr(), epoch, k.as_mut_ptr()) };
    (rc, k)
}

fn seal(key: &[u8; 32], block: &mut [u8], lba: u64, gen: u64, rec: &mut [u8; 32]) -> u64 {
    unsafe { pdxb_block_encrypt(key.as_ptr(), block.as_mut_ptr(), lba, gen, rec.as_mut_ptr()) }
}

fn open(key: &[u8; 32], block: &mut [u8], lba: u64, gen: u64, rec: &[u8; 32]) -> u64 {
    unsafe { pdxb_block_decrypt(key.as_ptr(), block.as_mut_ptr(), lba, gen, rec.as_ptr()) }
}

fn kseal(key: &[u8; 32], block: &mut [u8], lba: u64, gen: u64, rec: &mut [u8; 32]) -> u64 {
    unsafe { pbc_seal(key.as_ptr(), block.as_mut_ptr(), lba, gen, rec.as_mut_ptr()) }
}

fn kopen(key: &[u8; 32], block: &mut [u8], lba: u64, gen: u64, rec: &[u8; 32]) -> u64 {
    unsafe { pbc_open(key.as_ptr(), block.as_mut_ptr(), lba, gen, rec.as_ptr()) }
}

fn nonzero_dek() -> impl Strategy<Value = [u8; 32]> {
    any::<[u8; 32]>().prop_filter("all-zero DEK is refused", |d| d.iter().any(|&b| b != 0))
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(64))]

    #[test]
    fn matches_reference(
        dek in nonzero_dek(), uuid in any::<[u8; 16]>(), epoch in any::<u64>(),
        lba in 0..FIELD, gen in 1..FIELD, pt in proptest::collection::vec(any::<u8>(), 4096),
    ) {
        let _g = PDX.lock().unwrap();
        let (rc, key) = derive(&dek, &uuid, epoch);
        prop_assert_eq!(rc, OK);
        prop_assert_eq!(key, ref_key(&dek, &uuid, epoch));

        let mut n = [0xAAu8; 16];
        prop_assert_eq!(unsafe { pdxb_block_nonce(lba, gen, n.as_mut_ptr()) }, OK);
        prop_assert_eq!(&n[..12], &ref_nonce(lba, gen)[..]);
        prop_assert_eq!(&n[12..], &[0u8; 4][..]);

        let (ct, want_rec) = ref_seal(&key, lba, gen, &pt);
        let mut block = pt.clone();
        let mut rec = [0x55u8; 32];
        prop_assert_eq!(seal(&key, &mut block, lba, gen, &mut rec), OK);
        prop_assert_eq!(&block, &ct);
        prop_assert_eq!(rec, want_rec);

        prop_assert_eq!(open(&key, &mut block, lba, gen, &rec), OK);
        prop_assert_eq!(&block, &pt);
    }

    #[test]
    fn tampering_is_refused_and_scrubbed(
        dek in nonzero_dek(), uuid in any::<[u8; 16]>(), lba in 0..FIELD - 1, gen in 1..FIELD - 1,
        pt in proptest::collection::vec(any::<u8>(), 4096), at in 0usize..4096 + 16, mask in 1u8..=255,
        dl in 1..FIELD, dg in 1..FIELD,
    ) {
        let _g = PDX.lock().unwrap();
        let key = derive(&dek, &uuid, 0).1;
        let mut ct = pt.clone();
        let mut rec = [0u8; 32];
        prop_assert_eq!(seal(&key, &mut ct, lba, gen, &mut rec), OK);
        let scrubbed = |b: &[u8]| b.iter().all(|&x| x == 0);

        // One flipped bit in the ciphertext or the tag.
        let (mut b, mut r) = (ct.clone(), rec);
        if at < 4096 { b[at] ^= mask } else { r[12 + at - 4096] ^= mask }
        prop_assert_eq!(open(&key, &mut b, lba, gen, &r), TAG_MISMATCH);
        prop_assert!(scrubbed(&b));

        // The block and its record read at another LBA, or at another generation (replay).
        let (lba2, gen2) = ((lba + dl) % FIELD, (gen - 1 + dg) % (FIELD - 1) + 1);
        for (l, g) in [(lba2, gen), (lba, gen2)] {
            let mut b = ct.clone();
            prop_assert_eq!(open(&key, &mut b, l, g, &rec), STALE);
            prop_assert!(scrubbed(&b));
            // ... with the record's nonce rewritten to match: the tag still refuses it.
            let mut forged = rec;
            forged[..12].copy_from_slice(&ref_nonce(l, g));
            let mut b = ct.clone();
            prop_assert_eq!(open(&key, &mut b, l, g, &forged), TAG_MISMATCH);
            prop_assert!(scrubbed(&b));
        }
    }
}

#[test]
fn gates() {
    let _g = PDX.lock().unwrap();
    let key = derive(&[9u8; 32], &[1u8; 16], 0).1;
    let pt = vec![0x3Cu8; 4096];
    let mut rec = [0u8; 32];
    let mut b = pt.clone();
    for (lba, gen, want) in [(0, 0, GEN_RANGE), (0, FIELD, GEN_RANGE), (FIELD, 1, LBA_EXHAUSTED)] {
        assert_eq!(seal(&key, &mut b, lba, gen, &mut rec), want);
        assert_eq!(b, pt, "encrypt leaves the block alone on error");
        assert_eq!(rec, [0u8; 32], "encrypt leaves the record alone on error");
    }
    assert_eq!(seal(&[0u8; 32], &mut b, 1, 1, &mut rec), BAD_KEY);
    assert_eq!(unsafe { pdxb_block_encrypt(key.as_ptr(), b.as_mut_ptr(), 1, 1, std::ptr::null_mut()) }, NULL_PTR);

    // The largest legal pair round-trips.
    assert_eq!(seal(&key, &mut b, FIELD - 1, FIELD - 1, &mut rec), OK);
    assert_eq!(rec[..12], ref_nonce(FIELD - 1, FIELD - 1));
    assert_eq!(open(&key, &mut b, FIELD - 1, FIELD - 1, &rec), OK);
    assert_eq!(b, pt);

    // A FREE record (flags bit 0) is refused even when nonce and tag are right.
    assert_eq!(seal(&key, &mut b, 5, 5, &mut rec), OK);
    let mut free = rec;
    free[28] = 1;
    assert_eq!(open(&key, &mut b.clone(), 5, 5, &free), TAG_MISMATCH);
    assert_eq!(open(&[0u8; 32], &mut b.clone(), 5, 5, &rec), BAD_KEY);

    let (rc, k) = derive(&[0u8; 32], &[1u8; 16], 0);
    assert_eq!((rc, k), (BAD_KEY, [0u8; 32]), "a refused derivation zeroes its output");
}

// The decrypt gates must fire before the record check: a stale nonce scratch from the previous
// call would otherwise match this record and open it under arguments the contract refuses.
#[test]
fn decrypt_refuses_out_of_range_arguments() {
    let _g = PDX.lock().unwrap();
    let key = derive(&[9u8; 32], &[1u8; 16], 0).1;
    let mut ct = vec![0x3Cu8; 4096];
    let mut rec = [0u8; 32];
    assert_eq!(seal(&key, &mut ct, 5, 5, &mut rec), OK);
    for (lba, gen, want) in [(5, 0, GEN_RANGE), (5, FIELD, GEN_RANGE), (FIELD, 5, LBA_EXHAUSTED), (5 | FIELD, 5, LBA_EXHAUSTED)] {
        let mut b = ct.clone();
        assert_eq!(open(&key, &mut b, 5, 5, &rec), OK);
        let mut b = ct.clone();
        assert_eq!(open(&key, &mut b, lba, gen, &rec), want, "lba {lba:#x} gen {gen:#x}");
        assert!(b.iter().all(|&x| x == 0));
    }
}

// Every byte of the record, one at a time: nonce bytes are STALE, tag bytes TAG_MISMATCH, and only
// FREE (bit 0) refuses among the flag bits. The rest of the flags byte and the reserved bytes are
// read by no one, so a flip there is harmless.
#[test]
fn every_record_byte_is_checked() {
    let _g = PDX.lock().unwrap();
    let key = derive(&[9u8; 32], &[1u8; 16], 0).1;
    let pt = vec![0x3Cu8; 4096];
    let mut ct = pt.clone();
    let mut rec = [0u8; 32];
    assert_eq!(seal(&key, &mut ct, 0x1234_5678_9ABC, 0x0102_0304_0506, &mut rec), OK);
    for at in 0..32 {
        for bit in 0..8 {
            let mut r = rec;
            r[at] ^= 1 << bit;
            let mut b = ct.clone();
            let want = match at {
                0..=11 => STALE,
                12..=27 => TAG_MISMATCH,
                28 if bit == 0 => TAG_MISMATCH,
                _ => OK,
            };
            assert_eq!(open(&key, &mut b, 0x1234_5678_9ABC, 0x0102_0304_0506, &r), want, "byte {at} bit {bit}");
            assert_eq!(b == pt, want == OK);
            if want != OK { assert!(b.iter().all(|&x| x == 0)); }
        }
    }
    // Every ciphertext byte, first and last bits.
    for at in (0..4096).step_by(61).chain([4095]) {
        let mut b = ct.clone();
        b[at] ^= 0x80;
        assert_eq!(open(&key, &mut b, 0x1234_5678_9ABC, 0x0102_0304_0506, &rec), TAG_MISMATCH);
    }
}

// Another uuid, DEK or epoch derives another key, so its blocks do not open.
#[test]
fn other_volume_or_epoch_does_not_open() {
    let _g = PDX.lock().unwrap();
    let (dek, uuid) = ([9u8; 32], [1u8; 16]);
    let key = derive(&dek, &uuid, 7).1;
    let pt = vec![0x5Au8; 4096];
    let mut ct = pt.clone();
    let mut rec = [0u8; 32];
    assert_eq!(seal(&key, &mut ct, 3, 4, &mut rec), OK);
    let (mut d2, mut u2) = (dek, uuid);
    d2[31] ^= 1;
    u2[0] ^= 1;
    for other in [derive(&d2, &uuid, 7).1, derive(&dek, &u2, 7).1, derive(&dek, &uuid, 8).1, derive(&dek, &uuid, 7 | 1 << 40).1] {
        assert_ne!(other, key);
        let mut b = ct.clone();
        assert_eq!(open(&other, &mut b, 3, 4, &rec), TAG_MISMATCH);
        assert!(b.iter().all(|&x| x == 0));
    }
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(64))]

    // A block the kernel seals opens in the library, and the reverse; both match the reference.
    #[test]
    fn kernel_and_library_interoperate(
        key in nonzero_dek(), lba in 0..FIELD, gen in 1..FIELD,
        pt in proptest::collection::vec(any::<u8>(), 4096),
    ) {
        let _g = PDX.lock().unwrap();
        let (ct, want_rec) = ref_seal(&key, lba, gen, &pt);

        let mut kb = pt.clone();
        let mut krec = [0x55u8; 32];
        prop_assert_eq!(kseal(&key, &mut kb, lba, gen, &mut krec), OK);
        prop_assert_eq!(&kb, &ct);
        prop_assert_eq!(krec, want_rec);
        prop_assert_eq!(unsafe { pbc_record_gen(krec.as_ptr()) }, gen);
        prop_assert_eq!(open(&key, &mut kb, lba, gen, &krec), OK);
        prop_assert_eq!(&kb, &pt);

        let mut lb = pt.clone();
        let mut lrec = [0u8; 32];
        prop_assert_eq!(seal(&key, &mut lb, lba, gen, &mut lrec), OK);
        prop_assert_eq!(kopen(&key, &mut lb, lba, gen, &lrec), OK);
        prop_assert_eq!(&lb, &pt);
    }

    // The kernel refuses what the library refuses, and leaves the block zeroed.
    #[test]
    fn kernel_and_library_refuse_alike(
        key in nonzero_dek(), lba in 0..FIELD - 1, gen in 1..FIELD - 1,
        pt in proptest::collection::vec(any::<u8>(), 4096), at in 0usize..4096 + 16, mask in 1u8..=255,
    ) {
        let _g = PDX.lock().unwrap();
        let (tag, stale) = unsafe { (PBC_TAG_MISMATCH, PBC_STALE) };
        let (ct, rec) = ref_seal(&key, lba, gen, &pt);
        let zeroed = |b: &[u8]| b.iter().all(|&x| x == 0);

        let (mut b, mut r) = (ct.clone(), rec);
        if at < 4096 { b[at] ^= mask } else { r[12 + at - 4096] ^= mask }
        let mut lb = b.clone();
        prop_assert_eq!(kopen(&key, &mut b, lba, gen, &r), tag);
        prop_assert_eq!(open(&key, &mut lb, lba, gen, &r), TAG_MISMATCH);
        prop_assert!(zeroed(&b));

        for (l, g) in [(lba + 1, gen), (lba, gen + 1)] {
            let mut b = ct.clone();
            prop_assert_eq!(kopen(&key, &mut b, l, g, &rec), stale);
            prop_assert!(zeroed(&b));
        }
        let mut free = rec;
        free[28] |= 1;
        let mut b = ct.clone();
        prop_assert_eq!(kopen(&key, &mut b, lba, gen, &free), tag);
        prop_assert!(zeroed(&b));
    }
}

#[test]
fn kernel_gates() {
    let _g = PDX.lock().unwrap();
    let (gen_range, lba_range, bad_key) = unsafe { (PBC_GEN_RANGE, PBC_LBA_RANGE, PBC_BAD_KEY) };
    let key = [7u8; 32];
    let pt = vec![0x3Cu8; 4096];
    let mut rec = [0u8; 32];
    let mut b = pt.clone();
    for (lba, gen, want) in [(0, 0, gen_range), (0, FIELD, gen_range), (FIELD, 1, lba_range)] {
        assert_eq!(kseal(&key, &mut b, lba, gen, &mut rec), want);
        assert_eq!(b, pt, "seal leaves the block alone on error");
        assert_eq!(rec, [0u8; 32], "seal leaves the record alone on error");
    }
    assert_eq!(kseal(&[0u8; 32], &mut b, 1, 1, &mut rec), bad_key);

    // The largest legal pair: the kernel's bytes are the library's, and they round-trip.
    let (mut lb, mut lrec) = (pt.clone(), [0u8; 32]);
    assert_eq!(kseal(&key, &mut b, FIELD - 1, FIELD - 1, &mut rec), OK);
    assert_eq!(seal(&key, &mut lb, FIELD - 1, FIELD - 1, &mut lrec), OK);
    assert_eq!((&b, rec), (&lb, lrec));
    assert_eq!(kopen(&key, &mut b, FIELD - 1, FIELD - 1, &rec), OK);
    assert_eq!(b, pt);
}
