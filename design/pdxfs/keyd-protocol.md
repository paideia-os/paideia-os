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

- The intended authority is a seeded endpoint cap, not a pid. keyd's `_init_caps` holds its own
  endpoint (`KEYD_ENDPOINT_ID`). Each client image's `_init_caps` holds a send cap on that endpoint
  and its own reply endpoint. `keyd_endpoints_bringup` claims all three at boot. Slots are listed in
  `design/capabilities/loader-seeded-slot-allocation.md`.
- keyd grants each reply endpoint one op. mount.pdxfs's (`KEYD_MOUNT_REPLY_EP_ID`) may only
  UNLOCK, and mkfs.pdxfs's (`KEYD_MKFS_REPLY_EP_ID`) may only WRAP. Another op gets `DENIED`. A
  request naming any other reply endpoint gets no answer.
- UNLOCK needs a `KIND_VOLUME` slot with `R_VOL_READ`, which `sys_dek_seal` checks. Knowing the
  passphrase is proved by the AEAD open of the wrapped DEK.

## What is not enforced today

Endpoint caps live in the one global cap table, so none of the checks above stops a hostile ring-3 task:

- **Sending.** Any task can send on slot 17 with a header that names reply endpoint 26 or 27, so
  it is treated as mount.pdxfs or mkfs.pdxfs.
- **Receiving.** Any task can receive on slot 17, 19 or 21. On 17 it reads requests, and with them
  cleartext passphrases. On 19 or 21 it takes replies meant for a client.
- **Unbound UNLOCK.** An UNLOCK is not bound to the volume it names. A task can wrap a key slot
  under a passphrase of its own, then have keyd seal the resulting attacker-chosen K_blk against
  any `KIND_VOLUME` slot, the root volume's included.
- **Leaked rows.** `KIND_DEK` rows are capped at 16. A mounted volume's rows go at its umount, and
  mount.pdxfs drops the rows of a mount that failed (`dek_scrub`, `sys-dek-seal-abi.md` §12). A client
  that unlocks and never mounts or scrubs still holds a row until reboot.

The fixes that remain:

- **Per-task capability spaces** (`design/capabilities/per-task-cspace.md`). Slot numbers become
  private, so only the seeded images hold the send and reply caps.
- **Binding the request to the volume.** keyd checks the key slot against the superblock that the
  named volume cap refers to, and the volume cap travels with the request instead of being named
  by number.

## Requests and replies

Both ops use one layout of `LPV_KEYD_REQ_BYTES`. The frame header carries the op,
`LPV_KEYD_VERSION` and the reply endpoint. The reply's op has `LPV_KEYD_OP_REPLY_BIT` set, and every
reply is `LPV_KEYD_REPLY_BYTES`.

| Field | UNLOCK | WRAP |
|---|---|---|
| `REQ_ID` | client's TSC, echoed in `REP_ID` | same |
| `REQ_PASS_LEN`, `REQ_PASS` | 1 to `LPV_KEYD_PASS_MAX` bytes | same |
| `REQ_VOL_SLOT` | `KIND_VOLUME` slot to seal against | 0 |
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
`KDF`, `PASSPHRASE` (the wrapped DEK did not open), `AEAD`, `SEAL`, `NO_ENTROPY`; and, on the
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
  `PDXB ROOT LOCKED`, falls back to a tmpfs `/` and keeps the volume's cap at slot 176.
  `mount.pdxfs --passphrase-fd` reads the key slot through `vol_header`, and keyd unlocks and seals
  K_blk. `sys_mount` then arms and mounts the volume, and a file written through the VFS bridge is
  sealed in the data region and opens on read.
- keyd starts after `mount_bootstrap`, so an encrypted root first mounts below the tmpfs `/`.
  `mount.pdxfs --pivot` then makes it `/` through `root_pivot` (`encrypted-root-designation.md`);
  keyd keeps running from the tmpfs. Only the root the boot chose can be pivoted to; the seeded
  `KIND_ROOT_PIVOT` is no authority until sidecars are authenticated.
- Still open: per-task cspaces and binding UNLOCK to its volume (above), and
  #2774. Under #2774 hot-plug volume caps are unowned, so `vol_header` and `sys_mount` refuse them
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
