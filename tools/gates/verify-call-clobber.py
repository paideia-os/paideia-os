#!/usr/bin/env python3
"""Call clobbers: paideia-as does not track registers across `call`, so a caller-saved register
read after `call F` (before any rewrite, straight-line code only) where F transitively writes it
reads F's garbage.

Heuristic: no CFG; a label ends the scan; push/pop pairs in a callee count as preserved; rdx is
exempt (rax:rdx pair returns). `// clobber-ok: <reason>` on the reading line silences a reviewed read.

Usage: verify-call-clobber.py [--cache <file>] <dir-or-file>...   (exit 1 on any hit)
"""
import collections
import functools
import os
import pathlib
import pickle
import re
import sys

CALLER_SAVED = {"rcx", "rsi", "rdi", "r8", "r9", "r10", "r11"}
_SUBS = {"rax": "eax ax al", "rbx": "ebx bx bl", "rcx": "ecx cx cl", "rdx": "edx dx dl",
         "rsi": "esi si sil", "rdi": "edi di dil", "r8": "r8d r8w r8b", "r9": "r9d r9w r9b",
         "r10": "r10d r10w r10b", "r11": "r11d r11w r11b"}
ALIAS = {r: r for r in _SUBS}
for r64, subs in _SUBS.items():
    for s in subs.split():
        ALIAS[s] = r64
# 8/16-bit writes (and mov_b/mov_w) merge into the register, so they also read it.
NARROW = {s for subs in _SUBS.values() for s in subs.split() if not s.startswith("e") and not s.endswith("d")}
MERGE_OPS = {"mov_b", "mov_w", "sete", "setne", "setz", "setnz"}
REG = re.compile(r"\b(" + "|".join(sorted(ALIAS, key=len, reverse=True)) + r")\b")
FN = re.compile(r"^\s*(?:pub\s+)?let\s+([A-Za-z_]\w*)\s*:")
LABEL = re.compile(r"^[A-Za-z_]\w*:$")
PURE_DEST = {"mov", "lea", "movzx", "movsx", "movsxd", "pop", "mov_b", "mov_w", "mov_d",
             "sete", "setne", "setz", "setnz"}
NO_DEST = {"cmp", "test", "push", "out", "call", "ret"}
BLOCK = re.compile(r"^\s*block:\s*\{")
ARGSPLIT = re.compile(r",(?![^\[]*\])")


def parse(paths, cache_file=None):
    """{(file, fn): [(line, stmt, suppressed)]}; per-file results cached by (mtime, size)."""
    cache, fresh, bodies = {}, {}, {}
    if cache_file and os.path.exists(cache_file):
        try:
            with open(cache_file, "rb") as f:
                cache = pickle.load(f)
        except Exception:
            cache = {}
    for p in paths:
        st = os.stat(p)
        stamp = (st.st_mtime_ns, st.st_size)
        hit = cache.get(str(p))
        if hit and hit[0] == stamp:
            fresh[str(p)] = hit
            bodies.update(hit[1])
            continue
        mine = parse_one(p)
        fresh[str(p)] = (stamp, mine)
        bodies.update(mine)
    if cache_file:
        with open(cache_file + ".tmp", "wb") as f:
            pickle.dump(fresh, f)
        os.replace(cache_file + ".tmp", cache_file)
    return bodies


def parse_one(p):
    bodies = {}
    if True:
        key, inblock = None, False
        for i, raw in enumerate(p.read_text(errors="replace").splitlines(), 1):
            m = FN.match(raw) if "let" in raw else None
            if m and ("->" in raw or raw.rstrip().endswith("=")):
                key, inblock = (str(p), m.group(1)), False
                bodies[key] = []
                continue
            if key is None:
                continue
            if "block" in raw and BLOCK.match(raw):
                inblock = True
                continue
            if not inblock:
                continue
            code, _, comment = raw.partition("//")
            ok = comment.strip().startswith("clobber-ok:")
            body = bodies[key]
            for stmt in code.split(";"):
                stmt = stmt.strip()
                if stmt:
                    body.append((i, stmt, ok))
    return bodies


@functools.lru_cache(maxsize=None)
def effects(stmt):
    """(op, args, written, read) or None for a label."""
    if LABEL.match(stmt):
        return None
    op, _, rest = stmt.partition(" ")
    op = op.lower()
    args = [a.strip() for a in ARGSPLIT.split(rest)] if rest.strip() else []
    w, r = set(), set()
    for k, a in enumerate(args):
        regs = {ALIAS[x] for x in REG.findall(a)}
        if k == 0 and not a.startswith("[") and op not in NO_DEST and not op.startswith("j"):
            w |= regs
            if op not in PURE_DEST or op in MERGE_OPS or a in NARROW:
                r |= regs
        else:
            r |= regs
    if op in ("xor", "sub") and len(args) == 2 and args[0] == args[1] and args[0] not in NARROW:
        r = set()
    if op in ("rdtsc", "rdmsr"):
        w |= {"rax", "rdx"}
    if op == "cpuid":
        w |= {"rax", "rbx", "rcx", "rdx"}
    if op == "syscall":
        w |= {"rax", "rcx", "r11"}
    if op.startswith("rep") or op in ("movsb", "movsq", "stosb", "stosq"):
        w |= {"rcx", "rsi", "rdi"}
    if op in ("mul", "div", "imul", "idiv") and len(args) == 1:
        w |= {"rax", "rdx"}
    return op, tuple(args), frozenset(w), frozenset(r)


def main(argv):
    cache_file = None
    if argv[:1] == ["--cache"]:
        cache_file, argv = argv[1], argv[2:]
    paths = []
    for a in argv:
        p = pathlib.Path(a)
        paths += sorted(p.rglob("*.pdx")) if p.is_dir() else [p]
    bodies = parse(paths, cache_file)
    by_name = collections.defaultdict(list)
    for key in bodies:
        by_name[key[1]].append(key)

    clob, calls = {}, collections.defaultdict(set)
    for key, body in bodies.items():
        pushed, popped, wrote = set(), set(), set()
        for _, stmt, _ in body:
            e = effects(stmt)
            if not e:
                continue
            op, args, w, _ = e
            if op in ("push", "pop") and args:
                (pushed if op == "push" else popped).add(ALIAS.get(args[0], args[0]))
                continue
            wrote |= w
            if op == "call" and args:
                calls[key].add(args[0])
        clob[key] = (wrote - (pushed & popped), pushed & popped)

    def name_clob(name):
        keys = by_name.get(name)
        return set().union(*(clob[k][0] for k in keys)) if keys else None

    changed = True
    while changed:
        changed = False
        for key in bodies:
            wrote, saved = clob[key]
            for callee in calls[key]:
                add = (name_clob(callee) or set()) - wrote - saved
                if add:
                    wrote |= add
                    changed = True

    hits = 0
    for (path, fn), body in bodies.items():
        for k, (ln, stmt, _) in enumerate(body):
            e = effects(stmt)
            if not e or e[0] != "call" or not e[1]:
                continue
            callee = e[1][0]
            dead = (name_clob(callee) or set()) & CALLER_SAVED
            for ln2, stmt2, ok in body[k + 1:]:
                e2 = effects(stmt2)
                if e2 is None or not dead:
                    break
                op2, _, w2, r2 = e2
                bad = r2 & dead
                if bad and not ok:
                    print(f"{path}:{ln2}: {fn}: reads {','.join(sorted(bad))} after "
                          f"`call {callee}` (line {ln}), which clobbers it: {stmt2}")
                    hits += 1
                dead -= w2
                if op2 in ("ret", "jmp", "call", "iretq", "sysretq"):
                    break
    if hits:
        print(f"[call-clobber] {hits} caller-saved register(s) read after a clobbering call. "
              "Keep the value in rbx/r12-r15, the stack, or recompute it; "
              "or mark a reviewed line `// clobber-ok: <reason>`.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
