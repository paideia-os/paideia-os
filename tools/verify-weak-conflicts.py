#!/usr/bin/env python3
"""Weak-constant conflicts: one `pub let NAME` defined with different values
in two kernel objects. ld silently keeps one, so a reader through the symbol
gets whichever object linked first. Fails on any conflict not in KNOWN, and
on any conflicting symbol that is relocated against.

Usage: verify-weak-conflicts.py <obj>...
"""
import collections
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


def main(objs):
    vals = collections.defaultdict(dict)
    relocated = set()
    for path in objs:
        with open(path, "rb") as f:
            elf = ELFFile(f)
            symtab = elf.get_section_by_name(".symtab")
            if symtab is None:
                continue
            for sym in symtab.iter_symbols():
                if sym["st_info"]["bind"] != "STB_WEAK" or sym["st_info"]["type"] != "STT_OBJECT":
                    continue
                shndx = sym["st_shndx"]
                if not isinstance(shndx, int):
                    continue
                sec = elf.get_section(shndx)
                if sec["sh_type"] == "SHT_NOBITS":
                    continue
                off = sym["st_value"]
                vals[sym.name][path] = sec.data()[off:off + sym["st_size"]]
            for sec in elf.iter_sections():
                if isinstance(sec, RelocationSection):
                    st = elf.get_section(sec["sh_link"])
                    for rel in sec.iter_relocations():
                        relocated.add(st.get_symbol(rel["r_info_sym"]).name)
    bad = 0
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
        print(f"[weak-conflicts] {bad} weak constant(s) with conflicting values; rename one side.",
              file=sys.stderr)
        return 1
    print(f"[weak-conflicts] OK ({len(KNOWN)} known unreferenced conflicts)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
