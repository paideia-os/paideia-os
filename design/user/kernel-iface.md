# Kernel interface module

**Status:** Landed in part (#2814): module, generator, gate, `cspace_probe`, and the satellites `cat`, `cp`, `mv`,
`rm`, `libpdx-elevate` and `libpdx-volume`. The others migrate in later slices.

Satellites copied syscall numbers, kinds and op codes by hand, and the copies drifted without anything noticing
(ecosystem plan D8). The interface is now one generated module that satellites name constants from.

## Shape

- `tools/user/kernel-iface/exports.tsv` selects the kernel declarations; each `[group]` is one family.
  `tools/lib/gen-kernel-iface.sh` writes them to `tools/user/kernel-iface/src/kernel_iface.pdx` (`module KernelIface`).
  `generated.tsv [kernel-iface]` fails the build while the module is stale.
- Syscall numbers have no `pub let`. The arms of `dispatch.pdx` are where they are declared, so the generator reads
  each `cmp rdi, N` + `je dispatch_<name>` pair as `SYS_<NAME>`. It fails when the enosys bound is not one of the arms, when two names share a sysno, and on a
  constant that is not a plain u64 literal; a declaration split across lines is not seen.
- Each constant has its own section. A consumer names the constant (`mov rax, SYS_CSPACE_OP`), which is a load
  through a relocation, and links with `--gc-sections`, so only the constants it names stay in the image.
- A family that satellites need is a new manifest row: a kind's cap_invoke error band, for example.

## Where it lives

The module is committed in this tree as a plain directory under `tools/user/`, not in a submodule of its own.
The interface belongs to a kernel revision. In its own repository, every kernel change would wait on a second
commit and a submodule bump before the gate could see it.

Consumers never vendor a copy, because a copy is what D8 describes.
- In tree, an image links the `kernel-iface` object set (`tools/build/user-sat-sets.tsv`); `/bin/cspace_probe` is the first.
  `tools/build.sh` links `kernel_iface.o` once beside the satellite libraries, so a tool that links them names
  the interface through them.
- `verify-user-satellites.sh` compiles the module with the satellites, and every satellite host-test suite links it.
  A suite that also links `src/kernel` gets the names from the kernel objects instead, since both define them.
- A satellite that links an image in its own `tools/build.sh` compiles the module from `$PAIDEIA_KERNEL_IFACE`,
  else from the paideia-os checkout that holds it as a submodule, else from where it finds paideia-as.
  A library does not link, so its build needs no lookup.
- A satellite that links a library which names the module cannot keep its own copy of a name the module exports:
  the two definitions collide at link. Such a satellite migrates with the library.

## Gate

`owns.tsv [kernel-iface]` fails a file under `tools/user/` that declares a name the module exports, or any
`SYS_*`, `SYSNO_*` or `SYSCALL_*` name, with at most one module prefix (`LINUX_` numbers excepted). `kernel-iface-baseline.tsv` lists today's copies. It only shrinks: each migration deletes
its rows, and the gate fails a row whose declaration is gone.
