#!/usr/bin/env python3
"""Stack-ABI ratchet: paideia-as B1709 (misaligned call) / B1710 (unbalanced ret) /
B1711 (callee-saved register not restored)
warnings in src/ and tests/, read from the per-object `.diag` files compile-one.sh
writes, must be a subset of tools/gates/rules/stack-abi-baseline.tsv. Fixed entries must be removed.
--satellites: tools/user instead, from verify-user-satellites.sh's objects,
against tools/gates/rules/stack-abi-satellites.tsv.

Usage: verify-stack-abi.py <repo-root> <build-dir> [--update] [--satellites]
"""
import os
import pathlib
import re
import sys

WARN = re.compile(r"^warning\[(B1709|B1710|B1711)\]: \w+ in `([^`]+)`")
FIX = {"B1709": "push/sub rsp so rsp % 16 == 0 at the call", "B1710": "balance the stack before ret",
       "B1711": "save and restore the callee-saved register (push/pop)"}
LOC = re.compile(r"^\s*--> (.+?):\d+:\d+")


def diags(build, satellites):
    # host-test compiles the same sources with whatever compiler it was given.
    for d, sub, files in os.walk(build):
        if not satellites and d == str(build) and "host-test" in sub:
            sub.remove("host-test")
        for f in files:
            if f.endswith(".o.diag"):
                yield pathlib.Path(d, f)


def collect(root, build, satellites):
    hits = set()
    scope = (("tools", "user"),) if satellites else (("src",), ("tests",))
    for diag in diags(build, satellites):
        if not diag.with_suffix("").exists():
            continue
        text = diag.read_text(errors="replace")
        if "warning[B17" not in text:
            continue
        pending = None
        for line in text.splitlines():
            m = WARN.match(line)
            if m:
                pending = (m.group(1), m.group(2))
                continue
            m = LOC.match(line)
            if m and pending:
                path = pathlib.Path(m.group(1))
                if path.is_absolute():
                    path = path.relative_to(root) if path.is_relative_to(root) else path
                if path.parts[:len(scope[0])] in scope and (root / path).exists():
                    hits.add((str(path), pending[1], pending[0]))
                pending = None
    return hits


def main():
    root, build = pathlib.Path(sys.argv[1]).resolve(), pathlib.Path(sys.argv[2]).resolve()
    satellites = "--satellites" in sys.argv
    base_file = root / ("tools/gates/rules/stack-abi-satellites.tsv" if satellites else "tools/gates/rules/stack-abi-baseline.tsv")
    hits = collect(root, build, satellites)
    if "--update" in sys.argv:
        rows = sorted(hits)
        base_file.write_text("# path\tfunction\tcode -- existing stack-ABI violations; may only shrink.\n"
                             + "".join("\t".join(r) + "\n" for r in rows))
        print(f"[stack-abi] baseline written: {len(rows)} entries")
        return 0
    base = {tuple(l.split("\t")) for l in base_file.read_text().splitlines()
            if l and not l.startswith("#")}
    new, fixed = sorted(hits - base), sorted(base - hits)
    for path, fn, code in new:
        print(f"[stack-abi] FAIL - new {code} in {fn} ({path}); "
              f"{FIX[code]}",
              file=sys.stderr)
    for path, fn, code in fixed:
        print(f"[stack-abi] FAIL - {code} in {fn} ({path}) is fixed; delete its baseline row", file=sys.stderr)
    if new or fixed:
        print(f"[stack-abi] {len(new)} new, {len(fixed)} fixed; baseline: {base_file.relative_to(root)}",
              file=sys.stderr)
        return 1
    print(f"[stack-abi] OK ({len(hits)} baselined violations, none new)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
