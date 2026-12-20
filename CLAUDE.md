# PaideiaOS — agent notes

x86_64 microkernel in `.pdx` assembly, built by paideia-as (`tools/paideia-as`).
Design record: `design/`. Velocity plan: `design/infrastructure/development-velocity-analysis.md`.

## Write less prose

About 72% of the lines each wave writes are prose (plan §F9). Every later reader pays for it.

- Comments explain *why*, in 1–3 lines. Don't restate the code, narrate history or list issue numbers.
- Write each fact once: a `pub let` constant, a declaration, or one design doc.
  Elsewhere, refer to it by name. Never copy magics, error bands or layouts into comments, STATUS or other docs.
- `justification:` strings state intent. Leave out facts a tool checks (no `test`, no and-imm64, rsp alignment).
- Commit messages: a subject line plus a few bullets. Narrative goes in issue comments.
- `STATUS.md` and `ECOSYSTEM_STATUS.md` are generated (`tools/dev/gen-status.sh`, `gen-ecosystem-status.sh`; gated
  by `generated.tsv`): never edit them, edit the generator. `caps.decl`: add only what changed, one line per item.
  After a change that moves a count they report (tests, modes, rules, satellite tags), regenerate both or the build fails.
- The push gate enforces this on added `src/` and `tests/` lines: a justification is at most 300 chars,
  and a comment run at most 12 lines (`tools/gates/verify-prose-budget.py`).

## Build and test

- `bash tools/build.sh`: full build and all gates. A no-op build takes under 1 s.
  When nothing is cached, expect about 30 s. Objects are also kept in a content-addressed store shared by
  worktrees and compiler switches (`~/.cache/paideia/cas`; `PAIDEIA_CAS=off` disables).
  `NO_INCREMENTAL=1` recompiles everything; `PARALLEL_JOBS` overrides `nproc`.
- `bash tools/run-qemu.sh`: interactive boot.
- Compiler fixes: `(cd tools/paideia-as && cargo build --profile dev-opt -p paideia-as)` rebuilds in seconds;
  `find-paideia-as.sh` uses whichever of dev-opt/release is newer (identical output).
- `bash tools/host-test.sh <lib-dir>` (or `--src <dir>… <tests>`): L1, runs `() -> u64 !{mem} @{}` tests
  (0 = pass) natively on the host. `--gated` runs every suite the push gate runs, in about 4 s; its `kernel` suite runs
  every `tests/kernel` witness, except those in `tools/gates/rules/l1-kernel-xfail.tsv` (that list may only shrink).
  A witness that reads state an earlier boot witness sets up declares it: `// host-test: prelude <fn>…`.
- `cargo test --offline --release --manifest-path tools/l2/Cargo.toml`: L2, proptest/differential tests of
  `.pdx` libraries against Rust references (`tools/l2/tests/`). Seconds.
- `bash tools/run-smoke.sh <mode>`: one QEMU smoke. It stops as soon as the expected output appears.
  Set `SMOKE_FULL_TIMEOUT=1` to run it to the limit. Modes are rows in `tools/smoke/modes.tsv`;
  `--list` lists them, `--print-cmd <mode>` shows the QEMU command without booting.
- `bash .githooks/pre-push </dev/null`: push gate, a few minutes (it reads refs on stdin; without the redirect it waits).
  It runs the build, then the checks that need the pushed range, cargo or QEMU. Enable it once with `bash tools/setup-dev.sh`.
- Gate data lives in `tools/gates/rules/`: source, object and compiler-diagnostic rules (`verify-rules.py`), artifact canaries (`canary.py`),
  fingerprint exemptions. Add a row, not a script; `design/infrastructure/tools-layout.md` says where things go.
- Capture exit codes with `cmd >log 2>&1; echo $?` or `set -o pipefail`.
  A pipe to `tail` hides the status.
- A green kernel build covers `src/` only. `tools/user` satellites are compiled by `tools/gates/verify-user-satellites.sh`.
  Every satellite with a `src/` is covered.

## paideia-as pitfalls (until the encoder is fixed)

| Wrong | Error | Write instead |
|---|---|---|
| `and/or/xor r11, imm64` | U1615 | another register; `shl r11,32; shr r11,32` for the low 32 bits |
| `record`, `loop`, `if`, … as binding names | P0100 | `rec` (asm labels may use them since v0.40.0) |
| `\|`, `\'` in strings | E0008 | standard escapes only |
| module name ≠ file basename | M0305 | `foo_bar.pdx` → `module FooBar`; `lib.pdx` → `module Lib` |
| mixed operand widths (`add eax, rcx`), 8-bit `imul` | U1624 | matching widths; 8/16/32-bit ALU encodes since v0.40.0 |

More rules:

- `mov_b reg, [mem]` writes only the low byte. Put `xor reg, reg` first when the full register is read.
- `[u8; N] = "…"`: N is the literal's byte length, `\0` included (T0579 warns when shorter).
  Keep a fingerprint tag's declaration on one line.
- rsp % 16 == 0 at every `call` (paideia-as B1709); rbx/rbp/r12–r15 restored before `ret` (B1711); `tools/gates/rules/stack-abi-baseline.tsv` (satellites: `stack-abi-satellites.tsv`) may only shrink.
- An immediate outside i32 (and/or/xor/add/sub/cmp, `mov [mem], imm64`) is staged through r11;
  U1617 rejects it while r11 is live. `and r, 0xFFFFFFFF` needs no scratch.
- A `call` needs the callee's effect and capability rows in the caller's signature rows;
  `tools/gates/verify-effect-rows.py` gates this (`tools/gates/rules/effect-rows-baseline.tsv` may only shrink).
- rcx, rsi, rdi, r8–r11 die at every `call` (`*_note` helpers write r10). Keep values in rbx/r12–r15,
  the stack, or recompute. `tools/gates/verify-call-clobber.py` gates this; `// clobber-ok: <reason>` silences a reviewed read.
