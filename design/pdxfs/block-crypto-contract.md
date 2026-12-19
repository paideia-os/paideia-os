# pdxfs block-crypto contract

**Status:** construction PDXB-BLK-v1, landed in libpdx-volume 1.5.0 (paideia-os#2730, #2734).
It replaces the v1 nonce `volume_prefix[4] || LE64(lba)`, which repeated whenever an LBA was rewritten.
**Code:** libpdx-volume `src/pdxb_crypto.pdx` (construction), `src/pdxb_block_meta.pdx` (record, §5);
kernel `sys_dek_apply` (sealed-key path, §2.3), `fs/pdxfs/block_crypt.pdx` and `block_io.pdx` (block path, §6.1).
Decisions the record codec needed: `block-meta-record-codec.md`.

---

## §1 Construction

**ChaCha20-Poly1305 (RFC 8439) per 4 KiB block, with a counter nonce (RFC 5116 §3.2) under a
per-volume key from HKDF-SHA256 (RFC 5869); nonce and tag sit in paired metadata, as in dm-integrity's
authenticated mode (Broz, Patočka, Matyáš, IFIP SEC 2018).**

```
K_blk  = HKDF-SHA256(salt = uuid[16], IKM = DEK[32], info = "PDXB-block-key-1" || LE64(epoch), L = 32)
nonce  = LE48(lba) || LE48(gen)                      0 <= lba < 2^48,  1 <= gen < 2^48
C || T = ChaCha20-Poly1305(K_blk, nonce, AAD = empty, P = block[4096])
record = nonce[12] || T[16] || flags[1] || 0[3]      (§5.1)
```

- `uuid` is superblock +8, `epoch` the `epoch_counter` anchor (+268), `lba` the block's device LBA, and `gen`
  its write generation (§4.1).
- AAD is empty. The nonce carries (lba, gen) and the key carries (volume, epoch). Opening a ciphertext under any
  other nonce or key would forge it, which AEAD integrity excludes. Swap, replay and transplant therefore fail at the tag (§4.4).

### 1.1 Why this construction

- **Authenticated.** The 32-byte record already reserves the tag slot, so integrity adds no layout cost.
  Tampering, misplacement and replay are refused, not decrypted to garbage.
- **Constant time without hardware help.** ChaCha20 and Poly1305 use add, rotate, xor and multiply, and no
  secret-indexed table. Software AES does not have that property.
- **In tree.** The `ChaCha20Poly1305` and `Hkdf` intrinsics exist (RustCrypto `chacha20poly1305`,
  paideia-as SHA-256), so no primitive is new.

## §2 ABI

### 2.1 Key in hand

```
pdxb_block_key_derive(dek_ptr, uuid_ptr, epoch, out_key_ptr) -> u64   !{crypto, mem} @{paideia.crypto}
pdxb_block_encrypt(key_ptr, block_ptr, lba, gen, rec_ptr)    -> u64   !{crypto, mem} @{paideia.crypto}
pdxb_block_decrypt(key_ptr, block_ptr, lba, gen, rec_ptr)    -> u64   !{crypto, mem} @{paideia.crypto}
pdxb_block_nonce(lba, gen, out_ptr)                          -> u64   !{mem}
```

- `encrypt` seals in place and writes the whole record with flags 0. On error the block and record are unchanged.
- `decrypt` takes the generation the reader expects. On success the block holds plaintext. On any error except a
  NULL block, the block is zeroed. Checks run in this order: arguments, then a FREE record (TAG_MISMATCH, §4.3),
  then a record nonce other than nonce(lba, gen) (STALE), then the tag.
- An all-zero key or DEK is refused (BAD_KEY_LEN): it is what an unset key buffer holds.
- Users: host and offline tools, `keyd` (`kek-derivation-home.md`), and the tests that pin the kernel path.

### 2.2 Results

The `LPV_CRYPTO_*` band in `pdxb_crypto.pdx` defines the codes: `OK`, `KDF_FAIL`, `AEAD_FAIL`, `TAG_MISMATCH`,
`BAD_KEY_LEN`, `SYSCALL`, `NO_DEK`, `LBA_EXHAUSTED`, `GEN_RANGE`, `STALE` and `NULL_PTR`.

### 2.3 Sealed key

`pdxb_block_encrypt_sealed(frame_ptr, lba, gen, rec_ptr)` and `_decrypt_sealed` use the same construction
with the key in the mount's `KIND_DEK` row. The kernel does the AEAD in `sys_dek_apply`: mode 2 seals and
mode 3 opens, with `gen` passed in the argument slot that held `volume_prefix`. `frame_ptr` must be 4 KiB aligned
and holds block[4096] || tag[16]. The library derives the nonce, checks the record and packs it.

- Modes 0 and 1 (the v1 nonce) are retired. A kernel that predates v2 answers modes 2 and 3 with `SDA_INVALID_MODE`.
  The library reports that as `SYSCALL`, so the path fails closed.
- The row holds K_blk, not the DEK: `keyd` derives K_blk before calling `sys_dek_seal`, so the kernel never holds the root key.
- The kernel folds a tag mismatch into `SDA_AEAD_FAIL`. This path therefore reports it as `AEAD_FAIL`.

## §3 Keys

### 3.1 One DEK per volume

There is one random 32-byte DEK per volume, wrapped in the superblock (`wrapped_dek` +192, `kdf_salt` +240,
`wrap_nonce` +256). A per-block DEK adds nothing against the threat model, because the KEK is the trust anchor.

### 3.2 KEK → DEK

```
passphrase --Argon2id(kdf_salt, RFC 9106 second option)--> KEK
DEK, wrap_nonce <- CSPRNG at mkfs;  wrapped_dek = ChaCha20-Poly1305(KEK, wrap_nonce, DEK)
```

`keyd` runs both directions (`kek-derivation-home.md`). The KEK is never stored.

### 3.3 DEK → K_blk, epochs

K_blk is as in §1. The DEK is the root of every per-purpose key, and K_blk is the block-data key: a later key
(for example, for names) takes another HKDF label. Advancing `epoch_counter` gives a fresh K_blk, and generations
restart at 1. Because the epoch is volume-wide, an epoch change re-encrypts every block and re-signs the
superblock (+268 lies inside the signed range).

## §4 Nonce discipline

### 4.1 Uniqueness

`LE48(lba) || LE48(gen)` is injective, so under one K_blk a nonce repeats only if the same (lba, gen) is sealed
twice. The writer must make that impossible:

- `gen` strictly increases across the writes of one LBA within an epoch. For example, it can be the WAL transaction
  number of the commit that writes the block: under CoW an LBA is written at most once per transaction.
- `gen` is durably reserved before its first seal (a WAL begin record, or a counter lease persisted ahead of use).
  A crash then never hands an already-used generation to new plaintext.

The library refuses `lba >= 2^48`, `gen == 0`, `gen >= 2^48` and an all-zero key. It keeps no write history, so a
second seal of one (lba, gen) is the caller's to prevent. If one happens, that block leaks P1 ⊕ P2 and loses
integrity, because the keystream and the Poly1305 key both repeat.

### 4.2 Ceilings

`lba` and `gen` are 48-bit fields; `pdxb_block_meta` refuses the same LBAs. A generation reaching 2^48 refuses
writes (`GEN_RANGE`), and the fix is an epoch change (§3.3). No birthday bound applies, because nonces are counters, not random.

### 4.3 LBA reclamation

A reclaimed LBA is safe to reuse, because its next write carries a higher generation. Defence #1: the reclaim path
marks the record `META_FLAG_FREE`, and decrypt refuses a FREE record with `TAG_MISMATCH`.

### 4.4 What is detected

| Tamper | Result |
|---|---|
| ciphertext or tag bit flipped | `TAG_MISMATCH` |
| block and record moved to another LBA | `STALE`; with the record nonce rewritten, `TAG_MISMATCH` |
| older generation replayed (block and record) | `STALE`; with the record nonce rewritten, `TAG_MISMATCH` |
| other volume or other epoch | `TAG_MISMATCH` |

These limits hold:

- Replay detection is only as good as the reader's source of `gen`, which must be authenticated metadata (the CoW
  block pointer, PFS-11). A reader that takes `gen` from the record itself still detects corruption and
  misplacement, but not replay.
- A rollback of the whole volume (blocks, records and pointers together) goes undetected without a trusted
  monotonic counter off the disk. Writes after such a rollback reuse (lba, gen) pairs under the same key, which
  breaks ChaCha20-Poly1305 confidentiality for those blocks; only an off-disk counter or a rekey on mount prevents it.
- Flags are not authenticated, because they change after sealing. A flipped flag can only cause a refusal. A caller
  must never read a refused FREE record as "unwritten, all zeros": that would turn a flag flip into silent data loss.
- A cloned image shares K_blk and the generations. The clone must move to a new epoch before its first write.

### 4.5 Constant time

The pdx code branches only on public values: pointers, lba, gen, record flags and nonce, and thunk status. It
reads key bytes only to OR the four qwords for the all-zero check. The tag compare is RustCrypto's
(`subtle`). No library buffer ever holds key or plaintext bytes.

## §5 Paired-metadata storage

### 5.1 Record

For every 128 contiguous data blocks, one metadata block holds 128 records of 32 bytes:

```
[+0]  nonce [u8; 12]   LE48(lba) || LE48(gen)
[+12] tag   [u8; 16]
[+28] flags u8         bit 0 META_FLAG_FREE, bit 1 META_FLAG_WRITING, bits 2..7 reserved
[+29] reserved [u8; 3] zero
```

128 × 32 = 4096, so there is no padding and no change to the 4 KiB addressing unit. An all-zero record (never
written) is refused as `STALE`, because no legal nonce has gen 0.

### 5.2 Metadata block address

The metadata region follows the data region:

```
meta_block_count      = ceil(data_region_lba_count / 128)
meta_region_lba_start = data_region_lba_start + data_region_lba_count
record_block_for(lba)  = meta_region_lba_start + (lba - data_region_lba_start) / 128
record_offset_for(lba) = ((lba - data_region_lba_start) % 128) * 32
```

### 5.3 Superblock anchors

`+268 epoch_counter`, `+276 meta_region_lba_start` and `+284 meta_block_count` are u64 values inside the signed
range [0, 696), so moving the region breaks the signature.

### 5.4 I/O and atomicity

A read costs a data I/O and a metadata I/O; one metadata block serves 128 sequential blocks. A write is the data
block plus a read-modify-write of one record. Both LBAs join one WAL transaction, from
`pdxb_block_meta_record_wal_pair`. `META_FLAG_WRITING` marks a record whose transaction has not committed.

### 5.5 Volume-level slots

The volume-level slots (§3.1) are read once at mount. The per-block records are read on every block I/O.

## §6 Call sites

| Site | State |
|---|---|
| libpdx-volume `pdxb_block_*` | landed (1.5.0), L1 and L2 tested |
| kernel `sys_dek_apply` | landed: modes 2/3 with the gen gate (§2.3) |
| kernel pdxfs block path (PFS-11) | landed for file data (§6.1), L1 and L2 tested; directory blocks wait for a name key (§3.3) |
| `keyd` / mount.pdxfs (#2579) | `keyd` derives K_blk and seals it with `sys_dek_seal` |
| mkfs.pdxfs | stamps the §5.3 anchors; it provisions no data region until `--size` lands |
| host `mkfs-pdxb --encrypt` | version 2 with a data region and its records (§5.2: the largest data region whose records fit), the §5.3 anchors through the same libpdx-volume setters, and the key slot as `keyd` wraps it |

### 6.1 Kernel block path

- **Probe.** `sb_validate_version` accepts version 1 without `PDXB_FLAG_ENCRYPTED` and version 2 with it; any other
  pairing is `PDXB_SB_VERSION_BAD`.
- **Mount.** `mount_pdxfs_block` calls `pdxb_crypt_arm` before replay or any write. An encrypted volume needs the §5.3
  anchors to describe its data region, else `PDXB_CRYPT_LAYOUT_BAD`, and a live `KIND_DEK` row for `volume_id = row + 1`
  (`sys-dek-seal-abi.md` §4), else `PDXB_VOLUME_LOCKED`. `sys_mount` returns that code as is: `keyd` unlocks before the
  mount. The armed entry keeps the anchors from the probe-verified bytes; umount disarms it, then scrubs the row.
  At boot no row exists yet, so a locked root logs `PDXB ROOT LOCKED` and `/` falls back to tmpfs (`mount_bootstrap`).
- **Seam.** `pdxb_data_write` and `pdxb_data_read` carry every file-data block (`pdxfs_block_write`, `pdxfs_block_read`).
  An unarmed volume goes straight to `bdev_write_at` / `bdev_read_at`, so a version-1 volume is byte-for-byte unchanged.
  The key is read from the row for each block and zeroed after it. The L2 differential holds `block_crypt.pdx` to the
  library's bytes in both directions.
- **gen in the block pointer.** The inode's `cow_gen` (+56) is the gen of `root_block`'s blocks. A write takes
  `gen = max(cow_gen, record gen) + 1`. The record is the LBA's high-water mark, so an LBA reclaimed by a new owner never
  repeats a nonce (§4.3). A read opens only at `cow_gen` (§4.4); the inode table is not signed yet, so a rollback of
  pointer, block and record together is the §4.4 limit.
- **Paired record, in place.** A write reads the record block and seals into a bounce buffer. It writes the record block,
  flushes, and writes the ciphertext; the caller then persists the inode with the new `cow_gen`. The flushed record is
  §4.1's durable gen lease. After a crash, a read fails closed (`PBC_STALE` or `PBC_TAG_MISMATCH`) and the next write
  takes a higher gen, so no nonce is reused. `pdxfs_block_write` has no WAL transaction yet. When it gets one, both LBAs
  join it (`pdxb_block_meta_record_wal_pair`, §5.4), and a torn pair replays instead of refusing.
- **Refusal.** Once the volume is armed, every read error leaves the caller's buffer zeroed. A block that does not open
  is also logged once (`pdxb block refused`, lba, gen). The error code is returned.
- **Concurrency.** `pdxfs_block_write` and `pdxb_data_write/read` share unlocked scratch (`_pbio_meta`, `_pbio_bounce`,
  `_pbio_key`, `_pbc_frame`, `_itable_row_scratch`). §4.1's uniqueness holds only while writes to one volume are
  serialised. Today the caller does that: the r55 boot witness is the only writer. The lock will live in `block_io.pdx`
  beside `_pbio_vol`. `pdxfs_block_write` and `pdxfs_block_read` will hold it from the inode read through the inode
  write. It stays one lock for every volume until that scratch is per volume.
- **Scope.** Directory blocks stay plaintext until names get their own HKDF label (§3.3). The inode table, bitmap and
  journal are outside the data region.
- **Precedent.** dm-crypt derives each sector's IV from its number and stores nothing, so a rewrite reuses the IV, which
  XTS tolerates but an AEAD does not. Here one record per block buys a counter nonce and a tag. Keeping `gen` with the
  pointer follows ZFS: its block pointer holds the child's checksum (with encryption, its MAC), so a stale or misplaced
  block fails against its parent.

## §7 Alternatives

### 7.1 Rejected

- **AES-256-XTS (IEEE 1619, SP 800-38E).** Unauthenticated, so it cannot detect tampering, swaps or replay.
  The tree also has no constant-time AES: no AES-NI encoding, and table AES leaks through the cache.
- **Random 96-bit nonces.** SP 800-38D §8.3 caps them at 2^32 seals per key, which is a few TiB of block writes.
- **LBA-only nonce (v1).** It repeats on every rewrite of an LBA.
- **AES-GCM-SIV / SIV (RFC 8452, RFC 5297).** These resist nonce misuse, but there is no intrinsic, and counters
  already give uniqueness.
- **XChaCha20-Poly1305.** There is no intrinsic, and 48-bit counters are enough.
- **Truncated-hash nonce of (uuid, lba, gen).** It is not injective; collisions follow the birthday bound.
- **Inline 4124-byte unit, or a 1:16 metadata ratio.** The first changes every block driver's addressing unit; the
  second wastes 89% of each metadata block.

### 7.2 Deferred

- The rekey operation (§3.3).
- A hardware root of trust for the KEK (`kind_kek.pdx`).
- Directory blocks under a name key, and the data block and its record in one WAL transaction (§6.1).

## §8 References

RFC 8439 (ChaCha20-Poly1305), RFC 5869 (HKDF), RFC 5116 §3.2 (nonce formation), NIST SP 800-38D §8.2–8.3,
RFC 9106 (Argon2), M. Broz, M. Patočka, V. Matyáš, "Practical Cryptographic Data Integrity Protection with
Full Disk Encryption", IFIP SEC 2018.
