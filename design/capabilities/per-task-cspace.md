# Per-task capability spaces

Status: landed (steps 0–6, §Migration). Residual of paideia-os#2579. Supersedes `loader-seeded-slot-allocation.md`.

## Problem

There is one `cap_table` of `CAP_SLOT_MAX` rows for every task, and a syscall's slot argument is a row number. As a result:

- Any task can name any row. That includes keyd's endpoints (ids 25–27 on rows 17–21), mv's reply endpoint (id 28, row 23),
  the root volume (`MBOT_ROOT_VOLUME_CAP_SLOT`) and mount's pool (`SM_CAP_POOL_LO`..`SM_CAP_POOL_HI`).
  `keyd-protocol.md` "What is not enforced today" lists what this gives an attacker.
- The `cap_owner` column records who holds a row, but only the gates that read it enforce that:
  `pdxb_mount_cap_row`, `pdxfs_txn_held_row` and `pipe_edge_row_with_right`. IPC (`ipc_slot_to_endpoint`) checks only
  kind and rights.
- IPC headers name reply endpoints by global endpoint id (`ENDPOINT_ID_MAX`), which is a second global namespace.
- `loader_seed_caps` mints whatever `_init_caps` an image declares, and `execve` reads images from any path. A sidecar
  can name any endpoint id, so a per-task table alone does not close the hole. Seeding must be authenticated as well.
- Images collide on row numbers, so `loader-seeded-slot-allocation.md` §3 partitions the rows by hand.

## Options

| Option | Basis | Verdict |
|---|---|---|
| (a) Per-task descriptor arrays: each task owns its own 24-byte rows. | seL4 CNodes: a copy is a second descriptor, and revoke walks the derivation tree. | Rejected. It changes the meaning of every `cap_table` access (399 address sites; 245 files name the table), and revoke would need a cross-task derivation tree that this tree does not have. |
| (b) A per-task handle table over the global rows. An index resolves to (row, generation) at the syscall boundary. | Fuchsia per-process handle tables; EROS allocation counts. | **Chosen.** Only the boundary changes. Rows, kind gates, the owner sweep and the lineage cascade stay as they are. |
| (c) An owner filter over the global numbering, kept permanently. | `cap_owner` as it was. | Transitional only (`CS_VIEW`, steps 2–5; deleted at step 6). It has no transfer semantics, and the numbering still collides. |

Precedents:
- seL4: each thread has a CSpace of CNodes addressed by CPtr, with badged endpoint caps and reply caps (seL4 Reference Manual; Klein et al., SOSP 2009). Adopted: badges and reply-by-cap.
- Fuchsia/Zircon: a handle table per process; handles move by channel write, rights shrink on duplicate, and a new process inherits nothing implicitly (fuchsia.dev, "Handles"). Adopted: the shape.
- Capsicum (Watson et al., USENIX Security 2010): capability mode removes global names, and descriptor rights narrow. Adopted: NARROW, and no global names once a task opts in.
- KeyKOS/EROS (Hardy, OSR 1985; Shapiro et al., SOSP 1999): rescinding an object bumps its allocation count, which voids its keys without visiting them. Adopted: row generations.

## Data structures

| Structure | Where | Size |
|---|---|---|
| handle | cspace entry | 8 B: row [15:0], row generation [47:16], flags [55:48] (`H_INHERIT`, `H_EXEC_KEEP`). 0 means empty, because a live row's generation is never 0. |
| cspace | last KiB of each `TASK_SLOT_BYTES` slot; the live footprint ends at 2224 B | `CSPACE_SLOTS` = 128 handles = 1 KiB; 64 KiB for all of `MAX_PIDS`, inside `_task_pool` |
| `cap_row_gen` | column beside `cap_owner`, split from the row for the same reason (`cap/table.pdx`) | [u64; 256] = 2 KiB. Every write that ends or replaces a row bumps it; handles compare the low 32 bits. |
| `cap_offer_to` | column | [u64; 256] = 2 KiB: the addressee owner key of a pending grant, spent by one CAS |
| `ksvc` service table | kernel | 16 entries × 16 B: row and generation, holder key of a singleton; kind, minimum tier and singleton are the rodata `KSVC_POLICY` |
| exec shadow cspace | kernel .bss | 1 KiB; `_execve_lock` (`sys_execve_shim`) serialises it with `_execve_image_scratch` |
| sealed bit | tmpfs inode | `TMPFS_INODE_FLAG_SEALED` in the flags byte: set by `tmpfs_bin_seal` after the last seeding witness, cleared by `tmpfs_write` before it writes |
| IPC transfer | each queued message | 2 × 8 B: (row, generation, copy or move) |

In the kernel, "row" means a `cap_table` index and "index" means a cspace position. Kernel code keeps passing rows; only
the syscall boundary translates.

## What a slot number means

- The number is an index into the caller's cspace, `0..CSPACE_SLOTS-1`. `cspace_resolve` returns the row when the
  handle's generation equals `cap_row_gen[row]`, and `-EBADF` otherwise. The index names nothing in any other task.
  Images keep their literals (`mov rdi, 8`), because the sidecar's `slot` field is the index it seeds. Every task in
  `_task_pool` has a cspace; kernel context (no task, or a witness TCB outside the pool) has none and names nothing
  at the seam, so kernel code passes rows to the bodies.
- **Syscalls that return a slot** claim a row (`cap_slot_claim`), mint it, install a handle at the lowest free index
  and return that index, or `-ENOSPC` when the cspace is full.
- **Ownership is accountability; the cspace is naming.** A task's death still sweeps the rows it owns
  (`cap_owner_sweep_revoke`), and CLOSE on a handle to a row the caller owns revokes that row. A handle to a row someone
  else owns is a co-hold, valid until that owner revokes.

## How caps move

- **fork.** The child gets co-hold copies of the parent's `H_INHERIT` handles and nothing else. Linear kinds
  (pipe-edge ends, `KIND_PDXFS_TXN`; `linearity-and-tags.md`) refuse `H_INHERIT` and can only move.
- **exec.** The new cspace is built in the shadow and committed with the address space (`sys_execve_body`'s
  fresh-then-swap). Handles without `H_EXEC_KEEP` close first, as `fd_cloexec_walker` closes fds. Then the sidecar
  entries the image's tier allows are installed at their indices; one that clashes with a kept handle fails the exec
  before commit. `.caps.decl` requests narrow the kept handles. `cspace_op` KEEP sets `H_EXEC_KEEP` on exactly a
  listed set of indices, which is how a shell passes handles (`sys-mount-abi.md` §2.6).
- **grant.** Syscall 149's offer/address/take, generalised to every kind (`cap_grant`, 155). The owner offers a row,
  narrowed in place to a subset of its rights, and addresses it to a (pid, generation); the addressee takes it into
  its own cspace. A take re-stamps the owner and moves the row's generation, so the offerer's handles stop resolving
  (a move); to keep a copy the owner NARROWs first and offers the derived row. DUP gives a co-hold (a copy), and
  linear kinds refuse it.
- **IPC.** A send or reply may carry two handles. The kernel checks them in the sender's cspace at send, carries them
  as (row, generation), installs them in the receiver's cspace at recv and writes the receiver's indices into the
  header. A moved handle is owned by `CAP_OWNER_KERNEL` in transit; at recv the row's generation moves, as a grant's
  take does, so a DUP the sender kept stops resolving. The first handle replaces the header's reply-endpoint
  id. An endpoint row carries a badge in `target_ptr` above the bits `endpoint_tail_encode` uses ([17:0]), delivered at recv.
- **keyd v2 (step 4).** mount.pdxfs sends UNLOCK on a send handle badged UNLOCK and attaches its reply handle and the
  volume handle. keyd binds the key slot to that volume and keys its per-op rule on the badge, not on reply ids 26
  and 27. Together these are the two remaining fixes in `keyd-protocol.md`.

## Kernel-held caps

No cspace contains a kernel row (`CAP_OWNER_KERNEL`) directly. The kernel rows a service needs are `ksvc` entries: the
root volume, keyd's receive endpoint, keyd's UNLOCK and WRAP send endpoints, the elevate broker's receive and send
endpoints, and root pivot. A sidecar entry names one by index (a `KSVC_REF` tag in `target_ptr`) or asks for a fresh
endpoint of its own (`EP_FRESH`); it never names a raw endpoint id. The loader grants a handle only when the image's
tier is at least the entry's minimum, and grants a singleton (the receive sides) only while no live task holds it.
No `ksvc` row is ever registered with the service broker (`svc_lookup`).

A tool that takes a capability on its command line (`cap:volume:N`, `cap:blkdev:N`) gets it from the shell at
exec, by index: in the forked child the shell keeps exactly the named handles (`cspace_op` KEEP), and the exec keeps
each at index `N`, where the tool's argv still names it. This is fd inheritance across exec, so it needs no grant
round trip. The shell seeds the root volume at index 64; tools seed below it, and a clash fails the exec before
commit (`sys-mount-abi.md` §2.6).

## Authenticating sidecars

The loader assigns a tier from where the image bytes came from:
- **T0:** `boot_spawn` of an ELF embedded in the kernel image, which carries the kernel image's provenance (`design/security/secure-boot.md`).
- **T1:** `execve` of a sealed tmpfs `/bin` inode.
- **T2:** anything else. It may seed `EP_FRESH` only; any other authority comes from a grant or an `H_EXEC_KEEP` handle.

`KIND_SEEDABLE_TABLE` gains a minimum tier for each kind; hardware kinds are T0. A sidecar that asks for more than its
tier allows fails the exec with `-EPERM` and a klog line; it is never trimmed silently. Stronger T1 sources need
primitives the kernel lacks: a digest manifest of shipped images needs a real SHA-256 (`fw_manifest_sha256_verify` is
a dev bypass today), and signed out-of-tree sidecars need ML-DSA verification (`design/security/pq-trust-root.md`).
Either plugs in as a T1 source without changing the rest of the design.

## Fate of today's gates

| Gate | After |
|---|---|
| The `LOADER_SEED_SLOT_TAKEN` pre-pass, `SLOT-COLLISION` (`verify-user-images.py`) and the §3 table | Done: deleted at step 6. `LOADER_SEED_SLOT_TAKEN` now means a sidecar index a kept handle holds. |
| The owner checks in `pdxb_mount_cap_row`, `pdxfs_txn_held_row` and `pipe_edge_row_with_right` | Done: removed at step 6. Their rights and row checks stay. |
| `pdxb_mount_cap_row`'s admission of row 176 | Done: replaced by the `ksvc` root-volume handle (step 5). |
| The seeded `KIND_ROOT_PIVOT` right, a hint today | Becomes the real gate at step 5. `pdxb_boot_volume_row` stays, because it decides which volume, not who. |
| Kind and rights checks (`cap_verify_read`, `ipc_slot_to_endpoint`) | Unchanged. They run on the resolved row. |
| `KIND_SEEDABLE_TABLE` | Stays, with the new tier column. |
| `_syscall_cap_check` | Unchanged. Cap-env rows hold rights masks, not slots. |
| `cap_owner_sweep_revoke` and `cap_owner_claim*` | Unchanged. |

## Syscall-visible changes

- Slot arguments and results are cspace indices.
- New `cspace_op(op, a, b)` with CLOSE, DUP, NARROW (a new index on a derived row; `_cap_minter_derive` for the caller's
  own handles), FLAGS, INFO (kind and rights) and KEEP (`H_EXEC_KEEP` on exactly two masks' indices).
- New `cap_grant(op, a, b)`. `pipe_edge_handoff` (149) becomes its pipe-edge case and stays as an alias until its callers move.
- `ipc_send`, `ipc_reply` and `ipc_recv` carry two transfer handles and a badge. The header layout goes into
  `userspace-server-substrate.md` when it lands.
- New errors: `-ENOSPC` (the cspace is full), `-EBUSY` (a singleton service is already held), `-EPERM` (a sidecar asks
  for more than its tier allows).
- Sysnos are assigned in `design/user/syscall-table.md` at implementation time.

## Migration, with no flag day

Each step passes `bash .githooks/pre-push` and leaves every image working.

0. **Inventory and one seam.** Add `tools/gates/rules/cspace-syscalls.tsv`: every sysno, which of its arguments are
   slots, whether it returns one, and the slots that sit in user memory (the IPC header, `openpty`'s packed return,
   `pipe_edge_recv`'s `mem_cap`). A `require.tsv` row makes each listed arm call `cspace_resolve` or `cspace_install`,
   both identity at this step. The briefing counts about 60 slot-taking syscalls and `syscall-table.md` documents about
   30; this inventory fixes the real number. Proof: no golden changes, and an L1 test of the seam.
   *Status:* landed: 52 of 103 dispatched sysnos carry a slot (`tools/gates/rules/cspace-syscalls.tsv`),
   `require.tsv` [cspace-seam] ties each arm to its row and checks its args and ret columns against the arm,
   and slots read from user memory resolve where they are read. `cap_invoke`'s per-kind results leave through
   one install, taken only for the (kind, op) pairs `cspace_invoke_slot_op` lists. Open: slots inside
   `cap_invoke`'s `op_arg`, and rows queued raw by 131 and 143 (step 4).
1. **Row generations.** Add `cap_row_gen`, bumped in `cap_mint_write` and in every clear. `confine.tsv` limits it to
   `cap/`, and a `forbid.tsv` row bans kind-word stores to `cap_table` outside `cap/`. Proof: an L1 witness of mint,
   revoke and remint; an L2 proptest against a Rust model; a mutation that drops one bump must trip the rule.
   *Status:* landed. `cap_mint_write` and `cap_revoke_slot_deferred` bump before they write (`require.tsv`
   [cap-row-gen]); a per-kind revoke reached without `cap_revoke_slot` clears without a bump, which is safe
   because the next mint bumps and resolve will refuse a `KIND_NULL` row. `forbid.tsv` [cap-kind-confine]
   matches straight-line stores only and excludes the files that predate it.
2. **`CS_VIEW`: audit, then enforce.** Resolve first logs `CSPACE VIEW DENY` (sysno, row, owner) without refusing. Run
   every `tools/smoke/modes.tsv` mode, fix each hit or admit it in its inventory row, then refuse with `-EBADF`. Proof:
   a new smoke `cspace_probe`, in which an image without a sidecar tries rows 17, 19, 21, 23 and 224 and gets `-EBADF`
   for each; `keyd_enc_mount`, `keyd_enc_root_pivot` and `boot_r31_spawn_pair` stay green.
   *Status:* landed. The audit found no hit in 22 smoke modes, and `cspace_resolve` now answers `-EBADF`
   for a hidden row, logging `CSPACE VIEW DENY` once per (sysno, row). A row is shown when unowned or
   dead-owned, owned by the caller or an ancestor, or kernel-held under `cspace_resolve_kernel`; row 176 is
   still unowned, so every sysno reaches it until step 5. `cspace_probe` sends on rows 17, 19, 21, 23 and
   224 with kernel-half buffers: a live row the refusal missed would answer `-EFAULT` or `-EACCES`, and
   its golden asserts the deny line for keyd's row 17. In the `shell` profile the other four rows are empty.
   Next: step 3 with the echo pair. About 30 `cap_invoke` QUERY ops answer a parent's or sibling's row as a
   value; under `CS_PRIVATE` they must map it to the caller's index or refuse. T2's unsealed-inode rule
   (§What to do first) is still open.
3. **`CS_PRIVATE`.** Put the cspace in the task slot (widening `task_free`'s zeroing to cover it), and add resolve,
   install, `cspace_op`, the fork copy and the exec shadow. Images opt in with one of the sidecar header's 14 reserved
   bytes. echo_client and echo_server move first, both seeding index 0. Proof: an L1 test per op, an L2 differential
   test against a Rust cspace model, and `boot_r31_spawn_pair`'s golden unchanged.
   *Status:* landed. The cspace is `cap/cspace_handles.pdx` over a base pointer (the task slot's last KiB,
   the exec shadow, the L2 model); the mode byte is sidecar header +2 (`CS_PRIVATE` = 1). `cspace_op` is
   sysno 154 (`syscall-table.md`). NARROW mints a derived row itself rather than through `_cap_minter_derive`,
   whose parent is a cap-env slot; it requires the caller to own the row and refuses each kind
   `cap_revoke_slot_deferred` revokes per kind (`require.tsv` [cspace-derivable]), so a derived row never
   outlives or ends its parent's object. A `CS_PRIVATE` install makes an ownerless row the caller's (sysnos
   43, 71, 74, 87, 90, 109 and 122 mint without an owner), so CLOSE, a full install and death all revoke
   what the caller owns once no other index names it. `cspace-row-values.tsv` gives every `cap_invoke` op
   that could answer a row a verdict; the 87 `row` ops map to the caller's index or `-EBADF`. `openpty`
   refuses `-ENOSPC` before it makes anything. An exec into a `CS_VIEW` image drops every handle: rows the
   task owns stay its own, named by row under the view, and its death sweeps them.
   Open: T2's sealed-inode audit; slots inside `cap_invoke`'s `op_arg` and rows queued raw by 131 and 143
   (step 4, which closed the latter).
4. **Transfer.** Add `cap_grant`, IPC attachment and badges. Move keyd and its clients to v2, then mv and the elevate
   broker. Proof: the keyd smokes pass on v2; `cspace_probe` replays a reply index and forges a badge, and both are
   refused; L1 tests check that a move empties the sender and that DUP of a linear kind is refused.
   *Status:* landed. `cap_grant` is sysno 155 (`cap/cap_grant.pdx`); 149 stays as its pipe-edge case, and a 155 take
   of a pipe edge pays as 149's does. IPC transfers and badges are `ipc/ipc_xfer.pdx`, with the header in
   `userspace-server-substrate.md` §4.6; they serve `CS_VIEW` and `CS_PRIVATE` tasks alike, through the same resolve
   and install. Receiving a move or a reply handle moves the row's generation, as a 155 take does, and a ver 2 reply
   spends its handle on every outcome but busy (1). A sender claims the endpoint's slot by CAS, so two senders no
   longer race on one payload page.
   `EP_FRESH` landed here: each client's reply endpoint is its own, so the boot-claimed reply ids 26–32 are gone and
   #2791 is closed. Rows queued by 131 and 143 carry their generation, and 132 refuses a stale one.
   keyd, the elevate broker daemon and umount.pdxfs are `CS_PRIVATE`; keyd and the broker authorise by badge and
   answer on the request's reply handle. mount.pdxfs, mkfs.pdxfs, mv and rm talk the same protocol from `CS_VIEW`,
   because they name rows no cspace can hold yet: the command line's `cap:volume:N` and `cap:blkdev:N`, and the
   root volume (row 176). They move with step 5's `ksvc` root-volume handle and a shell that passes handles at exec.
   `cspace_probe` gained rows 30 and 31; its deny line is now acpi_supervisor's row 8, since keyd's endpoint row is
   claimed, not 17. A root revoke wakes the endpoint's receiver with `-ECONNRESET`, and a second concurrent
   receiver gets `-EBUSY` (userspace-server-substrate.md §4.6). Open: T2's sealed-inode audit; slots inside
   `cap_invoke`'s `op_arg`.
5. **`ksvc` and tiers.** Sidecars use `KSVC_REF` and `EP_FRESH`; add the sealed `/bin` bit and the tier column. Proof:
   `verify-user-images.py` checks each shipped sidecar against its tier (`SIDECAR-TIER`, `SVC-UNKNOWN`). Smokes show
   that a copy of `/bin/keyd` in `/tmp` fails exec with `-EPERM`, a second `/bin/keyd` fails with `-EBUSY`, and
   `root_pivot` without `KIND_ROOT_PIVOT` is refused.
   *Status:* landed. `ksvc` is `cap/ksvc.pdx`; `KSVC_REF` is `target_ptr` bit 63 with the index in [15:0], and an
   endpoint entry keeps a badge in [62:32], which a badged kernel row overrides. The loader mints the image a row of
   its own from the kernel row, rights narrowed; a service that is down (no root volume) seeds nothing. Keyd's and
   the broker's endpoints and root pivot register in `ksvc_bringup` after the last boot witness; the root volume
   registers where row 176 is stamped, which makes the row `CAP_OWNER_KERNEL`. A singleton is busy while the task
   whose owner key holds it lives. `cspace_seed_tier` gives every load T0 but execve's, whose tier the shim sets from
   the inode it read; `tmpfs_bin_seal` seals `/bin` once, before init runs. `KIND_SEEDABLE_TIER` is the tier column:
   a raw endpoint id is T0's. A refusal fails the whole seed: `-EPERM` logging `SIDECAR TIER DENY`, `-EBUSY` logging
   `KSVC BUSY`. `pdxb_mount_cap_row` admits a `CS_PRIVATE` handle, a `CS_VIEW` caller's own row, or kernel context,
   and no sysno admits a kernel-held row any more. keyd, the broker daemon, umount.pdxfs, mv, rm and cp are
   `CS_PRIVATE`; mount.pdxfs and mkfs.pdxfs use `KSVC_REF` from `CS_VIEW` rows (§Kernel-held caps says why), and
   mount.pdxfs reads `cap:volume:0x00B0` as its own root-volume copy until step 6 retires that literal. Proof: smoke
   `ksvc_tiers`, `cspace_probe`'s `pivot` line, and L1 `ksvc_l1`, `loader_tier_l1`, `tmpfs_seal_l1`. Open: slots
   inside `cap_invoke`'s `op_arg`; init rewrites `/bin/ls`, `cat` and `ps` from ring 3, so they run as T2.
6. **Flip, then delete.** `verify-user-images.py` refuses `CS_VIEW` images, and `CS_VIEW` is removed together with
   everything the gate table marks as deleted and the §3 table. Fixed row literals (`MBOT_ROOT_VOLUME_CAP_SLOT`, the
   staging slots) become claimed rows held in variables. Proof: a `forbid.tsv` row bans the literals, the full smoke
   suite passes, and `loader-seeded-slot-allocation.md` is marked superseded.
   *Status:* landed. Every pool task has a cspace and no mode: a sidecar's byte +2 is `CS_PRIVATE`, 0 reads the
   same, and an image without one starts empty; `verify-user-images.py` refuses a 0 (`SIDECAR-MODE`). Kernel context
   resolves nothing; witnesses that drove arms by row now install handles or call bodies. A ver 1 reply id is
   refused for every task in `ipc_reply_x`. A 149 take moves the row's generation, as a 155 take does: the removed
   pipe-edge owner check had stood in for that. A load for no task (a boot witness's check) validates and admits a
   sidecar and mints nothing. The shell passes `cap:volume:N` handles by `cspace_op` KEEP (6), so
   mount.pdxfs and mkfs.pdxfs 2.0.0 are `CS_PRIVATE`; the root volume is the shell's index 64. The staging rows are
   claimed per call, the root volume's row once at boot (`root_volume_row`); `CAP_WITNESS_ROW_LIMIT` keeps claims off
   the rows boot witnesses write by number, and `forbid.tsv` [cap-row-literal] lists those files (shrink-only, `s`).
   The NVMe, e1000e and chaos rows are claimed; NVMe's, claimed before the witnesses that scrub rows, are kernel
   holds (`loader-seeded-slot-allocation.md` §3.3). acpi_supervisor, audio_supervisor and pci_enumerator answer
   v2 (`src/user/rpc_v2`). Open: the xHCI and HID attach rows are still fixed and on that list.

## Hazards

- **pid reuse.** Grants address a (pid, generation) through `cap_owner_key_of_pid`, so a take by a reused pid fails.
  The cspace lives in the slab that `task_free` zeroes.
- **Generation.** A handle keeps 32 bits of generation, so a stale handle only becomes valid again after 2^32 re-mints
  of its row. Every row write must bump the generation; the three-store clears `cap/mint.pdx` mentions are the risk,
  and step 1's rule closes it.
- **Revoke across cspaces.** One bump voids every handle at once, without walking any cspace (as in EROS). The lineage
  cascade under the owner sweep is unchanged. A co-holder loses access when the owner dies; a holder that must outlive
  the owner has to take by move.
- **SMP.** A cspace is written only by its own task (CLOSE, DUP, take, recv) or before that task first runs (fork,
  seeding), and each write is one 8-byte CAS. Resolve reads the handle, then the row and its generation, then re-reads
  the generation, because a row write is three stores. It does not keep the target object alive; that remains each
  kind's job (vnode holds, refcounts).
- **Transit.** Handles moved into queued messages hold rows. Endpoint teardown must revoke them, or they leak until
  reboot; `endpoint_cap_revoke_slot` does, for a fresh endpoint's root. A boot-claimed endpoint is never torn down, so
  a move queued on one waits for its receiver.
- **Exhaustion.** All tasks still share `CAP_SLOT_MAX` rows, and derived rows (NARROW, badges, fresh endpoints) use
  them up. After step 6 come a per-account row quota (as `pe_account_fork` does for pipe-edge rows) and a larger
  `CAP_SLOT_MAX`, which is one constant under the cap-stride rows.

## What to do first

Steps 0–2 as one round. They need no image changes, and `CS_VIEW` alone closes keyd's endpoints, mv's reply endpoint
and mount's pool; row 176 stays reachable through the sysnos that admit it by design until step 5. Pull T2's rule into
the same round in a stricter form, so that an image from an unsealed inode seeds nothing, audited first as in step 2.
It needs only the sealed bit, and it closes forged sidecars, the half of the hole that `CS_VIEW` leaves open. Then do
step 3 with the echo pair.
