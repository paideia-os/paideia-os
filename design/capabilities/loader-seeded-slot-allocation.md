# Loader-seeded capability slot allocation

**Status.** Superseded by `design/capabilities/per-task-cspace.md` (step 6): a sidecar's slot is an index of the
image's own cspace, so §1–§4 (the global partition, `LOADER_SEED_SLOT_TAKEN`'s pre-pass, `SLOT-COLLISION`) are
gone. What is still true is the free-slot allocator and the accept set below.

---

## 3.3 Free-slot allocation (#2784)

A kernel allocator that wants "a free slot" claims it with
`cap_slot_claim` / `cap_slot_claim_in(lo, hi)` (`cap/slot_claim.pdx`): a
`lock cmpxchg` of the kind word from `KIND_NULL` to `CAP_KIND_CLAIMED`,
then `cap_mint_write`, or `cap_slot_release` on an exit that did not mint.
A CAS rather than a table lock, because some claimers hold
`pdxb_vfs_lock` and a lock would need an order against it. Slot 0 is
never claimed. A claimed slot is no capability: `cap_verify_read` refuses
it and `cap_revoke_slot_deferred` passes over it. A holder empties a slot
with `cap_slot_clear`, which holds the claim marker while the owner column
clears, so a claimer's stamp is never erased; `forbid.tsv [cap-slot-clear]`
bans the zero-kind `cap_mint_write` it replaces.

Whole-table claimers: `blkdev_cap_request`, `a11y_node_cap_mint`,
`pty_cap_mint`, `tcp_socket_new`, `tcp_socket_mint_child`,
`udp_socket_new`, the loader's sidecar seed, `root_volume_row`, and the
bodies of `sys_volume_mint`, `sys_vol_mint`, `sys_dek_seal`,
`sys_framebuffer_create` (each also claims its transient KIND_MEMORY
parent for the call), `sys_pdxfs_open`, `pdxfs_txn_open_publish`,
`sys_pipe_edge_mint` and `sys_svc_lookup`.

Bands, claimed with `cap_slot_claim_in` over the owner's constants:

| band | claimer |
|---|---|
| `POWER_SLOT_BASE`..`POWER_SLOT_LIMIT` | `power_claim_slot` (`core/power/power.pdx`) |
| `ES_SLOT_BASE`..`ES_SLOT_LIMIT` | `es_claim_cap_slot` (`core/svc/env_sharing.pdx`) |
| `KS_SLOT_BASE`..`KS_SLOT_LIMIT` | `ks_claim_cap_slot` (`core/cap/kind_shell_session.pdx`) |
| `CM_SLOT_BASE`..`CM_SLOT_LIMIT` | `cmnt_claim_cap_slot` (`core/svc/cap_minter.pdx`) |
| `SM_CAP_POOL_LO`..`SM_CAP_POOL_HI` | `sys_mount_body`, block arm |
| `SL_GRANT_SLOT_BASE`..`SL_GRANT_SLOT_LAST` | `scanout_grant` (`core/drivers/dpy/scanout.pdx`) |
| `SVM_CAP_POOL_LO`..`SVM_CAP_POOL_HI` | `sys_vol_mint_body` |

Bands overlap one another; claims keep two band claimers from sharing a
slot, nothing more.

Fixed slots are written by number, never claimed: only the boot
witnesses now (`forbid.tsv` [cap-row-literal] lists the files, and the
list only shrinks).
A `tests/kernel` fixture that a boot witness runs and that clears a
window by number borrows it: `fixture_rows_save` before its entry clear,
`fixture_rows_restore` after its exit clear, so the band claims the
window covers survive it. No driver cap has a fixed row any more.

**Kernel holds.** A row the kernel claims before the boot witnesses that
scrub rows, and keeps, is held as row and generation (`cap_hold_row`,
`cap_hold_set`, `cap_hold_clear`), as a `ksvc` entry is. Any other write
moves the generation and voids the hold. Whole-table claims pass over a
held row (`_cap_hold_map`), so a row a witness scrubs stays free for the
next `cap_hold_row`, which takes it back; a volume registry entry or mount
that recorded the number keeps reaching it. Only a row someone wrote by
number is given up for another. The NVMe controller and boot-disk rows,
the xHCI controller rows and the HID keyboard rows are held; their
brokers are claimed for one mint and cleared. Readers ask the driver
for the row (`xhci_attach_pub_row`), never name it.

**Reservation (#2790).** `cap_slot_reserved_until` holds one row per fixed
slot and per band, each named by the constant its owner declares: the
rows below `CAP_WITNESS_ROW_LIMIT`, which boot witnesses write by number,
and every band above. The whole-table
`cap_slot_claim` skips them all, so it never takes a slot that a fixed
writer or a band claimer is owed; `cap_slot_claim_in` ignores the rows,
because a band claimer owns its band. A new fixed writer or band adds its
row there. The power window is declared in the leaf
`core/power/power_slots.pdx`, so naming it does not link the boot image
into every object that claims.

Left unreserved:

- Boot witnesses that write a literal slot and scrub it before init
  spawns. They run in sequence on the BSP, so only a claim an earlier
  witness left live can meet one; the witness slots that stay live
  lie below `CAP_WITNESS_ROW_LIMIT` or in a band.
- A fixed slot inside a band, against that band's own claimer: the KS
  band is the NVMe controller slots, and the ES band holds the staging
  slots. Reserving them there would empty the KS band.

---

## 5. The accept set (#1597), and why it lives elsewhere

`init_caps_validate` used to accept `kind <= 15 || kind == 0x15 || kind ==
0x16`. `KIND_ACPI` (0x20) and `KIND_PCI_DEV` (0x30) were therefore
un-seedable, which is why `acpi_supervisor` and `pci_enumerator` could not
be loaded at all — the hard block under #1086.

The set now has exactly one definition, `KIND_SEEDABLE_TABLE` in
`cap/kind.pdx`, consulted through `kind_is_loader_seedable`. It lives with
the kinds because it is a statement *about* the kinds. The full argument —
including why `kind <= 15` was never a decision about authority, why the
change is a **narrowing** as well as a widening, and why the numbering
regions are accretion rather than taxonomy — is in the comment block above
that table.

The one-line summary: **seedable = {5, 0x15, 0x16, 0x20, 0x30, 0x197}**,
and the kernel-object base kinds are refused because their `target_ptr`
is an unvalidated kernel pointer supplied by untrusted image bytes.

### 5.1 Additions after R31.M2

| round     | issue    | added                | reason (one line)                                                                 |
|-----------|----------|----------------------|-----------------------------------------------------------------------------------|
| R106.SHELL | paideia-os#2425 | `KIND_TTY` (0x197) | Shell (and any tool with `KIND_TTY(write)` in its caps.decl) has no other path to acquire a stdin/stdout sink; the mint gate still refuses every ill-formed sidecar row. Persistent boot-time seed witnessed by `src/kernel/boot/witness/r106_shell_tty_seed.pdx` (fingerprint `boot kind_tty seed ok -- row=<idx> fd=0`). |

Every future addition must land here, one row per issue, with the
reason a boot image may be handed authority of that kind without asking
anyone.

Since `per-task-cspace.md` step 5 each kind also has a tier in `KIND_SEEDABLE_TIER`, the least trusted image that
may seed it directly; a kernel service is asked for by `KSVC_REF` instead (`design/loader/init-caps-sidecar.md`).

---

## 6. Guardrails, and the mutations that prove they bite

| guardrail | tag on failure | induced by |
|---|---|---|
| build-time kind accept set | `KIND-NOT-SEEDABLE` | name kind 3 in `acpi_supervisor`'s sidecar |
| build-time cspace byte | `SIDECAR-MODE` | a sidecar header byte +2 of 0 (CS_VIEW) |
| seedable table integrity | `TABLE-ENTRY-NOT-A-KIND` | put 0x31 in `KIND_SEEDABLE_TABLE` |
| predicate/table agreement | `SCAN-BOUND` | make the predicate scan 4 of 5 entries |
| sidecar within its image's tier | `SIDECAR-TIER` | name a raw endpoint id in a `/bin` image's sidecar |
| `KSVC_REF` names a service of its kind | `SVC-UNKNOWN` | point a `KSVC_REF` entry at an index `KSVC_POLICY` leaves 0 |
| validator narrowing | `R20b INIT CAPS FMT FAIL` (sub-test 5) | add kind 3 to `KIND_SEEDABLE_TABLE` |
