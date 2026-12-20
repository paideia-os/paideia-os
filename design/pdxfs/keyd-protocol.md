---
issue: 2579
subsystem: pdxfs
touching:
  - src/user/keyd.pdx, src/user/keyd.ld, tools/build/keyd_entropy.S   (the service)
  - src/kernel/core/ipc/keyd_endpoints.pdx                            (endpoints claimed at boot)
  - tools/user/libpdx-volume/src/keyd_wire.pdx                        (wire numbers, client call)
  - tools/user/mount.pdxfs/src/passphrase_wire.pdx                    (UNLOCK client)
  - src/kernel/core/syscall/handlers/sys_vol_header.pdx               (the key slot from the volume)
  - tools/user/mkfs.pdxfs/src/encrypt.pdx                             (WRAP client)
---

# keyd: the volume-key service protocol

Steps 3 and 4 of `kek-derivation-home.md`. keyd is the one process that runs Argon2id and sees a KEK,
a DEK or K_blk. Clients send a passphrase and public superblock fields, and get back a sealed
`KIND_DEK` row id or a wrapped DEK, never key bytes. The numbers (ops, field offsets, statuses) are
the `LPV_KEYD_*` constants in libpdx-volume `keyd_wire.pdx`. This note uses their names.

## Who may call

- The authority is the badge on a seeded send cap, not a pid (`userspace-server-substrate.md` §4.6). keyd is
  `CS_PRIVATE` and holds its endpoint (`KEYD_ENDPOINT_ID`, which `keyd_endpoints_bringup` claims at boot) at index
  0, from the singleton `KSVC_KEYD_RECV`. mount.pdxfs's send cap is `KSVC_KEYD_UNLOCK`, whose kernel row carries
  `KEYD_BADGE_UNLOCK`, and may only UNLOCK; mkfs.pdxfs's is `KSVC_KEYD_WRAP` (`KEYD_BADGE_WRAP`) and may only WRAP.
  Another op gets `DENIED`. Only a T1 image, a sealed `/bin` file, may ask for any of the three
  (`design/capabilities/per-task-cspace.md` §Authenticating sidecars).
- Each request carries a reply handle on the client's own fresh reply endpoint (`IPC_XFER_REPLY`); keyd answers
  on it, which spends it. A request without one gets no answer.
- UNLOCK carries the volume as a copied handle (`IPC_XFER_COPY`), and keyd binds the key slot to it: it reads the
  volume's head (`vol_header`); an encrypted v2 head's own key slot replaces the request's, and a plain head admits
  a detached key slot only for its own uuid. Otherwise UNLOCK answers `UNBOUND`, after the unwrap, so a wrong
  passphrase still reads as one. `sys_dek_seal` seals against that handle. Knowing the passphrase is proved by
  the AEAD open of the wrapped DEK.

## What is not enforced today

- **Leaked rows.** `KIND_DEK` rows are capped at 16. A mounted volume's rows go at its umount, and
  mount.pdxfs drops the rows of a mount that failed (`dek_scrub`, `sys-dek-seal-abi.md` §12). A client
  that unlocks and never mounts or scrubs still holds a row until reboot.
- **Handing keyd's row on.** keyd can move its receive row to another task by `cap_grant` MOVE; that task then
  receives in its place, with keyd's cooperation, and the endpoint's one-receiver claim refuses a concurrent second
  receiver. init's ring-3 rewrites of `/bin/ls`, `cat` and `ps` clear their seal, so those run at T2.

Fixed by `per-task-cspace.md` step 4: impersonation by reply id (keyd keys on the badge, and reply ids no longer
route to a fresh endpoint), receiving on keyd's or a client's endpoint (keyd's row is in its own cspace, each
reply endpoint is fresh and owned by its client, and no cspace names another task's), and the unbound UNLOCK
(above).
Fixed by step 5: forged sidecars. A sidecar names keyd's endpoint only through `KSVC_REF`, the badge comes from the
kernel's row, and an image that is not a sealed `/bin` file is refused (`-EPERM`), as is a second keyd (`-EBUSY`).
Fixed by step 6: clients naming the volume by a global row. mount.pdxfs and mkfs.pdxfs are `CS_PRIVATE`, and the
volume an UNLOCK attaches is the handle the shell passed (`sys-mount-abi.md` §2.6).

## Requests and replies

Both ops use one layout of `LPV_KEYD_REQ_BYTES`. The frame header is ver 2 (`LPV_KEYD_VERSION`, the 32-byte
header of `userspace-server-substrate.md` §4.6) and carries the op and the transfers. The reply's op has
`LPV_KEYD_OP_REPLY_BIT` set, and every reply is `LPV_KEYD_REPLY_BYTES`.

| Field | UNLOCK | WRAP |
|---|---|---|
| `REQ_ID` | client's TSC, echoed in `REP_ID` | same |
| `REQ_PASS_LEN`, `REQ_PASS` | 1 to `LPV_KEYD_PASS_MAX` bytes | same |
| `REQ_VOL_SLOT` | the client's slot for the volume, attached as xfer[1] | 0 |
| `REQ_UUID` | superblock [8, 24) | 0 |
| `REQ_KEYSLOT` | superblock [192, 276): wrapped DEK, kdf salt, wrap nonce, epoch | 0 |
| reply `REP_BODY` | the `KIND_DEK` row id | superblock [192, 268): wrapped DEK, salt, nonce |

- The passphrase is the client fd's first line without its newline, at most `LPV_KEYD_PASS_MAX`
  bytes (`lpv_keyd_read_passphrase`). A typed line, `cat file |` and a file with or without a final
  newline all give the same passphrase. The shell's pipes return 0 on an empty read instead of
  blocking, so the reader yields and retries (`LPV_KEYD_READ_YIELDS`) until the first bytes arrive.
- A client that fails prints the stage where it stopped (read, send, recv or status) and the raw
  value (`lpv_keyd_report`).
- **UNLOCK**: Argon2id(passphrase, salt) → KEK; open the wrapped DEK; K_blk = `pdxb_block_key_derive`
  (DEK, uuid, epoch); then `sys_dek_seal`(slot, K_blk page). The row holds K_blk, not the DEK
  (`block-crypto-contract.md` §2.3).
- **WRAP**: one hardware entropy draw yields the DEK, salt and nonce; then Argon2id(passphrase,
  salt) → KEK, and the DEK is wrapped. mkfs writes the record into a v2 superblock with
  `PDXB_FLAG_ENCRYPTED`. The DEK is wiped in keyd and is never seen outside it.
- `REQ_ID` lets a client skip a reply that a dead earlier client left on its reply endpoint.

## The key slot

mount.pdxfs fills `REQ_UUID` and `REQ_KEYSLOT` from the volume's superblock head, which `vol_header`
(sysno 151, `design/user/syscall-table.md`) copies out under `sys_mount`'s cap gate. `--key-header`
names a detached header file instead, the shape of `cryptsetup --header`. Both feed the same v2 check.

- The head is public. Its DEK is wrapped under an Argon2id KEK, so the head gives a cap holder what
  read access to the disk gives: material for an offline guess at the passphrase, bounded by the KDF
  cost, as with a LUKS header. No key byte crosses the call.
- The kernel reads the head from the device, not from the probe's verified copy, so a locked volume
  is served. keyd's AEAD open of the wrapped DEK is what authenticates the key slot.

## Statuses

`OK`, `MALFORMED` (length, version or passphrase length), `DENIED`, `NO_MEMORY` (grant refused),
`KDF`, `PASSPHRASE` (the wrapped DEK did not open), `AEAD`, `SEAL`, `NO_ENTROPY`, `UNBOUND` (the key slot is not
the attached volume's); and, on the
client side, `IPC` (not sent, or no matching reply). mount.pdxfs reports `PASSPHRASE` as
`WRONG_PASSPHRASE` and anything else as `KEYD_FAILED`. mkfs.pdxfs puts the status in its FAIL
record and exits `MKFS_EXIT_ENCRYPT_FAILED`.

## The arena and the wipes

- Each derivation takes a fresh `mem_grant` of `LPV_ARGON2_ARENA_BYTES` (demand-zero,
  `design/kernel/frame-alloc-demand-zero.md`). `pdxb_kek_derive` runs the paideia-as arena thunk,
  which zeroes the blocks it used before it returns, and then the grant is released. A derivation
  counts as successful only if the release reports every arena page touched. That is how keyd's
  `WRAP OK` and `UNLOCK OK` lines prove the arena was taken and given back. The arena is never part
  of the image, so the image stays inside `verify-user-images.py`'s eager page budget.
- The KEK is wiped right after the unwrap or wrap, the DEK right after K_blk exists, and K_blk
  right after the seal. The request, which holds the passphrase, is wiped before the reply goes out.
  The clients wipe their copy of the request (`lpv_keyd_call`) and their read buffers.
- The kernel's IPC copies (the bounce scratch and the endpoint's payload page) still hold the
  passphrase after the request is delivered. keyd then sends a zero `LPV_KEYD_OP_SCRUB` frame of the
  same length to itself through the same path, which overwrites them. If a client's request got
  there first, that request overwrote the copies instead.

## Entropy

There is no in-OS CSPRNG syscall, and paideia-as does not encode RDSEED or RDRAND (U1605). So
`tools/build/keyd_entropy.S` uses RDSEED, then RDRAND with the Intel DRNG guide's retry counts. With
neither, WRAP fails with `NO_ENTROPY` rather than wrap a guessable DEK.

## Where this stops today

- The smoke `keyd_enc_mount` runs the whole path on a host-formatted encrypted root. The boot logs
  `PDXB ROOT LOCKED`, falls back to a tmpfs `/` and keeps the volume's cap, kernel-held, as `KSVC_ROOT_VOLUME`.
  `mount.pdxfs --passphrase-fd` reads the key slot through `vol_header`, and keyd unlocks and seals
  K_blk. `sys_mount` then arms and mounts the volume, and a file written through the VFS bridge is
  sealed in the data region and opens on read.
- keyd starts after `mount_bootstrap`, so an encrypted root first mounts below the tmpfs `/`.
  `mount.pdxfs --pivot` then makes it `/` through `root_pivot` (`encrypted-root-designation.md`);
  keyd keeps running from the tmpfs. Only the root the boot chose can be pivoted to, and only by an image holding
  `KIND_ROOT_PIVOT`, which a T1 image gets through `KSVC_ROOT_PIVOT`.
- Still open: #2774. Under #2774 hot-plug volume caps are unowned, so `vol_header` and `sys_mount` refuse them
  from ring 3, and a file in a block mount holds a single block.
- keyd serves one request at a time. A busy keyd answers `EAGAIN`, and the client yields and
  retries.
- A reply endpoint that still holds an unread frame answers keyd's reply with `EAGAIN`. keyd yields
  and retries a bounded number of times (`KEYD_REPLY_TRIES`), then logs `KEYD REPLY DROPPED`.

## Limits

- `sys_ipc_recv` has no timeout, so a client whose reply is dropped, or whose keyd is gone, blocks
  in `lpv_keyd_call` until it is killed.
- Stack frames of the crypto thunks may hold key schedule residue until later calls overwrite them.
  The RustCrypto key types zeroize on drop. Plain stack temporaries are not covered.
- A failed release leaves the grant live, and the next request's grant then fails with `NO_MEMORY`.
  That fails closed.

## Precedent

OpenSSH privilege separation (Provos, Friedl, Honeyman, USENIX Security 2003) and Fuchsia's zxcrypt
key handling: the secret-holding code is a small separate process with a narrow request interface.
