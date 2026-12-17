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
| `tools/build/` | Build stages `build.sh` runs (user images, UEFI stub, embed glue) | Called only by `build.sh`. |
| `tools/image/` | Boot media and disk images | One builder per artifact. |
| `tools/gates/` | Every check, plus `gates.tsv`, the registry `build.sh` and the push hook run from | A check not in the registry does not exist. |
| `tools/gates/rules/` | Data the gates read (baselines, xfail lists, confinement rules) | Baselines may only shrink. |
| `tools/smoke/` | QEMU smoke suites and helpers behind `run-smoke.sh` | Modes are data, not code. |
| `tools/hw/` | Manual procedures for real hardware | One document. |
| `tools/dev/` | Manual developer aids (reproducibility check, boot-message inventory) | First comment line says what it is for. |
| `tools/l2/`, `tools/paideia-as/`, `tools/user/` | L2 tests, compiler, user-space satellites | Unchanged. |

Kernel boot assembly (`boot_stub.S`, `ap_trampoline.*`) is kernel source and lives in
`src/kernel/boot/`.

## Rules

- A script that no entry point, registry row or manual procedure reaches is deleted, not kept in case.
- Scripts find the repository with `git rev-parse --show-toplevel`, never by counting `..`,
  so a move cannot silently retarget them.
- Gates fail closed, and each has a seeded-violation test, because a gate nothing exercises
  rots the same way an unwired one does.
