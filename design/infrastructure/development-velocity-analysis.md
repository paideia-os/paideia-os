# Development velocity analysis — build, compile, test, process

**Status:** Analysis + proposed plan (not yet adopted)
**Date:** 2026-12-13
**Scope:** Why development on paideia-os is slow, measured end to end: the
compile model, `tools/build.sh`, the test and smoke matrix, the paideia-as
toolchain loop, the satellite libraries, and the agent wave process.
Proposes a staged plan: refactoring, hierarchical compilation with binary
caching, and a local-to-global ladder of test scopes.

**Relation to prior work:** an earlier `build.sh` perf pass (perf #1–#8)
optimised the inside of `build.sh` — no-op stamp, parallel compile,
objdump cache, symbol index. Those landed and are still in force. This
document looks at what that pass did not touch: what the build verifies,
what it re-verifies needlessly, what nothing verifies, and how the
development loop is shaped around those facts. It supersedes the
"Phase 0" rationale of `design/infrastructure/build-system.md` BS-D3
(build orchestrator as a POSIX shell script) and proposes the re-hosting
that decision anticipated.

---

## 0. Summary

**The compiler is not the bottleneck.** A full rebuild of all 1,643
kernel objects takes 8.5 s of a 256 s build (3%). One module compiles in
0.01 s. Yet touching one kernel file — without changing its content —
costs **195 s** before anything can boot. The time goes elsewhere:

1. **Most of what gets written is never executed.** The only tests that
   run anywhere in paideia-os are QEMU boot-log greps on the kernel. Every
   satellite library "test" and "proptest" is assembled and never run;
   `paideia-as test` marks a test passed when its file *parses*.
   `libpdx-pds-parser` (62 modules, 72K lines) has no tests and was never
   compiled at all for 24 waves (112–135), each of which committed with
   "Build: 19/19 verifications pass". Defects surface late, through an LLM
   debugger reading assembly by hand (43% of the last 60 waves needed a
   debugger patch), or not at all.
2. **75% of build time is serial bash policy checks** — 818 objdump
   "confinement" checks at ~0.25 s each (each loops over all 1,643
   objects) plus 591 text-grep "arity pins". The cost grows with
   (gates × objects), i.e. roughly quadratically with the number of
   features, and every build pays all of it — including builds where
   nothing those gates check has changed. Another 14% is a single lint
   that reads 660K lines through a bash loop for 34 s to find **zero**
   matches (`grep` gives the same answer in 0.04 s).
3. **The language has no module interfaces.** Cross-file calls are bare
   symbols resolved by `ld`; the compiler never sees a callee's signature,
   effects or capabilities. The 1,409 pin and confinement checks are a
   hand-maintained substitute for a type and visibility system, and about
   half of the debugger's findings (stack alignment, callee-saved clobbers)
   are calling-convention errors a tool could catch mechanically.
4. **Invalidation is coarse.** One whole-build stamp; any edit anywhere in
   the watched set re-runs every gate. Editing `build.sh` recompiles all
   objects. Editing a satellite library (which the kernel does not link)
   re-runs the whole kernel gate suite. Comment-only edits — which produce
   byte-identical objects — cost the same as code edits.
5. **The test pyramid is inverted, and the push gate is not running.**
   The push gate boots QEMU 14 times, serially, mostly on the *same*
   kernel image to grep different subsets of the same deterministic log;
   each boot waits out its full timeout (`boot_r10`: done at 0.49 s,
   killed at 10 s). Flakes are retried silently; 25 scenario gates sit
   behind opt-in variables nobody sets. And **the hook is not
   installed**: nothing sets `core.hooksPath`, `.git/hooks/pre-push` does
   not exist, and the project has (by policy) no CI — so no regression
   gate runs on push. On the current tree, the default-matrix mode
   `boot_r17_shell_echo_hello` fails deterministically
   (`TASK POOL BOUNDS FAIL line=4`).
6. **About 72% of what each wave writes is prose**, and many facts are
   restated by hand across 4–14 files that nothing checks against each
   other. Three shared manifests are edited by every wave.
7. **The compiler iteration loop is heavy**: a 386K-line, 38-crate Rust
   workspace built with fat LTO and a single codegen unit; 37 of the last
   100 commits are paideia-as submodule bumps; the test suite spawns
   `cargo run` per case; `target/` holds 120 GB.
8. **Work stalls unlanded.** No commit since 2026-10-24; uncommitted
   work dated Oct 27 – Nov 9 is still in the tree; 26 stale agent
   worktrees and 5 stashes.

**The plan (§3), in order of return on effort:**

| Tier | What | Main effect |
|---|---|---|
| 0 (days) | Activate the push hook; fix two bash loops (~89% of build time); scope the stamps; stop boots at success and boot once for many fingerprints; land or discard stale work; add `CLAUDE.md` | One-file build 195 s → well under 1 min (est.); smoke boots ~10 s → ~0.5–2 s each (measured basis); a regression gate that actually runs |
| 1 (1–3 wk) | Execute tests: host-native unit tests for pure `.pdx` code (proven feasible, §3.2), differential/property tests against the Rust reference crates, the L0–L6 scope ladder | Defects caught in seconds at the module, not by a debugger pass or a QEMU boot |
| 2 (2–6 wk) | Hierarchical, content-addressed build (component graph, early cutoff, shared object cache, cached gate verdicts) | Edit → feedback proportional to what changed, not to the size of the tree |
| 3 (1–3 mo) | Language/toolchain: module interfaces, declared confinement, ABI verifier, assembler pitfall fixes, faster compiler profile | Retires the 1,409 hand-written checks and the largest class of debugger findings |
| ∥ (ongoing) | Process: definition of done = tests executed; single source of truth for constants; scaffolds stay open | Fewer rework cycles; parallel agents stop colliding |

---

## 1. Method and measurements

All numbers below were measured on the development machine (8 cores,
15 GB RAM, NVMe) on 2026-12-13 against HEAD `68bae522` plus the
uncommitted Wave 136/137 tree, unless a section says otherwise.

### 1.1 Codebase size

| Area | `.pdx` files | Lines | Comment lines | `justification:` strings |
|---|---:|---:|---:|---:|
| `src/kernel/core` | 1,081 | 589,928 | 36.0% | 8,721 |
| `src/kernel/boot` | 121 | 62,667 | 49.3% | 172 |
| `src/user` | 143 | 123,455 | 37.9% | 1,993 |
| `tests/kernel` | 454 | 137,811 | 17.8% | 830 |
| `tools/user/libpdx-pds-parser` | 62 | 72,168 | 48.6% | 310 |
| all `tools/user/*` satellites | 355 | — | — | — |

paideia-as: 38 crates, 386,560 lines of Rust, 8,474 `#[test]` functions.

### 1.2 Build timing (full rebuild, `bash tools/build.sh`)

The uncommitted `build.sh` edit invalidated every object (see F3), so this
run was a de facto full rebuild: 1,643 kernel objects recompiled.

| Phase | Wall time | Share |
|---|---:|---:|
| Pre-compile source lints (11, parallel; the slowest one gates all — see below) | 35.9 s | 14% |
| User binaries + satellite tools (`build-user.sh`, r64v2) | ~10 s | 4% |
| **Compile 1,643 kernel objects** (`xargs -P 8`) | **8.5 s** | **3%** |
| Symbol → owners index (`objdump -r` × 1,643) | 2.5 s | 1% |
| **Serial confinement / pin gates** | **~191 s** | **75%** |
| Link `kernel.elf` | < 0.5 s | — |
| R_X86_64_32 audit + 3 post-link gates | ~9 s | 3% |
| **Total** | **256 s** | |

Single-module compile: `paideia-as build --emit elf64 utf8.pdx` → 0.01 s,
5.9 MB peak RSS.

**Where the gate phase goes.** No single gate dominates: of ~270
inter-line gaps in the phase, 7 exceed 3 s, 67 are 1–3 s, 67 are
0.3–1 s. Per-call cost of a confinement check, from whole blocks:
`r48b-confine` 21 calls / 5.96 s, `r47-confine` 20 / 5.47 s,
`g4-confine` 16 / 3.74 s — **~0.25 s per call**; × 818 calls ≈ the whole
phase. A micro-benchmark of the same loop shape (1,643 objects) against
the referencer-only rewrite (Q1) measured a ~580× reduction.

The post-link `R_X86_64_32` audit (7.5 s) has the same shape: one
`readelf -r` per object and one `awk` process per relocation target,
across all 1,643 objects; one joined pass would be sub-second.

A secondary inefficiency: the symbol index appends an owner once per
*relocation*, not per distinct (symbol, object) pair — 53,139 rows for
21,721 distinct pairs (2.4×); `SUBSYS_BOOT`'s owner string is ~100 KB.

**Pre-compile lints, each run alone** (named by what replaced each script: a `tools/gates/rules/` row or
a `tools/gates/` checker):

| Gate | Time |
|---|---:|
| `[file-id]` | **34.16 s** |
| `[no-aml]` | 4.88 s |
| `[init-handoff]` | 1.66 s |
| `verify-fingerprint-coverage.py` | 1.49 s |
| `[cap-stride]` | 0.99 s |
| `[cap-descriptor-confine]` | 0.91 s |
| `verify-user-satellites.sh` (100 modules) | 0.66 s |
| 4 others | < 0.3 s each |

The `[file-id]` script read every kernel line through a bash
`while read` loop with a per-line regex, looking for numeric literals
paired with a `FILE_ID_*` comment. It finds **0** such sites (all 6
remaining sites use the symbolic form its own message calls
"drift-proof"). `grep -rE` with the same expression: 0.036 s.

### 1.3 Edit → feedback, measured

| Scenario | Wall time |
|---|---:|
| No-op build (stamp fresh) | 0.08 s |
| One kernel file touched, **content unchanged** | **195 s** |
| One `libpdx-pds-parser` file touched (not linked into the kernel) | **180 s** |
| Full rebuild (all 1,643 objects) | 256 s |
| Smoke `boot_r10` (timeout 10 s) | 10.18 s |
| Smoke `boot_r14b_kpti` (timeout 5 s) | 5.20 s |
| Smoke `boot_r17_shell_echo_hello` (timeout 12 s) | 12.19 s — **FAIL** (see F6) |
| Time at which `boot_r10`'s **last expected line** appears in the serial log | **0.49 s** |
| Sum of timeouts across the 14-mode default push matrix | 140 s |

Each smoke runs QEMU under `timeout ${TIMEOUT}` and checks the log only
after QEMU exits; the test kernel never signals completion, so every
boot lasts its full timeout. For `boot_r10`, ~95% of the run is waiting.

### 1.4 Process data (git history)

- Waves 112–135 (24 waves, 2026-10-14 → 10-24): parser-tier work in
  `tools/user/libpdx-pds-parser`, none of it compiled by any gate.
- Cadence: 17 waves on 2026-10-11, 13 on 10-14, 17 on 10-15, 1 on 10-24,
  then no commits through 2026-12-13.
- Last 60 waves: 26 carry a debugger patch. Of the 13 recorded
  "Debugger: … PATCHED" findings, 7 are calling-convention errors (stack
  misalignment at a nested call, or a callee-saved register clobbered).
- Last 30 waves added 149,015 lines: design docs 25.6%, manifests and
  status files 8.1%, `.pdx` 63.3% (of which roughly 45–49% is comments in
  the parser tier). About 28% of what was written is executable code.
- Last 100 commits: 37 bump the paideia-as submodule.

---

## 2. Findings

Each finding states the evidence, the mechanism by which it costs time,
and the remedy it motivates (cross-referenced to §3).

### F1. Verification does not cover what is being changed — *the most expensive finding*

**Evidence.**

- `tools/build.sh` builds the kernel and `src/user/`. Until the
  (still uncommitted) `tools/gates/verify-user-satellites.sh`, nothing built the
  libraries under `tools/user/`. When `libpdx-pds-parser` was first
  compiled, 13 of its 62 modules failed (6 × reserved word `record`, 3 ×
  unsupported `cmp reg,[mem]`, 2 × negative immediate / zero index with a
  scale, 1 × string escape, 1 × module-name mismatch).
- No satellite `tools/build.sh` (18 of them) executes anything. Files named
  `tests/proptest_*.pdx` are assembled to `.o` and discarded. The parser
  library's `tests/` directory does not exist.
- `paideia-as test` "passes" a `#[test]` when the file parses without
  error-severity diagnostics; its own header defers "an actual runtime
  fixture-invocation protocol" to v0.34. The submodule is at v0.37.0.
- `lib.pdx` advertises readiness through hand-flipped constants
  (`LPX_PDS_PARSER_R226_M7_READY = 1`) that no test derives.
- 13 of 62 parser modules are self-described SCAFFOLDs behind closed
  issues ("real body lands at R226.M4.1"); 413 kernel/user functions carry
  a stub justification and return a constant.
- Waves 112–135 committed with "Build: 19/19 verifications pass" — 19
  checks of the *kernel*, none of which looked at the code those waves
  changed.

**Mechanism.** A green build is read as "done". Defects are discovered
late — by the debugger's manual review, by a later wave that tries to call
the code, or after a 24-wave gap — when the context that produced them is
gone. Each late discovery is a rework cycle plus a re-verification cycle.
Scaffolds closed as done must be re-opened and re-designed later, often by
an agent that never saw the original reasoning.

**Remedy.** Tier 1 (§3.2): make tests *execute*, starting at the most
local scope; make readiness a test result, not a constant; keep scaffold
issues open (§3.5).

### F2. Build time is dominated by serial, quadratically-growing bash gates

**Evidence.** §1.2: ~191 s of 256 s is the confinement/pin phase.
`tools/build.sh` is 9,998 lines (206 lines at `62aa5f79`, 2026-08-12;
9,995 by 2026-09-26). It contains 101 shell functions, 58 near-identical
`*_pin_one` variants that differ only in error prose, 591 pin call sites,
818 confinement call sites and 44 `for o in "${OBJECTS[@]}"` loops.

The perf #2 symbol index made each lookup O(1), but every
`*_confine_one` still iterates **all** objects and, inside that, the owner
list:

```bash
for o in "${OBJECTS[@]}"; do              # 1,643 iterations
    for w in ${owner_full}; do ...; done  # owner list
    if obj_relocs_against "${o}" "${sym}"; then strays+=...; fi
done
```

818 × 1,643 ≈ 1.34 M bash iterations per build. Gate count and object
count both grow linearly with features, so this phase grows roughly with
the square of project size: perf #2 was sized at 910 objects × 756 sites;
it is now 1,643 × 1,409.

The link — the step that actually produces something bootable — runs at
line 9,934, after all of it. The edit → boot loop is blocked behind every
global policy check.

**Remedy.** Tier 0 (§3.1 Q1): iterate the symbol's referencers
(`${__SYM_OWNERS[$sym]}`, typically 1–5 objects) instead of all objects —
same semantics, ~1,000× fewer iterations. Tier 2: move every gate into a
declarative manifest checked by one program in one pass, cache verdicts.
Tier 3: retire the gates into the language (F4).

### F3. Invalidation is coarse, so every edit pays for the whole tree

**Evidence.**

- `tools/lib/compile-one.sh` recompiles an object if the source, **`build.sh`**,
  or the paideia-as binary is newer. Any `build.sh` edit (196 commits have
  touched it) recompiles all 1,643 objects.
- One whole-build stamp (`build/.verified-stamp`) watches `src/kernel`,
  `tests/kernel`, **all of `tools/user`**, every verify/lint script and the
  compiler. Any change to any of them re-runs all 11 pre-compile lints,
  the satellite gate, every confinement/pin gate and the post-link gates.
  A one-line change to a satellite library — which the kernel does not
  link — therefore costs the full kernel gate suite.
- Comment-only and `justification:`-only edits produce **byte-identical
  objects** (verified: adding a comment line that shifts every line number,
  and rewording a justification string, both yield the same SHA-256 —
  paideia-as emits no line-number debug info). Comments are 36–49% of
  source lines. These edits still re-run everything downstream.
- `PAIDEIA_BUILD_MODE=release` rewrites `src/kernel/core/config/build_mode.pdx`;
  the next default build rewrites it back. Each toggle invalidates the
  stamp and re-runs the full suite twice.
- `verify-user-satellites.sh` compiles all 100 satellite modules from
  scratch into a fresh `mktemp` directory on every build (0.66 s — cheap
  today, but it scales with the satellites).
- Measured: touching one kernel file's mtime, with **no content change**,
  costs 195 s — one 0.01 s recompile followed by every gate.
- Measured: touching one `libpdx-pds-parser` file — a library the kernel
  does not link — costs **180 s**, all of it kernel gates. This is the
  path every one of the last 24 waves took.

**Remedy.** Tier 0 (§3.1 Q2–Q4): scope stamps, drop `build.sh` from
object invalidation, persist satellite objects. Tier 2 (§3.3):
content-addressed caching with early cutoff — unchanged object bytes stop
propagation.

### F4. No module interfaces: 1,409 hand-written checks stand in for a type and visibility system

**Evidence.** Across 1,222 kernel files there are zero `import`, `extern`,
`use`, `include` or `open` declarations. A cross-file call is a bare
symbol resolved by `ld`. Signatures are rich —
`pub let thermal_zone_assess : (u64, u64) -> u64 !{mem} @{}` — but the
compiler only ever sees the signature in the defining file. Consequences:

- Arity and type agreement between caller and callee is unchecked. The
  591 pins assert it by `grep -qF` for the exact signature *text* in the
  defining file (whitespace-sensitive; says nothing about call sites).
- Effect rows (`!{mem}`) and capability rows (`@{}`) cannot be checked
  across a call boundary, which is most of where they matter.
- Module privacy does not exist, so "storage X has exactly one legitimate
  writer" is enforced post-link by scanning relocations of every object
  (818 confinement checks).
- Register discipline inside `unsafe` blocks is unchecked. Justification
  strings restate it in prose ("Entry rsp%16==8 (no pushes; no CALL)"),
  and the debugger re-derives it by reading assembly. 7 of 13 recorded
  debugger patches were exactly this class.

**Remedy.** Tier 3 (§3.4): typed module interfaces with interface
hashing; declared confinement checked by the toolchain; an ABI verifier
for `unsafe` blocks.

### F5. Recurring assembler gaps cost iterations and bloat every function

**Evidence.** The project memory `feedback_pdx_encoder_pitfalls.md`
lists encoder rejections agents "keep hitting even when told about them":
`test r,r`; 2-operand `imul r, imm`; `and r11, imm64` (r11 is the internal
scratch); `cmp reg,[mem]`; negative immediates; `record` as an
identifier; module name ≠ PascalCase basename; and one silent hole — a
string literal's size is not checked against its declared `[u8; N]`, so
off-by-one fingerprint tags compile. Workaround checklists are pasted into
justification strings: "no and-imm64" ×327, "No test;" ×323,
"no multiline let" ×294, "no imul-r-imm" ×293, "imm32 with bit 31 clear"
×295.

**Mechanism.** Each hit is a failed build at main-coordinator time, a
diagnosis, a sed fix and a rebuild — and every dispatch prompt has to
carry the list.

**Remedy.** Tier 3 (§3.4 T3.4): fix them in paideia-as. Most are
standard x86-64 forms; the size check is a type error the compiler should
emit. Until then, Tier 0 Q8 puts the list in `CLAUDE.md` so it reaches
every agent without manual prompt injection.

### F6. The test pyramid is inverted and the push gate is serial

**Evidence.**

- **The push gate is not active.** `.githooks/pre-push` exists, but
  `git config core.hooksPath` is unset (all scopes), `.git/hooks/pre-push`
  does not exist, and no README, setup script or design doc activates it.
  `feedback_paideia_os_no_cicd.md` lists "pre-push hook discipline" as one
  of the project's only verification mechanisms. HEAD (`68bae522`) equals
  `origin/main`, so pushes have been going through ungated.
- **A default-matrix test is failing.** On the current tree,
  `boot_r17_shell_echo_hello` fails twice in a row: the boot log contains
  `TASK POOL BOUNDS FAIL line=4` (witness body in
  `tests/kernel/sched/task_pool_bounds.pdx`, called from
  `src/kernel/boot/witness/r15_task.pdx`) where the golden expects
  `TASK POOL BOUNDS OK`. Not yet determined: whether HEAD already fails or
  the uncommitted tree introduced it (the only uncommitted kernel edits
  are five `xor rax/rdx` insertions in `core/driver/{keyring,registry_lookup,sig_verify}.pdx`).
- The only executed tests are whole-kernel QEMU boots (`run-smoke.sh`,
  3,041 lines, 78 modes).
- Every boot runs to its timeout: the log is checked only after
  `timeout ${TIMEOUT} qemu …` returns, and the test kernel never exits on
  its own. Measured: `boot_r10`'s last expected line at 0.49 s, test
  duration 10.18 s. The 14 default modes' timeouts sum to 140 s.
- The default push matrix (`.githooks/pre-push`, 889 lines) runs 14 boot
  modes serially. The non-interactive ones boot the **same `kernel.elf`
  with the same QEMU arguments** (only `-smp` and the timeout vary) and
  grep different `expected-*.txt` subsets of one deterministic boot log.
- `run-smoke.sh` invokes `tools/build.sh` at the start of every mode.
- `run_smoke_with_retry` retries any failure once, silently, and every
  smoke's output goes to `/dev/null`: flakes are masked and failures carry
  no diagnostics.
- 25 scenario gates (disk, network, SMP, release, UEFI…) are opt-in via
  `PAIDEIA_*=1`. Their stated promotion rule ("after 5/5 consecutive
  passes") has no mechanism, so they are effectively never run, and rot
  silently — #1588 documents one such breakage found by accident.
- `tests/` is organised by round (`r10/`, `r53/`…) rather than by
  subsystem, so "which tests cover this module" has no answer short of
  reading them.
- 421 test-witness files from `tests/kernel/` (plus 104 under
  `src/kernel/boot/witness`) are linked into the production `kernel.elf`;
  touching a test relinks the kernel and re-runs every gate.
- A per-subsystem kernel-linked test runner exists as a pattern
  (`design/testing/kernel-test-runner.md`) but is realised only for the
  compositor.

**Remedy.** Tier 0 Q5 (one boot, N fingerprint files), Tier 1 (§3.2 —
the scope ladder), Tier 2 (test selection from the component graph).

### F7. The compiler iteration loop is heavy

**Evidence.** `[profile.release]` uses `lto = "fat"` and
`codegen-units = 1` — the slowest release configuration — and the OS
build requires the release binary. 37 of the last 100 commits bump the
submodule (the cross-repo escalation loop). The paideia-as test suite has
161 integration-test files (each a separately linked binary) and 112 test
files that spawn `cargo run` per case (124 sites), each of which
re-checks the workspace and contends for cargo's target-directory lock;
3 files use `CARGO_BIN_EXE_*`. `target/` is 120 GB (114 GB `debug/`:
59 GB incremental, 54 GB deps). No `.cargo/config.toml` linker override;
`lld` is installed but unused.

**Remedy.** Tier 3 (§3.4 T3.5): a dev-optimised profile for the inner
loop, `CARGO_BIN_EXE_*` in tests, `lld`, a prebuilt-binary cache keyed by
submodule commit.

### F8. Two implementations of the shell language, with no link between them

**Evidence.** paideia-as contains `shell-datalog` (9.4K lines),
`shell-hm` (5.8K), `shell-repl`, `shell-pds`, `shell-completion`,
`shell-lex`, `shell-ast`, `shell-cmd` — ~39K lines of tested Rust carrying
the same roadmap IDs (R226.M1/M2…) as the 72K untested `.pdx` lines in
`libpdx-pds-parser`.

**Mechanism.** The duplication may be intended (host reference vs.
target implementation), but today the tested implementation does not
check the untested one.

**Remedy.** Tier 1 (§3.2 L2): use the Rust crates as differential-testing
oracles for the `.pdx` library (McKeeman, *Differential Testing for
Software*, Digital Technical Journal 10(1), 1998), via FFI — both sides
are x86-64 SysV.

### F9. Prose and hand-synchronised facts dominate each wave's output

**Evidence.** §1.4: ~72% of lines written per wave are prose.
`tools/user/libpdx-pds-parser/caps.decl` is 8,795 lines with **zero**
non-comment lines; Wave 135 added 700 lines to it. The record magic
`MREW` / `0x5745524D` appears 18 times across 4 files; error band
`0x6900` 49 times across 14 files; `R226.M4` 107 times across 19 files.
`STATUS.md`, `lib.pdx` and `caps.decl` were edited by every one of the
last 20 waves.

**Mechanism.** Writing the same fact 4–14 times is direct cost; every
later agent pays again to read it; copies drift with nothing to detect
it; and three files edited by every wave serialise parallel agents and
invite merge conflicts.

**Remedy.** §3.5: one source of truth per fact (the `pub let` constant),
generated catalogues, design docs per decision. This keeps the standing
rule that every architectural decision is captured under `design/`; it
removes the copies, not the record.

### F10. Process shape: serial hand-offs, late verification, stalled landings

**Evidence.**

- The loop is softarch (writes, cannot build) → main (builds, ~4 min) →
  debugger (reads the diff) → main (rebuilds) → commit. Sub-agents cannot
  build because a 4-minute build outlives their turn
  (`feedback_no_background_builds.md`). So the author of the code never
  sees it compile or run.
- No repo `CLAUDE.md`; conventions reach agents only via hand-written
  dispatch prompts.
- Uncommitted work dated 2026-10-27 → 11-09 has sat in the tree for 5–7
  weeks; 26 agent worktrees (most from 2026-08-24/25) and 5 stashes are
  stale.
- Satellite build scripts are 18 copies in 12 variants; their
  `MIN_VERSION` (0.21.0) disagrees with `find-paideia-as.sh` (0.4.0), and
  their PATH / sibling-clone fallback contradicts BS-D2 (submodule binary
  only).

**Remedy.** §3.1 Q6–Q8 and §3.5. The structural fix is Tier 1: once
L0–L2 take seconds, the author agent runs them in the foreground before
handing off, which removes the largest serial hand-off.

---

## 3. Plan

Principles:

1. **Most local first.** Every change is checked first at the smallest
   scope that can refute it, in the time it takes to save the file; wider
   scopes run less often and only on what changed.
2. **Execute, don't assemble.** A test that is compiled but not run is
   not a test.
3. **Content, not timestamps.** Rebuild when bytes change; stop when the
   output is unchanged (early cutoff).
4. **Declare, don't script.** Policies are data checked by one program,
   and ultimately properties of the language.
5. **One copy of each fact.**

### 3.1 Tier 0 — quick wins (days)

| ID | Change | Evidence | Expected effect |
|---|---|---|---|
| Q0 | `[file-id]` gate: prefilter with `grep -rnE` and process only matching lines. (Better: since zero literal sites remain, make the symbolic form the only accepted form and retire the gate.) Same treatment for the `R_X86_64_32` audit: one `readelf` pass + one `awk` join instead of an `awk` per target. | §1.2 | Pre-compile phase 36 s → ~5 s (bounded by the `[no-aml]` scan), measured gate cost 34 s → 0.04 s; audit 7.5 s → ~1 s (est.). |
| Q1 | Rewrite each `*_confine_one` / stray loop to iterate `${__SYM_OWNERS[$sym]}` (actual referencers) instead of `${OBJECTS[@]}`; dedupe the index to distinct (symbol, object) pairs. Keep every gate's message and semantics. | F2, §1.2 | Gate phase ~191 s → a few seconds (est. from the ~580× loop benchmark). Mechanical; verify that each gate still fails on a seeded violation (positive-fixture discipline, `design/testing/positive-fixtures-for-gates.md`). |
| Q2 | Remove `BUILD_SH -nt obj` from `compile-one.sh`; key recompilation on source, compiler and a hash of compile flags. | F3 | `build.sh` edits stop recompiling 1,643 objects. (Compile is cheap, but this also stops a full re-gate.) |
| Q3 | Split the single stamp into scoped stamps: kernel, user, each satellite. A satellite edit runs only that satellite's compile + tests. | F3 | Parser-tier work (the last 24 waves) no longer pays for the kernel gate suite. |
| Q4 | Add `libpdx-volume` / `libpdx-pipeline-rt` to `verify-user-satellites.sh` once they land. Making it incremental is low priority: it measured 0.66 s for 100 modules. | F1, §1.2 | Closes the remaining compile-coverage gap. |
| Q5 | **Stop at success:** tail the serial log and stop QEMU once every expected line has matched (or have test builds write `isa-debug-exit` after the last witness); keep the timeout as a failure bound only. **Boot once, assert many:** for the non-interactive default modes, boot `kernel.elf` once (plus once with `-smp`), check every `expected-*.txt` against that log; build once per push, not once per mode. Keep each mode's name in the report. | F6, §1.3 | Measured: `boot_r10` 10.18 s → ~0.5 s of real work. Push matrix: 140 s of timeouts across 14 boots → ~4 boots of a few seconds each (est.). |
| Q5b | **Activate the push gate:** `git config core.hooksPath .githooks`, done by a checked-in setup script; `build.sh` warns when it is unset. Then fix or file the `TASK POOL BOUNDS FAIL` regression before the next push. | F6 | Restores the project's only regression gate. |
| Q6 | No silent retry: a retry that passes is recorded as a flake (file + count) and surfaced; smoke logs kept under `build/smoke/<mode>.log` instead of `/dev/null`. | F6 | Flakes become visible and fixable; failures carry diagnostics. |
| Q7 | Land or discard: build + verify the Wave 136/137 tree and commit it; triage the 5 stashes; `git worktree prune` the 26 stale worktrees; `cargo clean` the stale `target/debug`. Rule: no verified-but-uncommitted wave older than a day. | F10 | Restores a clean baseline; frees ~114 GB. |
| Q8 | Add a repo `CLAUDE.md`: encoder pitfalls (until T3.4), naming rules, the scope-ladder commands (once they exist), definition of done. | F5, F10 | Conventions reach every agent without manual prompt injection. |

### 3.2 Tier 1 — execute tests, from most local to most global (1–3 weeks)

The scope ladder. Each level runs only on what the change affects, and a
change does not move up until the level below is green.

| Level | Scope | Mechanism | Target latency | Runs |
|---|---|---|---|---|
| **L0** | One file, static | paideia-as diagnostics; per-file lints; (Tier 3: interface + ABI checks) | < 0.1 s | on every save; author agent |
| **L1** | One module, executed | Host-native unit tests of pure functions (below) | < 1 s | author agent, before hand-off |
| **L2** | One library, executed | Property + differential tests on the host against Rust reference crates | seconds | author agent; per commit |
| **L3** | One kernel subsystem | Kernel-linked per-subsystem test-runner ELF booted in QEMU (generalise the compositor pattern) | ~5–10 s | per commit, affected subsystems only |
| **L4** | Whole kernel | One boot, all fingerprint files (Q5); one SMP boot | ~10–20 s | per commit |
| **L5** | Scenarios | Interactive shell, disk, network, release, UEFI — every current opt-in mode | minutes | pre-push for affected areas; all nightly |
| **L6** | Hardware | T14 G4 smokes (`tools/hw/README.md`) | manual | per milestone |

**L1 — host-native execution is feasible today.** paideia-as emits x86-64
SysV ELF objects and the development host is x86-64 Linux, so any
function that executes no privileged instruction and makes no PaideiaOS
syscall can run natively. Demonstrated on 2026-12-13: `libpdx-unicode-tables/src/utf8.pdx`
compiled unchanged, linked with a 20-line `_start` (GNU `as`) and
`ld -static`, run directly — `utf8_is_valid` returned 1 for a valid
buffer and 0 for a truncated sequence, in under a millisecond.

The effect system selects what is host-testable: functions whose rows
are `!{} @{}` or `!{mem} @{}` are pure computation over memory — exactly
the population L1 can run without a kernel. That covers most of the
parser and unicode tiers.

Implementation:

1. `paideia-as test --run` (completing the deferred v0.34 protocol):
   discover `#[test]` items, emit a harness `_start` that calls each,
   reports pass/fail on stdout, exits with a status; link with
   `ld -static`; run. Tests live next to the module
   (`src/foo.pdx` → `tests/foo_test.pdx` or inline).
2. A test that needs a kernel service is not an L1 test; the effect row
   says so, and the harness refuses it with a pointer to L3.

**L2 — property and differential tests.** A Rust test crate links the
`.pdx` objects (already the pattern for `paideia-satellite-runtime`) and
calls them through `extern "sysv64"`. This gives the `.pdx` side what its
own comments say it lacks: real property-based testing (`proptest`, after
QuickCheck — Claessen & Hughes, ICFP 2000) with shrinking. Where a Rust
reference exists (`shell-datalog`, `shell-hm`, `paideia-as-unicode`),
assert agreement on generated inputs (F8). The 7 `proptest_*.pdx`
witness files become real properties.

**L3 — subsystem runners.** Generalise `--compositor-tests` into
`--tests <subsystem>` per `design/testing/kernel-test-runner.md`, and move
test witnesses out of the production `kernel.elf` link (F6).

**Test organisation.** Re-home `tests/r*/` by subsystem
(`tests/<subsystem>/…`), keep the round as metadata. This is what makes
"which tests cover this change" answerable — which Tier 2's test selection
needs.

**Definition of done** becomes: L0–L2 green for every touched library
(executed, not assembled), L3/L4 green for every touched subsystem.
`*_READY` constants are generated from test results.

### 3.3 Tier 2 — hierarchical, content-addressed build (2–6 weeks)

**Component graph.** Each directory that forms a unit (a kernel
subsystem, a satellite library, a user program) gets a small declarative
manifest: sources, dependencies, the policy rules it owns (confinement,
pins), its tests and their level. Three levels of artefact:
object → component archive → image (`kernel.elf`, user ELFs,
satellite ELFs).

**Content-addressed caching with early cutoff.** Every step is keyed by
the hash of its inputs: an object by (source bytes, compiler-binary
hash, flags); a component archive by its objects' hashes; a gate verdict
by (rule, hashes of the objects that reference its symbol); a test result
by (test, hashes of the objects it links). If a step's output hash is
unchanged, nothing downstream re-runs. Because comment and justification
edits already produce identical objects (F3), roughly a third to a half
of edits by line count would stop at the object.

This is the "verifying/constructive traces + early cutoff" design point in
Mokhov, Mitchell & Peyton Jones, *Build Systems à la Carte* (ICFP 2018;
extended in JFP 2020), the model behind Shake and Bazel.

**Binary cache.** The object store lives outside the worktree
(`~/.cache/paideia/cas/`), so the parallel agent worktrees share it: a
fresh worktree builds by lookup. Prebuilt paideia-as binaries are cached
the same way, keyed by submodule commit, so agents never rebuild the
compiler for a commit someone has already built.

**Engine.** Recommended: a small Rust tool, `pdx-build`, in the paideia-as
workspace. It can call the compiler crates in-process and read objects
with the `object` crate (already a dependency), so the symbol index,
confinement checks and pins become in-memory passes rather than 1,643
`objdump` processes and bash loops. It also matches BS-D3's intent to
re-host the orchestrator and the toolchain-lives-with-its-code principle
(BS-D1).

Alternative: generate a Ninja file from the manifests (`restat` gives
early cutoff; Ninja is mature and tiny). Faster to land, but caching
across worktrees and cached gate verdicts would still need custom
wrapping. Reasonable as a stepping stone if `pdx-build` is deferred.

**Migration.** Strangler pattern: `build.sh` keeps working throughout.
(1) Extract the 818 confinement and 591 pin rules from `build.sh` into
manifest data (they are already `(symbol, owners)` and
`(file, signature)` tuples) and check them with `pdx-build check` —
`build.sh` calls it in place of ~9,000 lines. (2) Move compile and link
into `pdx-build`. (3) Move tests and test selection. (4) Retire `build.sh`
to a thin wrapper. Each step is verified by running old and new side by
side until they agree, including on seeded violations.

### 3.4 Tier 3 — language and toolchain (1–3 months, paideia-as side)

These remove the reason the hand-written checks exist.

- **T3.1 Typed module interfaces.** paideia-as extracts each module's
  `pub` signatures into an interface (`.pdxi`, or a section in the
  object). Callers import: `import Enqueue.{runqueue_enqueue}`. The
  compiler checks arity, types, effect rows and capability rows at every
  call site. The interface hash is the dependency key: dependents
  re-check only when an interface changes, not when a body does (as with
  OCaml `.cmi` files). Retires the 591 pins, with real call-site checking
  in place of text matching.
- **T3.2 Declared confinement.** Storage carries its allowed accessors,
  e.g. `confined_to(core/acpi/ec_event)`, or is module-private by default
  with explicit friends. Checked at link time (paideia-as-linker exists).
  Retires the 818 confinement gates and most of `build.sh`. The
  justification prose that today lives beside each gate in `build.sh`
  moves beside the declaration it explains.
- **T3.3 ABI verifier for `unsafe` blocks.** A pass that tracks the stack
  offset through push/pop/`sub rsp`/`add rsp` and checks `rsp % 16 == 0`
  at every `call`; checks that each callee-saved register written
  (rbx, rbp, r12–r15) is restored on every path to `ret`; warns when a
  caller-saved register is read after a call without being redefined.
  This class is ~half of recorded debugger patches (F4). The function
  signature already gives the arity, so register-use of arguments can be
  checked too.
- **T3.4 Encoder pitfall fixes.** Accept `test r,r`; accept 2-operand
  `imul r, imm` as the 3-operand form; accept negative immediates and
  `cmp r,[m]`; make `record` contextual; diagnose `[u8; N]` vs literal
  length; pick a non-colliding scratch (or a clear diagnostic) for
  `and r11, imm64`. Each one deletes a recurring failure class and a
  workaround paragraph from hundreds of justification strings.
- **T3.5 Compiler dev loop.** Add a `dev-opt` profile (opt-level 2, thin
  or no LTO, codegen-units 16, incremental) for day-to-day iteration;
  keep fat LTO for tagged releases. `find-paideia-as.sh` accepts either.
  Switch the 124 `cargo run` test sites to `CARGO_BIN_EXE_paideia-as`;
  link with `lld` via `.cargo/config.toml`; consider fewer, larger
  integration-test binaries. Measure before and after — the current cost
  of a compiler-fix iteration has not been measured here.

### 3.5 Process (in parallel with every tier)

- **Author verifies.** Once L0–L2 exist, the implementing agent runs them
  in the foreground before handing back (seconds — compatible with
  `feedback_no_background_builds.md`, which exists because the build takes
  minutes). Main runs L3/L4; the debugger reviews semantics against the
  design rather than re-deriving register discipline, which T3.3 checks.
- **Scaffolds stay open.** An issue whose body is a scaffold remains open,
  or is closed only with an explicit follow-up issue linked in the
  closing commit. No "real body lands at M4.1" behind a closed issue.
- **One source of truth.** Record magics, error bands, record layouts and
  arities are `pub let` constants or declarations in source. Design docs
  and STATUS refer to them by name; catalogues (the parser's error-band
  table, STATUS rows) are generated. `caps.decl` either becomes
  machine-readable and checked, or is retired.
- **Design docs per decision, not per milestone.** The standing rule that
  every architectural decision is captured under `design/` is unchanged;
  what changes is that facts the source already states are referenced,
  not copied, and justification strings carry intent rather than
  mechanically-checkable facts.
- **Per-wave manifests are generated**, which removes the three files
  every wave currently edits by hand.
- **Opt-in gates are promoted or deleted.** Each of the 25 runs nightly
  (L5); one that stays green for a week joins the default push set for
  its area; one that cannot be made to pass gets an issue or is removed.

---

## 4. Sequencing

1. **Week 1:** Q5b first (activate the hook; resolve the failing
   witness), Q7 (clean baseline), Q0 + Q1 (the two loops that are ~89%
   of build time), Q5 + Q6 (push gate), Q2–Q4 (scoped invalidation),
   Q8 (`CLAUDE.md`). Re-measure §1.2–1.3.
2. **Weeks 1–3:** L1 harness and `paideia-as test --run` on
   `libpdx-unicode-tables`, then `libpdx-pds-parser`; L2 differential
   harness for Datalog and HM; definition of done updated.
3. **Weeks 3–6:** manifest extraction of confinement/pin rules +
   `pdx-build check`; then content-addressed compile with the shared
   cache; then test selection.
4. **Months 2–3:** T3.4 first (cheapest, immediate iteration savings),
   then T3.3, then T3.1 and T3.2 — each retires its corresponding
   manifest rules.

## 5. Metrics to track

Re-measure monthly and record here:

- edit → first feedback, per level (L0–L4)
- no-op, one-file-kernel, one-file-satellite, comment-only build times
- push-gate wall time; QEMU boots per push
- debugger patch rate per wave; share of findings that are ABI-class
- defects found per level (the goal is to move discovery leftward)
- share of satellite modules with executed tests
- count of hand-written pins / confinement rules remaining

### 5.1 Measured

| Metric | Baseline (§1.2–1.3) | 2026-12-13 |
|---|---:|---:|
| No-op build | 0.08 s | 0.03 s |
| One kernel file edited | 195 s | 4.6 s; comment-only 3.7 s (early cutoff) |
| One satellite file edited (incl. its L1 tests) | 180 s | 1.0 s |
| Full rebuild | 256 s | 16 s |
| Push gate (pre-push, all steps) | — | 31 s (9 boots in parallel, one build) |
| L1 gated suites | none | 56 library test files + 385 kernel witnesses, ~4 s; 8 expected failures (boot-order coupling via `host-test: prelude`) |
| Confinement / pin rules in data | 0 / 0 | 13 / 633 (`tools/gates/rules/`); 840 confinement rows replaced by private symbols (T3.2) |
| `build.sh` lines | ~9,000 | 2,036 |
| Opt-in `PAIDEIA_*` gates | 25, unrun | 3 (release, OVMF, hardware); r86/r87 promoted, the rest redundant, SKIP stubs or tracked in #2737/#2738 |
| Call-site effect/capability closure | unchecked | gated; 439 gaps baselined (824 at introduction) |
| T3.3 ABI verifier | none | B1709/B1710/B1711 ratcheted; callee-saved violations 45 -> 4 (trampoline-restored handlers) |
| T3.4 encoder pitfalls | 6 classes | test, imul r,imm, cmp r,[m], negative imm, narrow ALU, keyword labels: all accepted |
| T3.5 compiler edit -> rebuilt `paideia-as` | unmeasured | 1.2 s (dev-opt, incremental) |
| T3.2 WEAK data definitions in the kernel link | 25,957 (268 duplicated names, 20 conflicting) | 0: private data LOCAL, `pub` data GLOBAL |

## 6. Risks and non-goals

- **Gate rewrites can silently weaken a guarantee.** Every gate change in
  Q1 and in the manifest migration must be shown to fail on a seeded
  violation before and after.
- **Host-native tests do not prove kernel behaviour.** L1/L2 cover pure
  computation; anything touching privileged state, interrupts or devices
  stays at L3+.
- **Early cutoff requires deterministic output.** Verified for comment
  and justification edits; must be re-verified if paideia-as starts
  emitting line-number debug info (`paideia-as-dwarf`), e.g. by keeping
  DWARF in a separate, non-keyed artefact.
- **Not proposed:** abandoning the confinement *policies* (they encode
  real security arguments); dropping design documentation; changing the
  kernel's architecture.
