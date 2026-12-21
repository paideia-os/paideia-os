# Kernel interface module

**Status:** Landed (#2814): module, generator, gate, `cspace_probe`, and every satellite; no declared copy is left
in `tools/user` or `src/user`. `src/user` still writes syscall numbers as literals (see Gate).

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
  the interface through them. `keyd` links the set beside `keyd-crypto`, and the host `mkfs-pdxb` lists the module
  in its `links` file.
- `verify-user-satellites.sh` compiles the module with the satellites, and every satellite host-test suite links it.
  A suite that also links `src/kernel` links it weak: the kernel defines every name it mirrors, but has no symbol for
  a syscall number, so the module still supplies those.
- A satellite that links an image in its own `tools/build.sh` compiles the module from `$PAIDEIA_KERNEL_IFACE`,
  else from the paideia-os checkout that holds it as a submodule, else from where it finds paideia-as.
  A library does not link, so its build needs no lookup.
- A satellite that links a library which names the module cannot keep its own copy of a name the module exports:
  the two definitions collide at link. Such a satellite migrates with the library.

## Gate

`owns.tsv [kernel-iface]` fails a file under `tools/user/` or `src/user/` that declares a name the module exports, or any
`SYS_*`, `SYSNO_*` or `SYSCALL_*` name, with at most one module prefix (`LINUX_` numbers excepted).
`kernel-iface-baseline.tsv`, the copies still allowed, is empty and only shrinks.

The rule sees declarations, not literals. `src/user` programs still write syscall numbers as literals, and the
`[libc/shim]` canaries pin those bytes, so moving them to names also needs new canaries and `gc` on the images that
link the shim.
