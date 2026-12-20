# PS/2 keyboard

**Status:** Landed — `src/kernel/core/drivers/input/ps2_*.pdx` (#2883); the T14 itself is checked under #2831

A laptop's built-in keyboard is normally an AT keyboard on an i8042 controller that the embedded controller
emulates. The driver turns its scan codes into the bytes a terminal would send and puts them in the ring the
UART feeds. Readers, raw mode and the line discipline do not know which of the two a byte came from.

| file | part |
|---|---|
| `ps2_ports.pdx` | the only code that touches ports 0x60 and 0x64; `confine.tsv` lists who may call it |
| `ps2_i8042.pdx` | controller bring-up |
| `ps2_decode.pdx`, `ps2_keymap_us.pdx` | scan codes to bytes, pure; the layout is a table passed in |
| `ps2_kbd.pdx` | interrupt, tick, delivery |
| `ps2_init.pdx` | the boot step |

## Bring-up

It follows Linux's `i8042.c` and `atkbd.c` on a machine with no quirks.

- **Presence is decided by the ports.** Status 0xFF means nothing is there. The FADT flag is logged and not
  obeyed: Linux also overrides it, from the ACPI namespace, which ring 0 does not read.
- **No self-test (0xAA).** Linux sends it at boot only to machines on a quirk list. Two ThinkPads are on it
  (L460, Twist S230u) and no T14.
- **Port 2 is switched off twice**, by command 0xA7 and in the configuration byte, in case one is ignored.
  A byte flagged AUX is dropped as well. Enabling the TrackPoint later means undoing all three.
- **Translation is forced on.** Linux leaves it off where firmware did and decodes set 2. Here the keyboard is
  told to use set 2 in that case, so the decoder has one input.
- **No reset, no identify.** Linux skips identify on laptops too. The one command always sent is 0xF4.
- **Waits** end by the HPET. Where the HPET reads 0 or stands still, a poll count ends them.

## Interrupts

IRQ 1 goes to the boot CPU at vector 37, edge or level as the MADT says. 0x21 was taken by an IPI. The order is
controller, IOAPIC entry, then start: an edge raised before the entry is live is lost, and with the byte still in
the buffer no later key raises another.

The keyboard's answer to 0xF4 is the first interrupt, so the boot step waits for it and logs `irq=1` or `irq=0`.

**Fallback.** `handle_timer` calls `ps2_kbd_tick`. A byte seen by two ticks with no interrupt between them means
IRQ 1 is not arriving, and from then on each tick reads the controller. An interrupt that brings a byte ends that.
This is expected to matter on a T14: `msix_ir_bringup_all` turns on VT-d remapping in extended mode, which blocks
the compatibility-format messages the IOAPIC sends. Fixing that needs an IOAPIC path through the remapping table.

## Delivery

Both producers run on the boot CPU behind interrupt gates, so they never interleave and the ring stays
single-producer. A key's bytes go in whole or not at all, because half an escape sequence would type its tail.
A refused key counts in `_uart_rx_drops`; the decoder still sees it, so no modifier sticks.

Keys typed before the boot step are discarded with firmware's leftovers.

## Not done

- Lock LEDs do not follow the lock state.
- Function keys, the ThinkPad's Fn keys, the Windows and Menu keys type nothing.
- Modified arrows send the plain sequence.
- `/bin/sh` reads cooked lines and drops ESC, so an arrow leaves `[A` in the line, as it does over the UART.
- `kbd_route_scan` is not fed: focused surfaces already get these bytes through `kbd_route_from_tty_byte`.
