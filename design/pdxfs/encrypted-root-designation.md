# Making an encrypted volume the designated root

Status: proposed (paideia-os#2579). Design only.

## Problem

An encrypted root boots locked: `mount_bootstrap` prints `PDXB ROOT LOCKED`, mounts tmpfs at `/`, and keeps the
volume's cap at `MBOT_ROOT_VOLUME_CAP_SLOT`. Once keyd unlocks it, `sys_mount` mounts it below `/` like any other
volume. `_pdxb_root_slot` stays `MOUNT_MAX`, so every path keyed on `pdxb_root_row` ignores it: `KIND_PDXFS_TXN`
commits, the shutdown flush, and `sys_umount`'s refusal to unmount the root.

## Options

| Option | Research basis | Verdict |
|---|---|---|
| (a) The kernel starts keyd before `mount_bootstrap`. The passphrase comes from the console, or from a sealed key. | Kernel-side unlock, as in Linux `dm-crypt` with keys in the kernel keyring. | Rejected. The prompt and a 64 MiB Argon2id arena would run before init, and the KDF would move back into the kernel (`kek-derivation-home.md` rejects that). There is no TPM to unseal a key from. |
| (b) Boot on tmpfs, let init start keyd and unlock, then a `switch_root`-shaped step designates the volume as `/`. | Linux initramfs: `systemd-cryptsetup` unlocks LUKS in ring 3, then `switch_root` changes the root and execs the real init. | **Recommended.** The locked fallback already is the initramfs. Key handling stays in keyd; the kernel gains one designation step. |
| (c) Keep the root plaintext and signed, and encrypt only data volumes. | Android FBE: the system image is verified, and userdata keys come from vold. Fuchsia: zxcrypt data volumes, unlocked by fshost from a separate key source. | Supported today. It is the right layout when the root holds no user data. It does not answer the request for an encrypted `/`. |

## Recommendation: (b)

The boot does not change up to `PDXB ROOT FALLBACK TMPFS`. init starts keyd from the seeded tmpfs `/bin`.
`mount.pdxfs --passphrase-fd` unlocks and mounts the locked root at a staging point. init then calls the
pivot, and re-execs `/bin/init`, as `switch_root` does. Only init and keyd exist at that moment. keyd is
restarted under the new root.

Kernel changes:

1. `pdxb_root_designate(mount_slot)` in `root_volume.pdx`, the only writer of `_pdxb_root_slot` besides
   `pdxb_root_mount`. It refuses when a root is designated already. It clears the locked-root record
   (`pdxb_root_locked_set(VOL_ROW_NONE)`), so `pdxb_boot_volume_row` follows the new root.
2. A syscall `root_pivot(vol_slot)` at the next free sysno. Its gate is `sys_mount`'s plus init's identity
   (pid 1, the elevate broker's INIT role). Slot secrecy is not a gate until per-task cspaces exist. It requires the volume
   to be mounted by `sys_mount` and crypt-armed (`pdxb_crypt_armed`). It designates the slot, rebinds `/` to the
   volume's root vnode (`mount_root_vnode`), and unbinds the staging point.
3. `/bin` after the pivot. Either the volume carries its own `/bin`, installed when it is formatted, or the tmpfs
   `/bin` is bound at the volume's `/bin`. The second needs a directory bind, which the VFS bridge lacks. The
   rest of the tmpfs is released.
4. `sys_umount` and `dek_scrub` need no change. Both already refuse the designated root, so its `KIND_DEK`
   row lives until reboot.
5. The pivot runs before the shell, so only init and keyd hold a cwd in the old tmpfs. init re-execs and keyd
   is restarted, and the tmpfs is released once those holds drop (`vnode_cwd_hold`).

## Honest limits

- No unattended boot. Without a TPM or another sealed key, every boot of an encrypted root needs a passphrase
  at the console. (a) has the same limit.
- The tmpfs that unlocks the root is the trust anchor. It is seeded from the kernel image, so its integrity is
  the kernel's integrity, as an initramfs is the bootloader's.
- Boot witnesses that write the root through `pdxb_root_row` run before the pivot. They see no root, so they
  stay plaintext-root tests.
- Anything written before the pivot, logs included, stays in tmpfs and is lost at reboot.
- Until per-task cspaces exist, any task can still ask keyd to seal against the root volume
  (`keyd-protocol.md`). The pivot's init gate limits who can designate the root. It does not limit who can
  unlock it.
