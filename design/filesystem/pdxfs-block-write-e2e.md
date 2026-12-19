---
issue: 1783, 1784, 1785, 1786
milestone: R55.M2 (pdxfs-block write path end-to-end)
subsystem: filesystem / pdxfs-on-block v1
topic: End-to-end write path for a fresh file on a pdxfs-block volume.
       Four landings so far: §Allocator (extent-run first-fit),
       §Inode-table-write (RMW of a 128-B inode row over bdev_write_at),
       §WAL (retired), and §pdxfs_block_write (composed end-to-end write
       that threads the primitives together). §Cache is the next landing.
touching:
  - src/kernel/core/fs/pdxfs/allocator.pdx      (extend: alloc_extent_run)
  - src/kernel/core/fs/pdxfs/inode_table.pdx    (extend: inode_table_write
                                                 + _inode_write_scratch)
  - src/kernel/core/fs/pdxfs/bdev_write.pdx     (extend: bdev_write_at)
  - src/kernel/core/fs/pdxfs/cow_write.pdx      (extend: pdxfs_block_write
                                                 -- composed end-to-end write)
  - src/kernel/core/fs/pdxfs/journal_csum.pdx   (header note: csum choice
                                                 delegated to jnl_crc32c_range)
  - src/kernel/core/klog/keys.pdx               (extend: tag_pdxb_alloc_ok,
                                                 tag_pdxb_alloc_verify_ok,
                                                 k_start_lba, k_len_lba,
                                                 tag_pdxb_inode_write_ok,
                                                 k_ino, k_records, k_lba,
                                                 tag_pdxb_write_ok,
                                                 k_offset)
  - tools/build.sh                              (confine _inode_write_scratch)
  - tests/r55/expected-r55-alloc.txt            (2-line spec golden)
  - tests/r55/expected-r55-inode-write.txt      (1-line spec golden)
  - tests/r55/expected-r55-write-e2e.txt        (1-line spec golden)
  - design/filesystem/pdxfs-block-write-e2e.md  (this doc)
related:
  - src/kernel/core/fs/pdxfs/allocator.pdx      (alloc_block / free_block —
                                                 mirrored allocation posture)
  - src/kernel/core/fs/pdxfs/inode_table.pdx    (128-byte on-disk row —
                                                 receives the extent stamp)
  - src/kernel/core/cap/bdev_barrier.pdx        (bdev_barrier_write — the
                                                 shared durable-writeback path)
  - design/filesystem/volume-fs-substrate.md    (bitmap + inode + WAL layout)
  - design/filesystem/r52-implementation-plan.md §2.3 / §2.4
---

# pdxfs-block write path end-to-end

The pdxfs-block volume becomes writable in a fixed order of primitives:

1. **§Allocator** (R55.M2-001 / #1783) — reserve a contiguous run of
   data blocks and record the reservation on disk.
2. **§Inode-table-write** (R55.M2-002 / #1784) — persist a 128-B inode
   row into its 4-KiB bearer block via read-modify-write over
   `bdev_write_at`.
3. **§WAL** (R55.M2-003 / #1785) — retired; see the section.
4. **§pdxfs_block_write** (R55.M2-004 / #1786) — the composed
   end-to-end write op that threads the primitives above into
   one callable that resolves the inode, allocates an extent if
   needed, writes the data block, and persists the mutated inode row.
5. **§Cache** (later) — the block-cache handle that folds identical
   bitmap-block writes across a burst of allocations into one physical
   write.

Landed so far: §Allocator (R55.M2-001), §Inode-table-write
(R55.M2-002), and §pdxfs_block_write (R55.M2-004).
§Cache is added by its own issue; the doc is the composition point.

## §Device addressing (#2738) — supersedes the nsid and substrate text below

Every block access on this path goes through the volume's KIND_BLKDEV
cap: `volume_row_device_slot(vol_row)` names it, and `bdev_write_at` /
`bdev_read_at(bdev_cap, lba, count, buf)` (bdev_write.pdx) invoke
WRITE_LBA / READ_LBA on it and map the result to `0 | BDEVFS_EIO |
BDEVFS_INVOKE_FAILED`. Nothing branches on `_nvme_io_queue_count`, and
no caller names an NVMe nsid, so:

- `inode_table_write(bdev_cap, sb_ptr, ino, inode_ptr)` reads strictly
  (a failed read is `ALLOC_BITMAP_TORN`, never a splice into an unfilled
  page) and drops the resident `_itable_state` block after its write.
- `pdxfs_block_write` has no substrate short-circuit: a volume without a
  live device forwards the first failure and emits nothing. It re-seeds
  the allocator (`alloc_init`) before allocating extent[0].
- `nvw_batch_flush` only accounts: SQ entries carry no source page.
- mkfs (kernel `mkfs_run` and host `mkfs-pdxb`) writes inode 1 as the
  empty root directory (`inode_root_row_fill`, `INODE_ROOT_DIR_HEADER`).
- A mount starts a journal-writer session from this volume's own replay
  (`journal_writer_resume`, volume-fs-substrate.md §4.3), so state another
  occupant of the KIND_VOLUME row left cannot steer the writer.

## §Allocator — extent-run first-fit (#1783)

### Signature

```
alloc_extent_run(bdev_cap: u64,
                 want_len: u64,
                 out_start_lba_ptr: u64,
                 out_granted_len_ptr: u64,
                 inode_row_ptr: u64) -> u64
```

- `bdev_cap` — the block-device capability the underlying `bdev_barrier
  _write` invokes. Same posture as `alloc_block` (see the file's header
  gap 1 on why this is threaded caller-side rather than looked up in a
  vol_slot registry that does not exist yet).
- `want_len` — caller-requested contiguous block count. Silently capped
  at `ALLOC_EXTENT_RUN_MAX` = 8. `want_len == 0` returns
  `ALLOC_EXHAUSTED` rather than a zero-length success.
- `out_start_lba_ptr` — where to write the run's absolute first LBA.
  Ignored when 0 (test/witness callers can exercise the fingerprint
  without caring about the value).
- `out_granted_len_ptr` — where to write the actually-allocated length
  (`<= want_len`). Ignored when 0.
- `inode_row_ptr` — pointer to the caller-owned 128-byte inode row. When
  non-zero, the allocator stamps extent slot 0 at row-offset 48 (see
  "Extent slot 0 stamping" below). Ignored when 0.

Returns 0 on success, or one of `ALLOC_EXHAUSTED` (0xFFFFED10) /
`ALLOC_BITMAP_TORN` (0xFFFFED11). No new failure code is minted for
#1783 — the M3 band already names both codes and the write path here is
identical in shape to `alloc_block`'s.

### First-fit scan (single resident bitmap block)

The scan operates on the single 4-KiB bitmap block already loaded by
`alloc_bm_ensure_loaded` at `alloc_lba` (bit `i` covers `data_lba + i`).
Multi-block scanning is a deliberate NON-goal for #1783, carrying
forward the same posture the file's own header gap 2 documents for
`alloc_block`/`free_block`: the allocator holds one resident bitmap
block at a time, and `alloc_scan_on_mount`'s whole-region walk already
handles the multi-block case for hint seeding.

Scan shape (pseudocode; the real body is entirely in registers, no
allocations):

```
i = 0
while i + granted_len <= 32768:
  for j in 0..granted_len:
    if bit(i + j) == 1:
      i = i + j + 1        # skip past the blocker
      break
  else:
    return i               # first-fit success
return ALLOC_EXHAUSTED
```

The `i = i + j + 1` skip is what makes the scan first-fit rather than
naively O(n·k) — every set bit advances the outer cursor past itself
rather than retrying from `i + 1`. Under a mostly-empty bitmap the scan
terminates on iteration 0.

### Immediate-commit posture

On finding a run:

1. `alloc_bit_set` fires for every bit in `[start_i, start_i +
   granted_len)`.
2. `bdev_barrier_write` durably writes the modified bitmap block back
   in ONE I/O regardless of run length — matching `alloc_block`'s
   own single-write posture (a torn write between the set of bit `i`
   and bit `i+1` cannot happen because the bits share a 4-KiB block
   that is either fully committed or fully un-committed).
3. `bbjw_check` filters `bdev_barrier_write`'s forwarded status; any
   non-acceptable result maps to `ALLOC_BITMAP_TORN`. The set bits are
   NOT rolled back on failure — the in-memory bitmap has bits set that
   are not on disk yet, exactly as `alloc_block` already leaves things
   on this failure (the next `alloc_bm_ensure_loaded` re-loads the
   on-disk state and the in-memory diff is silently discarded).

The immediate-commit posture is inherited from `alloc_block` — softarch
already confirmed it there. `inode_table.pdx`'s own gap 1 called out
the same posture for `inode_alloc_fresh`; this landing extends the
precedent to extent-run allocation without adding a new question.

### Extent slot 0 stamping (over `root_block`)

On success, when `inode_row_ptr != 0`, the allocator writes one packed
u64 at `inode_row_ptr + INODE_EXTENT_SLOT0_OFF` (= 48):

```
packed = (granted_len << 48) | (start_lba & 0x0000_FFFF_FFFF_FFFF)
```

- Low 48 bits carry the absolute start LBA. 2^48 blocks at 4 KiB each
  is 1 PiB of addressable volume — well past what pdxfs-on-block will
  see in the field.
- High 16 bits carry the run length. 2^16 blocks is 256 MiB at 4 KiB
  per block — well past `ALLOC_EXTENT_RUN_MAX` = 8, so the field is
  underused today but leaves headroom for a widening.

**Aliasing note.** Offset 48 is where `inode_table.pdx`'s R52.M4 on-disk
row layout put the single `root_block` field. R55's move to extent-based
files supersedes the single-block root_block model, and
`inode_table.pdx` will be widened alongside `pdxfs_block_write` (#1784)
to name this offset as `extent[0]`. Until that landing lands, the
allocator's stamp writes valid extent-slot bytes at the position the
old layout named `root_block`; no reader in the current tree consults
that field on a fresh inode, so the aliasing is benign in this window.
Callers wanting to reserve the extent without stamping (mid-transition)
pass `inode_row_ptr = 0`.

Slots 1..7 are NOT written by this landing — a fresh file that fits in
one 8-block extent uses only slot 0; multi-slot orchestration for
larger files lands in `pdxfs_block_write` (#1784).

### Post-condition self-verify

After the durable writeback, the allocator re-reads every bit in
`[start_i, start_i + granted_len)` via `alloc_bit_test` and refuses
(returns `ALLOC_BITMAP_TORN`) if any reads back as 0. This is defensive
against an encoder-time regression in `alloc_bit_set` that would leave
bits at their pre-call values without the durable write ever noticing
(the write goes through regardless of what the buffer holds). The
verify pass adds `granted_len` extra `alloc_bit_test` calls on the
success path — negligible cost at the ceiling of 8 blocks per run.

### Fingerprint (wire — two lines per successful call)

Both lines are emitted via `klog_s1_x2` inside `alloc_extent_run` on
the success path, LEVEL_INFO / SUBSYS_FS__, in the order:

```
pdxb alloc ok [legacy: PDXB ALLOC OK] start_lba=0x0000000000000200 len_lba=0x0000000000000004
pdxb alloc verify ok [legacy: PDXB ALLOC VERIFY OK] start_lba=0x0000000000000200 len_lba=0x0000000000000004
```

The two-in-one bracketed legacy suffix (`[legacy: PDXB ALLOC OK]`) is
the R51 Phase C option-B shape `tag_pdxb_bdev_flush_ok` (R54.M1-002 /
#1779) already uses in this file family; the wire carries both the
R51 narrative form (`pdxb alloc ok`) and the historic operator grep
marker (`PDXB ALLOC OK`) in a single line so the composer's k=v
suffix stays clean.

The tags contain a whole-word `OK` for `tools/gates/verify-fingerprint-coverage.py`
(space before, `]` after). Golden row
at `tests/r55/expected-r55-alloc.txt` names both lines as prefix
substrings (the gate's `covers()` check accepts the substring-either-way
match `marker.startswith(a) or a.startswith(marker)`).

Zero-length runs never emit — the `want_len == 0` guard returns
`ALLOC_EXHAUSTED` before the scan, and both fingerprints fire only
after `bdev_barrier_write` and the verify loop both succeed.

### What §Allocator does NOT prove

- **Multi-block bitmap-region iteration.** Only the resident block is
  scanned, per the file's own header gap 2. A future issue widens
  `alloc_block` / `alloc_extent_run` to select among the multiple
  bitmap blocks a large volume can hold; today's cap is 32768 - 8 = 32760
  addressable start positions in the resident block.
- **Journal replay through a WAL.** `bdev_barrier_write` records the
  submission event; the WAL itself is #1786. A crash between the bitmap
  writeback and the inode-row writeback (#1785) is TODO for the WAL
  landing to make atomic — until then, a crash mid-allocation leaves
  bitmap bits set for an inode that was never populated (leaked
  blocks). `pdxfsck` (#1695) will find these on the next mount.
- **Multi-extent files.** Only slot 0 is populated. A file exceeding
  8 blocks lands in `pdxfs_block_write`'s scope, which loops
  `alloc_extent_run` and populates slots 1..7 as needed.
- **Free-stack reuse for extent runs.** `alloc_block` preferentially
  reuses the LIFO free-stack for CoW-write locality; `alloc_extent_run`
  does NOT — a single freed block cannot serve a multi-block
  contiguous request without additional coalescing that the LIFO shape
  cannot express. A widening at M4+ could add an extent-aware
  free-stack; the ceiling-8 posture makes this a low-value optimization
  until the run length is uncapped.

## §Inode-table-write — RMW over bdev_write_at (#1784)

### Signature

```
inode_table_write(bdev_cap: u64,
                  sb_ptr: u64,
                  ino: u64,
                  inode_ptr: u64) -> u64
```

- `bdev_cap` — the volume's KIND_BLKDEV cap (§Device addressing).
- `sb_ptr` — pointer to the caller-held superblock image. Read (once
  each) by `sb_itable_lba(sb_ptr)` and `sb_itable_bcount(sb_ptr)`;
  never mutated. Unlike `inode_write` (R52.M4-002, #1698), this path
  does NOT consult the cached `_itable_state` fields — the fresh
  read makes the function safe to call on a boot where `itable_init`
  has not run.
- `ino` — inode number (linear index into the on-disk inode table;
  0 is the permanent invalid-inode sentinel, but the R55 landing
  refuses only the block-out-of-bounds case — a caller that writes
  to `ino == 0` gets no error, mirroring `inode_write`'s own
  header-only guard). Bound-checked against `sb_itable_bcount`.
- `inode_ptr` — pointer to the caller-owned 128-byte inode row that
  will be spliced into ino's slot. The caller is responsible for
  the row's contents (`in_use`, `mtime`, `byte_len`, `extent[0]`,
  etc.); this function only persists whatever it is handed.

Returns 0 on success, or one of `INODE_INVALID_INDEX` (0xFFFFED18) /
reused `ALLOC_BITMAP_TORN` (0xFFFFED11 — allocator.pdx's M3 band,
reused per the file's own gap 4 for every BDEV I/O failure in this
file).

### Signature note (u16 vs u64)

The ticket text names the return type `-> u16`. Every other function
in `inode_table.pdx` returns u64, and the two failure sentinels
(`0xFFFFED18`, `0xFFFFED11`) do not fit in u16. Landed as `-> u64`;
the ticket's `u16` is treated as a typo. Softarch should confirm
before any wider caller-side ABI locks it in.

### RMW pattern

The inode row is 128 B; the on-disk inode table packs 32 rows into
one 4-KiB block. Writing at a byte offset within a block requires
read-modify-write:

1. Bounds check: `(ino / 32) < sb_itable_bcount(sb_ptr)` else
   `INODE_INVALID_INDEX`.
2. Compute the target LBA and in-block byte offset (see LBA math).
3. `bdev_read_at(bdev_cap, target_lba, 1, &_inode_write_scratch)` —
   pull the full 4-KiB block. Non-zero → `ALLOC_BITMAP_TORN`. Preserves
   the other 31 rows in the block.
4. Splice 16 qwords (128 B) from `inode_ptr` into
   `&_inode_write_scratch + row_byte_offset`.
5. `bdev_write_at(bdev_cap, target_lba, 1, &_inode_write_scratch)` —
   push the patched page back. Non-zero → `ALLOC_BITMAP_TORN`.
6. Drop the resident itable block (`_itable_state[+24]`).
7. Emit fingerprint (see below).

### LBA math

```
block_idx      = ino / 32                            (safe imm8 shr 5)
target_lba     = sb_itable_lba(sb_ptr) + block_idx
slot_in_block  = ino % 32                            (safe imm and 31)
row_byte_offset = slot_in_block * 128                (safe imm shl 7)
```

`sb_itable_lba` is read fresh on every call. This matches
`inode_write` (R52.M4-002)'s own resolver arithmetic (`inode_read` /
`inode_write` / `inode_scrub_slot` all compute the same block_idx /
row_byte_offset inline; the public `inode_resolve` symbol exists but
is not called through — see `inode_table.pdx` "Design-doc gaps" item
5). The R55 landing mirrors that inline arithmetic rather than
threading through `inode_resolve` (whose packing loses the
row_byte_offset).

### Fingerprint (wire — one line per successful call)

Emitted via `klog_s1_x2` inside `inode_table_write` on the success
path, LEVEL_INFO / SUBSYS_FS__:

```
pdxb inode write ok [legacy: PDXB INODE WRITE OK] ino=0x0000000000000002 size=0x000000000000000d
```

- Two k=v pairs: `ino` (from the caller's argument) and `size` (the
  `byte_len` u64 at row offset +16 per the 128-B layout).
- Two-in-one bracketed legacy suffix (`[legacy: PDXB INODE WRITE OK]`)
  matches the R51 Phase C option-B shape `tag_pdxb_bdev_flush_ok` /
  `tag_pdxb_alloc_ok` already established in this file family.
- `k_size` reuses the R21 batch-4 XSAVE key (`"size\0"`, `[u8; 5]`);
  it is a plain generic key with no XSAVE-specific semantics.
- The tag contains a whole-word `OK` for `tools/gates/verify-fingerprint-coverage.py`
  (space before, `]` after).
- Byte counts: `tag_pdxb_inode_write_ok` = 49 chars + NUL = 50 bytes;
  `k_ino` = 3 chars + NUL = 4 bytes.

Golden row at `tests/r55/expected-r55-inode-write.txt` names one line
as a prefix substring (the gate's `covers()` check accepts the
substring-either-way match `marker.startswith(a) or
a.startswith(marker)`).

Failure paths (bad `ino`, `nvme_read_blocking` non-zero,
`bdev_write_at` non-zero) return the appropriate sentinel WITHOUT
emitting the fingerprint.

### bdev_write_at helper (why not extend nvw_submit?)

The ticket text reads "uses `bdev_write` (R54.M1-002)". Two options
were considered:

**(a)** Add `bdev_write_at(nsid, lba, count, buf_pa) -> u64` in
`bdev_write.pdx` that directly forwards to `nvme_write_blocking`
(with a substrate guard on `_nvme_io_queue_count`, mirroring
`nvw_batch_flush`'s own LIVE-vs-SUBSTRATE branch).

**(b)** Widen `nvw_submit`'s per-entry format from 4 u64s to include
a caller-supplied `buf_pa`, and iterate `nvw_batch_flush` over that
new field instead of the hardwired `_nvw_flush_scratch` page.

**(a) picked.** (b) re-opens the `_nvw_sq` scaffold format at a
moment when no caller yet needs the batching semantic for its RMW
writes; the sole R55 caller (`inode_table_write`) drives writes
synchronously (RMW: read, patch, write, emit — all in-line) and the
batching abstraction would be dead weight. (a) is one leaf function
(zero prologue-saved registers; direct forward of rdi/rsi/rdx/rcx
into `nvme_write_blocking`) that mirrors `nvw_batch_flush`'s
substrate posture without duplicating the accounting `_nvw_state`
maintains. A widening's async caller orchestration is free to land
(b) later without disturbing (a) — the two helpers describe distinct
posture (direct-submit vs accumulated-flush).

### Confined state

- `_inode_write_scratch : [u64; 512] @align(4096)` — 4 KiB RMW
  scratch page. Sole writer is `inode_table_write` itself (RMW read
  populates it, splice patches it, write consumes it). Confined at
  build time via `tools/build.sh`'s `ec_confine_one` to
  `core/fs/pdxfs/inode_table.o`. Page-aligned per NVMe PRP1's
  single-page-transfer requirement (drivers/nvme/sync.pdx §5.11).

Distinct from the existing `_itable_blk_buf` above: that page is
owned by the resident-block cache path (R52.M4-002's
`itable_ensure_block_loaded` / `inode_read` / `inode_write` /
`inode_alloc_fresh` / `inode_scrub_slot`, all of which go through
`bdev_barrier_write`). `_inode_write_scratch` is used only by
`inode_table_write`'s `bdev_write_at`-routed path, and never touches
the resident-block cache — `inode_table_write` does NOT stamp
`loaded_block_idx` or otherwise mutate `_itable_state`, so a
subsequent `itable_ensure_block_loaded` on the same block will
re-read from disk (and that reread will see the write
`inode_table_write` just committed).

### What §Inode-table-write does NOT prove

- **Multi-row batching.** Each call is one 4-KiB read + one 4-KiB
  write. A caller that stamps N inodes in a burst pays N read-write
  round-trips, even when all N share a single 4-KiB block. The
  §Cache milestone (later) will fold identical writes.
- **Journal ordering.** `bdev_write_at` records nothing in the
  write-ahead log; a crash between the inode-row write and any
  companion bitmap / directory write leaves an inconsistency the
  WAL landing (#1786) will make atomic.
- **Extent widening.** The caller supplies the full 128-B row; this
  function does not compute or stamp `extent[i]` slots. Extent
  orchestration (multi-slot large-file writes) lands in
  `pdxfs_block_write`.
- **Row-format validation.** No `in_use` / `refcount` /
  `content_hash` sanity check on the caller-supplied row. The
  companion `inode_read` (R52.M4-002) does an `in_use` header check
  on readback; `inode_table_write` trusts the caller (a wider
  posture matching `inode_write`'s "splice-copy-then-write" shape).

## §WAL — retired (#1785, #2764)

The bdev-backed WAL (`wal_append_write` / `wal_fsync_bdev`) is gone. Its records named the payload by
physical address and nothing replayed them, so they gave no recovery, and its fixed LBA 0x40 wrote into
the journal ring. The JBNL journal is the write-ahead log (volume-fs-substrate.md §2.4, §4.1).

## §pdxfs_block_write — composed end-to-end write (#1786)

### Signature

```
pdxfs_block_write(vol_row: u64,
                  ino:     u64,
                  offset:  u64,
                  len:     u64,
                  in_pa:   u64) -> u64
```

- `vol_row` — volume row id (0..15), resolved to `bdev_cap` by
  `volume_row_device_slot`.
- `ino` — inode number. Bound-checked downstream by `inode_read`
  (via `_itable_state.itable_bcount`) and by `inode_table_write`
  (via `sb_itable_bcount(sb_ptr)`).
- `offset` — byte offset within the file where the write begins.
  M2-004 refuses any non-zero value with `PDXB_WRITE_BAD_ARG`; a
  widening at M2+ (or a distinct issue for random-write) lifts this.
- `len` — payload byte count, refused unless in the interval
  (0, 4096]. Single-page, single-LBA write per the M2-004 posture.
- `in_pa` — physical address of the source page holding `len` bytes.
  Must be 4-KiB aligned (NVMe PRP1 requirement); this function does
  not re-check --- the caller is responsible.

Returns 0 on success, else a sentinel. Two new codes are minted in
the pdxfs-block M2 band (0xFFFFED2*) for arg-gate refusals no
sub-primitive can produce:

- `PDXB_WRITE_BAD_ARG`  (0xFFFFED0A) — `offset != 0`, `len == 0`, or
  `len > 4096`.
- `PDXB_WRITE_BAD_VOL`  (0xFFFFED0B) — `volume_row_device_slot`
  returned `VOL_DECODE_BAD` (dead row).

Every sub-primitive's own sentinel is forwarded verbatim — sb_read's
`PDXB_SB_*` band, inode_read's `INODE_*` / reused `ALLOC_BITMAP_TORN`,
alloc_extent_run's `ALLOC_EXHAUSTED` / `ALLOC_BITMAP_TORN`,
bdev_write_at's forwarded status, inode_table_write's
`INODE_INVALID_INDEX` / reused `ALLOC_BITMAP_TORN`. No wrapper
transform: the caller sees the originating band and can decide how
to widen.

### Composed flow

The ticket names an 11-step flow; the actual body expands it to 13
numbered steps by breaking out (a) the two arg-gate refusals as
distinct steps 1 and 2, (b) the substrate short-circuit as a
distinct step 3, and (c) `sb_read` + `itable_init` as separate
sub-steps (needed to seed `_itable_state` before `inode_read` will
pass its own bound check). Step 10 in the ticket (`checkpoint
advance`) collapses to a no-op for M2-004 (documented below in
"What §pdxfs_block_write does NOT prove").

1. **Gate `offset == 0`.** Refuse with `PDXB_WRITE_BAD_ARG`
   otherwise. The M2-004 posture is single-LBA single-page write
   only.
2. **Gate `0 < len <= 4096`.** Same refusal code.
3. **Mark the superblock dirty** (`sb_mark_dirty`) before any data
   lands. (The substrate short-circuit this step replaced is gone;
   §Device addressing.)
4. **Resolve `vol_row` → `bdev_cap`** via `volume_row_device_slot`.
   `VOL_DECODE_BAD` (0xFFFFFFFFFFFFFFFF) → `PDXB_WRITE_BAD_VOL`.
5. **Read the superblock.** `sb_read(bdev_cap)` returns
   `&_sb_read_buf` on success or an error sentinel below
   `KERNEL_VMA_BASE` (0xFFFF800000000000). Sentinels are forwarded
   verbatim.
6. **Seed `_itable_state`.** `itable_init(sb_ptr)` stamps
   `itable_lba` / `itable_bcount` / `loaded_block_idx` /
   `init_mark`. Always returns 0. Required before `inode_read` will
   pass its own bound check (a fresh `_itable_state` has
   `itable_bcount == 0` and refuses every ino).
7. **Read the inode row.** `inode_read(bdev_cap, ino)` returns
   `&_itable_row_scratch` on success or an error sentinel below
   `KERNEL_VMA_BASE`. The pointer is kept in a callee-save register
   for the remainder of the flow.
8. **Allocate an extent if slot 0 is empty.** Check `inode_ptr[+48]`
   (packed extent[0]: `(granted_len << 48) | (start_lba & 0x…FFFF)`).
   If zero, call `alloc_extent_run(bdev_cap, want_len=1,
   out_start_lba_ptr=0, out_granted_len_ptr=0, inode_row_ptr)` —
   the allocator stamps extent[0] in place. Non-zero return →
   forward. Re-writes over an already-allocated extent skip this
   step and reuse the existing `start_lba`.
9. **Compute `data_lba`.** `inode_ptr[+48] & 0x0000_FFFF_FFFF_FFFF`
   extracts the low-48-bit start LBA. Since `offset == 0` is gated,
   the write hits `data_lba` directly with no in-block byte offset.
10. **`bdev_write_at(bdev_cap, data_lba, 1, in_pa)`.** Writes
    the caller's payload page before the inode names it. Non-zero → forward.
11. **Update inode `byte_len`.** `new_size = max(len, byte_len_old)`.
    Stamped at `inode_ptr[+16]` (the 128-B row's `byte_len` field).
12. **`inode_table_write(bdev_cap, sb_ptr, ino, inode_ptr)`.** RMW
    persists the mutated row (both the new `byte_len` and the
    stamped `extent[0]` from step 8) to disk. Emits
    `tag_pdxb_inode_write_ok` on success. Non-zero → forward.
13. **Emit `tag_pdxb_write_ok`.** `klog_s1_x3` with three hex KVs:
    `k_ino=ino`, `k_offset=0`, `k_len=len`. Exactly one emit per
    successful call.

### Fingerprint (wire — one line per successful composed op)

Emitted via `klog_s1_x3` inside `pdxfs_block_write` on the success
path, LEVEL_INFO / SUBSYS_FS__:

```
pdxb write ok [legacy: PDXB WRITE OK] ino=0x0000000000000002 offset=0x0000000000000000 len=0x000000000000000d
```

- Three hex k=v pairs: `ino` (caller arg), `offset` (always 0 per
  the M2-004 gate), `len` (caller arg).
- Two-in-one bracketed legacy suffix `[legacy: PDXB WRITE OK]`
  matches the R51 Phase C option-B shape `tag_pdxb_bdev_flush_ok` /
  `tag_pdxb_alloc_ok` / `tag_pdxb_inode_write_ok` already established in this file family.
- The tag contains a whole-word `OK` for
  `tools/gates/verify-fingerprint-coverage.py` (space before, `]` after).
- Byte counts: `tag_pdxb_write_ok` = 37 chars + NUL = 38 bytes;
  `k_offset` = 6 chars + NUL = 7 bytes. `k_ino` is reused from
  R55.M2-002; `k_len` is reused from the R7-era generic key block.
- Sub-primitive fingerprints (`tag_pdxb_alloc_ok`,
  `tag_pdxb_alloc_verify_ok`, `tag_pdxb_inode_write_ok`) ALSO fire
  on the LIVE path — those are the wire events R55.M2-001/002 own. The
  M2-004 golden matches only the composed `tag_pdxb_write_ok`
  line as a substring; the sub-primitive fingerprints are covered
  by their own R55.M2 goldens.

Golden fixture at `tests/r55/expected-r55-write-e2e.txt` names one
line as a prefix substring (the gate's `covers()` check accepts the
substring-either-way match `marker.startswith(a) or
a.startswith(marker)`).

Failure paths (bad arg, bad vol_row, sb_read err, inode_read err,
alloc err, bdev_write err, inode_table_write err) return the
appropriate sentinel WITHOUT emitting the fingerprint.

### Mount wire-up (DEFERRED to #1787)

`_pdxfs_block_write_stub` in `core/fs/pdxfs/vops_block.pdx` (R52.M5-005
/ #1707) currently returns `MOUNT_BACKEND_UNKNOWN` (0xFFFFED27). The
vop signature is `(vn, buf, len, off) -> u64`; the composed op's
signature is `(vol_row, ino, offset, len, in_pa) -> u64`. The
translator between them requires a vnode-to-`(vol_row, ino)` mapping
that has not landed yet (R52.M8 territory in the
`kind_pdxfs_txn.pdx` family).

M2-004 lands the primitive with a direct-call posture. The M2-005
smoke (#1787) exercises it directly (not via `sys_write`), and the
vop-adapter wiring lives in whichever issue lands the
vnode-to-row-id materialisation path. Documented here (rather than
adding a placeholder adapter that would corrupt callers on entry
before the mapping is available) per the ticket's "extra check"
guidance: "If the mount table's write vop is already a stub, replace
with pdxfs_block_write. If the mount table doesn't exist yet as a
vop dispatch surface, DEFER the mount wire-up to #1787 (which is the
smoke that will exercise it) and document; land the primitive with a
direct-call posture."

### Register discipline

- 6 callee-save pushes (`rbx=vol_row`, `rbp=ino`, `r12=len`,
  `r13=in_pa`, `r14=sb_ptr`, `r15=inode_ptr`) + `sub rsp, 8` land
  `rsp%16==0` for every nested call (entry `rsp%16==8` + 48 + 8 = 64,
  `%16==0`).
- Frame `[rsp+0]` = `bdev_cap` spill. No free 7th callee-save
  register — the 6 registers listed already carry the values that
  outlive `bdev_cap` (which is dead after step 8 / alloc).
- Cross-module symbol reference discipline: `_sb_read_buf` and
  `_itable_row_scratch` are confined via `ec_confine_one` to
  `superblock_read.o` and `inode_table.o` respectively (see
  `tools/build.sh`). Cross-module re-`lea` from `cow_write.o` would
  land as a build-time relocation refusal, so both pointers stay in
  callee-save registers after their producing calls return —
  `sb_read`'s return value in `r14`, `inode_read`'s in `r15` —
  rather than being re-computed by lea.
- `klog_s1_x3` push convention (per `wrappers.pdx` line 137-146):
  caller stack is `[rsp+8]=v2`, `[rsp+16]=k3`, `[rsp+24]=v3`
  (post-return-address push). Caller pushes in reverse (`v3`, `k3`,
  `v2`) after a leading `sub rsp, 8` alignment pad; the 3 pushes +
  pad = 32 B keep `rsp%16==0` pre-call. `add rsp, 32` undoes.

### What §pdxfs_block_write does NOT prove

- **Non-zero `offset`.** M2-004 rejects. Random-write is R55+ tail
  work: the extent-slot math (`data_lba + offset/4096`) is one line
  but the underlying RMW-into-mid-block path requires either a
  `bdev_read_at` sibling of `bdev_write_at` (partial-block updates
  need the whole 4-KiB block resident) or a data-region block cache
  the §Cache milestone will introduce.
- **`len > 4096` / multi-LBA writes.** M2-004 rejects. Multi-block
  writes need the multi-block `bdev_write_at`
  (`count > 1`) already supported by the primitive but not yet
  exercised by this composition.
- **Multi-extent files.** Only extent slot 0 is populated. A file
  exceeding 8 blocks (`ALLOC_EXTENT_RUN_MAX`) needs slot 1..7
  orchestration and per-slot append semantics; deferred to a
  distinct issue that lands multi-slot extent walkers.
- **Real `mtime` field.** M2-004 does not touch the 128-B row's
  `mtime_ns` field (`+32`). The R55 posture is single-namespace
  boot without a monotonic real-time source at this file's altitude;
  a widening that threads a clock source through the inode-write
  path stamps `mtime` alongside `byte_len`.
- **Mount-table vop wiring.** DEFERRED to #1787 per the section
  above.
- **`vnode`-based caller path.** Callers today must know the
  `(vol_row, ino)` pair up front. `sys_write` will need the vnode
  adapter deferred to #1787's own scope; this is not a soft-arch
  gap in the composed op itself but in the vfs-to-pdxfs bridge.
- **Idempotency across a crash.** The op writes no journal record. Data
  lands before the inode names it, so a crash leaves at worst an allocated,
  unnamed block (a leak `pdxfsck` finds), or a torn in-place overwrite.
