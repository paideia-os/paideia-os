#!/usr/bin/env python3
"""Type stdin's text on a QEMU guest's keyboard through the monitor's `sendkey` (run-smoke.sh's ps2-type profile):
the PS/2 one, or the USB one when no-i8042 removes it.

Usage: ps2-type.py MONITOR_SOCKET SCALE < text
Control characters are the keys that make them: \\n Enter, \\t Tab, \\x7f Backspace, \\x1b Esc, \\x01-\\x1a Ctrl-A..Z;
`ESC [ A`-style sequences are the arrow and editing keys. --check only translates, and prints the key names.
SCALE stretches the pace: the keyboard holds 16 bytes, about five keys, and a busy guest takes them late.
"""
import socket
import sys
import time

KEY_S, LINE_S, HOLD_MS = 0.06, 1.0, 20      # a command runs after Enter, with interrupts off for part of it
PLAIN = {" ": "spc", "-": "minus", "=": "equal", "[": "bracket_left", "]": "bracket_right", "\\": "backslash",
         ";": "semicolon", "'": "apostrophe", "`": "grave_accent", ",": "comma", ".": "dot", "/": "slash",
         "\n": "ret", "\r": "ret", "\t": "tab", "\x7f": "backspace", "\x1b": "esc"}
SHIFTED = dict(zip('!@#$%^&*()_+{}|:"~<>?', "1234567890-=[]\\;'`,./"))
SEQUENCES = {"\x1b[A": "up", "\x1b[B": "down", "\x1b[C": "right", "\x1b[D": "left", "\x1b[H": "home", "\x1b[F": "end",
             "\x1b[2~": "insert", "\x1b[3~": "delete", "\x1b[5~": "pgup", "\x1b[6~": "pgdn"}


def key(c):
    if c in PLAIN:
        return PLAIN[c]
    if c in SHIFTED:
        return "shift-" + key(SHIFTED[c])
    if c.isascii() and c.isalnum():
        return "shift-" + c.lower() if c.isupper() else c
    if "\x01" <= c <= "\x1a":
        return "ctrl-" + chr(ord(c) + 0x60)
    sys.exit(f"ps2-type: no key types {c!r}")


def keys(text):
    i = 0
    while i < len(text):
        seq = next((s for s in SEQUENCES if text.startswith(s, i)), None)
        yield SEQUENCES[seq] if seq else key(text[i])
        i += len(seq) if seq else 1


def prompt(mon):
    """Read up to the monitor's next prompt; False once QEMU has gone, as it does when the smoke's check is met."""
    seen = b""
    while b"(qemu) " not in seen:
        got = mon.recv(4096)
        if not got:
            return False
        seen += got
    return True


def main(argv):
    names = list(keys(sys.stdin.buffer.read().decode("ascii")))
    if argv == ["--check"]:
        print(" ".join(names))
        return 0
    path, scale = argv[0], float(argv[1])
    mon = socket.socket(socket.AF_UNIX)
    mon.settimeout(10 * scale)
    mon.connect(path)
    try:
        if not prompt(mon):
            return 0
        for n in names:
            mon.sendall(f"sendkey {n} {HOLD_MS}\n".encode())
            if not prompt(mon):
                return 0
            time.sleep((LINE_S if n == "ret" else KEY_S) * scale)
    except (BrokenPipeError, ConnectionResetError):
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
