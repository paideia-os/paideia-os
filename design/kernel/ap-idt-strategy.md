# AP-side descriptor tables: shared IDT + per-CPU TSS (R87, #1964)

## Decision

**Shared IDT, shared GDT, per-CPU TSS.** Every logical CPU (the BSP and up to
`ApLaunch.AP_BOOT_MAX` APs, `Percpu.MAX_CPUS` in all) loads its *own* IDTR and GDTR via its own
`lidt`/`lgdt`, but both point at the *same* underlying tables in memory
(`Idt._idt_storage` / `Idt._idt_descriptor`, `Gdt._gdt_new` /
`Gdt._gdt_ptr`). Only the Task Register (TR) — and the TSS it points at —
is genuinely per-CPU: each AP gets its own 104-byte TSS (`ApTss._ap_tss`,
one per AP record) and its own three IST stacks, installed via a
GDT descriptor pair per AP (slots 8 + 2k, selector 0x40 + 0x10k for cpu_idx k + 1; `Gdt.GDT_SLOTS`).

Rationale:

- **IDT**: 256 gates, all pointing at the same trampolines
  (`trampoline_vec32`, `_ipi_trampoline_f0/f1/f2`, exception trampolines).
  There is nothing CPU-specific in a gate itself — the CPU-specific part
  of "which stack do I land on" is carried by IST indices (per-gate,
  shared) resolving against the *current* TSS (per-CPU). One 4 KiB table
  shared read-only across CPUs costs nothing extra per CPU and avoids
  4x the bookkeeping of rebuilding it per AP.
- **GDT**: segmentation is vestigial in long mode (bases/limits are
  ignored for code/data segments), so there is no reason for per-CPU
  code/data descriptors. The *only* per-CPU necessity is the TSS
  descriptor, because a TSS descriptor's "busy" bit is flipped by `ltr`
  and a second CPU cannot `ltr` an already-busy descriptor — so each CPU
  needs its own descriptor slot even though they can live in the same
  table.
- **TSS**: RSP0 and IST1..3 are inherently per-CPU state (they name a
  physical stack this exact core will push onto). Sharing a TSS across
  CPUs is not an optimization, it is a race: two CPUs simultaneously
  taking a ring transition would push onto the *same* stack.

## Why per-CPU IST stacks are not optional

The shared IDT already carries nonzero IST indices for vectors 8 (#DF,
IST1), 2 (#NMI, IST2), 14 (#PF, IST3), 18 (#MC, IST3) —
`Idt.idt_apply_ist_fields`, unchanged by this round. Per the SDM (Vol 3A
§7.7), a nonzero IST field in a gate is a hard instruction to the CPU:
"switch RSP to IST\<n> of the *currently loaded* TSS" — this is not
conditional on the TSS's own IST fields being non-null. Concretely: the
instant `lidt` is executed on an AP (making this shared IDT reachable via
that AP's IDTR), any subsequent NMI/#MC/#PF/#DF on that AP **must** find
a valid, non-null IST1/2/3 in whatever TSS that AP's TR currently names,
or the CPU pushes onto address 0 and triple-faults. Since NMI is
non-maskable (bypasses `cli`), this is not a theoretical corner: it is
the very next instruction boundary after `lidt`.

Consequence for ordering in `ap_desc_tables_install`
(`core/smp/ap_tss.pdx`): **`ltr` (with a fully-populated, non-null-IST
TSS) must complete before `lidt`.** This round's AP bring-up sequence is
lgdt → CS/SS reload → ap_tss_install (zero TSS, RSP0, IST1..3, GDT
descriptor, ltr) → lidt → fingerprint. Reversing the last two would
reopen exactly the triple-fault class the pre-R87 `cli`-only design
accepted as "no IDT loaded, so no gate to speak of."

Storage cost: 3 ISTs × `AP_STACK_BYTES` per AP record (48 KiB each), plus a 104 B
TSS = negligible. Not shared with the BSP's own `Ist._ist1/2/3_stack` —
sharing would reintroduce the exact NMI-mid-write race per-CPU IST
stacks exist to avoid.

## CS/SS reload after `lgdt`

The AP enters `_ap_entry` running under the trampoline's own low-memory
GDT with CS = 0x18 (a valid code64 descriptor *there*). After this AP's
own `lgdt` repoints its GDTR at the shared kernel GDT, selector 0x18 in
*that* table is slot 3 — reserved, all-zero. CS's hidden descriptor
cache is not re-validated by `lgdt` itself, so ordinary execution
continues unaffected — but the first `iretq` this AP ever takes (e.g. a
future timer tick, once a later round enables `sti`) would re-fetch CS's
descriptor from the *now-current* GDT to restore it, and find a null
descriptor: #GP.

Fix: reuse the same same-privilege-`iretq`-to-self trick
`Gdt.gdt_install` already uses on the BSP after its own `lgdt`
(`#661-followup`), parameterized per-AP so concurrent APs (which *can*
be mid-bring-up simultaneously — `ap_launch.pdx` does not wait for one
AP to finish `_ap_entry` before SIPI-ing the next) do not race a shared
scratch frame. `ApTss.ap_gdt_cs_reload(cpu_idx)` builds a 5-slot iretq
frame in a per-AP slice of `_ap_gdt_reload_frame` (RIP = the *caller's*
return address, CS = 0x08, RFLAGS = current, RSP = current, SS = 0x10)
and `iretq`s to the shared, stateless `Gdt._gdt_reload_land` (`ret`) —
from the caller's perspective this is indistinguishable from an ordinary
`call`/`ret`, with CS/SS freshly validated as a side effect.

## LAPIC base: MSR vs. constant (#1970 audit — no code change)

Every LAPIC accessor already in the tree (`apic_eoi`, `apic_svr_enable`,
`lapic_timer_init`, `lapic_timer_init_periodic_count`,
`lapic_timer_rearm`) composes its MMIO address from `_xapic_mmio_va` — a
VA populated once by `platform_map_early_mmio` on the BSP
(`design/kernel/boot-mmio-mapping.md`) — with an x2APIC MSR fast path
gated on `_x2apic_active`. Neither is CPU-specific in a way that breaks
under multi-CPU use: xAPIC's physical MMIO window (`0xFEE00000` by
default, unrelocated) decodes to *the issuing CPU's own* local APIC by
hardware construction — every CPU reads/writes "the same address" and
each hits its own unit. `_xapic_mmio_va` maps that one physical window
once; every CPU's access to it is local by definition. **No change
needed**; calling these same functions from AP context (as
`ap_desc_tables_install` and a future round's timer-enable will) is
already correct.

## The blocking finding: `_current_tcb` / `_idle_tcb` / `_tss` are BSP-global, not per-CPU

This is the ceiling this round lands against, and the reason
#1967/#1968/#1969 are **not** wired to real dispatch or real timer
preemption on the AP in this round.

`Percpu` (`core/smp/percpu.pdx`) already reserves `PERCPU_OFF_CURRENT_TCB`
(+16) and `PERCPU_OFF_TSS_PTR` (+64) for exactly this purpose, and
`PERCPU_OFF_PREEMPT_NEEDED` (+48) / `PERCPU_OFF_IDLE_TCB` (+80) are
*already* wired per-CPU (`_ipi_handler_f1` writes CB+48;
`sched_pick_next_r15` reads/returns CB+80). But the consumption side of
the preempt path never migrated:

- `Exceptions.handle_timer` reads/writes `Runqueue._current_tcb`,
  `Idle._idle_tcb`, and `Runqueue._preempt_needed` — all **single
  global instances**, not `[gs:+16]` / `[gs:+80]` / `[gs:+48]`.
- `Idt.trampoline_vec32`'s preempt tail checks the same global
  `_preempt_needed`, ignoring the per-CPU flag `_ipi_handler_f1` writes.
- `Sched.sched_switch_r15` writes `Runqueue._current_tcb` (global) and
  `TSS.RSP0` into `Tss._tss` (the *single* BSP TSS), not a per-CPU TSS
  pointer.

`idle.pdx`'s own `_ap_sched_init` comment already flags half of this
("the module-global `_idle_tcb`, which is BSP-only under SMP"). The
other half — `_current_tcb`, `_preempt_needed` consumption, and
`_tss`-RSP0 — was not previously documented as broken because no AP has
ever had a loaded IDT before this round, so `handle_timer` could never
actually run on a CPU other than the BSP.

**Consequence**: with this round's per-CPU GDT/TSS/IDT installed, it
would now be *mechanically possible* to enable `sti` and the LAPIC timer
on an AP — but doing so before the fix above would mean: the AP's
timer tick calls the identical shared `handle_timer` code, which reads
and writes the BSP's `_current_tcb`/`_idle_tcb`/`_preempt_needed`
globals with **no locking**, concurrently with the BSP's own tick. Any
real task dispatch reached via `trampoline_vec32`'s preempt tail would
call `sched_switch_r15`, which would overwrite `Tss._tss`'s RSP0 (the
BSP's own ring-3→ring-0 stack pointer) with whatever task the AP picked
— corrupting the BSP's next syscall/interrupt entry.

**This round does not attempt that migration.** It is scoped as a
follow-up (tentatively "R88: per-CPU scheduler-state migration"):
redirect `_current_tcb`/`_idle_tcb`/`_preempt_needed` reads in
`handle_timer` and `trampoline_vec32` to `[gs:+16]`/`[gs:+80]`/`[gs:+48]`,
and redirect `sched_switch_r15`'s RSP0 write to `[gs:+64]`
(`PERCPU_OFF_TSS_PTR`, which this round populates on every AP —
see `ApTss.ap_tss_install`'s CB+64 publish — so the follow-up has a
ready-made value to consume). Until that lands, AP bring-up in this
round deliberately stops at "descriptor tables loaded, CS/SS valid,
`cli;hlt` retained" — mechanically real progress (an NMI/#MC/#PF/#DF on
an AP now dispatches through a valid IST stack instead of triple-
faulting on a null IDT limit) without touching the live scheduler.

## What this round lands (#1965/#1966)

1. `Gdt._gdt_new` grows from 8 qwords to `Gdt.GDT_SLOTS`; the slot pairs from 8
   are TSS descriptors, one per AP record, zero-initialized at BSP boot and
   populated lazily by each AP.
2. New module `core/smp/ap_tss.pdx`: per-AP TSS storage, per-AP IST1/2/3
   stacks, `ap_stack_top`-style accessors, `ap_tss_install(cpu_idx)`
   (zero + RSP0 + IST1..3 + IOMAP + GDT descriptor + `ltr` + CB+64
   publish), `ap_gdt_cs_reload(cpu_idx)` (per-AP CS/SS reload frame +
   shared landing pad), and `ap_desc_tables_install()` (the single
   `_ap_entry` call site: cpu_idx read → `lgdt` → CS/SS reload → TSS
   install/`ltr` → `lidt` → `ap idt ok` fingerprint).
3. `_ap_entry` calls `ap_desc_tables_install` once, after the existing
   R69 `sched_try_steal` call and before the (unchanged) `cli;hlt;jmp`
   park loop.
4. BSP-side witness `witness_r87_ap_idt` (`boot/witness/r87_ap_idt.pdx`),
   called from `kernel_main` once `ap_bring_up_all` returns:
   reads back every AP TSS descriptor's access byte from `_gdt_new`
   directly (busy bit `0xB9` proves `ltr` executed) and emits a single
   BSP-observable rollup fingerprint, `ap idt verify ok --
   cpus_ready=<N>`. This sidesteps relying on serial-interleaved
   per-AP fingerprints for the golden (those still print, presence-only,
   same discipline as `CPU_ID_XX_HELLO`).

## What this round does *not* land, and why (bail conditions)

- **`sti` / LAPIC timer / real task dispatch on AP** (#1968/#1969): see
  the blocking finding above. Landing this now would corrupt BSP
  scheduler state on the very next timer tick.
- **Re-enabling `witness_r69_smp_dispatch`**: its documented hang cause
  (`kernel_main.pdx`, the call site comment) is BSP's *own*
  `sched_pick_next_r15` eventually selecting one of the witness's
  synthetic, never-cleaned-up TCB slabs — a runqueue-hygiene bug
  independent of AP-IDT install. This round does not fix that, so the
  witness stays disabled.
- **A literal `cpu_ticks > 0` AP-dispatch witness** (#1971 as specified):
  not achievable without the items above landing first. The witness
  this round actually lands proves what's real (per-CPU descriptor
  tables, verified via the GDT busy bit) rather than fabricating a
  ticks histogram — same honest-scope discipline
  `boot/witness/r69_smp_dispatch.pdx` already set precedent for.

## Bring-up handshake (#2857)

A single trampoline slot patched per AP let a late vCPU read the next AP's stack, and the
`_ap_apic_ids` miss path sent it to cpu index 0, over the BSP's own Percpu block. Now:

- **Per-AP records, found by the AP.** `_ap_boot_recs` holds one record per AP (layout
  `ApLaunch.AP_REC_*`). It lives in `ApProgress` with the miss count, so the panic dump links
  only that data, never the bring-up code and its trampoline installer. The trampoline reads its APIC id with CPUID (leaf 0xB when present, so
  x2APIC ids work, else leaf 1), scans the table named by the parameter block
  (`ApBoot.AP_PARAMS_VA`, written once before the first SIPI), and calls `_ap_entry` on the
  record's stack. Nothing an AP reads is rewritten for another AP, so timing cannot mix them up.
  This is Linux 6.5's parallel bring-up lookup. A miss counts in `_ap_boot_misses` and parks.
  `tools/build.sh` passes the `AP_PARAM*`, `AP_REC_*` and `AP_TRAMPOLINE_PA` constants to the
  trampoline's `as` and `ld`, so the blob cannot drift from the `.pdx` side.
- **States** (`AP_ST_*`): the BSP plans READY. The AP's claim (`ap_boot_enter`) and the BSP's
  `ap_boot_give_up` both leave READY by `lock cmpxchg`, so one of them decides. An AP that loses
  marks its record LATE, its only write, and parks before touching per-CPU or scheduler state. A
  claimed index outside 1..`AP_BOOT_MAX` also parks; `gs_base_init_ap` has no index-0 fallback.
- **Whom to wake.** The MADT's enabled CPUs, through the XSDT or, under an ACPI 1.0 RSDP
  (SeaBIOS, `qemu -kernel`), the RSDT. A found MADT is authoritative even when it lists no AP,
  so `-smp 1` wakes nothing. A MADT under 44 bytes, over 1 MiB or failing its checksum is not used, and a
  LAPIC entry of id 0xFF (the xAPIC broadcast id) is no CPU. Only without a MADT is the guessed list [1,2,3] used.
  The first `AP_BOOT_MAX` distinct ids get records; `ap_bring_up_all` logs `ap unwoken` with the count of the rest.
- **Serial, bounded wake.** Per record: INIT, `AP_INIT_WAIT_MS`, SIPI, `AP_SIPI_WAIT_US`, SIPI
  (SDM Vol 3A 8.4.4.1); wait for the claim, then up to `AP_ONLINE_LIMIT_MS` for ONLINE, before the
  next AP, so APs do not share COM1 or `_gdt_new` with each other. The claim limit is
  `AP_START_LIMIT_LISTED_MS` for MADT-listed APs (they exist, so a slow one gets 10 s) and
  `AP_START_LIMIT_GUESSED_MS` for guessed ids, each of which may name no CPU.
  An id above `Ipi.lapic_dest_max` (the mode's `*_DEST_MAX`) is refused before any ICR write,
  never truncated onto another CPU; `ap_bring_up_all` logs `ap unreachable` and gives the record up at once.
  `ap_boot_report` logs `ap absent` per record not ONLINE and an `ap bring-up` total;
  `witness_r87_ap_idt`'s count agrees because only a claimed AP runs `ltr`.
- **Time source.** The waits use `PollWait`, not `tsc_ns_to_ticks`. That function returns 0 when
  calibration failed (the T14's PM timer port), which would turn every wait into none. Both
  delays carry PollWait's 1/16 margin.
- **Tests.** `tests/kernel/smp/ap_boot_l1.pdx` covers the records, the waits on a fake clock,
  `ap_wake_one`'s IPI order and spacing, the parameter block, the APIC id decision, and the BSP's
  loop over a simulated machine (ApBoot's hardware calls are replaced at link time).
  `tests/kernel/apic/init_sipi_l1.pdx` covers the ICR words in each mode, the refused ids and the
  delivery-status limit.
  `tests/kernel/smp/madt_rsdt_l1.pdx` and `madt_seed_l1.pdx` cover the MADT behind an RSDT or XSDT and its filters and refusals. The trampoline's CPUID scan
  runs only on real CPUs: the `-smp 4` smokes, with `canaries.tsv` pinning its bytes.
  The panic dump prints cpu 0's `_ap_progress` row and every marked one, the miss count and each planned record.
  `boot_smp8` boots more CPUs than the old four-CPU tables held.

## Encoder check (paideia-as, current tree)

Every mnemonic this round needs is already proven in-tree before this
round touches it: `lgdt [mem]` (`gdt.pdx`), `lidt [mem]` (`idt.pdx`),
`ltr r16` (`tss.pdx`), `iretq` + same-privilege reload frame
(`gdt.pdx`), `rdmsr`/`wrmsr` (pervasive), `imul r64, r64`
(`r69_smp_dispatch.pdx`), `shl r64, imm`/`shl r64, cl` (pervasive). No
new encoder gap; no paideia-as issue filed.
