# Where KEK derivation runs

Status: decided (paideia-os#2579, #2741). Implementation is partial; see "What remains".

## Problem

An encrypted PDXB volume wraps its DEK under a KEK derived from a passphrase with Argon2id
at `LPV_ARGON2_M_COST_KIB` (libpdx-volume `pdxb_crypto.pdx`). That memory cost cannot run where the
tools run today:

- A ring-3 tool image is limited to 64 mapped pages (`tools/gates/verify-user-images.py`).
  `elf_lite_load` maps every page of `p_memsz` eagerly.
- Every frame comes from the kernel's static `_phys_page_pool` (`src/kernel/core/mm/phys_pool.pdx`),
  which is smaller than one Argon2id arena.
- Lowering the cost in the OS would derive a KEK that is incompatible with the frozen parameters. It
  would also weaken every volume to whatever the smallest caller can afford.

## Options considered

| Home | Verdict |
|---|---|
| Kernel service (a `sys_kek_derive`) | Rejected. The kernel would run a 64 MiB, roughly one-second memory-hard loop in ring 0, and hold passphrases in ring 0. That works against a minimal TCB, and a microkernel exists to keep such policy out. |
| Reduced in-OS cost | Rejected. It forks the on-disk format: a volume made on a host would not open in the OS, and the reverse. |
| Inside each tool (mkfs, mount) | Rejected. Each image would need the arena, and every tool that reads a passphrase would hold a DEK. |
| **Dedicated volume-key service (`keyd`)** | **Chosen.** |

## Decision

A dedicated user-space process, `keyd`, owns three things: the passphrase-to-KEK derivation, DEK unwrap
and DEK wrap. It returns a sealed `KIND_DEK` row, never key bytes.

- mkfs.pdxfs and mount.pdxfs only read the passphrase from their fd, forward it over IPC, and wipe it.
  Neither image links a KDF (mount.pdxfs `passphrase_wire.pdx`; mkfs.pdxfs `encrypt.pdx`).
- `keyd` is the one process whose image is sized for the arena, and the only one that sees a KEK.
  It is the privilege-separation pattern of OpenSSH privsep (Provos, Friedl, Honeyman, USENIX Security 2003)
  and of Fuchsia's zxcrypt key handling. A later TPM- or hardware-backed KEK replaces one service, not every tool.
- The cost parameters stay at RFC 9106's second recommended option, the one the host formatter uses.

## Kernel side (landed)

- `umount_pdxfs_block` scrubs the volume's `KIND_DEK` row (`dek_lookup_body` / `dek_scrub_body`) after the
  CLEAN checkpoint, so a DEK never outlives its mount.
- `sys_dek_seal` (`sys-dek-seal-abi.md`) is the row's only source, and `keyd` is its caller.
- The probe accepts superblock version 2, and an encrypted volume mounts only while its `KIND_DEK` row is live
  (`block-crypto-contract.md` §6.1).

## What remains

1. Landed: a frame pool beyond `_phys_page_pool` and demand-zero memory grants (sysno 150), so an image
   can hold an arena that it does not map eagerly (`design/kernel/frame-alloc-demand-zero.md`).
2. paideia-as: an Argon2id thunk that writes into a caller-provided arena (`hash_password_into_with_memory`).
   The runtime's static bump pool cannot hold the arena. libpdx-volume's `pdxb_kek_derive` calls it
   through one shim until paideia-as lowers a trait method for it.
3. Landed: the `keyd` image, its seed caps and its IPC protocol (`keyd-protocol.md`).
4. Landed: mount.pdxfs unlocks through `keyd`, and mkfs.pdxfs wraps through it. mount.pdxfs reads the key slot from
   the volume (`vol_header`, sysno 151), or from a `--key-header` file.
5. Landed: the kernel encrypt/decrypt path for file data, with gen in the block pointer, and probe acceptance of
   version 2 (`block-crypto-contract.md` §6.1).

The smoke `keyd_enc_mount` covers 1 to 5 together. On a host-formatted encrypted root that the boot left locked, it
unlocks through keyd, mounts the volume, and writes and reads back a sealed file. Still open:

- keyd before `mount_bootstrap`, so that an encrypted root can be `/` rather than a mount below the tmpfs fallback.
- Per-task capability spaces, which make keyd's endpoints private and bind an UNLOCK to its volume
  (`keyd-protocol.md`, "What is not enforced today").
- A ring-3 scrub path for the `KIND_DEK` row that a failed mount leaves behind.
- #2774: hot-plug volume caps are minted unowned, so ring 3 cannot mount them, and block-mount files hold one block.

The passphrase read/wipe code and the KDF/unwrap code must live in separate modules, because
gc-sections drops whole modules only.
