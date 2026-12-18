#!/usr/bin/env python3
"""Effect/capability closure across asm calls. paideia-as checks rows within a function, not across
`call`, so in src/ a `call f` inside an unsafe body must sit in a function whose signature rows
include f's (custom-assembler.md Q-A8). Thunks defined outside src/ take their rows from
tools/gates/rules/extern-rows.tsv. Existing gaps are tools/gates/rules/effect-rows-baseline.tsv, which may only shrink.

Usage: verify-effect-rows.py <repo-root> [--update] [--cache FILE]
"""
import os
import pathlib
import pickle
import re
import sys

LET = re.compile(r"^\s*(?:pub\s+)?let\s+(?:mut\s+)?([A-Za-z_]\w*)\s*:")
ROWS = re.compile(r"!\{([^}]*)\}\s*@\{([^}]*)\}")
CALL = re.compile(r"^\s*call\s+([A-Za-z_]\w*)\s*;")


def items(s, lower):
    return frozenset(x.strip().lower() if lower else x.strip() for x in s.split(",") if x.strip())


def scan_file(path):
    """([(name, effects, caps)], [(caller, callee)]) for one file."""
    lets, calls = [], []
    lines = path.read_text(errors="replace").splitlines()
    cur = None
    for i, line in enumerate(lines):
        code = line.split("//")[0]
        m = LET.match(code)
        if m:
            head = " ".join(l.split("//")[0] for l in lines[i:i + 4])
            head = head.split("=", 1)[0] if "=" in head else head
            r = ROWS.search(head)
            cur = None
            if r:
                cur = (m.group(1), items(r.group(1), True), items(r.group(2), False))
                lets.append(cur)
            continue
        c = CALL.match(code)
        if c and cur:
            calls.append((cur, c.group(1)))
    return lets, calls


def scan(root, cache_file):
    cache = {}
    if cache_file and os.path.exists(cache_file):
        try:
            with open(cache_file, "rb") as f:
                cache = pickle.load(f)
        except Exception:
            cache = {}
    fresh, defs, calls, changed = {}, {}, [], False
    for path in sorted((root / "src").rglob("*.pdx")):
        rel = str(path.relative_to(root))
        st = path.stat()
        key = (st.st_mtime_ns, st.st_size)
        hit = cache.get(rel)
        if hit and hit[0] == key:
            parsed = hit[1]
        else:
            parsed, changed = scan_file(path), True
        fresh[rel] = (key, parsed)
        lets, fcalls = parsed
        for name, eff, cap in lets:
            defs.setdefault(name, set()).add((eff, cap))
        calls.extend((rel, cur, callee) for cur, callee in fcalls)
    if cache_file and (changed or len(fresh) != len(cache)):
        tmp = f"{cache_file}.{os.getpid()}"
        with open(tmp, "wb") as f:
            pickle.dump(fresh, f)
        os.replace(tmp, cache_file)
    return defs, calls


def extern_rows(root):
    """rules/extern-rows.tsv: {symbol: {(effects, caps)}} for thunks defined outside src/."""
    rows = {}
    for line in (root / "tools/gates/rules/extern-rows.tsv").read_text().splitlines():
        if line and not line.startswith("#"):
            sym, eff, cap = line.split("\t")
            rows[sym] = {(items(eff, True), items(cap, False))}
    return rows


def collect(root, cache_file=None):
    defs, calls = scan(root, cache_file)
    for sym, rows in extern_rows(root).items():
        defs.setdefault(sym, rows)
    hits = set()
    for rel, (caller, eff, cap), callee in calls:
        rows = defs.get(callee)
        if not rows or len(rows) != 1:  # unknown or ambiguous name
            continue
        (ceff, ccap), = rows
        if ceff - eff:
            hits.add((rel, caller, callee, "effects", ",".join(sorted(ceff - eff))))
        if ccap - cap:
            hits.add((rel, caller, callee, "caps", ",".join(sorted(ccap - cap))))
    return hits


def main():
    root = pathlib.Path(sys.argv[1]).resolve()
    base_file = root / "tools/gates/rules/effect-rows-baseline.tsv"
    cache = sys.argv[sys.argv.index("--cache") + 1] if "--cache" in sys.argv else None
    hits = collect(root, cache)
    if "--update" in sys.argv:
        base_file.write_text("# path\tcaller\tcallee\trow\tmissing -- existing closure gaps; may only shrink.\n"
                             + "".join("\t".join(r) + "\n" for r in sorted(hits)))
        print(f"[effect-rows] baseline written: {len(hits)} entries")
        return 0
    base = {tuple(l.split("\t")) for l in base_file.read_text().splitlines() if l and not l.startswith("#")}
    new, fixed = sorted(hits - base), sorted(base - hits)
    for path, caller, callee, row, missing in new:
        print(f"[effect-rows] FAIL - {caller} ({path}) calls {callee} but its {row} row lacks {missing}",
              file=sys.stderr)
    for path, caller, callee, row, missing in fixed:
        print(f"[effect-rows] FAIL - {caller} -> {callee} ({row}: {missing}) is closed; delete its baseline row",
              file=sys.stderr)
    if new or fixed:
        print(f"[effect-rows] {len(new)} new, {len(fixed)} fixed; baseline: {base_file.relative_to(root)}",
              file=sys.stderr)
        return 1
    print(f"[effect-rows] OK ({len(hits)} baselined gaps, none new)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
