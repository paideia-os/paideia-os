# Interrupt remapping (VT-d)

**Status:** Landed — `src/kernel/core/iommu/vtd_ir.pdx`

Every interrupt a device or IOAPIC sends goes through one table entry the kernel wrote, or, when remapping
cannot be turned on everywhere, through no table at all. Field layouts are the `pub let` constants and encoders in
`core/iommu/vtd_ir.pdx`, `vtd_unit.pdx` and `core/apic/irq_route.pdx`; the spec is VT-d 4.x §5.1 and §9.10.

## Decisions

1. **Entries.** One 256-entry table, shared by every unit. `vtd_ir_set` writes the high qword, then the low one
   with P, so a half-written entry is never present; an entry whose source id changes is retired (P=0, invalidated)
   first. Each change is followed by an index-selective IEC on every unit, issued through the unit's invalidation
   queue and finished with a wait descriptor. The register interface is not used: units that remap always have QI.
   Non-coherent units (ECAP.C=0) get a `clflush` of the entry before the invalidation.
2. **All units or none.** `msix_ir_bringup_all` checks every DRHD before touching any: each must have IR and QI,
   every MADT IOAPIC must sit in some unit's scope and have a kernel mapping (`ioapic_window`), and x2APIC CPUs
   need EIM on every unit, as in Linux. Any failure leaves every unit off, logs one
   `IRQ REMAP OFF <why>` line, and interrupts keep the compatibility format.
3. **IOAPIC.** `irq_ioapic_route` is the only writer of a routed entry. Under remapping it fills an entry from the
   redirection entry's own vector, destination, delivery mode, trigger and destination mode, with the source id
   from the DMAR IOAPIC scope, and writes the remappable form. The vector stays the same in both, so a level EOI
   broadcast still matches. Entries written before remapping are converted in place by `irq_ioapic_convert`; when
   only the high dword changes the write is a single store, so no edge is lost.
4. **MSI and MSI-X.** `irq_msi_route` builds every message: `msi_enable`, `msix_program_entry` (and through it
   `msix_assign_at`, the xHCI and e1000e MSI-X paths, `nvme_msix_arm`). Under remapping the address carries the
   handle and SHV=0, and the data is 0.
5. **Order.** Remapping turns on with CFI set, before any driver arms MSI or MSI-X and with interrupts off.
   Existing IOAPIC entries are converted, then CFI is cleared, so from then on a compatibility-format interrupt
   is blocked and reported. With EIME CFI has no effect, and QEMU's units do not implement it (CFIS never
   latches, `VTD_CFI_MS`); there every live IOAPIC entry is masked across the switch and unmasked once
   converted (`irq_ioapic_hold`, `irq_ioapic_release`), as Linux does for every switch.
6. **Faults.** Vector 38 drains the fault records; `vtd_fault_note` counts every record and logs the first with
   its source id, entry and reason.
7. **Firmware state.** Each unit is quiesced first: pending faults drained, then TE, IRE and QIE turned off in that
   order (QIE only once the queue is idle; a queue stopped on an error is emptied first). DMA translation is not
   turned back on here.
8. **Waits and queue errors.** Every wait is in time (`poll_wait`, `VTD_CMD_MS`); a unit that does not answer
   refuses. The fault handler clears only its own FSTS bits (`VTD_FSTS_FAULTS`). The queue's errors
   (`VTD_FSTS_QERR`) belong to `vtd_unit_qi`, which empties the queue, clears them, logs `VTD QUEUE ERROR` and
   fails that invalidation; stale ones are cleared before the queue starts.

GCMD is write-only. Each write is built from GSTS masked with `VTD_GCMD_PERSIST` (the one-shot bits cleared) and
changes one bit, then GSTS is polled for it.

## Testing

QEMU passes compatibility-format MSIs through even with remapping and CFI off (`vtd_interrupt_remap_msi`), so
a delivered interrupt there proves nothing about the format. The `boot_irq_remap` smoke instead clears the
NVMe entry's P bit and requires the fault, then restores it and requires delivery; the keyboard line requires
`remapped=1`. `boot_irq_remap_x2apic` needs KVM (`eim=on`, split irqchip).

L1: `vtd_ir_encode_l1` (encoders), `vtd_irte_program_l1` (fails on the old encoder), `vtd_bringup_l1` (the
bring-up against `vtd_fake_unit.pdx`, a register model that rejects GCMD writes changing more than one bit, a
tail past the queue, IRE on over a live compatibility-format entry, and an invalidated entry a unit without
coherent walks would read stale; it can lag GSTS, refuse IRE, lack CFI and stop on IQE).

## Open

- Real silicon only: IOAPIC source-id checking (QEMU's TCG IOAPIC sends no requester id), CFI blocking,
  the T14's integrated-graphics unit, firmware-left translation and PMRs.
- Only the default IOAPIC has a kernel mapping, so a board with a second one keeps remapping off.
- Requester-id aliasing behind PCIe-to-PCI bridges is not handled; the source id is the function's own BDF.
- `ioapic_program_redir` uses the GSI as the pin; a second IOAPIC with a non-zero GSI base is wrong (pre-existing).
