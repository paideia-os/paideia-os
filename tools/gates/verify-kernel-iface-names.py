#!/usr/bin/env python3
"""A satellite module compiles alone, so a misspelt KernelIface name is an extern nothing defines and the
build stays green until an image links it. Every SYS_/KIND_/CSPACE_OP_/CAP_GRANT_/H_ symbol a satellite
object leaves undefined must be defined by kernel_iface.o or by another satellite object.

Usage: verify-kernel-iface-names.py <satellite-object-dir> | --self-test
"""
import difflib
import pathlib
import re
import subprocess
import sys

FAMILY = re.compile(r"^(?:SYS|SYSCALL|KIND|CSPACE_OP|CAP_GRANT|H)_[A-Z0-9_]+$|^CSPACE_SLOTS$")
IFACE = "kernel_iface.o"


def parse(nm_text):
    """(defined, undefined) symbol names from `nm` output."""
    defined, undefined = set(), set()
    for line in nm_text.splitlines():
        f = line.split()
        if len(f) == 2 and f[0] == "U":
            undefined.add(f[1])
        elif len(f) == 3 and f[1] not in "Uw":
            defined.add(f[2])
    return defined, undefined


def check(objs):
    """objs: {object path: nm text}. Returns [(object, name, suggestion)] for undefined family names."""
    parsed = {o: parse(t) for o, t in objs.items()}
    known = set().union(*(d for d, _ in parsed.values())) if parsed else set()
    bad = []
    for o, (_, undef) in sorted(parsed.items()):
        for n in sorted(undef):
            if FAMILY.match(n) and n not in known:
                near = difflib.get_close_matches(n, [k for k in known if FAMILY.match(k)], 1)
                bad.append((o, n, near[0] if near else ""))
    return bad


def self_test():
    iface = "0000000000000000 R SYS_WRITE\n0000000000000008 R KIND_VOLUME\n"
    user = "                 U SYS_WRITE\n                 U helper\n0000000000000000 T f\n"
    typo = "                 U SYS_WRITEE\n                 U KIND_VOLUME\n"
    assert check({"kernel_iface.o": iface, "a.o": user}) == []
    assert check({"kernel_iface.o": iface, "a.o": user, "b.o": typo}) == [("b.o", "SYS_WRITEE", "SYS_WRITE")]
    # a name another satellite object defines (a satellite's own constant) is not a typo
    assert check({"kernel_iface.o": iface, "a.o": user, "c.o": "0000 R SYS_LOCAL\n", "d.o": "U SYS_LOCAL\n"}) == []
    print("[kernel-iface-names] self-test ok")


def main():
    if sys.argv[1:] == ["--self-test"]:
        return self_test()
    root = pathlib.Path(sys.argv[1])
    objs = {str(o): subprocess.run(["nm", str(o)], capture_output=True, text=True, check=True).stdout
            for o in sorted(root.rglob("*.o"))}
    if not any(p.endswith(IFACE) for p in objs):
        sys.exit(f"[kernel-iface-names] FAIL -- {IFACE} not among the objects under {root}")
    bad = check(objs)
    for o, n, near in bad:
        print(f"[kernel-iface-names] {o}: {n} is defined nowhere" + (f"; did you mean {near}?" if near else ""),
              file=sys.stderr)
    if bad:
        sys.exit(1)
    print(f"[kernel-iface-names] {len(objs)} objects, every SYS_/KIND_/CSPACE_OP_/CAP_GRANT_/H_ name resolves")


if __name__ == "__main__":
    main()
