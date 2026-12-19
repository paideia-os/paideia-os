# Making an encrypted volume the designated root

Status: landed (paideia-os#2579). Option (b): an initramfs-style pivot.

## Problem

An encrypted root boots locked: `mount_bootstrap` prints `PDXB ROOT LOCKED`, mounts tmpfs at `/`, and keeps the
volume's cap at `MBOT_ROOT_VOLUME_CAP_SLOT`. Once keyd unlocks it, `sys_mount` mounts it below `/` like any other
volume. Without a designation, `_pdxb_root_slot` stays `MOUNT_MAX`, so every path keyed on `pdxb_root_row` ignores
it: `KIND_PDXFS_TXN` commits, the shutdown flush, and `sys_umount`'s refusal to unmount the root.

## Options

| Option | Research basis | Verdict |
|---|---|---|
| (a) The kernel starts keyd before `mount_bootstrap`. The passphrase comes from the console, or from a sealed key. | Kernel-side unlock, as in Linux `dm-crypt` with keys in the kernel keyring. | Rejected. The prompt and a 64 MiB Argon2id arena would run before init, and the KDF would move back into the kernel (`kek-derivation-home.md` rejects that). There is no TPM to unseal a key from. |
| (b) Boot on tmpfs, let init start keyd and unlock, then a `switch_root`-shaped step designates the volume as `/`. | Linux initramfs: `systemd-cryptsetup` unlocks LUKS in ring 3, then `switch_root` changes the root. | **Chosen.** The locked fallback already is the initramfs. Key handling stays in keyd; the kernel gains one designation step. |
| (c) Keep the root plaintext and signed, and encrypt only data volumes. | Android FBE: the system image is verified, and userdata keys come from vold. Fuchsia: zxcrypt data volumes, unlocked by fshost from a separate key source. | Supported. It is the right layout when the root holds no user data. It does not answer the request for an encrypted `/`. |

## The pivot

The boot does not change up to `PDXB ROOT FALLBACK TMPFS`. keyd runs from the seeded tmpfs `/bin`.
`mount.pdxfs --passphrase-fd 0 --pivot <volume> <staging>` unlocks through keyd, mounts the volume at the staging
point, then calls `root_pivot(vol_slot)` (sysno 153, `design/user/syscall-table.md`).

The gate:

- The volume is the root the boot chose (`pdxb_boot_volume_row`): the one it left locked, and nothing else. This is
  the gate that holds today. The caller names it through `sys_mount`'s cap gate (`pdxb_mount_cap_row`), which for
  that volume admits its kernel-held cap at slot 176.
- It is unlocked (`pdxb_crypt_armed`). A plaintext volume is refused; a plaintext root is designated at boot.
- It is mounted, bound into the VFS, and not draining.
- No root is designated yet, so the pivot happens once per boot.
- The caller owns a `KIND_ROOT_PIVOT` cap with `R_ROOT_PIVOT`, found by owner as `KIND_POWER` is. mount.pdxfs's
  sidecar seeds it. This is not an authority yet: `sys_execve` seeds whatever sidecar an image declares, so any task
  that can write and run an ELF grants it to itself. It becomes one when sidecars are authenticated or per-task
  cspaces arrive. `KIND_POWER`'s model, a kernel-minted root that init grants down, would need a grant operation and
  a hop through init and the shell to reach a shell's child, and is left for that work. A cap, not pid 1, because
  the pivoting task (a shell child in the smoke) has no privileged identity.

What it does, under the bridge lock, designation first so a refusal changes nothing:

1. `pdxb_root_designate` names the volume's mount slot the root and ends the boot's locked-root record. Txn
   commits, the shutdown flush and `sys_umount`'s root refusal now reach the volume. After the lock,
   `pdxb_root_cap_restamp` points slot 176 at it, so rm, cp and mv open transactions on it.
2. `/` moves: slot 0's root vnode field, which `mount_root_vnode` returns, names the volume's root vnode, so every
   new absolute resolution starts in the volume. The volume keeps its own mount entry. `..` at the new root stays.
3. `/bin` binds by name. The volume carries no `/bin` and the bridge has no mkdir to make a mount point, so at the
   pivoted root a `bin` the volume does not have resolves to the tmpfs `/bin` (`pdxb_vfs_root_bind`, asked from
   `path_resolve`'s not-found arm). A volume with its own `/bin` shadows it. `..` from the tmpfs `/bin` is the new
   root.
4. Every task whose cwd is the old root moves to the new one, as `pivot_root(2)` does. A cwd below it stays. A child
   that `fork` is building on another CPU while the pivot scans can copy the old root after its parent moved; it then
   resolves relative paths in the tmpfs, as a cwd left below the old root does. Absolute paths reach the new root.
5. It logs `PDXB ROOT PIVOT OK`.

It does not:

- re-exec init or restart keyd. Both keep running from tmpfs images.
- release the tmpfs. It backs `/bin`, and the staging point keeps its binding in the old tree, which only a cwd left
  below the old root still reaches.
- list `bin` in a `readdir` of `/`. The bind answers lookups only.
- change `sys_mountinfo`'s slot 0 backend. It still says tmpfs, with the volume's root vnode; the volume's own entry
  says PDXB.
- name a cwd left in the old tmpfs truthfully. `sys_getcwd` stops at the old root, so `/tmp` there prints as `/tmp`,
  as if it were under the new root.

Smoke `keyd_enc_root_pivot`; L1 `tests/kernel/fs/pdxfs/root_pivot_l1.pdx`.

## Honest limits

- No unattended boot. Without a TPM or another sealed key, every boot of an encrypted root needs a passphrase
  at the console. (a) has the same limit.
- The tmpfs that unlocks the root is the trust anchor. It is seeded from the kernel image, so its integrity is
  the kernel's integrity, as an initramfs is the bootloader's.
- Boot witnesses that write the root through `pdxb_root_row` run before the pivot. They see no root, so they
  stay plaintext-root tests.
- Anything written before the pivot, logs included, stays in tmpfs and is lost at reboot.
- Until images are authenticated, `KIND_ROOT_PIVOT` gates nothing: any task can pivot, once per boot, the boot's own
  root once keyd unlocked and `sys_mount` mounted it. That moves `/` only to the volume the boot already chose.
  Until per-task cspaces exist, any task can also ask keyd to seal against the root volume (`keyd-protocol.md`).
