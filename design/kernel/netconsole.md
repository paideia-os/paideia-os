# Netconsole: klog over UDP on the e1000e

**Status:** Landed — #2829 (`src/kernel/core/net/netcon.pdx`, smoke `boot_netconsole`)

The T14 G4 has no chassis UART (`design/hardware/quirks.md`), so the hardware day (plan P4.2) needs another
channel for the klog ring. The netconsole sends every ring line as one UDP datagram on the e1000e. Serial and
the framebuffer console keep running beside it, and stay the only channels when it is off.

## 1. Transport

- One datagram per ring line: `<seq>;<line bytes>`, the line with its `\n`. A line longer than
  `NETCON_CHUNK_MAX` goes out in pieces, each with its own number. The receiver writes the payloads in
  number order, so the pieces join again.
- The target is the record at the top of `netcon.pdx` (`_netcon_dst_ip`, ports, `_netcon_dst_mac`). The
  defaults follow Linux's `netconsole=@/,@10.0.2.2/`: QEMU user networking delivers 10.0.2.2 to the host's
  loopback, and on the hardware day the capture host takes that address on the cable. The kernel parses no
  command line and has no boot config key yet, so the record keeps its defaults until one writes it before
  `netcon_start`.
- The destination MAC: the configured one; else one ARP at start (`net_arp_resolve`), if the link is up;
  else broadcast. A link still negotiating (seconds on an i219) is not waited for, and a capture host
  accepts a broadcast frame addressed to its IP.
  A test image on a real LAN therefore broadcasts its log at L2 until ARP succeeds; the product image never sends.
- The source port is fixed, so SLIRP keeps one host socket for the whole boot. The source address is read
  for each datagram, so lines after DHCP carry the lease. The IP and UDP checksums are computed: SLIRP
  drops a datagram with a bad one, so the smoke checks both.
- Frames go to `e1000e_tx_send` directly, never through `l2_tx_send`, whose shared buffer pool a line
  logged in the middle of a stack send would overwrite.

## 2. Start and replay

`netcon_start` is the boot step after `nic_boot_attach`, the first point where the e1000e can send. It sets
the cursor to ring offset 0 and registers the sink; the drain that follows sends everything boot logged
before the NIC existed. If the ring has wrapped, the drain resumes after the first line end still in it and
spends one sequence number on the hole, so the capture shows the loss.

It stays off, with one `netconsole off reason=` line, when there is no e1000e (`NETCON_OFF_NO_NIC`), when
the e1000e did not come up (`NETCON_OFF_NIC_DOWN`), and in the product image (`NETCON_OFF_RELEASE`), whose
klog policy lets no line reach a wire. Today the T14's i219 is the first case: its device ID is not in the
driver's table yet (#2829).

## 3. Sending in place

`klog_emit_core` calls `netcon_drain` right after the UART drain, under the emit gate with interrupts off.
The drain sends every whole line between its own cursor and the ring head, so it needs no queue of its own.

- It never calls klog. A failure is counted (`_netcon_drops`), never logged.
- Link down: the lines wait in the ring and go out at the first drain after the link comes up.
- Full transmit ring: polled for `NETCON_TX_WAIT_MS`, then the line is dropped and counted. After one such
  wait `_netcon_stalled` makes later full rings drop at once, until a send gets through, so a dead link
  costs each klog line one register read.
- A dropped line still spends its sequence number; the receiver reports the gap.

## 4. Who may touch the transmit ring

Interrupts off under the emit gate keep an interrupt handler on this CPU from logging into a drain. Two
cases remain, and two flags close them:

- `_netcon_busy`, taken by `xchg`: a drain entered while another runs returns at once and leaves its lines
  to the running one, which reads the head again before each line. This turns away a second CPU and the
  panic path, which clears klog's gate but not this flag.
- `_e1000e_tx_lock`, taken by `xchg` inside `e1000e_tx_send`: the stack's own send can be interrupted, by a
  fault or by an interrupt where it runs with interrupts on, and the handler's klog line reaches a drain.
  The drain then gets `E1000E_TX_ERR_BUSY` and leaves the line pending. Nobody spins on either flag: the
  holder may be the code this CPU interrupted.

## 5. Panic

`klog_ring_dump_panic` calls `netcon_panic_flush` first: the stall is forgiven and the pending lines go out,
polled, with interrupts off. The dump's BEGIN and END lines then go out as they are emitted. The history is
not sent again: it went out line by line. A panic inside a drain leaves `_netcon_busy` set, and the
netconsole then stays silent rather than touch a ring caught half-written.

## 6. Capture

`tools/hw/netconsole-recv.py` writes lines in sequence order, waits a short time for one out of order, and
reports each gap and a summary on stderr. `capture-t14-boot.sh --net` runs it on the capture host and writes
under `tests/hw/`. The smoke mode `boot_netconsole` runs it on the host beside QEMU and checks its capture
for an early line from the replay and late lines sent in place. Every frame the stack receives logs a
fingerprint line, so a peer that answers each datagram (an ICMP port-unreachable from a capture host with no
listener) adds a datagram per answer while the kernel polls its receive ring; Linux rate-limits those answers.
