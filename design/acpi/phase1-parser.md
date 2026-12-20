# PaideiaOS — ACPI: Phase-1 NASM Parser

**Status:** Landed — `src/kernel/acpi/` (594beda0, 60df1d7d), run at boot by `phase1_acpi_gather` and `topology_seed_from_madt`
**Date:** 2026-06-17
**Scope:** Scope and structure of the phase-1 hardcoded ACPI table parser. Addresses AC-O4.

---

## 0. Decisions summary

| # | Choice | Rationale |
|---|---|---|
| P1AC-D1 | Phase-1 parses only MADT, MCFG, FADT, RSDP/XSDT | Bare minimum for boot |
| P1AC-D2 | No AML interpretation | Phase 2 ACPICA bubble |
| P1AC-D3 | Implemented in `.pdx`, under `src/kernel/acpi/` | Per acpica-bubble.md §0.2 |
| P1AC-D4 | Targets only QEMU virtual hardware | Phase-1 dev env |

---

## 1. Tables parsed

| Table | Purpose |
|---|---|
| RSDP | Root System Description Pointer; entry point |
| XSDT | Extended System Description Table; lists other tables |
| FADT | Fixed ACPI Description Table; PM I/O ports, FACS pointer |
| MADT | Multiple APIC Description Table; CPU and IOAPIC topology |
| MCFG | PCI Express memory-mapped configuration space base addresses |

---

## 2. What phase-1 *does not* parse

- DSDT / SSDT (require AML interpretation; phase 2).
- TPM2 (phase 2).
- SRAT (NUMA topology — phase 2; phase 1 assumes single NUMA).
- All vendor-specific tables.

---

## 3. Output structure

The parser produces a kernel-visible structure:

```nasm
struct phase1_acpi_info {
   u32 cpu_count
   u32 ioapic_count
   u64 ioapic_bases[16]
   u32 cpu_apic_ids[256]
   u64 pcie_cfg_base
   u64 pcie_cfg_segment_count
   u64 pm1a_control_port
   u64 pm1b_control_port
   u64 pm_timer_port
   u64 sci_vector
}
```

This is consumed by the kernel to set up x2APIC, PCIe enumeration, and basic power-management knowledge.

---

## 4. Migration to phase 2

When phase 2 lands and the ACPICA bubble brings up the full parser, the phase-1 parser remains in the kernel for *kernel-internal* table reads (the kernel still needs IOAPIC base etc. before the bubble starts). The bubble's parser is the source of truth for AML and post-init queries.

---

## 5. Open issues

| ID | Issue |
|---|---|
| P1ACP-O1 | Table-overflow detection — corrupt tables on real hardware. |
| P1ACP-O2 | The exact NASM macro structure — TBD during implementation. |

---

*End of document.*

---

## 6. ACPI 1.0 RSDP: the RSDT path

Under `qemu -kernel`, SeaBIOS publishes an ACPI 1.0 RSDP whose only root is an RSDT of 32-bit
pointers. `phase1_acpi_gather` reads two tables through it: the FADT (power-off, PM timer) and the
MCFG (PCIe ECAM). `topology_seed_from_madt` reads the MADT through it for the AP list only, so a
`-smp 1` boot wakes no guessed AP; the MADT's routing entries (IOAPIC, ISO, NMI), HPET and DMAR stay
XSDT-only, so the default `pc` boot keeps the IRQ routing it has always run. `pc` has no ECAM, so it
publishes no MCFG and its boot is unchanged. Smokes that
need PCI devices (the NVMe disk modes) use the `q35` profile, whose RSDT carries an MCFG. A legacy
port-0xCF8 enumeration fallback was rejected: it would switch on PCI enumeration and every driver
probe in the default boot at once, it reaches only the first 256 bytes of each function's config
space, and it would add a second config-access path for a chipset (i440fx) that no target machine has.
