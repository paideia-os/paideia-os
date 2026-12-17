#!/usr/bin/env python3
"""Select L1 tests whose last result is stale: some input `ld -t -t` recorded is newer than the ELF.

An archive member resolves to every object of that basename under the archive's object dir
(basenames repeat; matching all of them is conservative). Tests come NUL-separated on stdin.

Usage: l1-select.py <out-dir> <repo-root>
"""
import os
import sys

out, root = sys.argv[1], sys.argv[2].rstrip("/") + "/"
roots = {"lib.a": "src", "klog.a": "klog", "helpers.a": "tobj"}
index = {}
for sub in set(roots.values()):
    for d, _, files in os.walk(os.path.join(out, sub)):
        for f in files:
            if f.endswith(".o"):
                index.setdefault((sub, f), []).append(os.path.join(d, f))


def mtime(p):
    try:
        return os.stat(p).st_mtime_ns
    except OSError:
        return None


def stale(test):
    rel = test[len(root):] if test.startswith(root) else test
    slug = os.path.join(out, "tests", rel[:-4].replace("/", "__"))
    elf = mtime(slug + ".elf")
    if elf is None or any(mtime(slug + x) is None for x in (".rc", ".res", ".deps")):
        return True
    with open(slug + ".deps") as f:
        for line in f:
            line = line.strip()
            if line.startswith("("):
                arch, member = line[1:].split(")", 1)
                sub = roots.get(os.path.basename(arch))
                paths = index.get((sub, member)) if sub else [arch]
                if not paths:
                    return True
            elif os.path.basename(line) in roots:
                continue  # rewritten whole; its members are checked above
            else:
                paths = [line]
            for p in paths:
                m = mtime(p)
                if m is None or m > elf:
                    return True
    return False


tests = [t for t in sys.stdin.buffer.read().decode().split("\0") if t]
sys.stdout.write("".join(t + "\0" for t in tests if stale(t)))
