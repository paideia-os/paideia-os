#!/usr/bin/env python3
"""Receives the kernel's netconsole (design/kernel/netconsole.md) and writes its lines in sequence order.

A datagram is b"<seq>;<bytes>". Bytes are written once every lower number has arrived. A number still missing
after --hold seconds, or once --window later datagrams wait behind it, is reported as lost; a number far below
the expected one starts a new boot. Gaps and a summary go to stderr.

Usage: netconsole-recv.py [--bind ADDR] [--port N] [--out FILE] [--ready FILE] [--duration S] [--stamp]
Exit: 0 when stopped (SIGTERM, SIGINT, --duration), 2 when the port cannot be bound.
"""
import argparse
import datetime
import signal
import socket
import sys
import time


class Reorder:
    def __init__(self, out, window, hold, stamp):
        self.out, self.window, self.hold, self.stamp = out, window, hold, stamp
        self.expected, self.pending, self.at_line_start = 0, {}, True
        self.lines = self.gaps = self.lost = self.late = self.dups = self.bad = 0
        self.highest = -1

    def write(self, data):
        if self.stamp and self.at_line_start:
            now = datetime.datetime.now(datetime.timezone.utc)
            self.out.write(f"[{now:%Y-%m-%dT%H:%M:%S}.{now.microsecond // 1000:03d}Z] ".encode())
        self.out.write(data)
        self.at_line_start = data.endswith(b"\n")
        self.lines += data.count(b"\n")

    def gap(self, upto, why):
        n = upto - self.expected
        self.gaps, self.lost = self.gaps + 1, self.lost + n
        last = f"..{upto - 1}" if n > 1 else ""
        print(f"netconsole-recv: lost {self.expected}{last} ({n}; {why})", file=sys.stderr, flush=True)
        self.expected = upto

    def datagram(self, raw):
        head, sep, data = raw.partition(b";")
        # 20 digits cover a u64; a longer run would make int() raise (Python caps it at 4300 digits).
        if not sep or not head.isdigit() or len(head) > 20:
            self.bad += 1
            return
        seq = int(head)
        if seq < self.expected:
            if self.expected - seq <= self.window:
                self.dups += 1
                return
            # Far behind what this boot reached: the machine restarted, and numbering with it.
            self.drain(final=True)
            print(f"netconsole-recv: sequence restarted at {seq}", file=sys.stderr, flush=True)
            self.expected, self.highest = seq, seq - 1
        if seq in self.pending:
            self.dups += 1
            return
        self.late += seq < self.highest
        self.highest = max(self.highest, seq)
        self.pending[seq] = (data, time.monotonic())
        self.drain()

    def drain(self, final=False):
        while True:
            while self.expected in self.pending:
                self.write(self.pending.pop(self.expected)[0])
                self.expected += 1
            if not self.pending:
                break
            first = min(self.pending)
            waited = time.monotonic() - min(t for _, t in self.pending.values())
            if final:
                self.gap(first, "capture ended")
            elif len(self.pending) >= self.window:
                self.gap(first, f"{self.window} later datagrams arrived")
            elif waited >= self.hold:
                self.gap(first, f"missing for {self.hold}s")
            else:
                break
        self.out.flush()

    def summary(self):
        return (f"netconsole-recv: {self.lines} lines, next seq {self.expected}, {self.gaps} gaps ({self.lost} lost), "
                f"{self.late} out of order, {self.dups} duplicates, {self.bad} malformed")


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--bind", default="127.0.0.1", help="address to listen on (0.0.0.0 for a capture host)")
    ap.add_argument("--port", type=int, default=6666)
    ap.add_argument("--out", help="capture file (default stdout)")
    ap.add_argument("--ready", help="file created once the port is bound")
    ap.add_argument("--duration", type=float, default=0, help="stop after this many seconds (0: run until signalled)")
    ap.add_argument("--window", type=int, default=64)
    ap.add_argument("--hold", type=float, default=0.5)
    ap.add_argument("--stamp", action="store_true", help="prefix each line with the UTC time it was written")
    args = ap.parse_args()

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    # No SO_REUSEADDR: on UDP it lets a second receiver bind the same port and take every datagram.
    try:
        sock.bind((args.bind, args.port))
    except OSError as e:
        print(f"netconsole-recv: cannot bind {args.bind}:{args.port}: {e}", file=sys.stderr)
        return 2
    sock.settimeout(0.1)
    out = open(args.out, "wb") if args.out else sys.stdout.buffer
    if args.ready:
        open(args.ready, "w").close()

    stop = []
    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, lambda *_: stop.append(1))
    rx = Reorder(out, args.window, args.hold, args.stamp)
    end = time.monotonic() + args.duration if args.duration else None
    while not stop and (end is None or time.monotonic() < end):
        try:
            raw, _ = sock.recvfrom(65535)
        except socket.timeout:
            rx.drain()
            continue
        except InterruptedError:
            continue
        rx.datagram(raw)
    rx.drain(final=True)
    print(rx.summary(), file=sys.stderr, flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
