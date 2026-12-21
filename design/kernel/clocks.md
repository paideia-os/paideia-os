# Clocks: TSC rate, LAPIC tick, monotonic time

**Status:** Landed — `src/kernel/core/time/tsc.pdx`

Code: `src/kernel/core/time/` (`hpet.pdx`, `tsc.pdx`, `clock_measure.pdx`, `clock_hw.pdx`) and
`src/kernel/core/timer/` (`lapic_count.pdx`, `lapic_regs.pdx`). Tests: `tests/kernel/time/clock_l1.pdx`.

kernel_main's clock block runs `phase1_acpi_gather`, `hpet_init`, `tsc_calibrate`, `lapic_tick_count`, in that
order, before anything that waits on time. Nothing in it assumes a QEMU address or rate.

## Sources, in order

| # | Source | Where it is found | Why here |
|---|---|---|---|
| 0 | CPUID 0x15 | ratio and crystal both non-zero | exact by definition, costs nothing; a hypervisor may misreport it, so it is checked |
| 1 | HPET | ACPI HPET table, else the architectural block; revision, period and liveness checked | fine-grained, one MMIO read |
| 2 | ACPI timer | FADT: X_PM_TMR_BLK if usable, else PM_TMR_BLK; I/O or memory; 24 or 32 bits | fixed 3.579545 MHz; no guessed port |
| 3 | PIT channel 2 | legacy ports | last measured source: three port accesses a read, and often gated off on new chipsets |
| 4 | CPUID 0x16 | base MHz | nominal, can be a few % off: only without any of the above |
| 5 | assumed | `TSC_HZ_ASSUMED`, 5 GHz | faster than any TSC, so every wait counted in it is at least as long as asked |

A 0x15 leaf without its crystal frequency gives only a ratio, so it is no source.

## Deciding

Sources are tried in order. The first one a later source agrees with (within 1 %, `CLOCK_AGREE_DIV`) wins; the
later one is the check. On a Raptor Lake that is CPUID 0x15 checked by the HPET; on QEMU, the HPET checked by the
ACPI timer. Sources after the check are not read.

- Disagreement: the next source votes. A source outvoted this way is reported in a WARN line listing every figure.
- No pair agrees: the first measured source wins over CPUID 0x15's claim, since a counter seen to advance is
  evidence; the WARN line says the rate is unconfirmed.
- Nothing measurable: CPUID 0x16, then `TSC_HZ_ASSUMED`. Boot continues either way.
- The rate can still be low by up to the 1 % of an agreeing pair, or by whatever separated two lone references or
  CPUID 0x16 from the truth. `poll_wait_delay`, which sets the floors a NIC reset needs, so lasts ms + ms/16 + 1.

## Measuring

`clock_rate` measures one counter against another; one is always the TSC.

- A window is 2 ms of the known counter. Its ticks are taken modulo the counter's width, so one wrap per window
  is harmless; 2 ms is far shorter than any counter's wrap (PIT 16 bits: 55 ms).
- Each end of a window is a pair: the other counter read between two TSC reads, the narrowest of four. A vCPU
  descheduled inside a pair shows as a wide one.
- Five windows; the median is the rate. A guest paused while the TSC ran on spoils at most the windows it falls
  in, and the median drops up to two.
- Every wait ends by a read count, never by the clock under test: `CLOCK_ALIVE_READS` (256) reads with no change
  end it as dead, and `CLOCK_POLLS` (50,000 reads; a third for the PIT, whose read is three port accesses) end
  it as useless. Either way the source gives 0.

## Worst-case delay added to boot

With every port or MMIO read taking 10 us:

| Case | HPET | ACPI timer | PIT | LAPIC | Total |
|---|---|---|---|---|---|
| Usual (Raptor Lake) | 10 ms | not read | not read | 10 ms | 20 ms |
| Usual (QEMU) | 10 ms | 10 ms | not read | 10 ms | 30 ms |
| Every reference dead | 2.6 ms | 2.6 ms | 7.8 ms | 10 to 50 ms | under 65 ms |
| Every reference advancing, uselessly slowly | 0.5 s | 0.5 s | 0.5 s | 10 to 50 ms | under 1.6 s |

The LAPIC is measured against the TSC, which by then is known to advance; its windows are 2 ms of TSC time,
up to five times longer if the TSC rate had to be assumed (a 1 GHz TSC taken for 5 GHz). `LAPIC_TSC_POLLS` caps
it at 2,000,000 TSC reads.
The old code could spin 100,000,000 port reads: 100 s at 1 us a read.

## The tick

`lapic_tick_count` measures the LAPIC timer (divide-by-1, masked, periodic) against the TSC and returns
`round(lapic_hz / 100)`. When CPUID 0x15 names a crystal and the measurement agrees with it, the crystal is the
rate: exact. A timer that does not count gets the crystal, else `LAPIC_HZ_ASSUMED` (100 MHz: a 24 Hz to 1 kHz tick
on clocks from 24 MHz to 1 GHz). From 1 MHz to 100 GHz the count fits 32 bits and rounding costs under 0.01 %.
The tick is within 1 % whenever the TSC rate came from an agreeing pair.

## What the log says

    TSC calibrated [legacy: TSC CALIBRATED] freq_hz=<tsc> ref="<source>" check="<source>"
    CLOCK ref="<source>" check="<source>" tsc_hz=<n> lapic="tsc|crystal|assumed" lapic_hz=<n> tick_hz=<n> count=<n>

and, only when a source lost or none was confirmed, a WARN line with what each of cpuid15, hpet, acpi and pit said
(0 = no figure). `HPET unusable` replaces the two HPET lines when no counter answers.

## Monotonic time

`hpet_now_ns` computes `ticks * period_fs / 10^6` exactly (the old integer period lost 1.2 % on a 14.318 MHz
HPET). Without a usable 64-bit HPET it answers from the TSC, so sleeps still end on a machine without one.
