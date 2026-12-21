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
   Non-coherent units (ECAP.C=0) get a `clflush` of the entry before the invalidation. Each source (MSI entry or
   IOAPIC pin, `vtd_ir_key`) owns at most one entry; a route that fails gives back an entry it took.
2. **All units or none.** `msix_ir_bringup_all` checks every DRHD before touching any: each must have IR and QI,
   every MADT IOAPIC must sit in some unit's scope and have a kernel mapping (`ioapic_window`,
   design/kernel/ioapic-routing.md), and x2APIC CPUs need EIM on every unit, as in Linux. Any failure leaves
   every unit off, logs one `IRQ REMAP OFF <why>` line, and interrupts keep the compatibility format.
3. **IOAPIC.** `irq_ioapic_route` is the only writer of a routed entry. Under remapping it fills an entry from the
   redirection entry's own vector, destination, delivery mode, trigger and destination mode, with the source id
   from the DMAR IOAPIC scope, and writes the remappable form. The vector stays the same in both, so a level EOI
   broadcast still matches. Entries written before remapping are converted in place by `irq_ioapic_convert`; when
   only the high dword changes the write is a single store, so no edge is lost. A pin masked at conversion, or
   routed masked, takes no entry until it is routed or `ioapic_set_mask`ed unmasked; one it has it keeps.
4. **MSI and MSI-X.** `irq_msi_route` builds every message: `msi_enable`, `msix_program_entry` (and through it
   `msix_assign_at`, the xHCI and e1000e MSI-X paths, `nvme_msix_arm`). Under remapping the address carries the
   handle and SHV=0, and the data is 0.
5. **Order.** Remapping turns on with CFI set, before any driver arms MSI or MSI-X and with interrupts off.
   Existing IOAPIC entries are converted, then CFI is cleared, so from then on a compatibility-format interrupt
   is blocked and reported. With EIME CFI has no effect, and QEMU's units do not implement it (CFIS never
   latches, `VTD_CFI_MS`); there every live IOAPIC entry is masked across the switch and unmasked once
   converted (`irq_ioapic_hold`, `irq_ioapic_release`), as Linux does for every switch.
6. **Faults.** Vector 38 drains the fault records; `vtd_fault_note` counts every record and logs the first with
   its source id, entry and reason. Each unit's registers are mapped through its last fault record and IOTLB
   register (`vtd_unit_span`), which may lie past the first page. The event goes to the boot CPU's
   `apic_self_id`: bits 7:0 in FEADDR, bits 31:8 in FEUADDR where ECAP.EIM gives the unit one.
7. **Firmware state.** Each unit is quiesced first: pending faults drained, then IRE and QIE turned off (QIE only
   once the queue is idle; a queue stopped on an error is emptied first). TE is never cleared, but a function
   boot enumeration found passes through even if firmware had blocked it. A unit left translating moves, TE still on, to a kernel table in which the functions
   boot enumeration found pass through and every other source id faults (`vtd_unit_dma_hold`, `vtd_boot_table`):
   firmware's tables may sit in memory the kernel reuses, and deny-all would stop the kernel's own drivers. A unit
   without pass-through gets an empty table; a scalable-mode firmware table is kept, as the mode cannot change
   under TE. The switch is SRTP under TES (the practice Linux's kdump path relies on; §11.4.4 orders the steps), then global context-cache and IOTLB invalidations by
   register; the fault event stays masked until remapping routes it. One `DMA REMAP` line per unit names the
   outcome (`VTD_DMA_*`).
8. **Waits and queue errors.** Every wait is in time (`poll_wait`, `VTD_CMD_MS`); a unit that does not answer
   refuses. The fault handler clears only its own FSTS bits (`VTD_FSTS_FAULTS`). The queue's errors
   (`VTD_FSTS_QERR`) belong to `vtd_unit_qi`, which empties the queue, clears them, logs `VTD QUEUE ERROR` and
   fails that invalidation; stale ones are cleared before the queue starts.

9. **Locks.** `_vtd_ir_lock` covers the owner keys and the entries: a source's lookup, its entry's write and that
   entry's invalidation are one hold, so two sources never share a handle and an entry is never given back while
   being written. Each unit's `VTD_U_LOCK` covers its queue from tail and descriptor writes to the wait's status
   write. Order: `_vtd_ir_lock`, then one unit's lock; never the reverse. Both are test-and-set words held with
   interrupts off (`tas_lock_irqsave`): no ISR takes them, but a holder preempted mid-wait would stall every
   routing CPU. Bring-up state (`_vtd_unit_count`, the unit records) is written once, before any route.
10. **Teardown.** `irq_msi_unroute` and `irq_ioapic_unroute` give a source's entry back (`vtd_ir_release`): P
    cleared, the index invalidated on every unit, the handle free. The caller masks the MSI first; the IOAPIC pin
    is left masked in compatibility format before its handle is freed, so no later unmask reaches the next owner.

GCMD is write-only. Each write is built from GSTS masked with `VTD_GCMD_PERSIST` (the one-shot bits cleared) and
changes one bit, then GSTS is polled for it.

## Testing

QEMU passes compatibility-format MSIs through even with remapping and CFI off (`vtd_interrupt_remap_msi`), so
a delivered interrupt there proves nothing about the format. The `boot_irq_remap` smoke instead clears the
NVMe entry's P bit and requires the fault, then restores it and requires delivery; the keyboard line requires
`remapped=1`. `boot_irq_remap_x2apic` needs KVM (`eim=on`, split irqchip).

L1: `vtd_ir_encode_l1` (encoders), `vtd_irte_program_l1` (fails on the old encoder), `vtd_bringup_l1` (the
bring-up against `vtd_fake_unit.pdx`, a register model that rejects GCMD writes changing more than one bit, a
tail past the queue, IRE on over a live compatibility-format entry, an invalidated entry a unit without
coherent walks would read stale, TE on without SRTP, a TTM change under TE and register invalidation beside a
running queue; it can lag GSTS, refuse IRE, lack CFI and stop on IQE). Cases 4, 5, 30 and 31 leave translation
on in firmware's place. QEMU's firmware never turns translation on, so the smokes see only `DMA REMAP OFF`.
Cases 32-37 cover decisions 6, 9 and 10: a second CPU reaching the table mid-route (a hook in the fake unit's
invalidation) finds both locks held; entries given back are reused, not present and invalidated; fault records
past the first page are mapped and drained; the fault event names x2APIC id 0x1234.

## Open

- Real silicon only: IOAPIC source-id checking (QEMU's TCG IOAPIC sends no requester id), a second IOAPIC, CFI blocking,
  the T14's integrated-graphics unit, firmware-left translation (decision 7) and PMRs.
- Before `vtd_unit_dma_hold` the unit still walks firmware's tables, which the kernel may already have reused;
  only the loader could reserve them. CAP.RWBF (write-buffer flush) is not issued.
- Requester-id aliasing behind PCIe-to-PCI bridges is not handled; the source id is the function's own BDF, in the
  interrupt table and in `vtd_boot_table`.
- No driver tears an MSI route down yet: `int_cap_revoke` (design/drivers/kind-interrupt.md, §1.5) is to call
  `irq_msi_unroute` once it lands.
- The IOAPIC's IOREGSEL/IOWIN pair has no lock, so two CPUs writing one IOAPIC at once can interleave.
