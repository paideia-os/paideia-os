//! PDXB superblock signature (design/filesystem/volume-fs-substrate.md §2.1): libpdx-volume signs,
//! libpdx-volume's pdxb_verify_superblock and the kernel's sb_sig_check verify. Both reach the
//! ML-DSA-65 thunks defined here, which make paideia-pq-sign's RustCrypto calls.
use ml_dsa::SignatureEncoding as _;
use ml_dsa::{MlDsa65, Signature as MlDsaSig, SigningKey, VerifyingKey};
use proptest::prelude::*;
use std::sync::Mutex;

const SIG_OFF: usize = 696;
const SIG_LEN: usize = 3309;
const PK_LEN: usize = 1952;
const LPV_OK: u64 = 0;
const KERNEL_OK: u64 = 0;
const VOL_MOUNT_KEY_MISMATCH: u64 = 0xFFFF_ED24;

extern "sysv64" {
    fn pdxb_sign_superblock(sb: *const u8, seed: *const u8, out: *mut u8, out_len: u64) -> u64;
    fn pdxb_verify_superblock(sb: *const u8, sig: *const u8, sig_len: u64, pk: *const u8) -> u64;
    fn pdxb_sb_signed_bytes(sb: *const u8, out: *mut u8) -> u64;
    fn pdxb_sb_is_unsigned(sb: *const u8) -> u64;
    fn sb_sig_check(sb: *const u8, pk: *const u8) -> u64;
    fn sb_signed_msg(sb: *const u8, out: *mut u8) -> u64;
    // superblock_sig.pdx's own constant, so the code is written once.
    static PDXB_SB_UNSIGNED: u64;
}

#[no_mangle]
pub unsafe extern "C" fn mldsa65_sign_runtime_entry(seed: *const u8, msg: *const u8, len: usize, out: *mut u8) -> i64 {
    if seed.is_null() || out.is_null() || msg.is_null() {
        return -1;
    }
    let seed: [u8; 32] = std::slice::from_raw_parts(seed, 32).try_into().unwrap();
    let sk = SigningKey::<MlDsa65>::from_seed(&seed.into());
    let sig = sk.expanded_key().sign_internal(&[std::slice::from_raw_parts(msg, len)], (&[0u8; 32]).into());
    std::slice::from_raw_parts_mut(out, SIG_LEN).copy_from_slice(&sig.to_bytes());
    0
}

#[no_mangle]
pub unsafe extern "C" fn mldsa65_verify_runtime_entry(
    msg: *const u8,
    msg_len: usize,
    sig: *const u8,
    sig_len: usize,
    pk: *const u8,
    pk_len: usize,
) -> i64 {
    if sig.is_null() || pk.is_null() || msg.is_null() {
        return -1;
    }
    if sig_len != SIG_LEN || pk_len != PK_LEN {
        return -2;
    }
    let pk: [u8; PK_LEN] = std::slice::from_raw_parts(pk, PK_LEN).try_into().unwrap();
    let vk = VerifyingKey::<MlDsa65>::decode(&pk.into());
    let Ok(sig) = MlDsaSig::<MlDsa65>::try_from(std::slice::from_raw_parts(sig, SIG_LEN)) else {
        return -3;
    };
    if vk.verify_internal(std::slice::from_raw_parts(msg, msg_len), &sig) {
        0
    } else {
        -3
    }
}

// The .pdx functions stage the message in static buffers.
static PDX: Mutex<()> = Mutex::new(());

#[repr(C, align(4096))]
#[derive(Clone)]
struct Sb([u8; 4096]);

fn public_key(seed: &[u8; 32]) -> Vec<u8> {
    let sk = SigningKey::<MlDsa65>::from_seed(&(*seed).into());
    let vk: &VerifyingKey<MlDsa65> = sk.as_ref();
    vk.encode().to_vec()
}

/// Reference message, from §2.1: [0, 696) with the clean bit (flags bit 0) and mount_gen zero.
fn reference_msg(sb: &Sb) -> Vec<u8> {
    let mut m = sb.0[..SIG_OFF].to_vec();
    m[28] &= !1;
    m[112..120].fill(0);
    m
}

fn pdx_msgs(sb: &Sb) -> (Vec<u8>, Vec<u8>) {
    let (mut a, mut b) = (vec![0u8; SIG_OFF], vec![0u8; SIG_OFF]);
    unsafe {
        assert_eq!(pdxb_sb_signed_bytes(sb.0.as_ptr(), a.as_mut_ptr()), SIG_OFF as u64);
        assert_eq!(sb_signed_msg(sb.0.as_ptr(), b.as_mut_ptr()), SIG_OFF as u64);
    }
    (a, b)
}

fn verdicts(sb: &Sb, pk: &[u8]) -> (u64, u64) {
    unsafe {
        let lib = pdxb_verify_superblock(sb.0.as_ptr(), sb.0.as_ptr().add(SIG_OFF), SIG_LEN as u64, pk.as_ptr());
        (lib, sb_sig_check(sb.0.as_ptr(), pk.as_ptr()))
    }
}

fn signed(body: &[u8], seed: &[u8; 32]) -> Sb {
    let mut sb = Sb([0u8; 4096]);
    sb.0[..SIG_OFF].copy_from_slice(body);
    let rc = unsafe { pdxb_sign_superblock(sb.0.as_ptr(), seed.as_ptr(), sb.0.as_mut_ptr().add(SIG_OFF), 3400) };
    assert_eq!(rc, SIG_LEN as u64, "pdxb_sign_superblock");
    sb
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(24))]

    #[test]
    fn both_verifiers_agree(
        body in proptest::collection::vec(any::<u8>(), SIG_OFF),
        seed in any::<[u8; 32]>(),
        flags_flip in any::<bool>(),
        gen in any::<u64>(),
        at in 0usize..SIG_OFF,
        mask in 1u8..=255,
    ) {
        let _g = PDX.lock().unwrap();
        let pk = public_key(&seed);
        let sb = signed(&body, &seed);

        let (lib_msg, kernel_msg) = pdx_msgs(&sb);
        prop_assert_eq!(&lib_msg, &reference_msg(&sb));
        prop_assert_eq!(&kernel_msg, &lib_msg);
        prop_assert_eq!(verdicts(&sb, &pk), (LPV_OK, KERNEL_OK));

        // Session state the kernel writes at umount stays outside the signature.
        let mut session = sb.clone();
        if flags_flip { session.0[28] ^= 1; }
        session.0[112..120].copy_from_slice(&gen.to_le_bytes());
        prop_assert_eq!(verdicts(&session, &pk), (LPV_OK, KERNEL_OK));

        // Any other change to [0, 696) must fail both.
        let mut tampered = sb.clone();
        tampered.0[at] ^= mask;
        let covered = reference_msg(&tampered) != reference_msg(&sb);
        let (lib, kernel) = verdicts(&tampered, &pk);
        prop_assert_eq!(lib == LPV_OK, !covered);
        prop_assert_eq!(kernel == KERNEL_OK, !covered);
        if covered {
            prop_assert_eq!(kernel, VOL_MOUNT_KEY_MISMATCH);
        }
    }
}

#[test]
fn other_key_signature_slack_and_unsigned() {
    let _g = PDX.lock().unwrap();
    let seed = [7u8; 32];
    let body: Vec<u8> = (0..SIG_OFF).map(|i| (i * 31) as u8).collect();
    let sb = signed(&body, &seed);

    let other = public_key(&[8u8; 32]);
    let (lib, kernel) = verdicts(&sb, &other);
    assert_ne!(lib, LPV_OK);
    assert_eq!(kernel, VOL_MOUNT_KEY_MISMATCH);

    let pk = public_key(&seed);
    let mut sig_flip = sb.clone();
    sig_flip.0[SIG_OFF + 100] ^= 0x40;
    let (lib, kernel) = verdicts(&sig_flip, &pk);
    assert_ne!(lib, LPV_OK);
    assert_eq!(kernel, VOL_MOUNT_KEY_MISMATCH);

    // Slack after the signature is not covered by it, so the kernel refuses it non-zero.
    let mut slack = sb.clone();
    slack.0[SIG_OFF + SIG_LEN] = 1;
    assert_eq!(verdicts(&slack, &pk).1, VOL_MOUNT_KEY_MISMATCH);

    let mut unsigned = sb.clone();
    unsigned.0[SIG_OFF..].fill(0);
    assert_eq!(unsafe { pdxb_sb_is_unsigned(unsigned.0.as_ptr()) }, 1);
    assert_eq!(unsafe { pdxb_sb_is_unsigned(sb.0.as_ptr()) }, 0);
    assert_eq!(verdicts(&unsigned, &pk).1, unsafe { PDXB_SB_UNSIGNED });
}

// One stray byte anywhere in [696, 4096) of an otherwise unsigned image is a bad signature, never
// "unsigned": the signature area and its slack are both scanned.
#[test]
fn single_byte_in_signature_area_is_not_unsigned() {
    let _g = PDX.lock().unwrap();
    let pk = public_key(&[7u8; 32]);
    let body: Vec<u8> = (0..SIG_OFF).map(|i| (i * 13) as u8).collect();
    let mut base = Sb([0u8; 4096]);
    base.0[..SIG_OFF].copy_from_slice(&body);
    base.0[128..160].fill(0xA5); // sig_key_hash set, signature zero
    assert_eq!(verdicts(&base, &pk).1, unsafe { PDXB_SB_UNSIGNED });
    for at in (SIG_OFF..4096).filter(|&i| i < SIG_OFF + 20 || i + 20 > 4096 || i % 97 == 0
        || (SIG_OFF + SIG_LEN - 9..SIG_OFF + SIG_LEN + 9).contains(&i)) {
        let mut sb = base.clone();
        sb.0[at] = 1;
        let (lib, kernel) = verdicts(&sb, &pk);
        assert_eq!(kernel, VOL_MOUNT_KEY_MISMATCH, "byte {at}");
        assert_ne!(lib, LPV_OK, "byte {at}");
    }
}

// Slack bytes past a valid signature: every one is refused, including the first and last.
#[test]
fn slack_boundaries_refused_on_valid_signature() {
    let _g = PDX.lock().unwrap();
    let seed = [9u8; 32];
    let pk = public_key(&seed);
    let sb = signed(&(0..SIG_OFF).map(|i| (i * 7) as u8).collect::<Vec<_>>(), &seed);
    assert_eq!(verdicts(&sb, &pk).1, KERNEL_OK);
    for at in SIG_OFF + SIG_LEN..4096 {
        let mut s = sb.clone();
        s.0[at] = 0x80;
        assert_eq!(verdicts(&s, &pk).1, VOL_MOUNT_KEY_MISMATCH, "slack byte {at}");
    }
}
