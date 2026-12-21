# Splitting the test image from the product image

**Status:** Landed — #2828

Every `kernel.elf` links and runs every witness. The product image must contain neither the witnesses nor a
call to them, while the test image keeps today's boot output line for line, because goldens match it in order.
Profiles (P3.3, #2825) build on the mechanism below.

## 1. What `kernel_main` calls

`image-split-inventory.tsv` classifies all 107 sites, in boot order: 102 witness calls and 5 inline checks.
Production work already moved out is a `boot` row of `steps.tsv` instead.

| class | sites | meaning |
|---|---:|---|
| PURE | 103 | no later production code needs it |
| PRODUCTION | 4 | the rootfs seeds: all of it is needed |

The class follows from state: what the call's closure writes, and whether code reachable from the other boot
steps, the syscall table or the interrupt handlers reads it. A PURE call may still leave residue that nothing
reads; the TSV lists it.

Eight more calls mixed checks with boot initialisation that nothing else performed, most of the kernel's:

| call | production part | the step that does it |
|---|---|---|
| `witness_r16_vfs` | mounts `/` | `vfs_boot_mount` |
| `witness_r16_tmpfs` | creates the tmpfs root and `/tmp`, fills the vnode operations | `tmpfs_boot_init` |
| `witness_r20b_substrate` | creates `/system` and the audit log; turns audit forwarding on | `audit_boot_open` |
| `witness_r30_platform` | probes LPSS I2C and GPIO, mounts the PDXB root, re-attaches the boot disk, settles the root | `lpss_i2c_probe`, `lpss_gpio_probe`, `pdxb_boot_root_mount`, `root_select`, `nvme_boot_disk_ensure`, `mount_bootstrap` |
| `fd_hygiene_witness_bringup` (gone) | fills the pipe operations | `pipe_vops_init` |
| `witness_r16_uart_rx` | enables the UART receive interrupt and routes IRQ 4 | `uart_rx_boot_init` |
| `witness_r16_tty` | initialises the TTY and its operations | `tty_boot_init` |
| `witness_r17_init_sched` | loads `/init`; sets the syscall MSRs, the APIC, the run queue and the idle task | `init_task_load`, `process_init`, `cpu_boot_init`, `runq_init`, `idle_init` |

Three PURE calls do harm that a product image must not inherit:

- `witness_rpc_servers` replaces the real `_pci_devices` table with four invented devices.
- `witness_r90_xrepo_010_005_pdxfs_fault_inject` leaves the fault-injection syscall enabled, in release builds as well.
- The spawn and crash-isolation witnesses leave service processes running and shift every later pid. The
  shell goldens pin those pids.

## 2. Mechanism: one boot table, one object list per image

**The table.** `src/kernel/boot/steps.tsv` lists the boot sequence, one step per row: `symbol`, then `boot` or
`test`. Row order is boot order. A generator emits, per image, a module with one array of function pointers:

```
pub let _boot_steps : [u64; N] = [&vfs_boot_mount, &witness_r16_vfs_mounted, …, 0]
```

`kernel_main_64` becomes the UART and banner prologue. `boot_continue_after_ring3` then runs `boot_run_steps`,
which calls each entry until the 0, and enters init.
The generated modules go to `build/gen/<image>/`, so `src/` never holds two definitions of `_boot_steps`.
`tools/lib/gen-boot-steps.sh` runs on every build, because an edit in `src/` can break a row that did not change.

**Registering and leaving out.** A witness registers by having a `test` row. Both images take the `boot` rows;
only the test image takes the `test` rows and links `src/kernel/boot/witness/` and `tests/kernel/`. Nothing is
decided at run time. A product step that needs test code fails the product link with an undefined symbol, so
the linker is the gate. A test-only call cannot survive as a dead call, because its row is gone.
A `test` row declared elsewhere in `src/kernel` needs an object of its own, which gc then drops (section 3).

**The images.** `tools/build/images.tsv` holds one row per image:

| image | rows | klog policy | `--gc-sections` |
|---|---|---|---|
| `kernel.elf` | boot, test | test | no |
| `kernel-product.elf` | boot | release | yes |

Every build links both. Objects are shared, and the second link took 0.34 s, so the product image cannot rot
unnoticed. P3.3 adds a `t14` row and a third step class.

**Walker rules.**

- The cursor lives in `.bss`, not a register: the ring-3 check abandons its stack, and the #GP handler resumes
  boot through `_ring3_resume_target`, which then points at `boot_continue_after_ring3`. The cursor moves before
  the call, so the walk resumes at the next step. `klog_panic` prints the running step's address as `BOOT STEP`.
- Steps take no arguments. Inline blocks that pass registers to each other become one named step each.
- The generator refuses a step whose signature is not `() -> ()` or `() -> u64`, or whose effect and capability
  rows exceed the walker's. An indirect call is invisible to `verify-effect-rows.py`. It refuses a `boot` row
  declared where the product image does not link it: outside `src/kernel`, or in `boot/witness/`, and one whose reach
  by name names such a declaration. A jump or `[rip + label]` to a label names only code in its own `unsafe` block, as in paideia-as. It also
  refuses a `witness_*` function in `boot/witness/` with neither a row nor a caller in `src/kernel`.
  `tests/tools/test-gen-boot-steps.py` plants each violation.
- The walker and `kernel_main_64` mask rsp to 16 on entry, because the boot stub keeps whatever rsp the loader
  left. `kernel_main`'s calls were misaligned (baselined B1709 rows), so a step moved out of it changes its entry
  alignment. Fix the B1709 rows of a moved step's module in the same commit, and of what a moved `boot` step calls.
- One walk, no stop marker: `boot_continue_after_ring3` calls the walker once, and in the test image the #GP
  handler calls it once more, after the ring-3 check. A step that still contains production work is a `test` row
  until its slice.
- A `boot` step reads only what the prologue or an earlier `boot` row wrote, and panics if it cannot do its work.
  `tests/kernel/boot/*_steps_l1.pdx` run them with no `test` row between them.
- `_boot_step` is cleared only at the end of the walk, so a step that never returns leaves its name for a later
  panic. `witness_r15_ring3` never returns, and the resumed walk overwrites its name with the next step's.
- The generated module is one data array, so the gates that scan sources skip it; object rules and the link read
  its object. `src/kernel/boot/run_steps.pdx` is an ordinary source with a file id.

**What paideia-as v0.43.8 offers** (probed, no change needed):

- `&fn` in a `[u64; N]` literal emits `R_X86_64_64`, also for an external symbol and beside constants.
- `@link_section` works on such data, but not on functions (P0284).
- `(rip + sym)` as an array element compiles to nothing, with no diagnostic (paideia-as#1647). Use `&sym`.

**Rejected.** Linker-sorted registration (`@link_section(".boot.0420")`, as in Linux initcalls) spreads one order
over 90 files as numeric keys; a reviewer could not read the boot order anywhere. Weak references leave a
call to address 0. Stub modules leave dead calls. A run-time flag leaves the code in the image.

**Klog policy.** The klog column replaced `PAIDEIA_BUILD_MODE`: `tools/build.sh` writes each image's
`_kernel_build_mode` into `build/gen/<image>/klog_policy.pdx` beside its boot table, so each image links its own.
The host-test harness defines the test policy. The policy stays separate from the composition, because a T14
image wants no witnesses but a talking klog.

## 3. `--gc-sections`

Usable, per file. paideia-as emits one `.text`, `.rodata`, `.data` and `.bss` per object, so the linker drops
whole modules, never single functions. Measured at slice 8, and the product again once test data had left the
production objects:

| image | text + rodata | `.data` | `.bss` |
|---|---:|---:|---:|
| `kernel.elf`, no gc | 2,094,331 | 73,738 | 34.4 MiB |
| `kernel-product.elf`, gc | 880,363 | 31,284 | 15.4 MiB |
| `kernel-product.elf`, test data moved out | 837,035 | 31,220 | 17.4 MiB |

The `[product/image]` canaries bound the product's size and reject any global symbol of a `tests/kernel` or
`boot/witness` object, or of an object that declares a `test` row, and any symbol named like test data.

- **Test data lives with its test.** A kept section keeps everything in it, so a witness's strings, buffers and
  stubs sit in that witness, or in `boot/witness/fixtures.pdx` when several share them; never in a production
  object. The product link then fails if kept code names any of it.
- **Probe slots.** A production path a test must steer calls through a slot that only a `test` row fills
  (`_ud_probe`, `_gp_probe`, `_nvme_attach_probe`); the product leaves it 0.
- **File ids.** Each `FILE_ID_*` has its own section, so gc keeps only the ids product code names.
- **Not moved:** `/bin/compositor_selftest` is embedded and run by the product's init. The name canary exempts it.

- **Roots.** `ENTRY(_pvh_entry)`, the `KEEP`s already in `link.ld`, and one addition: `EXTERN(kernel_main_uefi)`.
  Nothing in the kernel calls it, so gc drops it, and `build-uefi-stub.sh` then fails to find it.
- **Gates.** `build.sh` runs the `kernel.elf` canaries on the product image too, so gc keeps every function they
  name. Object rules read objects, so gc does not affect them.
- **The test image stays without gc**, so a module nobody calls still has to link.
- `--print-gc-sections` makes `--fatal-warnings` fail the link. Take the list from a second, unchecked link.
- Drivers reached from a static handler table stay. P3.3 needs per-profile tables for those.

## 4. Slices

Each is one commit. Until slice 8 only the test image exists.
Every slice runs `boot_default`, `boot_r17_shell_shutdown` and `boot_release`, plus the modes named.

1. **`core/semterm` leaves the kernel** (done). Its 25 witnesses ran from `witness_r30_platform`, so
   `r17/shell-shutdown.golden` loses their 25 lines. No other golden names them.
2. **Table, generator and walker** (done), moving one run of calls without inline code between them: from
   `witness_r90_xrepo_010_pdxfs_read_bytes` to `witness_r94_bounded_l3_rx`. The `uart_rx_poll` calls among them
   become `boot` rows. Modes: `boot_r121_pipe_boundary`, `boot_net_smoke`.
3. **Filesystem steps** (done) out of `r16_vfs`, `r16_tmpfs`, `r20b_substrate` and `fd_hygiene`. `r16_vfs` asserts an
   empty mount table first, so its checks split around the mount. The table now starts at `gs_base_init_bsp` and
   holds everything down to slice 2's rows; the firmware loader's inline block between them became
   `firmware_boot_load`. Modes: `boot_r119_shell_fd_hygiene`, `boot_r86_relative_path`.
4. **Console steps** (done) out of `r16_uart_rx` and `r16_tty`. The line buffer needs no step: `tty_input_release`
   loads it whole. Modes: `boot_r16_uart_rx`, `boot_r228_shell_tab`.
5. **CPU, scheduler and init steps** (done) out of `r17_init_sched`. The table now reaches down to it, which takes in
   the four `r90_xrepo_010` witnesses; the one that fires the faults arms them. None of slice 5's steps turns interrupts on;
   `ps2_kbd_init` (#2883) opens one window of up to 100 ms before them.
   Modes: `boot_r17_init`, `boot_smp`, `boot_r69_smp_dispatch`, `cspace_probe`.
6. **Storage steps** (done) out of `r30_platform`, now five segments around them: the root mount must follow the last
   fixture that resets the NVMe tables. No disk, a damaged one or a locked root continues on tmpfs; only a boot with
   nothing at `/` panics. `mount_bootstrap` keeps the `/` that `vfs_boot_mount` made: before, the umount smoke had
   always cleared it, and without that witness a second tmpfs would have covered the first.
   Modes: `boot_r53_round_trip`, `boot_r55_write_e2e`, `keyd_seal_root`.
7. **Seeds and inline blocks** (done). The four seeds move to `src/kernel/boot/rootfs/` without `witness` in their
   names; `kernel_main`'s inline blocks become named steps, and its witnesses `test` rows. A failed KPTI check no
   longer skips the ring-3 check. Modes: `boot_r14b_kpti`, `boot_r15_ring3`, `boot_r94_tcp_offbox`, `ksvc_tiers`.
8. **The product image** (done): `tools/build/images.tsv`, the second link with gc and its canaries. `boot_release`
   boots it, `PAIDEIA_BUILD_MODE` is gone, and `boot_product` runs a shell session on it from a clean `cap_table`.
9. **Shipping images use it** (done): `mkimage.sh build` installs `kernel-product.elf`, `esp` keeps the test image,
   and `--kernel` picks either. `boot_uefi_ovmf`'s golden needs lines only the test image prints, so
   `boot_uefi_product` boots the product from its own ESP through `boot_product`'s session.
   Modes: `boot_uefi_ovmf`, `boot_uefi_product`. #2825 starts here.
