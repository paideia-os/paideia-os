#!/usr/bin/env python3
"""Emits STATUS.md (`status`) or ECOSYSTEM_STATUS.md (`ecosystem`) on stdout from the tree alone.

Gate rows in tools/gates/rules/generated.tsv keep the committed copies equal to this output, so
every fact here is derived from checked-in files: no dates, hashes, or network. Open-issue counts
come from `tools/dev/ecosystem-issues.sh` into build/, never into a gated file.
"""
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True,
                                   text=True, check=True).stdout.strip())
SAT = ROOT / "tools/user"
RULES = ROOT / "tools/gates/rules"
PLAN = "design/roadmap/ecosystem-plan-2026-12.md"


# Build products the repo ignores are absent from a fresh checkout.
IGNORED = {ROOT / f for f in subprocess.run(["git", "ls-files", "-oi", "--exclude-standard", "--", "src", "tests"],
                                            cwd=ROOT, capture_output=True, text=True, check=True).stdout.splitlines()}


def sources(path, pattern="*.pdx"):
    return [p for p in path.rglob(pattern) if p.is_file() and p not in IGNORED]


def lines_in(path, pattern="*.pdx"):
    return sum(sum(1 for _ in p.open(errors="replace")) for p in sources(path, pattern))


def files_in(path, pattern="*.pdx"):
    return len(sources(path, pattern))


def data_rows(tsv):
    p = RULES / tsv
    if not p.exists():
        return 0
    return sum(1 for l in p.read_text().splitlines() if l.strip() and not l.startswith("#") and not l.startswith("["))


def submodules():
    out = subprocess.run(["git", "submodule", "status"], cwd=ROOT, capture_output=True, text=True).stdout
    return sorted(l.split()[1] for l in out.splitlines() if "tools/user/" in l)


def sat_tag(path):
    r = subprocess.run(["git", "-C", str(ROOT / path), "describe", "--tags", "--exact-match", "HEAD"],
                       capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else "untagged"


def changelog_top(path):
    p = ROOT / path / "CHANGELOG.md"
    if not p.exists():
        return "-"
    for l in p.read_text(errors="replace").splitlines():
        m = re.match(r"^## .*?(\d+\.\d+\.\d+)", l)
        if m:
            return m.group(1)
    return "-"


def readme_summary(path):
    p = ROOT / path / "README.md"
    if not p.exists():
        return "-"
    body = []
    for l in p.read_text(errors="replace").splitlines()[1:]:
        if l.startswith("#"):
            if body:
                break
            continue
        if l.strip():
            body.append(l.strip())
        if len(body) == 2:
            break
    text = " ".join(body)
    text = re.sub(r"\s+", " ", text).replace("|", "\\|")
    return (text[:110] + "…") if len(text) > 110 else text


def gate_modes():
    hook = (ROOT / ".githooks/pre-push").read_text()
    m = re.search(r"SMOKE_MODES=\((.*?)\)", hook, re.S)
    return set(m.group(1).split()) if m else set()


def all_modes():
    rows = [l.split("\t") for l in (ROOT / "tools/smoke/modes.tsv").read_text().splitlines()
            if l.strip() and not l.startswith("#")]
    return [r[0] for r in rows]


def seeds():
    """Image tiers per tools/gates/verify-user-images.py: T0 embedded, T1 seeded into /bin, T2 written by init."""
    seeded = set(re.findall(r"_(\w+)_bin_start", (ROOT / "src/kernel/boot/rootfs/bin_seeds.pdx").read_text()))
    init = set(re.findall(r"_init_(\w+)_bin", (ROOT / "tools/build/init_userbin_embed.S").read_text()))
    return seeded, init, list(image_rows())


def tier(img, seeded, init):
    key = img.replace(".", "_").replace("-", "_")
    return "T2 (init writes /bin)" if key in init else "T1 (kernel seeds /bin)" if key in seeded else "T0 (embedded, boot-spawned)" if img in ("init", "true", "child_hello") else "built, not shipped"


def image_rows():
    """build-user.sh IMAGES: image -> the object sets and steps its row links."""
    block = re.search(r"IMAGES=\((.*?)\n\)", (ROOT / "tools/build/build-user.sh").read_text(), re.S).group(1)
    return {m.group(1): m.group(2).split(",") for m in re.finditer(r'^\s*"(\S+)\s+\S+\s+(\S+)', block, re.M)}


def sat_sets():
    """tools/build/user-sat-sets.tsv: set -> the satellite it compiles."""
    rows = [l.split("\t") for l in (ROOT / "tools/build/user-sat-sets.tsv").read_text().splitlines() if l.strip() and not l.startswith("#")]
    return {r[0]: r[1] for r in rows}


def sat_images():
    """Images build-user.sh links from the same-named satellite's modules rather than from src/user."""
    sets = sat_sets()
    return {img for img, also in image_rows().items() if any(sets.get(x) == img for x in also)}


def build_sh_list(name):
    m = re.search(name + r"=\((.*?)\)", (ROOT / "tools/build.sh").read_text(), re.S)
    return set(m.group(1).split()) if m else set()


def host_test_gated():
    text = (ROOT / "tools/host-test.sh").read_text()
    names = set(re.search(r"L1_LIBS=\((.*?)\)", text, re.S).group(1).split())
    for row in re.findall(r'"([^"]+)"', re.search(r"PFS_SUITES=\((.*?)\)", text, re.S).group(1)):
        names.add(row.split()[0])
    names.update(n for n in ("cp", "rm", "libpdx-elevate") if f"want {n} " in text or f"want {n} &&" in text)
    return names


def pub_names(path):
    names = set()
    for p in (ROOT / path / "src").rglob("*.pdx"):
        names.update(re.findall(r"^\s*pub let (\w+)\s*:", p.read_text(errors="replace"), re.M))
    return names


def consumers(libs, tools):
    """A tool consumes a library when one of the library's pub names appears in the tool's sources."""
    names = {lib: pub_names(lib) for lib in libs}
    uses = {}
    for tool in tools:
        text = "\n".join(p.read_text(errors="replace") for p in (ROOT / tool / "src").rglob("*.pdx")) if (ROOT / tool / "src").exists() else ""
        idents = set(re.findall(r"\b[A-Za-z_]\w*\b", text))
        uses[tool] = sorted(lib.split("/")[-1] for lib in libs if lib != tool and len(names[lib] & idents) >= 2)
    return uses


def maturity(path, in_image, gated):
    if not (ROOT / path / "src").exists():
        return "scaffold"
    if in_image:
        return "shipped"
    if path.split("/")[-1] in gated and files_in(ROOT / path / "tests") > 0:
        return "tested"
    return "compiles"


def status():
    out = []
    w = out.append
    w("# PaideiaOS status")
    w("")
    w("Generated by `tools/dev/gen-status.sh` (gate row `[status]` in `tools/gates/rules/generated.tsv`); edit the")
    w("generator, not this file. History to 2026-09-05: `design/round-retrospectives/status-archive-2026-09.md`.")
    w(f"Plan and targets: `{PLAN}`.")
    w("")
    w("## Source")
    w("")
    w("| Tree | `.pdx` files | lines |")
    w("|---|---:|---:|")
    core = ROOT / "src/kernel/core"
    rows = [("src/kernel/core/" + d.name, files_in(d), lines_in(d)) for d in sorted(core.iterdir()) if d.is_dir()]
    rows += [(p, files_in(ROOT / p), lines_in(ROOT / p)) for p in ("src/kernel/boot", "src/user", "src/tools")]
    rows.sort(key=lambda r: -r[2])
    for name, f, n in rows:
        if n:
            w(f"| `{name}` | {f} | {n:,} |")
    w(f"| **src total** | {files_in(ROOT / 'src')} | {lines_in(ROOT / 'src'):,} |")
    w(f"| tests | {files_in(ROOT / 'tests')} | {lines_in(ROOT / 'tests'):,} |")
    w("")
    w("## Verification")
    w("")
    gate = gate_modes()
    modes = all_modes()
    xfail = data_rows("l1-kernel-xfail.tsv")
    w("| Level | Count |")
    w("|---|---:|")
    w(f"| L1 kernel witness files (`tests/kernel`) | {files_in(ROOT / 'tests/kernel')} ({xfail} xfail) |")
    w(f"| L1 satellite test files (gated: {', '.join(sorted(host_test_gated()))}) | {sum(files_in(ROOT / s / 'tests') for s in submodules() + ['tools/user/libpdx-pds-parser', 'tools/user/libpdx-unicode-tables', 'tools/user/libpdx-pipeline-rt'])} |")
    w(f"| L2 differential test files (`tools/l2/tests`) | {files_in(ROOT / 'tools/l2/tests', '*.rs')} |")
    w(f"| QEMU smoke modes | {len(modes)} ({len([m for m in modes if m in gate])} in the push gate) |")
    w(f"| Files under `tests/fuzz` | {files_in(ROOT / 'tests/fuzz', '*')} |")
    w("")
    w("Smoke modes outside the push gate: " + ", ".join(f"`{m}`" for m in modes if m not in gate) + ".")
    w("")
    w("## Gate rules and baselines")
    w("")
    w("| File | Data rows |")
    w("|---|---:|")
    for tsv in ("pins.tsv", "require.tsv", "confine.tsv", "forbid.tsv", "bounds.tsv", "asm.tsv", "canaries.tsv",
                "diagnostics.tsv", "generated.tsv", "owns.tsv", "relocs.tsv", "extern-rows.tsv", "fingerprint-allowlist.tsv"):
        w(f"| `{tsv}` | {data_rows(tsv)} |")
    w("")
    w("Baselines (may only shrink):")
    w("")
    w("| File | Rows |")
    w("|---|---:|")
    for tsv in ("stack-abi-baseline.tsv", "stack-abi-satellites.tsv", "effect-rows-baseline.tsv", "kernel-iface-baseline.tsv",
                "l1-kernel-xfail.tsv"):
        w(f"| `{tsv}` | {data_rows(tsv)} |")
    w("")
    w("## User images")
    w("")
    seeded, init, images = seeds()
    w("| Image | Tier |")
    w("|---|---|")
    for img in images:
        w(f"| `{img}` | {tier(img, seeded, init)} |")
    w("")
    w("## Satellites")
    w("")
    w("| Submodule | Tag | CHANGELOG top | `src` lines | test files |")
    w("|---|---|---|---:|---:|")
    for s in submodules():
        name = s.split("/")[-1]
        w(f"| `{name}` | {sat_tag(s)} | {changelog_top(s)} | {lines_in(ROOT / s / 'src'):,} | {files_in(ROOT / s / 'tests')} |")
    for s in ("libpdx-pds-parser", "libpdx-unicode-tables", "libpdx-pipeline-rt"):
        p = f"tools/user/{s}"
        w(f"| `{s}` (in tree) | - | {changelog_top(p)} | {lines_in(ROOT / p / 'src'):,} | {files_in(ROOT / p / 'tests')} |")
    w("")
    w("## Design")
    w("")
    docs = [p for p in (ROOT / "design").rglob("*.md")]
    w(f"Design docs: {len(docs)} files, {sum(sum(1 for _ in p.open(errors='replace')) for p in docs):,} lines.")
    return "\n".join(out) + "\n"


def ecosystem():
    out = []
    w = out.append
    subs = submodules()
    in_tree_libs = ["tools/user/libpdx-pds-parser", "tools/user/libpdx-unicode-tables", "tools/user/libpdx-pipeline-rt"]
    libs = sorted([s for s in subs if s.split("/")[-1].startswith("libpdx-")] + in_tree_libs)
    tools = sorted(s for s in subs if not s.split("/")[-1].startswith("libpdx-"))
    seeded, init, images = seeds()
    gated = host_test_gated()
    sets = set(sat_sets().values())
    linked = sat_images()
    uses = consumers(libs, tools)
    w("# PaideiaOS ecosystem status")
    w("")
    w("Generated by `tools/dev/gen-ecosystem-status.sh` (gate row `[ecosystem-status]`); edit the generator, not")
    w("this file. Snapshot history to 2026-09-23: `design/round-retrospectives/ecosystem-status-archive-2026-09.md`.")
    w("Open-issue counts: `bash tools/dev/ecosystem-issues.sh` writes `build/ecosystem-issues.md` (needs `gh`).")
    w(f"Plan: `{PLAN}` (P1.5 triages the org repositories that are not submodules).")
    w("")
    w("Maturity is derived: **scaffold** (no `src/`), **compiles** (gate assembles it), **tested** (its L1 suite runs")
    w("in the gate), **shipped** (linked into a user image or seeded into `/bin`).")
    w("")
    w("## Table 1 — Libraries")
    w("")
    w("| Library | Tag | Maturity | Consumers | Summary |")
    w("|---|---|---|---|---|")
    for lib in libs:
        name = lib.split("/")[-1]
        cons = sorted(t.split("/")[-1] for t in tools if name in uses[t])
        shipped = name in sets or name in build_sh_list("SAT_LIBS")
        tag = sat_tag(lib) if lib in subs else "in tree"
        w(f"| `{name}` | {tag} | {maturity(lib, shipped, gated)} | {', '.join(f'`{c}`' for c in cons) or '-'} | {readme_summary(lib)} |")
    w("")
    w("## Table 2 — Tools")
    w("")
    w("| Tool | Tag | Maturity | Ships as | Summary |")
    w("|---|---|---|---|---|")
    apps = build_sh_list("SAT_APPS")
    for t in tools:
        name = t.split("/")[-1]
        key = name.replace(".", "_")
        if name in apps:
            ship = "T1 `/bin`"
        elif name in linked:
            ship = tier(name, seeded, init)
        elif name in images:
            ship = f"not shipped; the in-tree twin `src/user/{name}.pdx` does"
        else:
            ship = "-"
        w(f"| `{name}` | {sat_tag(t)} | {maturity(t, name in apps or name in linked, gated)} | {ship} | {readme_summary(t)} |")
    w("")
    w("In-tree user programs (`src/user/*.pdx` with a link script): " + ", ".join(f"`{i}`" for i in images if i not in linked) + ".")
    w("")
    w("## Table 3 — Dependency matrix (tool → libraries whose public names it uses)")
    w("")
    short = [l.split("/")[-1] for l in libs]
    w("| Tool | " + " | ".join(f"`{s}`" for s in short) + " |")
    w("|---|" + "|".join(":-:" for _ in short) + "|")
    for t in tools:
        name = t.split("/")[-1]
        w(f"| `{name}` | " + " | ".join("●" if s in uses[t] else "" for s in short) + " |")
    return "\n".join(out) + "\n"


if __name__ == "__main__":
    mode = sys.argv[1] if len(sys.argv) > 1 else "status"
    sys.stdout.write(status() if mode == "status" else ecosystem())
