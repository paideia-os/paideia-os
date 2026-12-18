# pdxfs paired-metadata record codec — implementation decisions

**Status:** LANDED (libpdx-volume v1.2.0, mkfs.pdxfs v1.2.1).
**Implements:** `paideia-os/paideia-os#2730` (PFS-05-IMPL) and
`paideia-os/paideia-os#2734` (PFS-14b), as one coherent change.
**Parent contract:** `design/pdxfs/block-crypto-contract.md` —
**FROZEN, adopted verbatim.** §4.2 ceiling, §4.3 reclaim discipline,
§5.1 record layout, §5.2 address formulae and §5.3 superblock anchors
are taken as written and are NOT revisited here.
**Code:**
- `tools/user/libpdx-volume/src/pdxb_block_meta.pdx` (new)
- `tools/user/libpdx-volume/src/pdxb_superblock.pdx` (three accessor
  pairs appended)
- `tools/user/libpdx-volume/tests/test_pdxb_block_meta.pdx` (new)
- `tools/user/mkfs.pdxfs/src/format.pdx`
  (`mkfs_format_apply_meta_region` + its call site)

This note exists for one reason: the frozen contract specifies a
layout and two formulae, and an implementation needs a handful of
decisions the contract does not make. Each one below is recorded with
its rationale so a later wave can reverse it deliberately rather than
rediscover it. **Nothing here changes the contract.**

---

## §1 Two return conventions, not one

### 1.1 The problem

Four entry points return an address: `_record_block_for`,
`_record_block_for_checked`, `_record_offset_for` and
`_region_block_count`. For all four, **zero is a legal result**:

- record 0 of metadata block 0 sits at offset **0**;
- a volume with no data region has **0** metadata blocks.

So a banded status code in `rax` would be indistinguishable from a
real answer, and the `xor rax, rax` reflex would silently convert
"rejected" into "record 0, offset 0" — exactly the -1-sentinel class
of defect this codebase has shipped before.

### 1.2 The decision

| Entry points | `rax` on reject |
|---|---|
| `_record_block_for`, `_record_block_for_checked`, `_record_offset_for`, `_region_block_count` | `PDXB_BMETA_LBA_INVALID = 0xFFFFFFFFFFFFFFFF` (out-of-band) |
| `_record_pack`, `_record_unpack`, `_record_wal_pair` | a banded `LPV_BMETA_*` status |

The split is justified by where the result travels. The address
functions put their result in `rax`, so `rax` cannot also carry a
status. `_record_pack` / `_record_unpack` / `_record_wal_pair` deliver
their results through caller pointers, so their `rax` is free.

The sentinel follows `PdxbSuperblock::PDXB_ENC_ERR_BUF_TOO_SHORT`'s
existing "obviously not a legal value" posture in the same library. It
is always staged `mov rN, 0xFFFFFFFFFFFFFFFF` (MOVABS); `mov rN, -1`
does not parse (U1606) and `xor rN, rN` would be wrong.

### 1.3 Reversibility

An out-parameter status on all nine entry points would unify the
convention at the cost of an extra argument on four pure leaves. Not
worth it today; revisit if a caller ever needs to distinguish *which*
gate rejected an address.

---

## §2 Error band claim: 0x0C00..0x0CFF

`tools/user/libpdx-volume/src/lpv_errors.pdx`'s header reserves one
0x0100-step band per module. Survey at this landing:

| Band | Owner |
|---|---|
| 0x0100 | `vol_kind` |
| 0x0200 | `mount_table` row |
| 0x0300 | `mount_table` snapshot |
| 0x0400 | `pdxb_superblock` codec + checksum |
| 0x0500 | `pdxb_sign` |
| 0x0600 | `pdxb_verify` |
| 0x0700 | `vol_snapshot` |
| 0x0800 | `pdxb_quota` |
| 0x0900 | `pdxb_crypto` — `LPV_CRYPTO_*` **0x0901..0x0908** |
| 0x0A00 | `mount_deps` |
| 0x0B00 | `vol_snapshot` chain-walk |
| 0x0E00 | `vol_kind_mint` |
| 0x0F00 | `LPV_STUB` |

0x0C00 and 0x0D00 were the only free bands. **This landing claims
0x0C00 and leaves 0x0D00 unclaimed.**

```
LPV_BMETA_OK                = 0
LPV_BMETA_ERR_NULL_PTR      = 0x0C01
LPV_BMETA_ERR_LBA_RANGE     = 0x0C02
LPV_BMETA_ERR_BAD_FLAGS     = 0x0C03
LPV_BMETA_ERR_OUT_OF_REGION = 0x0C04
```

No sentinel in the band has `0x00` as its low byte, so none can be
misread as success by a caller's `and rN, 0xFF` check.

### 2.1 A correction to both issues' text

`#2730` and `#2734` both name `LPV_CRYPTO_ERR_LBA_EXHAUSTED = 0x0906`.
**That number is wrong in the issues.** PFS-14 (#2732) already landed
`0x0906` as `LPV_CRYPTO_ERR_SYSCALL` and `0x0907` as
`LPV_CRYPTO_ERR_NO_DEK`, so `LPV_CRYPTO_ERR_LBA_EXHAUSTED` landed at
**0x0908**. This landing uses 0x0908 (the code that is actually in
`src/pdxb_crypto.pdx`) wherever it mirrors that ceiling, and claims
nothing in the 0x0900 band.

---

## §3 Gate policy

The contract states the layout but not what to refuse. Every gate
below is **fail-closed**: on rejection nothing is written, so a
rejected call cannot leave a caller's buffer half-populated. This
matches `mount_table_row_parse`'s and `pdxb_parse_superblock`'s
existing failure discipline in the same library.

### 3.1 `meta_region_lba_start == 0` is refused

LBA 0 **is the superblock**, so zero can never be a legal metadata
region start. Refusing it in the derivation is what distinguishes
"provisioned" from "never stamped" — the superblock's reserved region
is all-zero in every image ever written, so without this gate an
unprovisioned v1 volume would derive plausible-looking metadata
addresses pointing into its own inode table.

The *getter* `pdxb_sb_get_meta_region_lba_start` deliberately does
**not** gate: a getter reports what is on disk, and fsck needs to be
able to read a bad value in order to report it. One condition, one
error channel, at the one place it matters.

### 3.2 `blk_lba < data_region_lba_start` is refused

Otherwise the subtraction in both §5.2 formulae wraps to a huge u64.
Gated before the subtraction, not sanity-checked after.

### 3.3 The §4.2 ceiling is mirrored, not re-derived

All three address formulae refuse `blk_lba >= 2^48`, so the legal LBA
set here is *identical* to the one `pdxb_block_encrypt` enforces (it
answers `LPV_CRYPTO_ERR_LBA_EXHAUSTED`). Two components that disagree
about which LBAs exist is a worse failure than either being strict.

`_region_block_count` uses `ja` where the others use `jae`: a *count*
of exactly 2^48 describes a volume whose LBAs run `0..2^48-1`, every
one of which is legal, so the count ceiling is inclusive where the LBA
ceiling is exclusive.

### 3.4 Reserved flag bits are refused by `_record_pack`

§5.1 fixes bits 2..7 as reserved. `_record_pack` refuses a `flags`
argument with any of them set (`LPV_BMETA_ERR_BAD_FLAGS`), which also
subsumes "flags does not fit in a byte".

This is the one gate that could bite a future wave: adding
`META_FLAG_*` bit 2 requires widening this check in the same commit.
That is the intended trade — a silently-truncated flag byte is worse
than a compile-time-visible refusal. The reserved 3 bytes at `+29` are
deterministically zeroed on every pack.

### 3.5 NULL: refused for the codec, "yes" for the predicates

- `_record_pack` / `_record_unpack` / `_record_wal_pair` refuse any
  NULL pointer with `LPV_BMETA_ERR_NULL_PTR`. NULL is **not**
  overloaded as "skip this field": a caller that accidentally passed a
  null `out_tag_ptr` would otherwise proceed to a decrypt with an
  uninitialised tag.
- `_record_is_free(NULL)` and `_record_is_writing(NULL)` both answer
  **1**. §4.3 defence #1 makes an *absent* record a hard decrypt
  refusal, so conflating "could not fetch" with "free" can only make
  the caller more conservative. A caller that failed to read the
  metadata block cannot fall through to a decrypt attempt.

---

## §4 Additions beyond the issues' deliverable lists

Three entry points are not in `#2730`'s or `#2734`'s lists. All three
are additive and none changes a listed signature.

| Added | Why |
|---|---|
| `pdxb_block_meta_region_block_count(n)` | §5.2's own `meta_block_count = ceil(n / 128)`. mkfs needs it to compute what it writes into `sb+284`; keeping the ceiling-division in the library means the formula lives in exactly one place. |
| `pdxb_block_meta_record_block_for_checked(..., meta_block_count)` | §5.2 gives the derivation but no upper bound. A `blk_lba` past the data region's tail derives a metadata LBA past the metadata region's tail — an I/O outside the signed, provisioned layout. Callers holding the `sb+284` anchor should prefer this over the unchecked form. |
| `pdxb_block_meta_record_is_writing(rec)` | The `META_FLAG_WRITING` half of §5.4's torn-write discipline, symmetric with the `_is_free` predicate §4.3 requires. |

`_record_block_for_checked` is written flat rather than as a call into
`_record_block_for`, specifically so it stays a pure leaf with no
stack-alignment or caller-saved-register concern.

---

## §5 WAL atomicity — what was and was not delivered

`#2734` bullet 4 asks for a "WAL atomicity hook for metadata block
updates (don't tear a 32B record across a crash)".

**libpdx-volume cannot enlist anything in the WAL.** It has no
cap-invoke path to the WAL because it has no cap-invoke path to
anything — that is the library's founding discipline
(`design/architecture.md` §7, §8.2), and breaking it for this would be
a far larger decision than this ticket carries. The real enlistment
lives in `src/kernel/core/fs/pdxfs/wal.pdx` and is **PFS-11's scope**.

What this landing contributes instead:

1. **`pdxb_block_meta_record_wal_pair(blk_lba, data_region_lba_start,
   meta_region_lba_start, out_pair_ptr)`** writes
   `{data_block_lba, metadata_block_lba}` into a caller-supplied
   16-byte slot, from **one** evaluation of the §5.2 derivation. The
   caller hands the WAL both LBAs together rather than recomputing the
   derivation at the call site, so the pair the transaction covers
   cannot skew from the pair the crypto path actually touches. That
   skew is the specific failure mode a hand-written call site would
   introduce.
2. **`META_FLAG_WRITING` + its predicate** are the in-record half: a
   writer stamps it before the data write and clears it once the
   metadata RMW commits, so a record still carrying it after a crash
   is recognisable as torn.

This is the honest extent of what a zero-cap-invoke library can
deliver. **The ticket's WAL bullet is therefore only partially
satisfied**, and the remainder is correctly PFS-11's.

---

## §6 mkfs.pdxfs values at this landing

`mkfs_format_apply_meta_region` runs on the **encoded** 4096-byte
on-disk buffer — the three slots live in the on-disk `_reserved`
region, which `PdxbSuperblockSummary` deliberately does not decode, so
there is no summary slot to set. The v2 `wrapped_dek` / `kdf_salt` / `wrap_nonce` fields need the
same posture; mkfs.pdxfs refuses `--encrypt` until KEK derivation has a home outside its image (#2741).

It is called **after** `pdxb_encode_superblock` (whose unconditional
4096-byte zero-fill would otherwise erase the stamps) and **before**
`pdxb_sign_superblock`, because all three offsets fall inside the
signed range `[0, 696)` and must be present when the ML-DSA-65
signature is computed. That ordering is the whole point of §5.3
putting these fields in the superblock: an attacker who could move the
metadata region could redirect every `(nonce, tag)` lookup to a region
they control.

| Slot | Value written | Why |
|---|---|---|
| `sb+268` `epoch_counter` | `0` | §4.3 defence #2 fixes the epoch at zero until the deferred rekey wave. Stamped **explicitly** rather than left to the encoder's zero-fill, so the commitment is visible in the pipeline. |
| `sb+276` `meta_region_lba_start` | `10 + journal_size_blocks` | §5.2's `data_region_lba_start + data_region_lba_count`. mkfs's layout is superblock(1) + itable(8) + bitmap(1) + journal(N), so the data region would begin at `10 + N` — the same value already written as `total_blocks`. **Deliberately nonzero**, per §3.1. |
| `sb+284` `meta_block_count` | `0` | `ceil(0 / 128)`. mkfs provisions **no data region** today (it has no `--size` flag; `data_lba` / `data_bcount` stay at zero), so there are no metadata blocks. `_record_block_for_checked` correctly refuses every `blk_lba` against a zero count. |

`meta_block_count` is **derived by calling
`pdxb_block_meta_region_block_count`**, not hardcoded, so that when a
`--size` flag lands only the `MKFS_META_DATA_BCOUNT` expression
changes. The `PDXB_BMETA_LBA_INVALID` gate between that call and the
setter is dead code at a zero input and becomes live the day the input
is caller-supplied.

### 6.1 Consequence worth stating plainly

Because mkfs provisions no data region, **a volume mkfs creates today
has a provisioned-but-empty metadata region.** Every
`_record_block_for_checked` lookup against it refuses. That is correct
and fail-closed — there are no data blocks to have records for — but
it means the end-to-end "encrypt → decrypt across a mounted volume"
round trip `#2734` asks for **cannot be exercised through mkfs until a
`--size` flag lands**.

---

## §7 References

- `design/pdxfs/block-crypto-contract.md` §4.2, §4.3, §5.1–§5.4 — the
  contract this implements (construction PDXB-BLK-v1, §1).
- `tools/user/libpdx-volume/design/architecture.md` §7, §8.2
  (zero cap-invoke), §11.4 (paired-block vs inline-trailer).
- `tools/user/libpdx-volume/src/lpv_errors.pdx` — the per-module
  error-band reservation this landing extends.
- `tools/user/libpdx-volume/src/pdxb_crypto.pdx` — the landed PFS-14
  bodies and the actual `LPV_CRYPTO_*` numbering.
- RFC 8439 — the AEAD whose nonce and tag the record stores.
