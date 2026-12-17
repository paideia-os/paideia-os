#!/usr/bin/env python3
"""Check tools/gates/rules/confine.tsv and tools/gates/rules/pins.tsv (formats in their headers).

A relocation names a symbol the way `objdump -r` prints it: section symbols by section name.
Every violation is printed; exit 1 if there is any.

Usage: verify-rules.py [--rules DIR] <repo-root> <build-dir> <obj>...
"""
import os
import struct
import sys

SHT_RELA, SHT_REL, STT_SECTION = 4, 9, 3


def relocated_names(path):
    """Names this ELF64 LE object relocates against; empty if unreadable (as objdump failing)."""
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError:
        return ()
    if data[:4] != b"\x7fELF" or data[4] != 2 or data[5] != 1:
        return ()
    mv = memoryview(data)
    shoff, = struct.unpack_from("<Q", data, 0x28)
    shentsize, shnum, shstrndx = struct.unpack_from("<HHH", data, 0x3A)
    secs = [struct.unpack_from("<IIQQQQIIQQ", data, shoff + i * shentsize) for i in range(shnum)]

    def cstr(off):
        return data[off:data.index(b"\0", off)].decode("utf-8", "replace")

    shstr_off = secs[shstrndx][4]
    names = set()
    for _name, typ, _fl, _addr, off, size, link, _info, _al, entsize in secs:
        if typ not in (SHT_RELA, SHT_REL) or size == 0:
            continue
        step = 3 if typ == SHT_RELA else 2
        idxs = {i >> 32 for i in mv[off:off + size].cast("Q")[1::step]}
        symtab = secs[link]
        str_off = secs[symtab[6]][4]
        for idx in idxs:
            if idx == 0:
                continue
            st_name, st_info, _o, st_shndx = struct.unpack_from("<IBBH", data, symtab[4] + idx * 24)
            if st_info & 0xF == STT_SECTION:
                names.add(cstr(shstr_off + secs[st_shndx][0]) if st_shndx < shnum else "")
            else:
                names.add(cstr(str_off + st_name))
    return names


def read_rules(path):
    """Yield (lineno, group, field1, field2)."""
    group = "?"
    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            line = line.rstrip("\n")
            if not line or line.startswith("#"):
                continue
            if line.startswith("[") and line.endswith("]"):
                group = line[1:-1]
                continue
            parts = line.split("\t")
            yield n, group, parts[0], (parts[1] if len(parts) == 2 else None)


def main(argv):
    rules_dir = None
    if argv[:1] == ["--rules"]:
        rules_dir, argv = argv[1], argv[2:]
    root, build, objs = argv[0], argv[1].rstrip("/") + "/", argv[2:]
    rules_dir = rules_dir or os.path.join(root, "tools", "gates", "rules")
    confine_tsv = os.path.join(rules_dir, "confine.tsv")
    pins_tsv = os.path.join(rules_dir, "pins.tsv")

    refs = {}  # symbol -> relocating objects, in argument order
    for obj in dict.fromkeys(objs):
        rel = obj[len(build):] if obj.startswith(build) else obj
        for name in relocated_names(obj):
            refs.setdefault(name, []).append(rel)

    bad = []
    n_conf = n_pin = 0
    for n, group, sym, owners in read_rules(confine_tsv):
        where = f"(confine.tsv:{n})"
        if owners is None or not owners.split():
            bad.append(f"[{group}] FAIL - malformed rule {where}")
            continue
        n_conf += 1
        own = owners.split()
        sym, _, scope = sym.partition("@")
        users = [o for o in refs.get(sym, []) if o.startswith(scope)]
        if own[0] not in users:
            bad.append(f"[{group}] FAIL - owner {own[0]} does not reference {sym}; "
                       f"the rule is vacuous {where}")
            continue
        strays = [o for o in users if o not in own]
        if strays:
            bad.append(f"[{group}] FAIL - objects other than {owners} relocate against "
                       f"{sym}: {' '.join(strays)} {where}")

    srcs = {}
    for n, group, src, decl in read_rules(pins_tsv):
        where = f"(pins.tsv:{n})"
        if not decl:
            bad.append(f"[{group}] FAIL - malformed rule {where}")
            continue
        n_pin += 1
        if src not in srcs:
            try:
                with open(os.path.join(root, src), "rb") as f:
                    srcs[src] = f.read()
            except OSError:
                srcs[src] = None
        if srcs[src] is None or decl.encode() not in srcs[src]:
            bad.append(f"[{group}] FAIL - declaration not found in {src}: {decl} {where}")

    for b in bad:
        print(b, file=sys.stderr)
    if bad:
        print(f"[rules] {len(bad)} violation(s); fix the code or, if the change is intended, "
              f"the rule in {os.path.relpath(rules_dir, root)}/ and the module header that argues it.",
              file=sys.stderr)
        return 1
    print(f"[rules] {n_conf} confinement and {n_pin} signature-pin rules hold")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
