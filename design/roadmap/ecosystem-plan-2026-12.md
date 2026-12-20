# Ecosystem development plan — December 2026

**Status:** Proposed (2026-12-20; challenger pass folded in). Supersedes `MASTER_PLAN.md`
(draft, never executed) and the operational parts of `ECOSYSTEM_STATUS.md` (snapshot 2026-09-23).
**Vantage:** paideia-os `0bdb9640`, paideia-as `v0.43.7`, 47 repositories in the `paideia-os` org.
**Scope:** kernel monorepo, assembler, every satellite. Eight diagnoses, six programs, four
horizons, one loop. §5 changes the loop and needs the user's approval before it applies.

---

## 1. State of development

Measured at the vantage commit. Where a number changes what to do, it is in a table.

### 1.1 Kernel monorepo (paideia-os)

| Measure | Value |
|---|---:|
| `.pdx` source lines under `src/` / files | 809,888 / 1,420 |
| of which `core/drivers` / `core/cap` / `src/user` / `boot` | 179,898 / 163,905 / 124,914 / 60,853 |
| of which `boot/witness` (test harness, linked into every image) | 54,697 |
| `kernel.elf` text | 2.67 MB |
| Design docs under `design/` (files / lines) | 864 / 273,830 |
| Design docs whose status line still says draft, planned or proposed | 161 |
| Commits 2026-08 / 09 / 10 / 11 / 12 | 780 / 298 / 71 / 0 / 134 |
| Open issues | 10 (7 Wave 59 placeholders, 3 T14-only witnesses) |
| Issues closed in 2026-12 | 124 |

Landed since the September snapshot: the semantic-shell arc R119–R141 and R220–R229 (Waves
85–135), the Wave 59 driver and GUI chain D1–D20, G1–G20, I2–I9, the velocity plan tiers 0–3
(December), encrypted PDXB root with `keyd`, the elevate broker, blocking pipes, and the per-task
capability space (`design/capabilities/per-task-cspace.md`, steps 0–6).

What the tracker does not show:

- **Linked but never executed.** Wi-Fi (10.7K lines), Bluetooth (10.1K), Thunderbolt (17.8K),
  Iris Xe display (22.3K) and GPU (15.7K), HDA (7.8K), I²C and GPIO (14.2K), camera, WWAN and TPM
  are compiled into `kernel.elf`. Of the 89 smoke modes only `boot_r104_iris_xe` (probe and skip
  paths) touches any of them; VT-d (`core/iommu`, 3.5K), e1000e and rtl8139 have QEMU models and
  no mode either (`PAIDEIA_NIC` defaults to virtio everywhere). Their witnesses (tb 30, gpu 25,
  wifi 22, hda 17, bt 15, dpy 14) are synthetic L1 tests of parsers and state machines.
- **Closed as skeleton.** 51 files under `core/` carry a "skeleton" justification. The two ring-3
  supervisors (`acpi_supervisor.pdx`, 45 lines; `audio_supervisor.pdx`, 35 lines) answer every
  request with zero bytes and hold only endpoint caps. `kind_interrupt.pdx` returns
  `INVOKE_UNSUPPORTED` from 22 arms (mint, revoke, mask, unmask, rebind, dispatch). `pci_map_bar_uc`
  and `pci_map_bar_wc` return 0. The issues that delivered them are closed.
- **Hardware gate never attempted.** `tests/hw/` does not exist. Every real-hardware entry in the
  retrospectives (R67, R76, R83) is PROVISIONAL. The T14 recipe is complete, and the T14 G4 has
  no chassis UART (`design/hardware/quirks.md:95`); the kernel logs to a 16550 at 0x3F8, so the
  recipe's capture would read nothing.
- **Ring-0 drivers.** The roadmap thesis (`next-wave-synthesis.md` §1) puts every driver in its own
  process. 180K lines of driver code run in the kernel.
- **Test harness in the product.** `boot/witness` (54.7K lines) is linked into every image; the
  kernel link has no `--gc-sections`; release mode flips one klog flag. `core/semterm` (17.4K lines,
  398 public functions) is called only from `tests/kernel/semterm`.
- **Capability kinds by hand.** `core/cap` holds 180 files; per-kind files run 70–206 KB. Sampled:
  `kind_pdxfs_txn.pdx` is 2,699 lines of which ~1,100 are real behaviour and ~22% of function lines
  are accessor boilerplate; `kind_thermal_zone.pdx` is ~42% boilerplate; comments are 23–31%.
- **Stale records.** `STATUS.md` stops at R106 (2026-09-05). `ECOSYSTEM_STATUS.md` is dated
  2026-09-23. `MASTER_PLAN.md` was a draft awaiting an `EXECUTE` that never came. 13
  `#657-SWAPGS-TODO` comments (`idt.pdx`, `ipi/vectors.pdx`, `uart/rx_trampoline.pdx`) refer to an
  issue closed in August.
- **Ratchets, not zero.** `stack-abi-baseline.tsv` 1,389 rows (1,383 of them B1709 misaligned
  calls; 296 in `core/cap`, 192 in `aml`, 123 in `semterm`), `effect-rows-baseline.tsv` 398,
  `stack-abi-satellites.tsv` 65. Data rows: `pins.tsv` 645, `confine.tsv` 48, `forbid.tsv` 35,
  `require.tsv` 31. L1 xfail 8.

### 1.2 Assembler (paideia-as)

| Measure | Value |
|---|---:|
| Rust lines / crates | 381,715 / 39 |
| Largest crates | elaborator 90.6K, cli 47.4K, encoder 40.3K, parser 34.6K, ir 21.3K |
| Shell-language crates (`paideia-as-shell-*`) | ~39K lines |
| Releases 2026-12-13 → 12-18 | v0.40.0 → v0.43.7 (ten tags) |
| Open issues | 22 |

December moved the assembler from "encoder with pitfalls" to "verifier": narrow ALU and keyword
labels (v0.40), callee-saved verifier B1711 (v0.41), strict symbol binding (v0.42, default in
v0.43), aligned calls, parallel-move argument setup, heap-free crypto thunks, RIP-relative ALU.
Compiler edit → rebuilt binary is 1.2 s with the `dev-opt` profile.

Open issues by class:

| Class | Issues |
|---|---|
| Miscompiles and silent acceptance | 1631 (indirect call clobbers r11 argument), 1630 (`@abi("ms")` params 5+ unbound), 1619 (`lea [rip+local]` emits undefined global), 1617 (frame padding vs `push rbp`), 1614 (duplicate `pub let` accepted), 1612 (weak data resolves to a function) |
| Verifier phase 2 | 1611 (callee-saved restore on every path, caller-saved read after call) |
| Crypto conformance | 1604 (ML-DSA-65 verify ACVP vectors) |
| fmt / LSP polish | 1582, 1583, 1584, 1585, 1586 |
| Test-infrastructure debt | 1529, 1530, 1531, 1532 (B7 reactivations), 1550 (boot snapshot baseline), 1603 (unicode acceptance doc) |
| Shell-parser debt | 1507, 1509, 1511 |

`README.md` still says v0.37.0. `STATUS.md` describes Phase 7 self-hosting as in flight; nothing
has moved there since Phase 2's bootstrap record. T3.1 (typed module interfaces) has not started.

### 1.3 Satellites

Fifteen repositories are submodules under `tools/user/`, compiled and L1-tested by the gate.
Three libraries live in the monorepo itself (`libpdx-pds-parser` 77.9K lines, `libpdx-unicode-tables`
6.5K, `libpdx-pipeline-rt` 1.2K).

| Satellite | Version | Last commit | Commits past tag | Open |
|---|---|---|---:|---:|
| cat | v1.2.1 | 2026-12-17 | 1 | 0 |
| cp | v1.4.0 | 2026-12-19 | 0 | 0 |
| doc | v1.0.0 | 2026-09-13 | 0 | 0 |
| libpdx-argv | v1.2.0 | 2026-09-13 | 0 | 0 |
| libpdx-audit | v1.1.1 | 2026-12-18 | 9 | 0 |
| libpdx-elevate | v5.0.0 | 2026-12-19 | 0 | 0 |
| libpdx-volume | v1.7.0 | 2026-12-19 | 0 | 0 |
| mkdir | v1.4.0 | 2026-09-13 | 0 | 0 |
| mkfs.pdxfs | v2.0.0 | 2026-12-19 | 0 | 1 (#26 elevate gate on format) |
| mount.pdxfs | v2.0.0 | 2026-12-19 | 0 | 0 |
| mv | v1.9.0 | 2026-12-19 | 0 | 0 |
| pdxsock | v1.2.2 | 2026-12-18 | 4 | 0 |
| rm | v2.3.0 | 2026-12-19 | 0 | 0 |
| shell | v0.2.0 | 2026-12-17 | 4 | 0 |
| umount.pdxfs | v1.7.0 | 2026-12-19 | 0 | 0 |

Satellites hard-code the kernel interface: 47 `pub let SYS*` constants across 10 files plus a raw
`rax = 115` in `cat/src/pipe_emit.pdx:205`, and no gate row ties any of them to the kernel.

**Thirty repositories sit outside the tree**, last pushed 2026-09-01 … 09-14, before strict
binding, the ABI verifiers, the `pub`-data link rule, the `CS_VIEW` removal and the cspace handle
model: `edit`, `fetch`, `libpdx-cap`, `libpdx-config`, `libpdx-event`, `libpdx-font`, `libpdx-gfx`,
`libpdx-net`, `libpdx-schema-registry`, `libpdx-semantic-pipe`, `libpdx-url`, `line`, `ls`,
`pdxclock`, `pdxcurl`, `pdxdig`, `pdxpaint`, `pdxping`, `pdxterm`, `pdxtrust`, `pdxwatch`, `ping`,
`pkg`, `postui`, `postui-dmesg`, `postui-hex`, `postui-top`, `remote`, `svc-compositor`, `svc-wm`.
Nothing builds them. Several are scaffolds (`edit` 4 files, `fetch` 1, `ping` 1, `remote` 4);
several duplicate in-tree code that moved on without them (`svc-compositor` against
`src/user/compositor`, 38.9K lines; `remote` against `core/svc/remote_*`, 5.8K lines with
ML-KEM-768; `postui` against `src/user/postui-desktop`); several duplicate each other
(`ping`/`pdxping`, `fetch`/`pdxcurl`). Assume none compiles today.

**Duplicates in the tree.** The image ships `src/user/{cat,cp,mv,mkdir,rm}.pdx` (260–520 lines
each) while satellites of the same names (2–5K lines each, released this week) are compiled but not
seeded. Four shells exist: `src/user/shell.pdx` + `dispatch.pdx` + `builtins.pdx` (ships as
`/bin/sh`), the `shell` satellite (16.5K lines, not shipped), `core/shell` + `core/semterm` in the
kernel (24.6K lines), and the Rust `paideia-as-shell-*` reference (39K lines). `src/user/ime`
(12.4K) and `src/user/a11y` (8.4K) exist while the G18 and G19 placeholders for them stay open.

### 1.4 Verification and process

| Level | Coverage today | Time |
|---|---|---:|
| L1 host-native | 56 library test files + 385 kernel witnesses, 8 xfail | ~4 s |
| L2 differential (Rust oracle) | 20 files: unicode, cspace, cap gen, pdxb crypto and signature, pipeline frames, codecs, completion, sched | seconds |
| QEMU smoke | 89 modes; 22 in the push gate (≈28 boots after sequence modes expand) | ≈ 31 s |
| Fuzzing | `tests/fuzz`: AML only, last touched August | — |
| Crash consistency | none (no power-loss or torn-write test for PDXB) | — |
| Hardware | none | — |

Not in the gate: `boot_r119_shell_fd_hygiene`, `boot_r228_shell_tab`, `cspace_probe`, `ksvc_tiers`,
the five `keyd_*` modes, `pdxb_vfs_bridge_root`, and every mode added in P3 and P4 below.

Process rules in force: softarch implements → main builds → debugger adversarially verifies every
iteration → main rebuilds → commit; sub-agents never run `build.sh` or smokes; worktree verify
pattern for parallel landings; compact commits; one `Closes #N.` per issue. Builds and smokes run
on main only, so parallel streams queue there.

---

## 2. Diagnosis

Eight structural problems. Every program item in §3 answers one of them.

- **D1 Verification stops at the QEMU boundary, and the tracker says otherwise.** ~110K lines of
  hardware-only driver code have never executed; closed issues delivered skeletons that return
  unsupported. The risk is not that the code is wrong but that nobody can know.
- **D2 Four copies of everything.** Shells, tools, shell-language implementations, status files,
  the 30 outside repos, the 161 draft design docs. Each copy costs every later reader
  (F9 in `development-velocity-analysis.md`) and drifts silently.
- **D3 The kernel is a monolith by mass.** 180K driver lines in ring 0 against a userspace-driver
  thesis, 164K lines of hand-written capability kinds, a 2.67 MB text. The capability discipline
  the project exists for is enforced by hundreds of gate rows instead of by structure.
- **D4 The assembler accepts wrong programs.** Six open miscompile or silent-acceptance issues and
  one verifier phase pending. Each miscompile class costs debugger iterations across every repo.
  The 1,389 stack-ABI rows are a separate, source-side debt that #1617 may partly explain.
- **D5 The security thesis is design-only.** 12 of 20 `design/security/` docs are Draft v0.1;
  firmware-manifest verification is a seam with no body; ML-DSA signs only PDXB superblocks; ACVP
  verify vectors are open; the docs say ML-KEM-1024 and the code says ML-KEM-768. Identity, keyd
  and block crypto are real. No parser of untrusted input (TCP, DNS, ELF, PDXB, remote handshake)
  is fuzzed; no crash-consistency test exists for the encrypted root.
- **D6 The daily-use surface is stranded or missing.** Editor, pkg, TLS, network clients exist as
  repos nobody builds, some of them scaffolds. Admitting them is new development, not integration.
- **D7 The test harness and the product are one image.** 54.7K lines of boot witnesses, dead
  `semterm`, and every hardware driver are in every `kernel.elf`; there is no profile mechanism, so
  nothing can be left out and goldens assert the skip lines of drivers that never run.
- **D8 The kernel interface is not a declared artifact.** Satellites copy syscall numbers, kinds and
  error bands by hand; the cspace migration changed the interface under thirty repos and nothing
  detected it. This, not the miscompiles, is what keeps the outside repos out.

---

## 3. Programs

Each program names its repos, its exit criteria, and the issues to file. Exit criteria are
executed tests or generated facts, never prose.

### P1 — Truth and consolidation (D2, D8)

1. **Generated status.** A script under `tools/dev/` emits `STATUS.md`'s round table and the three
   `ECOSYSTEM_STATUS.md` tables (`ECOTABLE` shape: libraries, tools, dependency-impact matrix) from
   `git`, the submodule manifests, `modes.tsv` and the gate rule counts. The push gate checks only
   the fields derivable from git, so an offline push still works; issue counts are refreshed by
   `ECOTABLE` and not gated. `MASTER_PLAN.md` carries a supersession header.
2. **Kernel interface module.** One generated `.pdx` module (syscall numbers, `KIND_*`, error bands,
   `cspace_op`/`cap_grant` op codes) emitted from the kernel's `pub let` tables and imported by every
   satellite; a gate row fails a satellite that defines its own `SYS*` constant. This is the first
   admission requirement for P5 and the first consumer of P2.3's interface files.
3. **One shell.** Measure, don't argue: list the builtins, pipeline forms and smoke modes each
   shell passes. Expected outcome: `src/user/shell.pdx` keeps shipping; the `shell` satellite is
   archived or reduced to what the in-tree shell lacks; `core/shell` and `core/semterm` either gain
   a smoke each or leave the kernel (P3.6). The Rust crates stay as the L2 oracle for
   `libpdx-pds-parser` (F8 remedy), wired through `tools/l2/`.
4. **One of each tool.** Seed the satellite `cat`, `cp`, `mv`, `mkdir`, `rm` and delete the in-tree
   copies, each only after the satellite passes the in-tree one's smoke lines, with
   `boot_r119_shell_fd_hygiene`, `boot_r228_shell_tab` and `boot_r86_relative_path` added to the gate
   first. `ls` moves out to its repo the same way, or that repo is archived.
5. **Triage the 30 outside repos**, in this order: (a) superseded by in-tree code → archived with a
   pointer (`svc-compositor`, `remote`, `postui`, and the `ping`/`fetch` duplicates); (b) scaffold →
   archived, design doc kept, issue filed as new development under P5; (c) real → admitted under P5
   as a submodule, compiling under v0.43 with the P1.2 module, L1-covered, tagged. Target: zero
   org repos outside the tree or the archive.
6. **Design-doc status sweep.** Each of the 161 draft/planned/proposed docs gets one of three
   headers: landed (commit), superseded (successor), or open (issue). A gate row refuses a new
   design doc without a status line. Includes the 20 under `design/security/` (P6.3).
7. **Version discipline.** Tag `libpdx-audit`, `pdxsock`, `shell`, `cat` at their heads; a gate row
   fails when a submodule's `CHANGELOG` top entry is not its tag.
8. Delete the 13 stale `#657-SWAPGS-TODO` comments.

Exit: status files generated and gated; satellites import the interface module; one shell and one
tool of each name ship; outside-repo count 0; draft-doc count 0; every submodule at a tag.

### P2 — Toolchain soundness (D4)

Repo: paideia-as, then bumps into paideia-os and every satellite.

1. **Miscompiles first**, one release each, with a reject-corpus fixture per issue: 1617 first
   (frame padding; then re-measure `stack-abi-baseline.tsv`, which it may shrink by hundreds of
   rows), then 1631, 1630, 1619, 1614, 1612. Each fix is followed by a paideia-os rebuild under the
   new binary and a sweep for sites the old behaviour hid.
2. **ABI verifier phase 2** (1611): callee-saved restore on every path, caller-saved read after
   call, as new ratchets. Separately, a **source sweep** retires the B1709 rows directory by
   directory (`core/cap` 296, `aml` 192, `semterm` 123 first; `semterm`'s vanish with P3.6) and
   `stack-abi-satellites.tsv` (65). The baselines are deleted, not shrunk, at the end.
3. **Typed module interfaces** (T3.1 of the velocity plan). The compiler emits each module's `pub`
   signatures, effect rows and capability rows as an interface; `import M.{f}` checks arity, types
   and rows at the call site; the interface hash is the dependency key. Retires `pins.tsv` (645
   rows), `effect-rows-baseline.tsv` (398) and most of `require.tsv`. Three slices, each behind a
   flag with the paideia-os tree compiling identically before the flag flips: emit and hash; import
   checking; flag default on and rule retirement.
4. **Declared confinement** (T3.2 remainder): `confine.tsv` (48 rows) and `forbid.tsv` (35) become
   attributes on the declaration they protect.
5. **Test debt**: 1529–1532 reactivations, 1550 snapshot baseline. The workspace is green at every
   tag or the tag is not cut.
6. **Crypto conformance**: 1604 ACVP ML-DSA-65 verify vectors; SLH-DSA verify vectors the same way.
   Unblocks P6.1.
7. **Park fmt/LSP polish** (1582–1586) in a milestone with no date unless P5's editor adopts the
   LSP; keep the tests green.
8. **Records**: README version line generated from `Cargo.toml`; `STATUS.md` rewritten to the
   present; self-hosting listed as not pursued until the OS is a daily driver.

Exit: zero open miscompile issues; baselines deleted; pins and effect-row rules replaced by
interface checks; cargo workspace green at HEAD.

### P3 — Kernel architecture (D3, D7)

0. **Driver substrate, for real.** Before any driver moves: `KIND_INTERRUPT` mint/mask/unmask/
   rebind with delivery through a notification cap (its 22 `INVOKE_UNSUPPORTED` arms become bodies);
   a user BAR-map operation (`pci_map_bar_uc`/`_wc` bodies, UC and WC mappings into the caller's
   address space); `KIND_DMA_DOMAIN` bound to a VT-d domain, smoked under `-device intel-iommu`
   (`boot_iommu_domain`, the first mode to use `core/iommu`). Acceptance: an L1 witness per
   operation and the two smokes.
1. **Userspace driver pilot: virtio_net alone.** Driver process holds `KIND_INTERRUPT`,
   `KIND_DMA_DOMAIN` and its BAR caps; the kernel keeps only the L2 dispatch seam
   (`nic_dispatch`). Acceptance: `boot_r91_nic`, `boot_r93_udp_dns`, `boot_net_smoke` unchanged,
   round-trip latency measured before and after, regression over 2× blocks the landing. The ring-0
   body is deleted at landing. NVMe (`boot_r52`–`r55`, pdxb trio) and xHCI (`boot_r113_m8_kbd_qemu`)
   follow in H3, each the same way. e1000e stays in ring 0 until after the hardware day (P4.0
   depends on it).
2. **Generated capability kinds.** Describe each kind's row layout, rights mask, invoke table and
   revoke hook in one TSV row (the shape `cspace-row-values.tsv` already uses) and generate the
   boilerplate; hand-written bodies remain for behaviour. Pilot on three kinds (`kind_thermal_zone`,
   `kind_battery`, `kind_gpio_line`); acceptance per kind is unchanged witnesses and goldens plus an
   objdump diff of every regenerated function (new tool; the canary gate checks byte patterns, not
   whole functions). Realistic target: a 30–40% cut of `core/cap`, and the 296 stack-ABI rows in it
   retired by generation.
3. **Build profiles.** `PAIDEIA_PROFILE=test|product|t14`: `product` omits `boot/witness`,
   `semterm`, and every driver without a smoke; `t14` adds the hardware-gated drivers; `test` is
   today's image. Requires P3.6 first so that the witnesses and `kernel_main` stop calling drivers
   directly. Goldens become per-profile. Drivers return to `product` one at a time as P4 gives
   each a smoke.
4. **IPC: finish what the design says.** `design/ipc/wait-free-dataflow.md` is Draft v0.1 and
   `slot_cap.pdx` is its only trace in `core/ipc`. Either land the SPSC slot discipline with an L2
   model (the `sched_wait_model.rs` pattern) and a smoke, or mark the doc superseded by the IPC v2
   endpoint model that shipped. The README's deadlock-freedom claim depends on which.
5. **SMP contention smoke.** Run the pipeline modes and the pdxb trio with `-smp 4` in one gate
   mode so every later change is checked under contention.
6. **Test/product image split.** Witnesses register through a table the profile selects, the
   kernel link gains `--gc-sections` with a size canary, `semterm` is deleted or moved to a
   satellite, and the 54.7K witness lines leave the product image. This is the mechanism P3.3
   builds on.

Exit: driver substrate with bodies and smokes; virtio_net in ring 3 with unchanged smokes;
three kinds generated with byte-level evidence; three profiles; IPC design and implementation
agree; SMP mode in the gate; product image without witnesses.

### P4 — Hardware reality (D1)

0. **A console the T14 can emit.** UDP netconsole over the i219 (e1000e) with the klog ring
   mirrored at boot, proven in QEMU with `PAIDEIA_NIC=e1000e` (`boot_netconsole`), plus the
   framebuffer console as fallback. `tools/hw/capture-t14-boot.sh` writes to `tests/hw/` (today
   `build/mvp/`). Without this the hardware day records nothing.
1. **QEMU models first.** One mode each for devices with a model and no smoke: `e1000e` and
   `rtl8139` (NIC variants of `boot_r91_nic`), `intel-iommu` (P3.0), `intel-hda` (7.8K lines),
   `ahci` + `ide-hd` (4.9K), `qemu-xhci` + `usb-storage` (`usb/msc`, 1.1K), `tpm-tis` with swtpm
   (1.1K), `virtio-gpu` beyond the probe. Promoted into the gate when green for a week.
2. **Hardware day.** Operator session on the T14 recipe with P4.0's console; the log lands in
   `tests/hw/`, scored per `design/hardware/t14-real-hw-smoke-scope.md`. Issues 2418–2420 close
   here. Every PROVISIONAL retrospective entry becomes CONFIRMED or an open issue.
3. **Hardware-gated drivers** (Wi-Fi, BT, TB, camera, WWAN, Iris Xe) stay in the `t14` profile
   until the hardware day gives each a captured fingerprint. Placeholders 2534–2537, 2555–2557
   remain their tickets.
4. **MMIO replay harness** for what QEMU cannot emulate: an L1 shim replaying captured traces
   under the driver's state machine, only for drivers whose fingerprint exists.
5. **Gate budget.** P3 and P4 add ~17 modes to a 22-mode gate. Add path-based smoke selection
   (the `l1-select.py` idea for modes: a mode runs when a file it depends on changed) and a nightly
   set for the rest; the gate stays under two minutes.

Exit: every driver in the `product` profile has a smoke; `tests/hw/` holds one fingerprint per
driver in the `t14` profile; no PROVISIONAL entries; gate under two minutes.

### P5 — Daily-use surface (D6)

The daily-driver definition: boot the T14 to a login on content-addressed identity, open a shell
with typed pipes on an encrypted persistent home, edit a file, install a package, fetch a page over
TLS, and do the same in a graphical terminal.

0. **Binaries from the volume, not the kernel.** `bin_seeds.pdx` is 2,705 lines, ~136 copied
   lines per seed, and every seed grows `kernel.elf`. Make seeding table-driven now; then install
   admitted tools onto the PDXB image at build time and run them from the pivoted root
   (`pdxb_vfs_bridge_root` and `keyd_enc_root_pivot` already pivot). `pkg` needs this path anyway;
   the T1 sealed-`/bin` tier from `per-task-cspace.md` extends to the volume's `/bin` with P6.1's
   signature check.

Admission (P1.5 class c) or new development (class b), in dependency order; effort is new
development unless the repo compiles under P1.2 on first try:

| Step | Repos | Depends on | Acceptance smoke |
|---|---|---|---|
| 1 | `libpdx-cap`, `libpdx-config`, `libpdx-semantic-pipe`, `libpdx-schema-registry` | P1.2, P2.1 | satellite L1 + one consumer |
| 2 | `ls`, `line`, `edit` (scaffold: new development) | 1 | `boot_edit_roundtrip`: edit, save, cat |
| 3 | `libpdx-url`, `libpdx-net`: TCP/UDP, DNS, TLS 1.3 with hybrid KEM (this is P6.2; one work item) | P6.2 | `boot_r72_tcp_echo` extended; `boot_tls_echo` against a host responder |
| 4 | `pdxdig`, `pdxsock`, `pdxcurl`, `pdxtrust`; `pdxping` (archive `ping`, `fetch`) | 3 | `boot_fetch_https` |
| 5 | `pkg` | 3, P5.0, P6.1 | `boot_pkg_install`: install, run, remove |
| 6 | graphical session on `src/user/compositor` (archive `svc-compositor`): `svc-wm`, `pdxterm`, `libpdx-gfx`, `libpdx-font`, `libpdx-event`, `pdxclock`, `pdxpaint`, `pdxwatch` | virtio-gpu (`boot_r103`), input (`boot_r113_m8_kbd_qemu`) | `boot_gui_session`: compositor, wm, pdxterm running `/bin/sh` |
| 7 | `postui-top`, `postui-dmesg`, `postui-hex`, `doc` on `src/user/postui-desktop` (archive `postui`) | 2 | one smoke each |
| 8 | remote shell on `core/svc/remote_*` (archive `remote`) | 3, P6.2 | `boot_remote_echo` |

Each admitted repo: compiles under current paideia-as with the interface module, L1 tests executed
by the gate, tagged, installed on the volume (P5.0), one smoke mode.

Exit: the eight acceptance smokes in the gate; the daily-driver sentence executed on QEMU, then on
the T14 (P4.2).

### P6 — Security thesis closure (D5)

1. **Firmware, `/bin` and package signatures.** Give `fw_manifest_verify_signature` a body: hybrid
   Ed25519 + ML-DSA-65 AND-verify, the `.pdx` ML-DSA verify validated by P2.6's ACVP vectors. The
   same verifier checks T1 `/bin` admission (kernel seeds now, volume `/bin` after P5.0), then `pkg`
   manifests.
2. **Transport.** TLS 1.3 in `libpdx-net` with a hybrid X25519 + ML-KEM key share; the remote
   shell on the same handshake. L2 vectors against the Rust crypto crates. One work item with P5.3.
3. **Decide the KEM size and the TLS identity model, then land the docs.** `tls-config.md` TLS-D2
   and `pq-trust-root.md` PQ-Q6 say ML-KEM-1024; `paideia-as-crypto` and `core/svc/remote_*`
   implement ML-KEM-768; `tls-config.md` §4 uses certificates while `libpdx-net`'s README says raw
   public keys. This plan proposes ML-KEM-768 and raw public keys (both are what exists; 768 is
   NIST level 3 and matches ML-DSA-65) and records the supersession in both docs. Then every
   Draft v0.1 under `design/security/` (12 of 20) leaves draft with a commit or an issue. Secure
   Boot acceptance: `boot_uefi_ovmf` with Secure Boot enabled and a PE-signed image.
4. **Escalation smoke.** One gate mode that attempts each ring-3 escalation shape the December
   debugger passes found (cap row literal, ownerless row, handle reuse after generation bump, IPC
   MOVE replay, second receiver on an endpoint, broker handle exhaustion) and expects refusal.
   Cheap, and the bugs are fresh: H0.
5. **Security drafts audit** is P1.6's `design/security/` slice.
6. **Fuzzing and crash consistency.** L2 proptest fuzzers for every ring-0 parser of untrusted
   input: TCP and DNS (`core/net`), the ELF loader, the PDXB on-disk format, the remote handshake,
   AML (extend `tests/fuzz`). A smoke that kills QEMU mid-write, then fscks and remounts the
   encrypted root (the `boot_r55` phase1/phase2 shape). Nothing is called a daily driver before
   these pass.

Exit: PQ hybrid signatures verified in the kernel for firmware, `/bin` and packages; TLS and
remote on hybrid KEM; no Draft v0.1 under `design/security/`; escalation, fuzz and crash smokes in
the gate.

---

## 4. Horizons and sequencing

| Horizon | Window | Kernel stream (one at a time) | Compiler stream | Satellite stream (worktrees) | Other |
|---|---|---|---|---|---|
| H0 | weeks 1–2 | P1.8, P6.4, P3.6 start | P2.1 (1617 first), P2.5, P2.6, P2.8 | P1.7 tags, P1.1 generator | P1.6 doc sweep begins |
| H1 | weeks 3–8 | P3.6, P3.0, P4.0, P4.1 modes, P1.3–P1.4, P5.0 | P2.2 verifier, P2.3 slice 1 | P1.2 interface module, P1.5 triage, P5.1 | P6.1, P1.6 |
| H2 | months 3–5 | P3.3 profiles, P3.1 virtio_net, P3.2 pilot, P3.4, P3.5, P4.5 | P2.3 slices 2–3, P2.4 | P5.2, P5.3/P6.2, P5.4, P5.5 | P4.2 hardware day, P6.3, P6.6 |
| H3 | months 6+ | NVMe and xHCI to ring 3, P4.3–P4.4 | P2.7 if adopted | P5.6, P5.7, P5.8 | — |

Critical paths:

1. **P1.2 interface module → P2.3 typed interfaces → P5 admissions.** Nothing outside the tree is
   admitted until the kernel interface is a declared, checked artifact; mass admission before P2.3
   repeats the drift that stranded the thirty repos.
2. **P3.6 split → P3.3 profiles → P4.1 smokes → P3.0 substrate → P3.1 pilot.** The image cannot be
   honest about what it verifies until witnesses and drivers are selectable, and no driver moves to
   ring 3 before interrupts, BAR mapping and DMA domains have bodies.
3. **P4.0 console → P4.2 hardware day → P4.3 gated drivers.** Operator time; nothing else blocks on
   it except the hardware-gated drivers and P5.6 on a real GPU.

Work-in-progress limit: one kernel-touching stream (P1.3–P1.4, P3, P4.1 all edit `kernel_main`,
`bin_seeds.pdx`, `build-user.sh`, `modes.tsv` and the goldens), one compiler stream (every bump
rebuilds everything), satellite admissions one agent per repo in worktrees. Capacity note: commits
fell from 780 in August to 71 in October and 0 in November; the horizons assume December's tempo
(134 commits, 124 issues closed in 20 days), and slip proportionally otherwise.

---

## 5. The loop (proposal; needs the user's approval)

The standing shape stays: softarch implements without building → main builds → debugger
adversarially verifies every iteration → main rebuilds → commit and push. Three additions:

1. **Author verifies L0–L2 before hand-back.** L1 and L2 take seconds; the implementing agent runs
   them in the foreground. Main runs smokes and the gate. The debugger still verifies everything
   adversarially; the verifiers simply make register discipline a thing it confirms rather than
   discovers.
2. **Definition of done** for every issue: an executed test at the lowest level that can refute the
   change; a smoke if the kernel can see it; the design doc's status line updated; the satellite
   tagged; one `Closes #N.` per issue; an issue closed on a skeleton or a stub is reopened. A gate
   row counts "skeleton" and "stub" justifications and may only shrink.
3. **Wave filing.** Each program item becomes an umbrella issue at horizon open; sub-issues are
   filed just in time at wave kickoff (the Q10=A discipline from `persistent-home-wave.md`). Bulk
   placeholder filing is not repeated.

---

## 6. Metrics

Re-measured monthly by the P1.1 generator and recorded in the generated status:

| Metric | 2026-12-20 | Target |
|---|---:|---:|
| Org repos outside tree or archive | 30 | 0 |
| Shells / duplicate tools shipped | 4 / 5 | 1 / 0 |
| Design docs in draft/planned/proposed | 161 | 0 |
| Submodules past their tag | 4 | 0 |
| Satellites defining their own `SYS*` constants | 10 files | 0 |
| Open miscompile issues | 6 | 0 |
| Stack-ABI baseline rows (kernel + satellites) | 1,389 + 65 | 0 (deleted) |
| Effect-row baseline rows | 398 | 0 (interface-checked) |
| Pin / require / confine / forbid data rows | 645 / 31 / 48 / 35 | interface-checked |
| Files with "skeleton" justifications under `core/` | 51 | 0 |
| Driver lines in ring 0 | 179,898 | < 100,000 |
| `core/cap` lines | 163,905 | < 110,000 |
| Witness lines in the product image | 54,697 | 0 |
| Drivers in the product profile without a smoke | 11 | 0 |
| Smoke modes in gate / total; gate wall time | 22 / 89; 31 s | selected by path; < 120 s |
| Hardware fingerprints in `tests/hw/` | 0 | one per `t14`-profile driver |
| Daily-driver acceptance smokes in gate | 0 of 8 | 8 |
| `design/security/` docs at Draft v0.1 | 12 of 20 | 0 |
| Fuzzed ring-0 parsers of untrusted input | 1 of 6 | 6 |

---

## 7. Risks

- **Admission finds the outside repos unsalvageable.** Expected for several. P1.5 makes archiving
  a success outcome; the design doc survives and the work is re-estimated as new development.
- **Generated kinds change behaviour.** P3.2 regenerates nothing without an objdump diff of every
  affected function and unchanged witnesses and goldens; three kinds before any more.
- **Userspace drivers cost latency.** P3.1 measures before and after; a regression over 2× blocks
  the landing until the IPC path is fixed, not the driver.
- **Typed interfaces (P2.3) are the largest compiler change since records.** Three slices, each
  behind a flag, each with the paideia-os tree compiling identically before the flag flips.
- **The hardware day records nothing.** P4.0 exists for this; it is proven in QEMU first.
- **Hardware day slips.** Operator time. P3.3 makes the wait visible; only P4.3–P4.4 and P5.6 on
  a real GPU block on it.
- **Consolidation deletes something a smoke depended on.** P1.3 and P1.4 delete only after the
  replacement passes the same smoke lines and the shell modes are in the gate.
- **The gate grows past what a push can bear.** P4.5 path-based selection and a nightly set keep
  it under two minutes; a mode outside the gate is run nightly or deleted, never merely kept.
- **One kernel stream is slow.** It is still faster than four agents queued on main's build and
  smokes, which is today's situation.

---

## 8. Issues filed at H0 open (2026-12-20)

Umbrellas, one per program item; sub-issues at wave kickoff.

| Item | Issue | Item | Issue | Item | Issue |
|---|---|---|---|---|---|
| P1.1 | #2813 | P3.0 | #2822 | P5.1 | #2835 |
| P1.2 | #2814 | P3.1 | #2823 | P5.2 | #2836 |
| P1.3 | #2815 | P3.2 | #2824 | P5.3/P6.2 | #2837 |
| P1.4 | #2816 | P3.3 | #2825 | P5.4 | #2838 |
| P1.5 | #2817 | P3.4 | #2826 | P5.5 | #2839 |
| P1.6 | #2818 | P3.5 | #2827 | P5.6 | #2840 |
| P1.7 | #2819 | P3.6 | #2828 | P5.7 | #2841 |
| P1.8 | #2820 | P4.0 | #2829 | P5.8 | #2842 |
| P2 sweep | #2821 | P4.1 | #2830 | P6.1 | #2843 |
| P2.3 | paideia-as#1634 (slices #1635–#1637) | P4.2 | #2831 | P6.3 | #2844 |
| P2.4 | paideia-as#1638 | P4.4 | #2832 | P6.4 | #2845 |
| P2.6b | paideia-as#1639 | P4.5 | #2833 | P6.6a | #2846 |
| P2.8 | paideia-as#1640 | P5.0 | #2834 | P6.6b | #2847 |

Pre-existing paideia-as issues carry `program:P2`: 1617, 1631, 1630, 1619, 1614, 1612, 1611, 1604, 1529–1532, 1550.

- P1: generated STATUS/ECOTABLE; kernel interface module + satellite gate; one shell; one tool per
  name; outside-repo triage (one per repo, 30); design-doc status sweep; satellite tag gate; SWAPGS
  comments.
- P2 (paideia-as): 1617, 1631, 1630, 1619, 1614, 1612 already filed; 1611; typed module interfaces
  (three slices); declared confinement; 1529–1532, 1550 already filed; README/STATUS rewrite.
  paideia-os: B1709 source sweep per directory; baseline deletion.
- P3: driver substrate (interrupt, BAR map, DMA domain + iommu smoke); ring-3 virtio_net; generated
  kinds pilot (three kinds + objdump-diff tool); build profiles; wait-free dataflow decision; SMP
  contention mode; test/product image split.
- P4: netconsole + capture path; eight QEMU-model modes; hardware day (operator); MMIO replay
  harness; smoke selection and nightly set.
- P5: table-driven seeding then volume install; eight admission or development steps, one
  umbrella each.
- P6: firmware/seed/package verify; TLS hybrid KEM (joint with P5.3); KEM size and identity-model
  decision + security docs out of draft; escalation smoke; fuzzers; crash-consistency smoke.

Sources: `design/infrastructure/development-velocity-analysis.md`,
`design/roadmap/next-wave-synthesis.md`, `design/roadmap/post-r60-daily-use-roadmap.md`,
`design/roadmap/persistent-home-wave.md`, `design/terminal/semantic-shell-materialization-plan.md`,
`design/graphics/r113-gpu-native-gui.md`, `design/hardware/t14-g4-first-boot.md`,
`design/hardware/quirks.md`, `design/security/{tls-config,pq-trust-root}.md`,
`design/library-status.md`, `MASTER_PLAN.md`, `ECOSYSTEM_STATUS.md`, `STATUS.md`,
`tools/paideia-as/{CHANGELOG,STATUS,README}.md`, `tools/paideia-as/design/paideia-as-debt-catalog.md`,
the issue trackers of all 47 repositories, the measurements in §1, and a challenger review of the
first draft (15 findings, all folded in).
