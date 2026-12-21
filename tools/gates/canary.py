#!/usr/bin/env python3
"""Object byte-pattern canaries: run the rows of tools/gates/rules/canaries.tsv.

usage: canary.py GROUP... [--artifact REL=PATH]...
tools/build/build-user.sh runs libc, shell, child-hello and init; tools/build.sh runs kernel and product post-link.
Every row also runs against a seeded violation of its own input, so a row that cannot fail fails the gate.
"""
import argparse
import functools
import re
import struct
import subprocess
import sys
from pathlib import Path

ROOT = Path(subprocess.run(["git", "-C", str(Path(__file__).resolve().parent), "rev-parse", "--show-toplevel"],
                           capture_output=True, text=True, check=True).stdout.strip())
TABLE = ROOT / "tools/gates/rules/canaries.tsv"
STEPS = ROOT / "src/kernel/boot/steps.tsv"
HEAD = re.compile(r"^[0-9a-f]+ <(.+)>:$")
INSN = re.compile(r"^\s*[0-9a-f]+:$")
JMP = re.compile(r"^([0-9a-f]+):.*?jmp\s+([0-9a-f]+)")
SHN = {0: "*UND*", 0xFFF1: "*ABS*", 0xFFF2: "*COM*"}


class Missing(Exception):
    """The scope names something the artifact does not have."""


def read_elf(data):
    """(e_entry, {section: bytes}, {symbol: [(section, size, value)]}, {defined global symbol}) of an ELF64 file."""
    if data[:5] != b"\x7fELF\x02":
        raise Missing("not an ELF64 file")
    (entry,) = struct.unpack_from("<Q", data, 0x18)
    (shoff,) = struct.unpack_from("<Q", data, 0x28)
    shentsize, shnum, shstrndx = struct.unpack_from("<HHH", data, 0x3A)
    shdrs = [struct.unpack_from("<IIQQQQIIQQ", data, shoff + i * shentsize) for i in range(shnum)]

    def cstr(sec, off):
        start = shdrs[sec][4] + off
        return data[start:data.index(b"\0", start)].decode()

    names = [cstr(shstrndx, h[0]) for h in shdrs]
    sections, symbols, globals_ = {}, {}, set()
    for name, h in zip(names, shdrs):
        sections.setdefault(name, b"" if h[1] == 8 else data[h[4]:h[4] + h[5]])  # 8 = SHT_NOBITS
    for h in shdrs:
        if h[1] != 2:  # SHT_SYMTAB
            continue
        for off in range(h[4], h[4] + h[5], 24):
            name, info, _, shndx, value, size = struct.unpack_from("<IBBHQQ", data, off)
            sec = names[shndx] if 0 < shndx < len(names) else SHN.get(shndx, "?")
            symbols.setdefault(cstr(h[6], name), []).append((sec, size, value))
            if info >> 4 == 1 and shndx:  # STB_GLOBAL, defined
                globals_.add(cstr(h[6], name))
    return entry, sections, symbols, globals_


class Artifact:
    def __init__(self, path):
        self.path = path
        self._dis = self._elf = None
        self.views = {}

    def _exists(self):
        if not self.path.is_file():
            raise Missing(f"{self.path} not found")

    def disassembly(self):
        if self._dis is None:
            self._exists()
            out = subprocess.run(["objdump", "-d", "-M", "intel", str(self.path)], capture_output=True, text=True)
            if out.returncode:
                raise Missing(f"objdump failed on {self.path}: {out.stderr.strip()}")
            lines = out.stdout.splitlines()
            heads = {}
            for i, line in enumerate(lines):
                m = HEAD.match(line)
                if m:
                    heads.setdefault(m.group(1), i)
            self._dis = (lines, heads)
        return self._dis

    def block(self, name):
        """Lines of the function's label block, up to the next label."""
        lines, heads = self.disassembly()
        if name not in heads:
            raise Missing(f"no function {name}")
        end = heads[name] + 1
        while end < len(lines) and not HEAD.match(lines[end]):
            end += 1
        return lines[heads[name] + 1:end]

    def span(self, a, b):
        lines, heads = self.disassembly()
        if a not in heads or b not in heads or heads[b] < heads[a]:
            raise Missing(f"no span {a}..{b}")
        return lines[heads[a]:heads[b]]

    def elf(self):
        if self._elf is None:
            self._exists()
            try:
                self._elf = read_elf(self.path.read_bytes())
            except (struct.error, ValueError, IndexError) as e:
                raise Missing(f"{self.path}: malformed ELF ({e})") from e
        return self._elf

    def view(self, scope):
        if scope not in self.views:
            try:
                self.views[scope] = build_view(self, scope)
            except Missing as e:
                self.views[scope] = e
        return self.views[scope]


def norm(lines):
    return [" ".join(line.split()) for line in lines]


def byte_tokens(lines):
    out = []
    for line in lines:
        cols = line.split("\t")
        if len(cols) >= 2 and INSN.match(cols[0]):
            out += cols[1].split()
    return out


def coverage(shim, table):
    if not shim.is_file() or not table.is_file():
        raise Missing(f"{shim} or {table} not found")
    rows = {int(m[1]) for line in table.read_text().splitlines()
            if (m := re.match(r"\|\s*\**(\d+)\**\s*\|", line))}
    src = re.sub(r"//.*", "", shim.read_text())
    return {"table": rows, "shim": {int(n) for n in re.findall(r"mov\s+rax,\s*(\d+);", src)}}


@functools.lru_cache(maxsize=None)
def class_symbols(pattern):
    """Global symbols of the objects only an image with steps.tsv class CLASS links: each object that declares one of
    the class's rows, and each built from a source under one of the DIRs (pattern: CLASS DIR...)."""
    cls, *dirs = pattern.split()
    rows = {f[0] for line in STEPS.read_text().splitlines()
            if not line.startswith("#") and len(f := line.split("\t")) == 2 and f[1] == cls}
    decl = re.compile(r"^[ \t]*pub let (\w+)\s*:", re.M)
    syms = set()
    for top in ("src/kernel", "tests/kernel"):
        for src in (ROOT / top).rglob("*.pdx"):
            rel = src.relative_to(ROOT)
            if not any(rel.is_relative_to(d) for d in dirs) and not rows & set(decl.findall(src.read_text(errors="replace"))):
                continue
            # tools/build.sh's object path; a source it does not compile links into no image.
            obj = ROOT / "build" / (rel.relative_to("src/kernel") if rel.is_relative_to("src/kernel") else rel)
            if obj.with_suffix(".o").is_file():
                syms |= read_elf(obj.with_suffix(".o").read_bytes())[3]
    return frozenset(syms)


def build_view(art, scope):
    """Text views are lists of lines; byte and section views are one line of hex."""
    kind, sep, name = scope.partition(":")
    if sep and kind == "bytes":
        return [" ".join(byte_tokens(art.block(name)))]
    if sep and kind == "sym":
        entry, _, symbols, globals_ = art.elf()
        return {"globals": globals_} if name == "*" else {"entry": entry, "syms": symbols.get(name, [])}
    if sep and kind == "table":
        return coverage(art.path, ROOT / name)
    if scope == "symtab":
        return sorted(n for n, rows in art.elf()[2].items() if n and any(sec != "*UND*" for sec, _, _ in rows))
    if scope == "*":
        return norm(art.disassembly()[0])
    if scope.startswith("."):
        sections = art.elf()[1]
        if absent := [s for s in scope.split("+") if s not in sections]:
            raise Missing(f"no section {absent[0]}")
        return ["".join(sections[s].hex() for s in scope.split("+"))]
    if ".." in scope:
        return norm(art.span(*scope.split("..", 1)))
    return norm([line for part in scope.split("+") for line in art.block(part)])


def expand(scope):
    """A,B checks A and B separately; bytes:A,B and sym:A,B likewise."""
    kind, sep, names = scope.partition(":")
    if sep and kind in ("bytes", "sym"):
        return [f"{kind}:{n}" for n in names.split(",")]
    return scope.split(",") if not sep else [scope]


def first(lines, rx):
    return next((i for i, line in enumerate(lines) if rx.search(line)), None)


def blank(lines, rx):
    out = []
    for line in lines:
        for _ in range(8):
            new = rx.sub(lambda m: "~" * len(m.group()), line)
            if new == line:
                break
            line = new
        out.append(line)
    return out


def compile_check(check, pattern):
    """(check, seed): check(view) is an error or None; seed(view) is a view the row must reject."""
    name, arg = re.fullmatch(r"([a-z]+)(.*)", check).groups()
    if name in ("has", "lacks", "count", "order", "window", "between"):
        rx = [re.compile(p.strip()) for p in pattern.split(";")]
    if name == "has":
        return (lambda v: None if first(v, rx[0]) is not None else f"nothing matches {pattern}",
                lambda v: blank(v, rx[0]))
    if name == "lacks":
        # The seed injects the pattern itself, so a lacks pattern must match its own text.
        return (lambda v: None if (i := first(v, rx[0])) is None else f"forbidden match: {v[i]}",
                lambda v: v + [pattern])
    if name == "count":
        op, want = re.fullmatch(r"(>=|==|=)(.+)", arg).groups()
        ok = {">=": lambda n: n >= int(want), "==": lambda n: n == int(want),
              "=": lambda n: str(n) in want.split("|")}[op]

        def check_count(v):
            n = sum(1 for line in v if rx[0].search(line))
            return None if ok(n) else f"{n} lines match, want {arg}"

        def seed_count(v):
            i = first(v, rx[0])
            return blank(v, rx[0]) if op == ">=" else v + [v[i] if i is not None else ""]
        return check_count, seed_count
    if name == "order":
        def check_order(v):
            at = [first(v, r) for r in rx]
            if None in at:
                return f"missing {rx[at.index(None)].pattern}"
            return None if at == sorted(set(at)) else f"out of order at lines {at}"
        return check_order, lambda v: ([s for s in v if not rx[0].search(s)]
                                       + [s for s in v if rx[0].search(s)])
    if name == "window":
        n = int(arg.lstrip(":"))

        def check_window(v):
            i = first(v, rx[0])
            if i is None:
                return f"missing {rx[0].pattern}"
            win = v[i:i + n] if n > 0 else v[max(0, i + n + 1):i + 1]
            return None if first(win, rx[1]) is not None else f"nothing matches {rx[1].pattern} in the window"
        return check_window, lambda v: blank(v, rx[1])
    if name == "between":
        def check_between(v):
            i, j = first(v, rx[0]), first(v, rx[1])
            if i is None or j is None:
                return f"missing {rx[0 if i is None else 1].pattern}"
            return None if first(v[i + 1:j], rx[2]) is not None else f"nothing matches {rx[2].pattern} between"
        return check_between, lambda v: blank(v, rx[2])
    if name == "backjmp":
        return (lambda v: None if any((m := JMP.search(s)) and int(m[2], 16) < int(m[1], 16) for s in v)
                else "no backward jmp", lambda v: blank(v, re.compile("jmp")))
    if name == "eq":
        return (lambda v: None if v[0] == pattern else f"got {v[0]}",
                lambda v: [v[0][:-2] + ("ff" if v[0].endswith("00") else "00")])
    if name == "size":
        lo, hi = (int(x, 0) if x else None for x in pattern.split(".."))

        def sizes(v):  # a list view is hex, spaced (bytes:) or not (.SECTION)
            return [s for _, s, _ in v["syms"]] if isinstance(v, dict) else [len(v[0].replace(" ", "")) // 2]

        def check_size(v):
            bad = [s for s in sizes(v) if s < (lo or 0) or (hi is not None and s > hi)]
            return "no such symbol" if not sizes(v) else f"size {bad[0]} outside {pattern}" if bad else None

        def seed_size(v):
            wrong = hi + 1 if hi is not None else lo - 1
            if isinstance(v, dict):
                return {**v, "syms": [(sec, wrong, val) for sec, _, val in v["syms"]]}
            return [" ".join(["90"] * wrong)]
        return check_size, seed_size
    if name == "sym":
        sec, *size = pattern.split()

        def check_sym(v):
            for s, sz, _ in v["syms"]:
                if sec != "*" and s != sec:
                    return f"in {s}, want {sec}"
                if size and sz != int(size[0], 0):
                    return f"size {sz:#x}, want {size[0]}"
            return None if v["syms"] else "no such symbol"
        return check_sym, lambda v: {**v, "syms": [] if sec == "*" else [("?", z, a) for _, z, a in v["syms"]]}
    if name == "entry":
        return (lambda v: None if v["syms"] and all(a == v["entry"] for _, _, a in v["syms"])
                else f"e_entry {v['entry']:#x} is not this symbol", lambda v: {**v, "entry": v["entry"] + 1})
    if name == "covers":
        exempt = {int(n) for n in pattern.split()}

        def check_covers(v):
            missing = sorted(v["table"] - v["shim"] - exempt)
            stale = sorted(exempt & v["shim"] | exempt - v["table"])
            if missing:
                return f"no shim wrapper for sysnos {missing}: add one, or list it with the reason"
            return f"listed but wrapped or not in the table: {stale}; drop them from the list" if stale else None
        return check_covers, lambda v: {**v, "shim": v["shim"] - {min(v["table"] - exempt)}}
    if name == "excludes":
        def check_excludes(v):
            leaked = sorted(v["globals"] & class_symbols(pattern))
            return f"{len(leaked)} symbols leaked, among them {', '.join(leaked[:3])}" if leaked else None
        return check_excludes, lambda v: {**v, "globals": v["globals"] | {min(class_symbols(pattern))}}
    raise ValueError(f"unknown check {check}")


class Row:
    def __init__(self, line, suite, artifact, scope, check, pattern, intent):
        self.line, self.suite, self.artifact = line, suite, artifact
        self.scope, self.check, self.pattern, self.intent = scope, check, pattern, intent
        self.run, self.seed = compile_check(check, pattern)

    def verdict(self, view):
        if isinstance(view, Missing):
            return str(view)
        try:
            err = self.run(view)
            if err is None and self.run(self.seed(view)) is None:
                err = "seeded violation passed: this row cannot fail"
        except (IndexError, KeyError, TypeError, ValueError, OSError) as e:
            err = f"check {self.check} does not apply here ({e!r})"
        return err


def load(path):
    """({suite: [Row]}, {suite or group: success tag}) in table order."""
    suites, tags, current = {}, {}, None
    for n, raw in enumerate(path.read_text().splitlines(), 1):
        if not raw.strip() or raw.startswith("#"):
            continue
        cols = raw.split("\t")
        try:
            if cols[0].startswith("["):
                name = cols[0].strip("[]")
                if len(cols) > 2 and cols[2]:
                    tags[name] = cols[2]
                current = (name, cols[1]) if "/" in name else None
                if current:
                    suites.setdefault(name, [])
                continue
            if current is None or len(cols) != 4:
                raise ValueError("row outside a [group/suite] section or not 4 columns")
            suites[current[0]].append(Row(n, *current, *cols))
        except (ValueError, AttributeError, re.error) as e:
            sys.exit(f"canary: {path}:{n}: {e}")
    return suites, tags


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("groups", nargs="+")
    ap.add_argument("--artifact", action="append", default=[], metavar="REL=PATH",
                    help="check PATH where the table names REL")
    args = ap.parse_args()
    override = dict(a.split("=", 1) for a in args.artifact)
    suites, tags = load(TABLE)
    known = {s.split("/")[0] for s in suites}
    if set(args.groups) - known:
        sys.exit(f"canary: unknown group(s) {sorted(set(args.groups) - known)}; known: {sorted(known)}")
    artifacts, failed = {}, False
    for group in args.groups:
        group_ok, checks = True, 0
        for suite, rows in suites.items():
            if suite.split("/")[0] != group:
                continue
            suite_ok = True
            for row in rows:
                art = artifacts.setdefault(row.artifact, Artifact(Path(override.get(row.artifact, ROOT / row.artifact))))
                for item in expand(row.scope):
                    checks += 1
                    err = row.verdict(art.view(item))
                    if err:
                        suite_ok = False
                        print(f"canary: FAIL {suite} {item} {row.check} {row.pattern!r}: {err}"
                              f"\n        ({row.intent}; {TABLE.name}:{row.line})", file=sys.stderr)
            if suite_ok and suite in tags:
                print(tags[suite])
            group_ok &= suite_ok
        if group_ok and group in tags:
            print(tags[group])
        if group_ok:
            print(f"canary: {group}: {checks} checks pass and reject their seeded violations")
        failed |= not group_ok
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
