#!/usr/bin/env python3
"""Check the rules in tools/gates/rules/; each file's header gives its format.

Source rules (pins, forbid, require, bounds, asm, diagnostics, generated) read the tree and the compiler;
object rules (confine, relocs, opcodes) read the build. Every violation is printed; exit 1 if any.
A source run starts with the self-test, so a rule kind that can no longer fail fails the gate.

Usage: verify-rules.py [--rules DIR] [<repo-root>]                     self-test, then source rules
       verify-rules.py [--rules DIR] <repo-root> <build-dir> <obj>...   object rules
       verify-rules.py --self-test        seeded violations in tools/gates/tests/rules/
"""
import ast
import collections
import concurrent.futures
import fnmatch
import multiprocessing
import operator
import os
import re
import struct
import subprocess
import sys
import tempfile

SHT_RELA, SHT_REL, STT_SECTION = 4, 9, 3
SOURCE_KINDS = ("forbid", "pins", "require", "bounds", "asm", "diagnostics", "generated")
OBJECT_KINDS = ("confine", "relocs", "opcodes")


class RuleError(Exception):
    """A rule that cannot be evaluated; reported as a violation, never skipped."""


# ---------------------------------------------------------------------------- objects

def relocations(path):
    """{name: relocation count} of this ELF64 LE object, names as `objdump -r` prints them."""
    counts = collections.Counter()
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError:
        return counts
    if data[:4] != b"\x7fELF" or data[4] != 2 or data[5] != 1:
        return counts
    mv = memoryview(data)
    shoff, = struct.unpack_from("<Q", data, 0x28)
    shentsize, shnum, shstrndx = struct.unpack_from("<HHH", data, 0x3A)
    secs = [struct.unpack_from("<IIQQQQIIQQ", data, shoff + i * shentsize) for i in range(shnum)]

    def cstr(off):
        return data[off:data.index(b"\0", off)].decode("utf-8", "replace")

    shstr_off = secs[shstrndx][4]
    for _name, typ, _fl, _addr, off, size, link, _info, _al, _es in secs:
        if typ not in (SHT_RELA, SHT_REL) or size == 0:
            continue
        step = 3 if typ == SHT_RELA else 2
        symtab = secs[link]
        str_off = secs[symtab[6]][4]
        for idx, n in collections.Counter(i >> 32 for i in mv[off:off + size].cast("Q")[1::step]).items():
            if idx == 0:
                counts["*ABS*"] += n
                continue
            st_name, st_info, _o, st_shndx = struct.unpack_from("<IBBH", data, symtab[4] + idx * 24)
            if st_info & 0xF == STT_SECTION:
                counts[cstr(shstr_off + secs[st_shndx][0]) if st_shndx < shnum else ""] += n
            else:
                counts[cstr(str_off + st_name)] += n
    return counts


FN_HEAD = re.compile(r"^[0-9a-f]+ <(.+)>:$", re.M)


def functions(path):
    """{function: its `objdump -d` lines}; lines before the first symbol go under ""."""
    r = subprocess.run(["objdump", "-d", path], capture_output=True, text=True, errors="replace")
    dis = r.stdout if r.returncode == 0 else ""
    heads = list(FN_HEAD.finditer(dis))
    out = {"": dis[:heads[0].start()] if heads else dis}
    for m, nxt in zip(heads, heads[1:] + [None]):
        out[m.group(1)] = out.get(m.group(1), "") + dis[m.end():nxt.start() if nxt else len(dis)]
    return out


# ---------------------------------------------------------------------------- tree

def _braces(pat):
    m = re.search(r"\{([^{}]*)\}", pat)
    if not m:
        return [pat]
    return [q for alt in m.group(1).split(",") for q in _braces(pat[:m.start()] + alt + pat[m.end():])]


class Tree:
    """Repository files, read once. A scope is space-separated globs over repo-relative paths:
    `*` crosses `/`, `{a,b}` alternates, `!glob` excludes (and prunes a directory it ends in)."""

    CONST = r"pub\s+let\s+(?:{})\s*:\s*u64\s*=\s*(?P<v>0x[0-9A-Fa-f]+|\d+)"
    # pub or not; the lookbehind follows the literal so re keeps its fast prefix scan.
    ANY_CONST = r"let(?<!\wlet)\s+(?:{})\s*:\s*u64\s*=\s*(?P<v>0x[0-9A-Fa-f]+|\d+)"

    def __init__(self, root):
        self.root = root
        self._walks, self._text = {}, {}

    def _walk(self, base, prune):
        key = (base, prune)
        if key not in self._walks:
            out = []
            for dirpath, dirs, files in os.walk(os.path.join(self.root, base)):
                rel = os.path.relpath(dirpath, self.root)
                rel = "" if rel == "." else rel + "/"
                dirs[:] = sorted(d for d in dirs
                                 if not any(fnmatch.fnmatchcase(rel + d + "/", p) for p in prune))
                out += [rel + f for f in sorted(files)]
            self._walks[key] = out
        return self._walks[key]

    def files(self, scope):
        inc, exc = [], []
        for tok in scope.split():
            (exc if tok.startswith("!") else inc).extend(_braces(tok.lstrip("!")))
        prune = tuple(sorted(p[:-1] for p in exc if p.endswith("*")))
        found = set()
        for pat in inc:
            lit = re.split(r"[*?\[]", pat, maxsplit=1)[0]
            if lit == pat:
                if os.path.isfile(os.path.join(self.root, pat)):
                    found.add(pat)
                continue
            found.update(r for r in self._walk(lit[:lit.rfind("/") + 1], prune)
                         if fnmatch.fnmatchcase(r, pat))
        return sorted(r for r in found if not any(fnmatch.fnmatchcase(r, e) for e in exc))

    def text(self, rel):
        if rel not in self._text:
            try:
                with open(os.path.join(self.root, rel), encoding="utf-8", errors="replace") as f:
                    self._text[rel] = f.read()
            except OSError:
                self._text[rel] = None
        return self._text[rel]

    def _must(self, rel):
        t = self.text(rel)
        if t is None:
            raise RuleError(f"cannot read {rel}")
        return t

    def const(self, files, name):
        vals = {num(m.group("v")) for f in files
                for m in re.finditer(self.CONST.format(re.escape(name)), self._must(f))}
        if len(vals) != 1:
            raise RuleError(f"{name} is {'ambiguous' if vals else 'not declared'} in {' '.join(files)}")
        return vals.pop()

    def array_values(self, files, name):
        rx = (r"let\s+(?:mut\s+)?" + re.escape(name)
              + r"\s*:\s*\[\s*u64\s*;\s*\d+\s*\]\s*=\s*\[([^\]]*)\]")
        found = [m.group(1) for f in files for m in re.finditer(rx, self._must(f))]
        if len(found) != 1:
            raise RuleError(f"[u64; N] {name} = [...] is {'ambiguous' if found else 'not declared'} "
                            f"in {' '.join(files)}")
        toks = [t.strip() for t in re.sub(r"//[^\n]*", "", found[0]).split(",")]
        try:
            return [num(t) for t in toks if t]
        except ValueError:
            raise RuleError(f"{name} has an element that is not an integer literal") from None

    def array_len(self, files, name):
        rx = r"let\s+(?:mut\s+)?" + re.escape(name) + r"\s*:\s*\[\s*u64\s*;\s*(\d+)\s*\]"
        vals = {int(m.group(1)) for f in files for m in re.finditer(rx, self._must(f))}
        if len(vals) != 1:
            raise RuleError(f"[u64; N] {name} is {'ambiguous' if vals else 'not declared'} "
                            f"in {' '.join(files)}")
        return vals.pop()

    def consts(self, scope, name_rx):
        return [num(m.group("v")) for f in self.scoped(scope)
                for m in re.finditer(self.ANY_CONST.format(name_rx), self._must(f))]

    def arrays(self, scope, n):
        rx = r"let\s+mut\s+([A-Za-z_]\w*)\s*:\s*\[\s*u64\s*;\s*" + str(n) + r"\s*\]"
        return {m.group(1) for f in self.scoped(scope) for m in re.finditer(rx, self._must(f))}

    def scoped(self, scope):
        files = self.files(scope)
        if not files:
            raise RuleError(f"scope matches no file: {scope}")
        return files


def num(v):
    return int(v, 16) if v.startswith("0x") else int(v)


def line_at(text, pos):
    """(1-based line number, line text) at offset pos."""
    start = text.rfind("\n", 0, pos) + 1
    end = text.find("\n", pos)
    return text.count("\n", 0, pos) + 1, text[start:end if end >= 0 else len(text)]


def region(text, start, end):
    """From the first line matching start through the next line matching end (awk's /a/,/b/)."""
    lines = text.split("\n")
    s = next((i for i, l in enumerate(lines) if re.search(start, l)), None)
    if s is None:
        raise RuleError(f"region start /{start}/ not found")
    e = next((i for i in range(s + 1, len(lines)) if re.search(end, lines[i])), None)
    if e is None:
        raise RuleError(f"region end /{end}/ not found after /{start}/")
    return "\n".join(lines[s:e + 1])


def function_body(text, name):
    m = re.search(r"pub\s+let\s+" + re.escape(name) + r"\s*:", text)
    if not m:
        raise RuleError(f"function {name} not found")
    nxt = re.search(r"\n  pub\s+let\s", text[m.end():])
    return text[m.start(): m.end() + (nxt.start() if nxt else len(text))]


# ---------------------------------------------------------------------------- rule files

class Ctx:
    def __init__(self, root, rules, build=None, objs=()):
        self.root, self.rules, self.tree = root, rules, Tree(root)
        self.build = build.rstrip("/") + "/" if build else None
        self.objs = [o[len(self.build):] if self.build and o.startswith(self.build) else o
                     for o in dict.fromkeys(objs)]
        self.bad, self.groups, self.counts = [], set(), {}
        self._relocs, self.cache, self.later = {}, {}, []

    def fail(self, group, msg, where):
        self.bad.append((group, f"[{group}] FAIL - {msg} ({where})"))

    def relocs(self, obj):
        if obj not in self._relocs:
            self._relocs[obj] = relocations(os.path.join(self.build, obj))
        return self._relocs[obj]

    def rows(self, kind, arity=None):
        """Yield (where, group, columns) from <kind>.tsv; a [group] line names later rows."""
        path = os.path.join(self.rules, kind + ".tsv")
        group = "?"
        with open(path, encoding="utf-8") as f:
            for n, line in enumerate(f, 1):
                line = line.rstrip("\n")
                if not line or line.startswith("#"):
                    continue
                if line.startswith("[") and line.endswith("]"):
                    group = line[1:-1]
                    self.groups.add(group)
                    continue
                where, cols = f"{kind}.tsv:{n}", line.split("\t")
                if arity and len(cols) not in arity:
                    self.fail(group, "malformed rule", where)
                    continue
                self.counts[kind] = self.counts.get(kind, 0) + 1
                yield where, group, cols


# ---------------------------------------------------------------------------- object kinds

def k_confine(ctx):
    refs = {}
    for obj in ctx.objs:
        for name in ctx.relocs(obj):
            refs.setdefault(name, []).append(obj)
    for where, group, (sym, owners) in ctx.rows("confine", (2,)):
        own = owners.split()
        sym, _, scope = sym.partition("@")
        users = [o for o in refs.get(sym, []) if o.startswith(scope)]
        if not own or own[0] not in users:
            ctx.fail(group, f"owner {own[0] if own else '-'} does not reference {sym}; "
                            f"the rule is vacuous", where)
            continue
        strays = [o for o in users if o not in own]
        if strays:
            ctx.fail(group, f"objects other than {owners} relocate against {sym}: "
                            f"{' '.join(strays)}", where)


def k_relocs(ctx):
    for where, group, (obj, mode, syms) in ctx.rows("relocs", (3,)):
        if not os.path.isfile(os.path.join(ctx.build, obj)):
            ctx.fail(group, f"{obj} not built", where)
            continue
        counts, want = ctx.relocs(obj), syms.split()
        names = set(counts)
        if mode == "only":
            extra = sorted(names - set(want))
            if not names:
                ctx.fail(group, f"{obj} relocates against nothing; the allowlist is vacuous", where)
            elif extra:
                ctx.fail(group, f"{obj} references outside its allowlist: {' '.join(extra)}", where)
        elif mode == "all":
            missing = [s for s in want if s not in names]
            if missing:
                ctx.fail(group, f"{obj} does not reference {' '.join(missing)}", where)
        elif mode == "once":
            off = [f"{s} x{counts[s]}" for s in want if counts[s] != 1]
            if off:
                ctx.fail(group, f"{obj} must relocate against each exactly once: {', '.join(off)}", where)
        else:
            ctx.fail(group, f"mode must be only, all or once, not {mode}", where)


def k_opcodes(ctx):
    for where, group, (scope, rx, owners) in ctx.rows("opcodes", (3,)):
        own = owners.split()
        objs = [o for o in ctx.objs if o.startswith(scope)]
        todo = [o for o in objs if ("fns", o) not in ctx.cache]
        with concurrent.futures.ThreadPoolExecutor() as pool:
            for o, fns in zip(todo, pool.map(lambda o: functions(os.path.join(ctx.build, o)), todo)):
                ctx.cache[("fns", o)] = fns
        hits = [(o, f) for o in objs for f, body in ctx.cache[("fns", o)].items() if re.search(rx, body, re.M)]

        def owned(tok, hit):
            return tok in (hit[0], f"{hit[0]}:{hit[1]}")
        if own == ["-"]:
            if not objs:
                ctx.fail(group, f"no object under {scope}; the rule is vacuous", where)
            strays = hits
        else:
            if not own or not any(owned(own[0], h) for h in hits):
                ctx.fail(group, f"owner {own[0] if own else '-'} has no instruction matching /{rx}/; "
                                f"the rule is vacuous", where)
            strays = [h for h in hits if not any(owned(t, h) for t in own)]
        if strays:
            ctx.fail(group, f"/{rx}/ outside {owners}: {' '.join(f'{o}:{f}' for o, f in strays)}", where)


# ---------------------------------------------------------------------------- source kinds

def k_pins(ctx):
    for where, group, (src, decl) in ctx.rows("pins", (2,)):
        text = ctx.tree.text(src)
        if text is None or decl not in text:
            ctx.fail(group, f"declaration not found in {src}: {decl}", where)


def strip_comment(line):
    return re.split(r"//|#", line, maxsplit=1)[0]


def forbid_hits(root, rules, work):
    """(rule index, rel, line number, line) for every forbidden match; runs in a worker process.
    rules: [(regex, flags)]; work: [(rel, [rule index])], so each file is read once."""
    rxs = [re.compile(pat, re.M | (re.I if "i" in flags else 0)) for pat, flags in rules]
    hits = []
    for rel, idxs in work:
        try:
            with open(os.path.join(root, rel), encoding="utf-8", errors="replace") as f:
                text = f.read()
        except OSError:
            continue
        for k in idxs:
            rx, flags = rxs[k], rules[k][1]
            if not rx.search(text):
                continue
            if "c" in flags:  # only code: a `//` or `#` comment cannot violate
                hits += [(k, rel, n, code) for n, l in enumerate(text.split("\n"), 1)
                         if rx.search(code := strip_comment(l))]
            else:
                hits += [(k, rel, *line_at(text, m.start())) for m in rx.finditer(text)]
    return hits


def k_forbid(ctx):
    rules, meta, per_file, probes = [], [], {}, set()
    for where, group, cols in ctx.rows("forbid", (2, 3)):
        scope, pat, flags = cols[0], cols[1], (cols[2] if len(cols) == 3 else "")
        try:
            re.compile(pat)
        except re.error as e:
            ctx.fail(group, f"bad regex: {e}", where)
            continue
        files = ctx.tree.files(scope)
        if not files:
            ctx.fail(group, f"scope matches no file: {scope}", where)
        if "p" in flags:  # the pattern judges the path, not the content
            rx = re.compile(pat, re.I if "i" in flags else 0)
            for rel in files:
                if rx.search(rel):
                    ctx.fail(group, f"{rel}: path matches /{pat}/", where)
            continue
        for rel in files:
            per_file.setdefault(rel, []).append(len(rules))
        rules.append((pat, flags))
        meta.append((where, group, False))
        if "s" in flags:  # shrink-only: every excluded file still matches, so a clean one leaves the list
            for tok in scope.split():
                rel = tok[1:]
                if not tok.startswith("!") or re.search(r"[*?\[{]", rel):
                    continue
                if not os.path.isfile(os.path.join(ctx.root, rel)):
                    ctx.fail(group, f"{rel}: excluded but missing; drop it from the scope", where)
                    continue
                per_file.setdefault(rel, []).append(len(rules))
                probes.add((len(rules), rel))
            rules.append((pat, flags))
            meta.append((where, group, True))
    # Python's re has no literal prefilter for most of these patterns, so the scan is spread over
    # processes in buckets of about equal size.
    nb = 3 * (os.cpu_count() or 1)
    buckets, load = [[] for _ in range(nb)], [0] * nb
    for rel in sorted(per_file, key=lambda r: -os.path.getsize(os.path.join(ctx.root, r))):
        b = load.index(min(load))
        buckets[b].append((rel, per_file[rel]))
        load[b] += os.path.getsize(os.path.join(ctx.root, rel)) * len(per_file[rel])
    pool = concurrent.futures.ProcessPoolExecutor(mp_context=multiprocessing.get_context("fork"))
    futures = [pool.submit(forbid_hits, ctx.root, rules, b) for b in buckets if b]

    def collect():  # after the other source kinds, which run meanwhile
        hits = sorted((h for f in futures for h in f.result()), key=lambda h: h[:3])
        pool.shutdown()
        for k, rel, n, line in hits:
            if meta[k][2]:
                probes.discard((k, rel))
                continue
            ctx.fail(meta[k][1], f"{rel}:{n}: {line.strip()[:160]}", meta[k][0])
        for k, rel in sorted(probes):
            ctx.fail(meta[k][1], f"{rel}: excluded but clean; drop it from the scope (the list only shrinks)", meta[k][0])
    ctx.later.append(collect)


def k_require(ctx):
    for where, group, cols in ctx.rows("require", (2, 3, 5)):
        scope, pat = cols[0], cols[1]
        trig = cols[2] if len(cols) > 2 and cols[2] != "-" else None
        srcs = None
        if trig and trig.startswith("@"):  # `@<path> <re>`: the trigger reads another file, or a glob of them
            src, _, trig = trig[1:].partition(" ")
            srcs = {f: ctx.tree.text(f) for f in (ctx.tree.files(src) if re.search(r"[*?{]", src) else [src])}
            if not any(t is not None and re.search(trig, t, re.M) for t in srcs.values()):
                ctx.fail(group, f"trigger /{trig}/ matches nothing in {src}; the rule is vacuous", where)
                continue
        files = ctx.tree.files(scope)
        if not files:
            ctx.fail(group, f"scope matches no file: {scope}", where)
        for rel in files:
            text = ctx.tree.text(rel) or ""
            wants = {pat: None}
            if trig:
                wants = {}
                for tf, ttext in (srcs.items() if srcs else [(None, text)]):
                    for m in re.finditer(trig, ttext or "", re.M):
                        w = re.sub(r"\\(\d)", lambda k: re.escape(m.group(int(k.group(1)))), pat)
                        at = f"{tf}:{line_at(ttext, m.start())[0]}" if tf else line_at(ttext, m.start())[0]
                        wants.setdefault(w, (at, m.group(0).strip()))
                if not wants:
                    continue
            try:
                body = region(text, cols[3], cols[4]) if len(cols) == 5 else text
            except RuleError as e:
                ctx.fail(group, f"{rel}: {e}", where)
                continue
            for w, at in wants.items():
                if not re.search(w, body, re.M):
                    why = f" (line {at[0]}: {at[1]})" if at else ""
                    ctx.fail(group, f"{rel} has no match for /{w}/{why}", where)


_BINOPS = {ast.Add: operator.add, ast.Sub: operator.sub, ast.Mult: operator.mul,
           ast.FloorDiv: operator.floordiv, ast.Mod: operator.mod, ast.LShift: operator.lshift,
           ast.RShift: operator.rshift, ast.BitAnd: operator.and_, ast.BitOr: operator.or_}
_CMPOPS = {ast.Eq: operator.eq, ast.NotEq: operator.ne, ast.Lt: operator.lt, ast.LtE: operator.le,
           ast.Gt: operator.gt, ast.GtE: operator.ge, ast.In: lambda a, b: a in b,
           ast.NotIn: lambda a, b: a not in b}


class Bound:
    """Evaluates one bounds.tsv expression; `seen` keeps every name it resolved, for the message."""

    def __init__(self, tree, use):
        self.tree, self.use, self.seen = tree, use, {}

    def ev(self, node):
        t = type(node)
        if t is ast.Constant and isinstance(node.value, (int, str)):
            return node.value
        if t is ast.Name:
            return self.seen.setdefault(node.id, self.tree.const(self.use, node.id))
        if t is ast.BinOp and type(node.op) in _BINOPS:
            return _BINOPS[type(node.op)](self.ev(node.left), self.ev(node.right))
        if t is ast.UnaryOp and type(node.op) is ast.USub:
            return -self.ev(node.operand)
        if t is ast.BoolOp:
            vals = (self.ev(v) for v in node.values)
            return all(vals) if type(node.op) is ast.And else any(vals)
        if t is ast.Compare:
            left = self.ev(node.left)
            for op, rnode in zip(node.ops, node.comparators):
                right = self.ev(rnode)
                if type(op) not in _CMPOPS or not _CMPOPS[type(op)](left, right):
                    if isinstance(left, set) and isinstance(right, set):
                        self.seen["only left"] = sorted(left - right)
                        self.seen["only right"] = sorted(right - left)
                    return False
                left = right
            return True
        if t in (ast.Set, ast.List, ast.Tuple):
            vals = [self.ev(e) for e in node.elts]
            return set(vals) if t is ast.Set else vals
        if t is ast.Call and isinstance(node.func, ast.Name) and not node.keywords:
            f, args = node.func.id, node.args
            if f == "len" and len(args) == 1 and isinstance(args[0], ast.Name):
                key = f"len({args[0].id})"
                return self.seen.setdefault(key, self.tree.array_len(self.use, args[0].id))
            if f == "values" and len(args) == 1 and isinstance(args[0], ast.Name):
                key = f"values({args[0].id})"
                return self.seen.setdefault(key, self.tree.array_values(self.use, args[0].id))
            vals = [self.ev(a) for a in args]
            fns = {"len": len, "max": max, "min": min, "set": set,
                   "consts": self.tree.consts, "arrays": self.tree.arrays}
            if f in fns:
                out = fns[f](*vals)
                if isinstance(out, int):
                    self.seen[ast.unparse(node)] = out
                return out
        raise RuleError(f"unsupported expression: {ast.unparse(node)}")


def k_bounds(ctx):
    path = os.path.join(ctx.rules, "bounds.tsv")
    group, use, rows = "?", [], []
    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            line = line.rstrip("\n")
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            if line[0].isspace() and rows:
                rows[-1][3] += " " + line.strip()
            elif line.startswith("[") and line.endswith("]"):
                group, use = line[1:-1], []
                ctx.groups.add(group)
            elif line.startswith("use\t"):
                use = line.split("\t", 1)[1].split()
            else:
                rows.append([f"bounds.tsv:{n}", group, use, line])
    for where, group, use, expr in rows:
        ctx.counts["bounds"] = ctx.counts.get("bounds", 0) + 1
        b = Bound(ctx.tree, use)
        try:
            ok = b.ev(ast.parse(expr, mode="eval").body)
        except (RuleError, SyntaxError, TypeError, ValueError) as e:
            ctx.fail(group, f"{expr}: {e}", where)
            continue
        if ok is not True:
            vals = " ".join(f"{k}={v}" for k, v in b.seen.items())
            ctx.fail(group, f"{expr} does not hold: {vals}", where)


# ---------------------------------------------------------------------------- asm kinds

REGS = r"(?:r[a-d]x|rsi|rdi|rbp|rsp|r8|r9|r1[0-5])"
CAP_SCOPE = "src/*.pdx tests/*.pdx !*/.git/* !*/paideia-as/* !*/build/* !*/target/* !*/node_modules/*"
CAP_SHL = re.compile(r"shl\s+([a-z0-9]+)\s*,\s*(\d+)")
CAP_MEM = re.compile(r"\[\s*(" + REGS + r")\s*([^\]]*)\]")
CAP_WRITE = re.compile(r"^\s*mov\s+\[\s*(" + REGS + r")\s*([^\]]*)\]\s*,\s*(\S+?)\s*;")
CAP_MOVREG = re.compile(r"^\s*mov\s+(" + REGS + r")\s*,\s*(" + REGS + r")\s*;")
CAP_ADDREG = re.compile(r"^\s*add\s+(" + REGS + r")\s*,\s*(\S+?)\s*;")
CAP_KILL = re.compile(r"^\s*(?:mov|lea|pop|xor|shl|shr|sar|and|or|sub|imul|movzx|movsx)\s+("
                      + REGS + r")\s*,")
ALIAS32 = {"eax": "rax", "ebx": "rbx", "ecx": "rcx", "edx": "rdx", "esi": "rsi", "edi": "rdi",
           "ebp": "rbp", "esp": "rsp", **{f"r{n}d": f"r{n}" for n in range(8, 16)}}
CAP_KILL32 = re.compile(r"^\s*(?:mov|lea|pop|xor|shl|shr|sar|and|or|sub|add|imul|movzx|movsx)\s+("
                        + "|".join(ALIAS32) + r")\s*,")
CAP_LABEL = re.compile(r"^\s*[A-Za-z_][A-Za-z0-9_]*\s*:\s*$")
CAP_STOP = re.compile(r"\b(?:call|ret)\b|^\s*\}")
CAP_OFFSET = re.compile(r"^\+\s*(\d+)$")
CAP_XOR0 = re.compile(r"^\s*xor\s+(" + REGS + r")\s*,\s*(" + REGS + r")\s*;")
CAP_WINDOW, CAP_ZERO_LOOKBACK, DESC, SLOTS = 80, 40, 24, 256


def cap_sites(ctx, sym):
    """Classify every `<sym>` base load: V slot*8+slot*16, C constant slot*24, Z slot 0."""
    if sym in ctx.cache:
        return ctx.cache[sym]
    base = re.compile(r"(?:mov|lea)\s+([a-z0-9]+)\s*,\s*(?:\[rip \+ )?" + re.escape(sym) + r"\b")
    sites, strays, files = [], [], {}
    for rel in ctx.tree.files(CAP_SCOPE):
        raw = (ctx.tree.text(rel) or "").split("\n")
        lines = [l.split("//")[0] for l in raw]
        files[rel] = (lines, raw)
        for i, line in enumerate(lines):
            m = base.search(line)
            if not m:
                continue
            reg = m.group(1)
            shls = sorted(a for _, a in CAP_SHL.findall("\n".join(lines[max(0, i - 6): i + 10])))
            if shls == ["3", "4"]:
                sites.append((rel, i, reg, "V", None))
                continue
            am = re.search(r"add\s+" + reg + r"\s*,\s*(\d+)\s*;", lines[i + 1] if i + 1 < len(lines) else "")
            if shls:
                strays.append((rel, i + 1, f"scaling by shl {{{','.join(shls)}}} is not slot*8 + slot*16"))
            elif not am:
                sites.append((rel, i, reg, "Z", 0))
            elif int(am.group(1)) % DESC == 0 and int(am.group(1)) // DESC < SLOTS:
                sites.append((rel, i, reg, "C", int(am.group(1))))
            else:
                strays.append((rel, i + 1, f"constant offset {am.group(1)} is not slot*{DESC} "
                                           f"for a slot < {SLOTS}"))
    ctx.cache[sym] = sites, strays, files
    return ctx.cache[sym]


def cap_walk(lines, i, reg, visit, strict):
    """Feed visit(j, line, tracked) each straight-line line after site i while the base is trusted.
    strict (the stride walk) also drops the base on an add after a dereference and on a 32-bit write."""
    tracked, derefed = {reg}, False
    for j in range(i + 1, min(len(lines), i + CAP_WINDOW)):
        l = lines[j]
        if not l.strip():
            continue
        if CAP_LABEL.match(l) or CAP_STOP.search(l):
            break
        derefed |= bool(visit(j, l, tracked))
        mm, am = CAP_MOVREG.match(l), CAP_ADDREG.match(l)
        if mm:
            dst, src = mm.groups()
            if src in tracked:
                tracked.add(dst)
            elif dst in tracked:
                tracked.discard(dst)
        elif am and am.group(1) in tracked:
            if re.fullmatch(r"\d+", am.group(2)) or (strict and derefed):
                tracked.discard(am.group(1))
        elif (km := CAP_KILL.match(l)) and km.group(1) in tracked:
            tracked.discard(km.group(1))
        elif strict and (k32 := CAP_KILL32.match(l)) and ALIAS32[k32.group(1)] in tracked:
            tracked.discard(ALIAS32[k32.group(1)])
        else:
            continue
        if not tracked:
            break


def asm_cap_stride(ctx, group, where, sym, decl, floors):
    """Every site addresses one descriptor and dereferences only inside it."""
    sites, strays, files = cap_sites(ctx, sym)
    table_bytes = ctx.tree.array_len([decl], sym) * 8
    ok_ann = re.compile(r"//.*\[cap-stride-ok:\s*(\S[^\]]*)\]")
    n = dict.fromkeys(("V", "C", "Z", "derefs", "V-derefs", "seeds", "past16", "annotated"), 0)
    for rel, i, why in strays:
        ctx.fail(group, f"{rel}:{i}: {why}", where)
    for rel, i, reg, form, cbase in sites:
        lines, raw = files[rel]
        n[form] += 1
        seed = form != "V" and bool(ok_ann.search(raw[i]))
        n["seeds"] += seed

        def visit(j, l, tracked, rel=rel, form=form, cbase=cbase, seed=seed, raw=raw):
            hit = False
            for dm in CAP_MEM.finditer(l):
                if dm.group(1) not in tracked:
                    continue
                hit, expr = True, dm.group(2).strip()
                at = f"{rel}:{j + 1} [{form}]"
                if ok_ann.search(raw[j]):
                    n["annotated"] += 1
                    continue
                om = CAP_OFFSET.match(expr) if expr else None
                if expr and not om:
                    ctx.fail(group, f"{at}: [{dm.group(1)} {expr}] through a {sym} base has no "
                                    f"constant offset; annotate it [cap-stride-ok: <reason>]", where)
                    continue
                off = int(om.group(1)) if om else 0
                n["derefs"] += 1
                if form == "V":
                    n["V-derefs"] += 1
                    if off not in (0, 8, 16):
                        ctx.fail(group, f"{at}: +{off} on a variable-slot base reaches descriptor "
                                        f"slot+{off // DESC}", where)
                elif off % 8:
                    ctx.fail(group, f"{at}: +{off} is not 8-byte aligned", where)
                elif cbase + off >= table_bytes:
                    ctx.fail(group, f"{at}: +{off} from byte {cbase} is past the end of {sym} "
                                    f"({table_bytes} bytes)", where)
                elif off > 16:
                    n["past16"] += 1
                    if not seed:
                        ctx.fail(group, f"{at}: +{off} on a constant-slot base reaches the next "
                                        f"descriptor; annotate the base [cap-stride-ok: <reason>]", where)
            return hit

        cap_walk(lines, i, reg, visit, strict=True)
    n["sites"] = n["V"] + n["C"] + n["Z"]
    low = [f"{k}={n[k]}<{v}" for k, v in floors.items() if n.get(k, 0) < v]
    if low:
        ctx.fail(group, f"vacuous scan of {sym}: {' '.join(low)}; re-baseline the floors only "
                        f"with the idiom change that lowered them", where)


def asm_cap_descriptor(ctx, group, where, sym, owner, field):
    """Only <owner> writes a non-zero value to descriptor field +<field>; zero-clears revoke."""
    sites, _strays, files = cap_sites(ctx, sym)
    ok_ann = re.compile(r"//.*\[cap-descriptor-ok:\s*(\S[^\]]*)\]")
    owned = [0]

    def zero_source(lines, j, src):
        if src == "0":
            return True
        if not re.fullmatch(REGS, src):
            return False
        for k in range(j - 1, max(-1, j - 1 - CAP_ZERO_LOOKBACK), -1):
            if not lines[k].strip():
                continue
            xz = CAP_XOR0.match(lines[k])
            if xz and xz.group(1) == src == xz.group(2):
                return True
            km = CAP_KILL.match(lines[k])
            if km and km.group(1) == src:
                return False
        return False

    for rel, i, reg, _form, _cbase in sites:
        lines, raw = files[rel]

        def visit(j, l, tracked, rel=rel, lines=lines, raw=raw):
            wm = CAP_WRITE.match(l)
            if not wm or wm.group(1) not in tracked:
                return False
            expr, src = wm.group(2).strip(), wm.group(3)
            om = CAP_OFFSET.match(expr) if expr else None
            off = 0 if not expr else (int(om.group(1)) if om else None)
            if off is None or off % DESC != field or ok_ann.search(raw[j]):
                return False
            if rel == owner:
                owned[0] += 1
            elif not zero_source(lines, j, src):
                ctx.fail(group, f"{rel}:{j + 1}: non-zero write `{l.strip()}` to +{field}; only "
                                f"{owner} may, or annotate [cap-descriptor-ok: <reason>]", where)
            return False

        cap_walk(lines, i, reg, visit, strict=False)
    if not owned[0]:
        ctx.fail(group, f"{owner} has no +{field} write through a {sym} base; the rule is vacuous", where)


def asm_handoff(ctx, group, where, decl_rel, access_rel, slots, calls, regs):
    """Slots declared once in decl, stored once and loaded once in access, every call between,
    and the registers they replaced poisoned non-canonical and untouched across the span."""
    decl = [l.split("//")[0] for l in ctx.tree._must(decl_rel).split("\n")]
    code = [l.split("//")[0] for l in ctx.tree._must(access_rel).split("\n")]
    reg = r"(?:r[a-d]x|rsi|rdi|r8|r9|r1[0-5])"
    stores, loads = {}, {}
    for s in slots:
        d = re.compile(r"^\s*pub let mut\s+" + s + r"\s*:\s*u64\s*=\s*0\s*$")
        if sum(1 for l in decl if d.match(l)) != 1:
            ctx.fail(group, f"{s} must be declared once in {decl_rel} as `pub let mut {s} : u64 = 0`", where)
        for i, l in enumerate(decl):
            if s in l and not d.match(l):
                ctx.fail(group, f"{decl_rel}:{i + 1}: {s} named outside its declaration", where)
        st = re.compile(r"\bmov\s*\[\s*rip\s*\+\s*" + s + r"\s*\]\s*,\s*(" + reg + r")\s*;")
        ld = re.compile(r"\bmov\s+(" + reg + r")\s*,\s*\[\s*rip\s*\+\s*" + s + r"\s*\]\s*;")
        stores[s] = [i for i, l in enumerate(code) if st.search(l)]
        loads[s] = [i for i, l in enumerate(code) if ld.search(l)]
        if len(stores[s]) != 1 or len(loads[s]) != 1:
            ctx.fail(group, f"{s} needs one store and one load in {access_rel}: stores at "
                            f"{[i + 1 for i in stores[s]]}, loads at {[i + 1 for i in loads[s]]}", where)
        for i, l in enumerate(code):
            if (s in l and i not in stores[s] and i not in loads[s]
                    and not re.match(r"^\s*pub let mut\s+" + s + r"\b", l)):
                ctx.fail(group, f"{access_rel}:{i + 1}: {s} named outside its store and load", where)
    if any(len(stores[s]) != 1 or len(loads[s]) != 1 for s in slots):
        return
    last_store = max(stores[s][0] for s in slots)
    first_load = min(loads[s][0] for s in slots)
    if last_store >= first_load:
        ctx.fail(group, f"read at line {first_load + 1} before written at line {last_store + 1}", where)
    for c in calls:
        hits = [i for i, l in enumerate(code) if re.match(r"^\s*call\s+" + c + r"\s*;", l)]
        if not hits:
            ctx.fail(group, f"vacuous span: call {c} not found in {access_rel}", where)
        for i in hits:
            if not last_store < i < first_load:
                ctx.fail(group, f"{access_rel}:{i + 1}: call {c} outside the span "
                                f"{last_store + 1}..{first_load + 1}", where)
    poison_rx = re.compile(r"^\s*mov\s+(" + "|".join(regs) + r")\s*,\s*(0x[0-9A-Fa-f]+)\s*;")
    poisoned = {}
    for i in range(last_store + 1, first_load):
        m = poison_rx.match(code[i])
        if m and int(m.group(2), 16) >> 47 not in (0, 0x1FFFF):
            poisoned.setdefault(m.group(1), i)
    unpoisoned = [r for r in regs if r not in poisoned]
    if unpoisoned:
        ctx.fail(group, f"{' '.join(unpoisoned)} not poisoned non-canonical after the store", where)
        return
    for i in range(max(poisoned.values()) + 1, first_load):
        for r in regs:
            if re.search(r"\b" + r + r"\b", code[i]):
                ctx.fail(group, f"{access_rel}:{i + 1}: {r} named again after its poison", where)


def k_asm(ctx):
    for where, group, cols in ctx.rows("asm"):
        try:
            check, args = cols[0], cols[1:]
            if check == "ceiling" and len(args) == 3:
                src, fn, name = args
                c = ctx.tree.const([src], name)
                body = function_body(ctx.tree._must(src), fn)
                cmps = re.findall(r"cmp\s+r[a-z0-9]+\s*,\s*(\d+)\s*;\s*(?://[^\n]*)?\n\s*(j\w+)", body)
                ceil = [(int(v), j) for v, j in cmps if int(v) == c or int(v) > c // 2]
                if not ceil:
                    ctx.fail(group, f"{fn} has no ceiling compare against {name}({c})", where)
                for v, j in ceil:
                    if v != c or j != "jae":
                        ctx.fail(group, f"{fn} bounds at `cmp {v}; {j}`, not `cmp {c}; jae`", where)
            elif check == "shift" and len(args) == 3:
                src, fn, name = args
                c = ctx.tree.const([src], name)
                shifts = re.findall(r"shl\s+r[a-z0-9]+\s*,\s*(\d+)", function_body(ctx.tree._must(src), fn))
                if not shifts:
                    ctx.fail(group, f"{fn} has no shl; {name} no longer describes its addressing", where)
                for s in shifts:
                    if int(s) != c:
                        ctx.fail(group, f"{fn} shifts by {s}, not {name}({c})", where)
            elif check == "annotated" and len(args) == 2:
                src, name = args
                c, text = ctx.tree.const([src], name), ctx.tree._must(src)
                rx = r"^[^/\n]*?,\s*(0x[0-9A-Fa-f]+|\d+)\s*;\s*//\s*" + re.escape(name) + r"\b"
                imms = [(line_at(text, m.start())[0], num(m.group(1))) for m in re.finditer(rx, text, re.M)]
                if not imms:
                    ctx.fail(group, f"no immediate in {src} is annotated // {name}; the rule is vacuous", where)
                for n, v in imms:
                    if v != c:
                        ctx.fail(group, f"{src}:{n}: immediate {v} is annotated {name}({c})", where)
            elif check == "fill" and len(args) == 2:
                src, name = args
                c = ctx.tree.const([src], name)
                lines = ctx.tree._must(src).split("\n")
                fills = [i for i, l in enumerate(lines) if re.match(r"^\s*rep_stosq\s*;?\s*(//.*)?$", l)]
                if not fills:
                    ctx.fail(group, f"no rep_stosq in {src}", where)
                for i in fills:
                    cnt = next((int(m.group(1)) for j in range(i - 1, max(i - 8, -1), -1)
                                if (m := re.search(r"mov\s+rcx\s*,\s*(\d+)\s*;", lines[j]))), None)
                    if cnt != c:
                        ctx.fail(group, f"{src}:{i + 1}: rep_stosq zeroes {cnt} qwords, not {name}({c})", where)
            elif check == "cap-stride" and len(args) == 3:
                floors = {k: int(v) for k, v in (f.split("=") for f in args[2].split())}
                asm_cap_stride(ctx, group, where, args[0], args[1], floors)
            elif check == "cap-descriptor" and len(args) == 3:
                asm_cap_descriptor(ctx, group, where, args[0], args[1], int(args[2]))
            elif check == "handoff" and len(args) == 5:
                asm_handoff(ctx, group, where, args[0], args[1], *(a.split() for a in args[2:]))
            else:
                ctx.fail(group, "malformed rule", where)
        except RuleError as e:
            ctx.fail(group, str(e), where)


# ---------------------------------------------------------------------------- compiler kinds

def compiler():
    """paideia-as as the build resolves it, from this script's checkout."""
    here = os.path.dirname(os.path.abspath(__file__))
    r = subprocess.run(["bash", os.path.join(here, "..", "lib", "find-paideia-as.sh")],
                       cwd=here, capture_output=True, text=True)
    if r.returncode or not r.stdout.strip():
        raise RuleError(f"cannot locate paideia-as: {r.stderr.strip()}")
    return r.stdout.strip()


def k_diagnostics(ctx):
    rows = list(ctx.rows("diagnostics", (3,)))
    if not rows:
        return
    pas = compiler()
    with tempfile.TemporaryDirectory() as tmp:
        for where, group, (src, verdict, codes) in rows:
            path = os.path.join(ctx.root, src)
            if not os.path.isfile(path):
                ctx.fail(group, f"{src} not found", where)
                continue
            r = subprocess.run([pas, "build", "--emit", "elf64", path, "-o", os.path.join(tmp, "out.o")],
                               capture_output=True, text=True, env={**os.environ, "NO_COLOR": "1"})
            want = [] if codes == "-" else codes.split()
            seen = [c for c in want if re.search(r"\b" + re.escape(c) + r"\b", r.stderr)]
            first = next((l for l in r.stderr.splitlines() if l.startswith("error")), "no error line")
            if verdict == "reject":
                if r.returncode == 0:
                    ctx.fail(group, f"paideia-as accepted {src}", where)
                elif len(seen) != len(want):
                    ctx.fail(group, f"{src} rejected without {' '.join(c for c in want if c not in seen)}: "
                                    f"{first}", where)
            elif verdict == "accept":
                if r.returncode != 0:
                    ctx.fail(group, f"paideia-as rejected {src}: {first}", where)
                elif seen:
                    ctx.fail(group, f"{src} accepted but reported {' '.join(seen)}", where)
            else:
                ctx.fail(group, f"verdict must be accept or reject, not {verdict}", where)


def k_generated(ctx):
    # Bytes, not text: a binary target (the console font) must match exactly, not after decoding.
    for where, group, (target, gen) in ctx.rows("generated", (2,)):
        r = subprocess.run(["bash", os.path.join(ctx.root, gen)], cwd=ctx.root, capture_output=True)
        try:
            with open(os.path.join(ctx.root, target), "rb") as f:
                have = f.read()
        except OSError:
            have = None
        if r.returncode:
            err = r.stderr.decode(errors="replace").strip()[-200:]
            ctx.fail(group, f"{gen} exited {r.returncode}: {err}", where)
        elif not r.stdout:
            ctx.fail(group, f"{gen} printed nothing; an empty target would match it", where)
        elif have != r.stdout:
            ctx.fail(group, f"{target} is stale; regenerate it: bash {gen} > {target}", where)


# ---------------------------------------------------------------------------- driver

KINDS = {"pins": k_pins, "forbid": k_forbid, "require": k_require, "bounds": k_bounds,
         "asm": k_asm, "diagnostics": k_diagnostics, "generated": k_generated,
         "confine": k_confine, "relocs": k_relocs, "opcodes": k_opcodes}


def run(root, rules, build=None, objs=()):
    ctx = Ctx(root, rules, build, objs)
    for obj in objs:
        if not os.path.isfile(obj):
            ctx.fail("objects", f"{obj} does not exist", "command line")
    for kind in (OBJECT_KINDS if build else SOURCE_KINDS):
        try:
            KINDS[kind](ctx)
            if not ctx.counts.get(kind):
                ctx.fail(kind, "no rules; an emptied rule file would pass everything", f"{kind}.tsv")
        except (RuleError, OSError) as e:
            ctx.fail(kind, str(e), f"{kind}.tsv")
    for finish in ctx.later:
        finish()
    return ctx


def self_test():
    """Every [ok-*] fixture group holds and every [bad-*] one is reported."""
    here = os.path.join(os.path.dirname(os.path.abspath(__file__)), "tests", "rules")
    root, rules = os.path.join(here, "tree"), os.path.join(here, "rules")
    with tempfile.TemporaryDirectory() as build:
        objs = []
        for rel in Tree(root).files("obj/*.S"):
            out = os.path.join(build, rel[len("obj/"):-2] + ".o")
            os.makedirs(os.path.dirname(out), exist_ok=True)
            subprocess.run(["as", "--64", "-o", out, os.path.join(root, rel)], check=True)
            objs.append(out)
        ctxs = [run(root, rules), run(root, rules, build, objs)]
        # Fail-closed paths no fixture group can express.
        hollow = os.path.join(build, "hollow-rules")
        os.makedirs(hollow)
        for kind in KINDS:
            with open(os.path.join(hollow, kind + ".tsv"), "w") as f:
                f.write("# no rules\n")
        saved = os.environ.get("PAIDEIA_AS_BIN")
        os.environ["PAIDEIA_AS_BIN"] = os.path.join(build, "no-such-paideia-as")
        try:
            no_compiler = run(root, rules)
        finally:
            if saved is None:
                del os.environ["PAIDEIA_AS_BIN"]
            else:
                os.environ["PAIDEIA_AS_BIN"] = saved
        probes = {
            "a kind that no run executes": set(KINDS) - {k for c in ctxs for k in c.counts},
            "an emptied rule file that passes": (set(SOURCE_KINDS) - {g for g, _ in run(root, hollow).bad})
                                                 | (set(OBJECT_KINDS) - {g for g, _ in run(root, hollow, build, objs).bad}),
            "a missing object that passes": {"objects"} - {g for g, _ in run(root, rules, build, objs + [build + "/none.o"]).bad},
            "a missing compiler that passes": {"diagnostics"} - {g for g, m in no_compiler.bad if "cannot locate" in m},
        }
    groups = set().union(*(c.groups for c in ctxs))
    failed = {g for c in ctxs for g, _ in c.bad}
    wrong = sorted(g for g in groups | failed if g.startswith("bad-") != (g in failed))
    for c in ctxs:
        for g, msg in c.bad:
            if g in wrong or not g.startswith("bad-"):
                print(msg, file=sys.stderr)
    for g in wrong:
        print(f"[rules self-test] {g}: {'not caught' if g.startswith('bad-') else 'flagged'}", file=sys.stderr)
    for what, names in probes.items():
        if names:
            print(f"[rules self-test] {what}: {' '.join(sorted(names))}", file=sys.stderr)
    if wrong or not groups or any(probes.values()):
        return 1
    print(f"[rules self-test] {len(failed)} seeded violations caught, "
          f"{len(groups) - len(failed)} clean fixtures pass")
    return 0


def main(argv):
    if argv == ["--self-test"]:
        return self_test()
    rules = None
    if argv[:1] == ["--rules"]:
        rules, argv = argv[1], argv[2:]
    if not argv:
        here = os.path.dirname(os.path.abspath(__file__))
        argv = [subprocess.run(["git", "-C", here, "rev-parse", "--show-toplevel"],
                               capture_output=True, text=True, check=True).stdout.strip()]
    if len(argv) == 2:
        print(__doc__, file=sys.stderr)
        return 2
    root = argv[0]
    rules = rules or os.path.join(root, "tools", "gates", "rules")
    if len(argv) == 1 and self_test():
        return 1
    ctx = run(root, rules, argv[1], argv[2:]) if len(argv) > 2 else run(root, rules)
    for _, msg in ctx.bad:
        print(msg, file=sys.stderr)
    if ctx.bad:
        print(f"[rules] {len(ctx.bad)} violation(s); fix the code or, if the change is intended, the rule "
              f"in {os.path.relpath(rules, root)}/ and the module header that argues it.", file=sys.stderr)
        return 1
    print("[rules] " + ", ".join(f"{n} {k}" for k, n in ctx.counts.items()) + " rules hold")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
