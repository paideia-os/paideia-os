#!/usr/bin/env python3
"""User images under build/user, read from the ELF headers and symbols the loader reads.

  extent   no PT_LOAD spans address space its sections do not fill (one p_align of slack per section):
           elf_lite_load maps all of p_memsz, so a hole costs real frames.
  budget   an image maps at most BOOT_SPAWN_MIN_FREE_FRAMES pages, the margin boot_spawn_user_task checks.
  ld-lint  no src/user/*.ld puts a location-counter jump between two sections of one PT_LOAD. With .data
           empty ld drops it and no header shows the hole, so the script is the only place the latent form shows.
  sidecar  every _init_caps kind is in KIND_SEEDABLE_TABLE, and the header's mode byte (+2) is CS_VIEW or
           CS_PRIVATE. A CS_VIEW slot is a row: no two images name one (the loader refuses the second seed at
           boot), and each is below CAP_SIDECAR_SLOT_LIMIT, the bound whole-table claims keep clear of.
           A CS_PRIVATE slot is an index of the image's own cspace: below CSPACE_SLOTS, each named once.
  tier     each entry is within the tier the loader gives the image (per-task-cspace.md §Authenticating sidecars):
           T0 embedded and boot-spawned, T1 seeded into /bin by the kernel, T2 written to /bin by init. An image
           that ships nowhere has no tier and is not checked.
           EP_FRESH is any tier's; a KSVC_REF entry names a KSVC_POLICY service of its kind (SVC-UNKNOWN) within
           that service's tier, and as init_caps_validate does, skips KIND-NOT-SEEDABLE; any other entry stays
           within its kind's KIND_SEEDABLE_TIER (SIDECAR-TIER).
Every policy also runs against a seeded violation of a real image, so a policy that cannot fail fails the gate.

Usage: verify-user-images.py [<image-dir>]
"""
import importlib.util
import pathlib
import re
import struct
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
ROOT = pathlib.Path(subprocess.run(["git", "-C", str(HERE), "rev-parse", "--show-toplevel"],
                                   capture_output=True, text=True, check=True).stdout.strip())
PAGE, MASK = 4096, (1 << 64) - 1
PT_LOAD, SHT_SYMTAB, SHT_NOBITS, SHT_DYNSYM, SHF_ALLOC, SHF_TLS = 1, 2, 8, 11, 2, 0x400
STUB = bytes(512)
KIND_SRC = "src/kernel/core/cap/kind.pdx"
SPAWN_SRC = "src/kernel/core/loader/boot_spawn.pdx"
CLAIM_SRC = "src/kernel/core/cap/slot_claim.pdx"
CSPACE_SRC = "src/kernel/core/cap/cspace_handles.pdx"
KSVC_SRC = "src/kernel/core/cap/ksvc.pdx"
BIN_SEEDS_SRC = "src/kernel/boot/witness/bin_seeds.pdx"
KERNEL_EMBED = "tools/build/userbin_embed.S"      # in the kernel image: T0, or T1 once bin_seeds writes it to /bin
INIT_EMBED = "tools/build/init_userbin_embed.S"   # written to /bin by init in ring 3: T2
KSVC_REF = 1 << 63
LD_FIXTURES = ROOT / "tests/linker/fixtures/rule3"


class Bad(Exception):
    """An image the gate cannot read is a failure, never a skip."""


def rules_tree():
    """verify-rules.py's source reader, so constants and tables are parsed one way."""
    sys.dont_write_bytecode = True  # a .pyc under tools/gates would defeat build.sh's no-op check
    spec = importlib.util.spec_from_file_location("verify_rules", HERE / "verify-rules.py")
    mod = importlib.util.module_from_spec(spec)
    sys.modules["verify_rules"] = mod
    spec.loader.exec_module(mod)
    return mod.Tree(str(ROOT)), mod.RuleError


# ---------------------------------------------------------------------------- ELF

class Elf:
    def __init__(self, name, data):
        self.name, self.data = name, data
        self.sym_at = {}  # symbol -> file offset of its table entry
        if data[:4] != b"\x7fELF" or data[4] != 2 or data[5] != 1:
            raise Bad("not an ELF64 little-endian file")
        try:
            phoff, shoff = struct.unpack_from("<QQ", data, 0x20)
            phentsize, phnum, shentsize, shnum, shstrndx = struct.unpack_from("<HHHHH", data, 0x36)
            # (type, flags, offset, vaddr, paddr, filesz, memsz, align)
            self.phdrs = [struct.unpack_from("<IIQQQQQQ", data, phoff + i * phentsize) for i in range(phnum)]
            # (name, type, flags, addr, offset, size, link, info, addralign, entsize)
            self.shdrs = [struct.unpack_from("<IIQQQQIIQQ", data, shoff + i * shentsize) for i in range(shnum)]
            strtab = self.shdrs[shstrndx][4]
            self.names = [self.cstr(strtab + h[0]) for h in self.shdrs]
        except (struct.error, IndexError, ValueError) as e:
            raise Bad(f"truncated or malformed headers ({e})") from None

    def cstr(self, off):
        return self.data[off:self.data.index(b"\0", off)].decode("utf-8", "replace")

    def loads(self):
        return [(i, p) for i, p in enumerate(self.phdrs) if p[0] == PT_LOAD]

    def sections_in(self, seg):
        """Section indices readelf maps into PT_LOAD seg (ELF_SECTION_IN_SEGMENT_STRICT)."""
        _t, _f, p_off, p_vaddr, _pa, p_filesz, p_memsz, _al = seg
        out = []
        for i, (_n, typ, flags, addr, off, size, *_r) in enumerate(self.shdrs):
            if i == 0 or not flags & SHF_ALLOC or (flags & SHF_TLS and typ == SHT_NOBITS):
                continue
            if typ != SHT_NOBITS and not (off >= p_off and off - p_off <= (p_filesz - 1) & MASK
                                          and off - p_off + size <= p_filesz):
                continue
            if addr >= p_vaddr and addr - p_vaddr <= (p_memsz - 1) & MASK and addr - p_vaddr + size <= p_memsz:
                out.append(i)
        return out

    def symbols(self):
        """{name: (value, size)}, later tables and entries winning, as readelf -s lists them."""
        syms = {}
        try:
            for _n, typ, _f, _a, off, size, link, *_r in self.shdrs:
                if typ not in (SHT_SYMTAB, SHT_DYNSYM):
                    continue
                names = self.shdrs[link][4]
                for e in range(off, off + size, 24):
                    st_name, _info, _other, _shndx, value, sz = struct.unpack_from("<IBBHQQ", self.data, e)
                    name = self.cstr(names + st_name)
                    if name:
                        syms[name], self.sym_at[name] = (value, sz), e
        except (struct.error, IndexError, ValueError) as e:
            raise Bad(f"malformed symbol table ({e})") from None
        return syms

    def offset(self, vaddr, n):
        """File offset of n bytes at vaddr inside one section with file contents, else None."""
        for _n, typ, _f, addr, off, size, *_r in self.shdrs:
            if typ != SHT_NOBITS and size and addr <= vaddr < addr + size:
                start = off + vaddr - addr
                return start if start + n <= off + size else None
        return None

    def read(self, vaddr, n):
        start = self.offset(vaddr, n)
        return None if start is None else self.data[start:start + n]

    def phdr_field(self, i, field):
        """File offset of a program header field: 0x28 p_memsz."""
        phoff, = struct.unpack_from("<Q", self.data, 0x20)
        phentsize, = struct.unpack_from("<H", self.data, 0x36)
        return phoff + i * phentsize + field


# ---------------------------------------------------------------------------- image policies

def image_tiers(root):
    """{elf name: the least trusted tier any of its shipping paths gives it}."""
    seeded = set(re.findall(r"\b(_\w+_bin_start)\b", (root / BIN_SEEDS_SRC).read_text()))
    tiers = {}
    for src, ring3 in ((KERNEL_EMBED, False), (INIT_EMBED, True)):
        for sym, name in re.findall(r"^(_\w+_bin_start):\s*\n\s*\.incbin\s+\"build/user/([^\"]+)\"",
                                    (root / src).read_text(), re.M):
            tier = 2 if ring3 else 1 if sym in seeded else 0
            tiers[name] = max(tiers.get(name, 0), tier)
    return tiers


def tier_of(name, tiers):
    """A seeded copy named ~t<N>~... is tier N; an image that ships nowhere has none (None)."""
    m = re.match(r"~t(\d)~", name)
    return int(m.group(1)) if m else tiers.get(name)


def check_tier(name, tier, slot, kind, target, tiering):
    """[(tag, message)] for one sidecar entry against the image's tier."""
    seed_tier, policy = tiering
    if target & KSVC_REF:
        idx = target & 0xFFFF
        pol = policy[idx] if idx < len(policy) else 0
        if not pol or pol & 0xFFFF != kind:
            return [("SVC-UNKNOWN", f"{name}: slot {slot} names ksvc {idx} as kind {kind:#x}; KSVC_POLICY has "
                                    f"{'no such service' if not pol else f'kind {pol & 0xFFFF:#x} there'}")]
        need = (pol >> 16) & 0xFF
        what = f"ksvc {idx}"
    elif kind == 5 and target & 0xFFFF == 0xFFFF:
        return []
    elif kind in seed_tier:
        need, what = seed_tier[kind], f"kind {kind:#x}"
    else:
        return []
    if tier is not None and tier > need:
        return [("SIDECAR-TIER", f"{name}: slot {slot} asks {what}, which needs T{need}; the image is T{tier}, "
                                 f"so its exec fails -EPERM")]
    return []


def check_images(images, budget, seedable, slot_limit, cspace_slots, tiering, tiers):
    """[(tag, message)] for [(name, bytes)]; also returns a summary dict."""
    out, slot_owner = [], {}
    info = {"images": 0, "sidecars": 0, "max_pages": 0}
    for name, data in images:
        info["images"] += 1
        try:
            elf = Elf(name, data)
            loads = elf.loads()
            if not loads:
                raise Bad("no PT_LOAD")
            pages = 0
            for n, (i, seg) in enumerate(loads):
                secs = elf.sections_in(seg)
                if not secs:
                    raise Bad(f"PT_LOAD {n} maps no section")
                content = sum(elf.shdrs[s][5] for s in secs)
                limit = content + (seg[7] or PAGE) * len(secs)
                if seg[6] > limit:
                    out.append(("EXTENT-HOLE", f"{name}: PT_LOAD {n} p_memsz {seg[6]} > {limit} "
                                f"(sections {','.join(elf.names[s] for s in secs)} hold {content} bytes, plus "
                                f"one p_align each); look for a `. = <addr>;` inside one PHDR of its .ld"))
                pages += (seg[6] + PAGE - 1) // PAGE
            info["max_pages"] = max(info["max_pages"], pages)
            if pages > budget:
                out.append(("PAGE-BUDGET", f"{name}: maps {pages} pages > BOOT_SPAWN_MIN_FREE_FRAMES ({budget})"))
            syms = elf.symbols()
            if "_init_caps" not in syms or "_init_caps_count" not in syms:
                continue
            info["sidecars"] += 1
            raw = elf.read(syms["_init_caps_count"][0], 8)
            if raw is None:
                raise Bad("_init_caps_count is not in a loadable section")
            count = struct.unpack("<Q", raw)[0] & 0xFFFF
            mode = raw[2]
            if mode > 1:
                out.append(("SIDECAR-MODE", f"{name}: header byte +2 is {mode}; 0 is CS_VIEW, 1 CS_PRIVATE"))
                continue
            va, size = syms["_init_caps"]
            if count * 16 > size:
                out.append(("SIDECAR-OVERRUN", f"{name}: _init_caps_count {count} needs {count * 16} bytes; "
                                               f"_init_caps has {size}"))
                continue
            raw = elf.read(va, count * 16)
            if raw is None:
                raise Bad("_init_caps is not in a loadable section")
        except Bad as e:
            out.append(("UNREADABLE", f"{name}: {e}"))
            continue
        seen = set()
        for k in range(count):
            slot, kind, _rights, target = struct.unpack_from("<HHIQ", raw, k * 16)
            if kind not in seedable and not target & KSVC_REF:
                out.append(("KIND-NOT-SEEDABLE", f"{name}: slot {slot} names kind {kind:#x}, not in "
                                                 f"KIND_SEEDABLE_TABLE; the loader would refuse to spawn it"))
            out += check_tier(name, tier_of(name, tiers), slot, kind, target, tiering)
            if mode == 1:
                if slot >= cspace_slots:
                    out.append(("SIDECAR-INDEX", f"{name}: index {slot} is not below CSPACE_SLOTS ({cspace_slots})"))
                elif slot in seen:
                    out.append(("SIDECAR-INDEX", f"{name}: index {slot} is named twice; the loader refuses the image"))
                seen.add(slot)
                continue
            if slot >= slot_limit:
                out.append(("SIDECAR-SLOT-UNRESERVED", f"{name}: slot {slot} is not below CAP_SIDECAR_SLOT_LIMIT "
                                                       f"({slot_limit}), so a whole-table claim can take it first"))
            prev = slot_owner.setdefault(slot, name)
            if prev != name:
                out.append(("SLOT-COLLISION", f"{prev} and {name} both name cap slot {slot}; give them "
                                              f"disjoint slots (design/capabilities/loader-seeded-slot-allocation.md)"))
    if not images:
        out.append(("NO-IMAGES", "no *.elf to check"))
    elif not info["sidecars"]:
        out.append(("NO-SIDECARS", "no image carries an _init_caps sidecar; the sidecar policies police nothing"))
    return out, info


def seeds(images, budget, seedable, slot_limit, cspace_slots, tiering):
    """[(tag, needle, expected, images)]: copies of real images, each on one side of a policy's edge.
    A violation must yield `tag` with `needle` in its message; the edge's accepted side must not yield the tag."""
    def patched(data, *edits):
        b = bytearray(data)
        for off, fmt, value in edits:
            struct.pack_into(fmt, b, off, value)
        return bytes(b)

    elfs = []
    for name, data in images:
        try:
            e = Elf(name, data)
            e.symbols()
            elfs.append(e)
        except Bad:
            continue
    out = [("NO-IMAGES", "", True, [])]
    loaded = next((e for e in elfs if e.loads()), None)
    carried = next((e for e in elfs if {"_init_caps", "_init_caps_count"} <= e.sym_at.keys()
                    and e.offset(e.symbols()["_init_caps_count"][0], 8) is not None
                    and e.data[e.offset(e.symbols()["_init_caps_count"][0], 8) + 2] == 0
                    and e.offset(e.symbols()["_init_caps"][0], 32) is not None
                    and e.symbols()["_init_caps"][1] >= 32), None)
    bare = next((e for e in elfs if "_init_caps" not in e.sym_at), None)
    if bare:
        out.append(("NO-SIDECARS", "", True, [(bare.name, bare.data)]))
    # A zero-filled placeholder must never pass as an image.
    out.append(("UNREADABLE", "not an ELF", True, [("~seeded-stub.elf", STUB)]))
    if loaded:
        i, seg = loaded.loads()[0]
        secs = loaded.sections_in(seg)
        edge = sum(loaded.shdrs[s][5] for s in secs) + (seg[7] or PAGE) * len(secs)
        rest = sum((p[6] + PAGE - 1) // PAGE for k, p in loaded.loads()[1:])
        memsz, filesz = loaded.phdr_field(i, 0x28), loaded.phdr_field(i, 0x20)
        one = lambda *edits: [(loaded.name, patched(loaded.data, *edits))]
        out += [
            ("EXTENT-HOLE", "", True, one((memsz, "<Q", edge + 1))),
            ("EXTENT-HOLE", "", False, one((memsz, "<Q", edge))),
            # Pages are summed over every PT_LOAD and rounded up, so the edge is a page count, not a size.
            ("PAGE-BUDGET", "", True, one((memsz, "<Q", (budget + 1 - rest) * PAGE - 1))),
            ("PAGE-BUDGET", "", False, one((memsz, "<Q", (budget - rest) * PAGE))),
            ("UNREADABLE", "truncated", True, [(loaded.name, loaded.data[:100])]),
            ("UNREADABLE", "no PT_LOAD", True, one(*[(loaded.phdr_field(k, 0), "<I", 4) for k, _ in loaded.loads()])),
            ("UNREADABLE", "maps no section", True, one((memsz, "<Q", 0), (filesz, "<Q", 0))),
        ]
    if carried:
        syms = carried.symbols()
        count_off = carried.offset(syms["_init_caps_count"][0], 8)
        ents_off, ents_size = carried.offset(syms["_init_caps"][0], 16), syms["_init_caps"][1]
        count = struct.unpack_from("<Q", carried.data, count_off)[0] & 0xFFFF
        kind = struct.unpack_from("<H", carried.data, ents_off + 2)[0]
        alien = next(k for k in range(0xFFFF, 0, -1) if k not in seedable)
        other = next(k for k in sorted(seedable) if k != kind)
        mine = lambda *edits: [(carried.name, patched(carried.data, *edits))]
        out += [
            ("KIND-NOT-SEEDABLE", "", True, mine((ents_off + 2, "<H", alien))),
            ("SIDECAR-OVERRUN", "", True, mine((count_off, "<Q", ents_size // 16 + 1))),
            ("SIDECAR-OVERRUN", "", False, mine((count_off, "<Q", ents_size // 16))),
            ("SIDECAR-SLOT-UNRESERVED", "", True, mine((ents_off, "<H", slot_limit))),
            ("SIDECAR-SLOT-UNRESERVED", "", False, mine((ents_off, "<H", slot_limit - 1))),
            # The same slot under another kind is still one slot.
            ("SLOT-COLLISION", "", True, [(carried.name, carried.data), ("~" + carried.name, patched(
                carried.data, *[(ents_off + 16 * k + 2, "<H", other) for k in range(count)]))]),
            ("SIDECAR-MODE", "", True, mine((count_off + 2, "<B", 2))),
            ("SIDECAR-MODE", "", False, mine((count_off + 2, "<B", 1))),
            ("SIDECAR-INDEX", "not below", True, mine((count_off + 2, "<B", 1), (ents_off, "<H", cspace_slots))),
            ("SIDECAR-INDEX", "not below", False, mine((count_off + 2, "<B", 1), (ents_off, "<H", cspace_slots - 1))),
            ("SIDECAR-INDEX", "twice", True, mine((count_off, "<Q", 0x10002), (ents_off + 16, "<H", 0), (ents_off, "<H", 0))),
            # A CS_PRIVATE slot is the image's own: neither reserved nor shared.
            ("SIDECAR-SLOT-UNRESERVED", "", False, mine((count_off + 2, "<B", 1), (ents_off, "<H", slot_limit))),
            ("SLOT-COLLISION", "", False, [(carried.name, carried.data),
                                           ("~" + carried.name, patched(carried.data, (count_off + 2, "<B", 1)))]),
            ("UNREADABLE", "_init_caps_count is not", True, mine((carried.sym_at["_init_caps_count"] + 8, "<Q", 1 << 40))),
            ("UNREADABLE", "_init_caps is not", True, mine((carried.sym_at["_init_caps"] + 8, "<Q", 1 << 40))),
            ("UNREADABLE", "malformed symbol table", True, mine((carried.sym_at["_init_caps"], "<I", 1 << 28))),
        ]
        policy = tiering[1]
        svc = next((i for i, p in enumerate(policy) if p and p & 0xFFFF == kind), None)
        # One entry, so the case is the edit alone and no other entry of the image speaks.
        as_tier = lambda t, *edits: [(f"~t{t}~{carried.name}", patched(carried.data, (count_off, "<Q", 1), *edits))]
        raw_ep = ((ents_off + 2, "<H", 5), (ents_off + 8, "<Q", 0x20003))
        out += [
            ("SVC-UNKNOWN", "", True, as_tier(0, (ents_off + 8, "<Q", KSVC_REF | len(policy)))),
            ("SVC-UNKNOWN", "", True, as_tier(0, (ents_off + 8, "<Q", KSVC_REF | policy.index(0)))),
            # A raw endpoint id is T0's; a fresh endpoint is anyone's.
            ("SIDECAR-TIER", "", True, as_tier(1, *raw_ep)),
            ("SIDECAR-TIER", "", False, as_tier(0, *raw_ep)),
            ("SIDECAR-TIER", "", False, as_tier(2, (ents_off + 2, "<H", 5), (ents_off + 8, "<Q", 0x1FFFF))),
        ]
        # A service of a kind no sidecar may seed directly (the root volume) passes as KSVC_REF in either mode.
        far = next((i for i, p in enumerate(policy) if p and p & 0xFFFF not in seedable), None)
        if far is not None:
            ksvc_far = ((ents_off + 2, "<H", policy[far] & 0xFFFF), (ents_off + 8, "<Q", KSVC_REF | far))
            out += [
                ("KIND-NOT-SEEDABLE", "", False, as_tier(0, *ksvc_far)),
                ("KIND-NOT-SEEDABLE", "", False, as_tier(0, (count_off + 2, "<B", 1), *ksvc_far)),
                ("SVC-UNKNOWN", "", False, as_tier(0, *ksvc_far)),
                ("KIND-NOT-SEEDABLE", "", True, as_tier(0, ksvc_far[0], (ents_off + 8, "<Q", far))),
            ]
        if svc is not None:
            need = (policy[svc] >> 16) & 0xFF
            out += [
                ("SVC-UNKNOWN", "", False, as_tier(0, (ents_off + 8, "<Q", KSVC_REF | svc))),
                ("SVC-UNKNOWN", "", True, as_tier(0, (ents_off + 2, "<H", alien), (ents_off + 8, "<Q", KSVC_REF | svc))),
                ("SIDECAR-TIER", "", True, as_tier(need + 1, (ents_off + 8, "<Q", KSVC_REF | svc))),
                ("SIDECAR-TIER", "", False, as_tier(need, (ents_off + 8, "<Q", KSVC_REF | svc))),
            ]
    return out


# ---------------------------------------------------------------------------- linker scripts

def scan(text):
    """(events, problem) for one linker script; events are ("DOT", stmt, line) and
    ("SEC", name, phdr or None, line) at depth 1 of SECTIONS, in order."""
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    m = re.search(r"\bSECTIONS\b\s*\{", text)
    if not m:
        return [], "no SECTIONS block"
    i, depth, events, pending, buf = m.end(), 1, [], None, ""
    line = text[:i].count("\n") + 1
    while i < len(text) and depth > 0:
        ch = text[i]
        if ch == "\n":
            line += 1
        if ch == "{":
            if depth == 1:
                sm = re.search(r"([.\w/]+[\w.*]*)\s*(?:\(NOLOAD\))?\s*:\s*(?:ALIGN\([^)]*\)\s*)?$", buf.strip())
                pending = (sm.group(1) if sm else "?", line)
            depth += 1
            buf = ""
        elif ch == "}":
            depth -= 1
            if depth == 1 and pending is not None:
                pm = re.match(r"\s*:\s*(\w+)", text[i + 1:i + 64])
                events.append(("SEC", pending[0], pm.group(1) if pm else None, pending[1]))
                pending = None
            buf = ""
        elif ch == ";":
            # The statement is the buffer's last line: after a section closes, its ` :phdr` precedes it.
            stmt = buf.rsplit("\n", 1)[-1]
            if depth == 1 and re.match(r"^\s*\.\s*=", stmt):
                events.append(("DOT", stmt.strip(), line))
            buf = ""
        else:
            buf += ch
        i += 1
    if not any(e[0] == "SEC" and e[2] for e in events):
        return events, "no output section carries a :phdr"
    if not any(e[0] == "DOT" for e in events):
        return events, "no location-counter statement"
    return events, None


def holes(events):
    """[(phdr, first, second, line, stmt)] for each jump between two sections of one PHDR."""
    out, last = [], {}
    for idx, ev in enumerate(events):
        if ev[0] != "SEC" or ev[2] is None:
            continue
        prev = last.get(ev[2])
        if prev is not None:
            dots = [e for e in events[prev[0] + 1:idx] if e[0] == "DOT"]
            if dots:
                out.append((ev[2], prev[1], ev[1], dots[-1][2], dots[-1][1]))
        last[ev[2]] = (idx, ev[1])
    return out


def lint_text(name, text):
    events, problem = scan(text)
    out = [("LD-UNREADABLE", f"{name}: {problem}")] if problem else []
    for phdr, a, b, line, stmt in holes(events):
        out.append(("SCRIPT-HOLE", f"{name}:{line}: `{stmt};` sits between {a} and {b}, both in PHDR "
                                   f"{phdr}; it stretches that PT_LOAD instead of starting a new one"))
    return out


# Scripts the extractor must refuse to call clean, one per vacuity guard in scan().
LD_DEGENERATE = {
    "no SECTIONS block": "PHDRS { a PT_LOAD; }",
    "no output section carries a :phdr": "SECTIONS { . = 0x400000; .text : { *(.text) } }",
    "no location-counter statement": "SECTIONS { .text : { *(.text) } :a }",
}


def lint_scripts(scripts, fixtures):
    """Lint scripts; known-bad fixtures must be flagged, since the guards in scan() pass on an extractor
    that sees only the first `. =` per script, which is the jump that never matters."""
    out = [] if scripts else [("LD-UNREADABLE", "no src/user/*.ld")]
    for p in scripts:
        out += lint_text(p.name, p.read_text())
    if not fixtures:
        out.append(("LD-SELF-TEST", f"no known-bad scripts under {LD_FIXTURES.relative_to(ROOT)}"))
    for p in fixtures:
        if not any(t == "SCRIPT-HOLE" for t, _ in lint_text(p.name, p.read_text())):
            out.append(("LD-SELF-TEST", f"known-bad {p.name} not flagged"))
    return out


def lint_self_test(scripts, fixtures):
    """The lint's own refusals: each degenerate input must fail it."""
    out = [("LD-SELF-TEST", f"a script with {why} read as clean") for why, text in LD_DEGENERATE.items()
           if not any(t == "LD-UNREADABLE" and why in m for t, m in lint_text("degenerate.ld", text))]
    if not any(t == "LD-UNREADABLE" for t, _ in lint_scripts([], fixtures)):
        out.append(("LD-SELF-TEST", "an empty script set read as clean"))
    if not any(t == "LD-SELF-TEST" for t, _ in lint_scripts(scripts, [])):
        out.append(("LD-SELF-TEST", "an empty fixture set read as clean"))
    return out


# ---------------------------------------------------------------------------- driver

def main(argv):
    image_dir = pathlib.Path(argv[0]) if argv else ROOT / "build/user"
    tree, RuleError = rules_tree()
    try:
        budget = tree.const([SPAWN_SRC], "BOOT_SPAWN_MIN_FREE_FRAMES")
        seedable = set(tree.array_values([KIND_SRC], "KIND_SEEDABLE_TABLE"))
        slot_limit = tree.const([CLAIM_SRC], "CAP_SIDECAR_SLOT_LIMIT")
        cspace_slots = tree.const([CSPACE_SRC], "CSPACE_SLOTS")
        kinds = tree.array_values([KIND_SRC], "KIND_SEEDABLE_TABLE")
        tiering = (dict(zip(kinds, tree.array_values([KIND_SRC], "KIND_SEEDABLE_TIER"))),
                   tree.array_values([KSVC_SRC], "KSVC_POLICY"))
        tiers = image_tiers(ROOT)
    except RuleError as e:
        print(f"[user-images] FAIL - {e}", file=sys.stderr)
        return 1
    if not seedable:
        print(f"[user-images] FAIL - KIND_SEEDABLE_TABLE is empty in {KIND_SRC}", file=sys.stderr)
        return 1

    paths = sorted(image_dir.glob("*.elf")) if image_dir.is_dir() else []
    images = [(p.name, p.read_bytes()) for p in paths]
    problems, info = check_images(images, budget, seedable, slot_limit, cspace_slots, tiering, tiers)
    scripts = sorted((ROOT / "src/user").glob("*.ld"))
    fixtures = sorted(LD_FIXTURES.glob("*.ld")) if LD_FIXTURES.is_dir() else []
    problems += lint_scripts(scripts, fixtures) + lint_self_test(scripts, fixtures)

    seeded = seeds(images, budget, seedable, slot_limit, cspace_slots, tiering)
    for tag, needle, violating, mutant in seeded:
        if violating != any(t == tag and needle in m for t, m in
                            check_images(mutant, budget, seedable, slot_limit, cspace_slots, tiering, tiers)[0]):
            problems.append(("SEED", f"a seeded {tag} {needle!r} was {'missed' if violating else 'flagged'}: "
                                     f"the policy {'cannot fail' if violating else 'rejects what it must accept'}"))

    for tag, msg in problems:
        print(f"[user-images] {tag} {msg}", file=sys.stderr)
    if problems:
        print(f"[user-images] FAIL ({len(problems)})", file=sys.stderr)
        return 1
    print(f"[user-images] {info['images']} images (largest {info['max_pages']}/{budget} pages), "
          f"{info['sidecars']} sidecars, {len(scripts)} scripts lint clean, {len(fixtures)} known-bad flagged, "
          f"{len(seeded)} seeded edge cases hold")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
