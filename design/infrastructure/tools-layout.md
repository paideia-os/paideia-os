# tools/ layout

**Status:** adopted 2026-12-17.

`tools/` grew one script per wave: 126 top-level files, of which 19 nothing called. Two of
those had rotted until they failed, and the build hid failed tool links behind stub ELFs.
The cause was structural. No file said what a script was for, who ran it, or when it
retired. This layout makes the role of every file follow from where it lives.

## Layout

| Path | Holds | Rule |
|---|---|---|
| `tools/*.sh` | Entry points: `build.sh`, `run-qemu.sh`, `run-smoke.sh`, `host-test.sh`, `setup-dev.sh` | Names are stable; CLAUDE.md and the push hook call them. Nothing else lives at the top level. |
| `tools/lib/` | Helpers the entry points share (compiler lookup, per-file compile, staleness, L1 selection) | No entry point of its own. |
| `tools/build/` | Build stages `build.sh` runs (user images, UEFI stub, embed glue) and `images.tsv`, the kernel images it links | Run by `build.sh`; `mkimage.sh` and `run-smoke.sh` may rebuild the UEFI stub. |
| `tools/image/` | Boot media and disk images | One builder per artifact. |
| `tools/gates/` | Every check: `verify-rules.py` (source, object and compiler-diagnostic rules), `canary.py` (artifact byte patterns), `verify-user-images.py` (user ELFs and their linker scripts), `verify-aml.sh` (AML objects run in native harnesses), and the few checks with their own shape | `build.sh` runs every check that needs only the tree and the build; the push hook adds the ones that need the pushed range, cargo or QEMU. |
| `tools/gates/rules/` | Data the gates read: one rule per row, each with its reason | Baselines may only shrink. A new check of an existing shape is a row, not a script. |
| `tools/smoke/` | `modes.tsv`, `blocked.tsv`, `absent.tsv` (text a mode's log must not hold), the QEMU command builder and the host-side helpers (TCP responder, PS/2 typer) behind `run-smoke.sh` and `run-qemu.sh` | A mode is a row, not code. A mode that cannot pass yet gets a `blocked.tsv` row naming its open issue, never a stub that exits 0. |
| `tools/hw/` | Manual procedures for real hardware | One document. |
| `tools/dev/` | Manual developer aids (reproducibility check, boot-message inventory) | First comment line says what it is for. |
| `tools/l2/`, `tools/paideia-as/`, `tools/user/` | L2 tests, compiler, user-space satellites; `tools/user/kernel-iface/` is the generated kernel interface they import | `design/user/kernel-iface.md`. |

Kernel boot assembly (`boot_stub.S`, `ap_trampoline.*`) is kernel source and lives in
`src/kernel/boot/`.

## Rules

- A script that no entry point, build step, push step or manual procedure reaches is deleted, not kept in case.
- Scripts find the repository with `git rev-parse --show-toplevel`, never by counting `..`,
  so a move cannot silently retarget them.
- Gates fail closed and test themselves: every rule kind and canary row must reject a seeded
  violation (`--self-test`, or on every run), because a gate nothing exercises rots the same
  way an unwired one does.
- A gate reads its limits where they are defined (a `pub let`, a table, a variable `build.sh`
  passes it), never a copy.
