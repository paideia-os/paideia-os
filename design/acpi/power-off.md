# Power-off: KIND_POWER and ACPI S5

**Status:** Implemented. **Code:** `src/kernel/core/power/power.pdx`, `src/user/init.pdx`,
`src/user/dispatch.pdx` (`poweroff`, `shutdown`). **Syscall:** 139 (`design/user/syscall-table.md`).

## Decisions

1. **Authority is a capability, not a privilege level.** `KIND_POWER` (`cap/kind.pdx`) has rights
   `R_POWER_OFF` and `R_POWER_GRANT`. The kernel mints the only root (both rights) for init, after
   every boot witness has run (`power_root_mint`). Holding means *owning* a `KIND_POWER` slot with the
   right: the owner column carries the caller's (pid, generation) key, so the caller names no slot
   and cannot guess one, and a recycled pid does not inherit the cap.
2. **Delegation is attenuating and local.** `sys_power(GRANT, pid)` needs `R_POWER_GRANT`, and
   `pid` must be a live child of the caller. The grantee receives `R_POWER_OFF` only, so it cannot
   delegate further, and its cap is revoked when it dies (the owner sweep in `task_free`).
3. **The kernel does not evaluate `\_S5`.** It reads only static tables (`no-aml-in-kernel.md`).
   SLP_TYP comes from `power_s5_table`, keyed by the FADT OEMID that `fadt_parse` records.
   QEMU and Bochs (`"BOCHS "`) declare `\_S5` as a constant package, so their row is a fact about the
   firmware, not an interpretation of it. Other platforms get their values once the userspace ACPI
   supervisor evaluates `\_S5` and hands them to the kernel (a `BIND` op on this syscall; not yet built).
   Under `qemu -kernel` SeaBIOS publishes an ACPI 1.0 RSDP (no XSDT): `phase1_acpi_gather` reads only the FADT, via the RSDT. MADT, HPET, MCFG and DMAR stay XSDT-only.
4. **Power-off sequence.** Check authority; resolve S5 (FADT present, `PM1a_CNT` non-zero, a table
   row); write dirty blocks back (`block_cache_flush_all`); disable interrupts; log `POWER OFF S5 OK`
   and drain the log ring; write SLP_TYP, then SLP_TYP|SLP_EN, to `PM1a_CNT` and, when present,
   `PM1b_CNT`. If the machine is still running half a second later, it logs `POWER OFF S5 STALLED`.
5. **Fallback is explicit, never a hang.** With no S5 path, or after a stall, the kernel uses the
   QEMU exit port (`POWER OFF DEBUG EXIT`) only when CPUID reports a hypervisor. Otherwise
   `sys_power` returns `-ENODEV` (no S5 path) or `-EIO` (S5 written, machine still on), and the
   caller reports it.
6. **Init powers off when the shell exits.** Pid 1 cannot exit, and the shell is the session. If
   power-off fails, init logs `INIT POWER OFF FAILED -- RESPAWNING SH` and starts a new shell, so
   the machine stays usable rather than halting in ring 3.

## Errors

`sys_power` returns 0 (GRANT), or `-EPERM` (no cap with the right), `-ESRCH` (the target is not the
caller's live child), `-ENOSPC` (no free slot in the `POWER_SLOT_BASE..POWER_SLOT_LIMIT` window),
`-EINVAL` (unknown op, or a non-zero arg to OFF), `-ENODEV`, or `-EIO`.

## Rejected alternatives

- Scan the DSDT for `\_S5` in the kernel: that is AML decoding, which the no-AML guardrail forbids.
- Let the caller pass SLP_TYP: any holder could then request any sleep state.
- Reuse `KIND_ACPI`: it would also grant table reads and event routing; power-off should be narrow.
- Use a cap-env rights bit in the syscall gate: that gate passes callers with no environment today, so power-off would be ambient.
- Make `KIND_POWER` loader-seedable: an image could grant power-off to itself through its sidecar.
- Respawn the shell instead of powering off: then `exit` would have no way to end a session, and the QEMU smokes would have to wait for the timeout.

## Verification

Smoke `boot_poweroff` (profile `shell,exits`) types `poweroff` and passes only if QEMU exits by
itself with rc 0 and the log shows `POWER OFF S5 OK`. `boot_r17_shell_shutdown` does the same with
`exit`.
