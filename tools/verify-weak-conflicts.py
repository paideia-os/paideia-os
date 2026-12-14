#!/usr/bin/env python3
"""Weak-constant conflicts: one `pub let NAME` defined with different values
in two kernel objects. ld silently keeps one, so a reader through the symbol
gets whichever object linked first. Fails on any conflict not in KNOWN, and
on any conflicting symbol that is relocated against. Also fails when a weak data
symbol shares its name with a function: every data access resolves to the code
(paideia-as#1612).

Usage: verify-weak-conflicts.py [--cache <file>] <obj>...
"""
import collections
import os
import pickle
import sys

from elftools.elf.elffile import ELFFile
from elftools.elf.relocation import RelocationSection

# Existing conflicts, unreferenced at the time of listing. Rename to remove.
KNOWN = {
    "CAP_RIGHT_BIND_SC", "CAP_RIGHT_CREATE_SC", "CAP_RIGHT_KILL_THREAD", "CM_NAME_MAX",
    "DEQUEUE_EMPTY", "KIND_CMD_MODULE", "KIND_INTERRUPT", "KIND_UDP_SOCKET",
    "KIND_UDP_SOCKET_BASE", "MAX_CPUS", "RING_MASK", "R_CM_ALL", "R_CM_INVOKE", "R_INT_ALL",
    "TOK_IDENT", "TOK_MAX", "VRC_APPLY_FAILED", "VRC_BAD_EV", "VRC_BAD_SLOT", "VRC_EV_MAX",
}


def scan(path):
    """(weak data name -> initial bytes or None for .bss, relocated names, defined function names)."""
    weak, relocated, funcs = {}, set(), set()
    with open(path, "rb") as f:
        elf = ELFFile(f)
        symtab = elf.get_section_by_name(".symtab")
        if symtab is None:
            return weak, relocated, funcs
        for sym in symtab.iter_symbols():
            info, shndx = sym["st_info"], sym["st_shndx"]
            if not isinstance(shndx, int):
                continue
            if info["type"] == "STT_FUNC" and info["bind"] != "STB_LOCAL":
                funcs.add(sym.name)
            if info["bind"] != "STB_WEAK" or info["type"] != "STT_OBJECT":
                continue
            sec = elf.get_section(shndx)
            off = sym["st_value"]
            weak[sym.name] = None if sec["sh_type"] == "SHT_NOBITS" else sec.data()[off:off + sym["st_size"]]
        for sec in elf.iter_sections():
            if isinstance(sec, RelocationSection):
                st = elf.get_section(sec["sh_link"])
                for rel in sec.iter_relocations():
                    relocated.add(st.get_symbol(rel["r_info_sym"]).name)
    return weak, relocated, funcs


def main(argv):
    cache_file = None
    if argv[:1] == ["--cache"]:
        cache_file, argv = argv[1], argv[2:]
    cache = {}
    if cache_file and os.path.exists(cache_file):
        try:
            with open(cache_file, "rb") as f:
                cache = pickle.load(f)
        except Exception:
            cache = {}
    vals = collections.defaultdict(dict)
    relocated, funcs, weak_names, fresh = set(), {}, {}, {}
    for path in argv:
        st = os.stat(path)
        key = (st.st_mtime_ns, st.st_size)
        hit = cache.get(path)
        rec = hit[1] if hit and hit[0] == key else scan(path)
        fresh[path] = (key, rec)
        weak, rel, fns = rec
        for name, data in weak.items():
            weak_names.setdefault(name, path)
            if data is not None:
                vals[name][path] = data
        relocated |= rel
        for fn in fns:
            funcs.setdefault(fn, path)
    if cache_file:
        with open(cache_file + ".tmp", "wb") as f:
            pickle.dump(fresh, f)
        os.replace(cache_file + ".tmp", cache_file)
    bad = 0
    for name in sorted(set(weak_names) & set(funcs)):
        print(f"[weak-conflicts] {name}: weak data in {weak_names[name]} and a function in {funcs[name]}")
        bad += 1
    for name, by_obj in sorted(vals.items()):
        if len(set(by_obj.values())) < 2:
            continue
        if name in KNOWN and name not in relocated:
            continue
        why = "relocated against" if name in relocated else "new conflict"
        print(f"[weak-conflicts] {name} ({why}):")
        for path, v in sorted(by_obj.items()):
            print(f"    {int.from_bytes(v, 'little'):#x}  {path}")
        bad += 1
    if bad:
        print(f"[weak-conflicts] {bad} weak-symbol conflict(s); rename one side.",
              file=sys.stderr)
        return 1
    print(f"[weak-conflicts] OK ({len(KNOWN)} known unreferenced conflicts)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
