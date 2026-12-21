# IOAPIC routing by GSI

**Status:** Landed — `src/kernel/core/apic/ioapic.pdx`, `ioapic_route.pdx` (#2894)

A board may have several IOAPICs, each owning the GSIs from its MADT base up to its entry count. The kernel
programs a GSI on the IOAPIC that owns it, at pin GSI − base, through a window it mapped itself.

## Decisions

1. **Table.** `_ioapics` holds one record per MADT IOAPIC (`IOAPIC_REC_*`): window, MADT address, GSI base,
   entry count (IOAPICVER[23:16] + 1) and id. `IOAPICS_MAX` is 8, the MADT parser's own limit: client boards
   have one IOAPIC, servers two to eight. More are logged (`IOAPIC TABLE FULL`) and their GSIs refused.
2. **Discovery.** `ioapic_discover` runs from `topology_seed_from_madt`, after the IOAPIC parse, once per boot.
   Every boot path parses the MADT before `smp_bringup_aps`, so each IOAPIC is mapped (UC, `platform_mmio_map`)
   while only the boot CPU runs. The default IOAPIC keeps the window `platform_map_early_mmio` made. One
   `IOAPIC id= gsi= pins=` line per IOAPIC; one that cannot be mapped logs `IOAPIC NOT MAPPED` and is left out.
3. **Lookup.** `ioapic_locate(gsi)` is the only GSI-to-(window, pin) mapping. A GSI no IOAPIC covers is refused
   and logged (`GSI ON NO IOAPIC`). Until a MADT lists IOAPICs (PVH boots read the RSDT, which has no routing
   entries), the default IOAPIC covers GSIs 0..23.
4. **Layers.** `ioapic_program_redir(window, pin, …)` and the `irq_ioapic_*` entry primitives take a pin.
   `ioapic_gsi_program`, `ioapic_mask`, `ioapic_unmask`, `ioapic_route_irq`, `ioapic_route_irq_via_madt` and
   `sci_route_install` take a GSI and go through `ioapic_locate`.
5. **Remapping.** `ioapic_window` and `ioapic_phys` translate between window and MADT address for every IOAPIC
   in the table, so each IOAPIC's entries carry the source id its DMAR scope names (`irq_ioapic_sid`). An
   IOAPIC the kernel could not map, or one past the table, still keeps remapping off
   (design/kernel/interrupt-remapping.md, decision 2).

## Testing

L1 `tests/kernel/apic/ioapic_multi_l1.pdx`: a MADT with two IOAPICs (bases 0 and 24, 24 pins each) read through
`topology_seed_from_madt`. QEMU's `q35` and `pc` machines have one IOAPIC, so every smoke covers one; the UEFI
remapping goldens assert its discovery line.
