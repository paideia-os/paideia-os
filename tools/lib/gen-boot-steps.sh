#!/usr/bin/env bash
# Generate an image's boot table: the rows of src/kernel/boot/steps.tsv in the named classes, in order, 0-ended.
# Usage: bash tools/lib/gen-boot-steps.sh <class>... > build/gen/<image>/boot_steps.pdx
# Fails on a row boot_run_steps may not call (the call is indirect, so verify-effect-rows.py cannot see it)
# and on a boot row that reaches a witness or a test.
# Refusals are exercised by tests/tools/test-gen-boot-steps.py.
set -euo pipefail
export LC_ALL=C
cd "$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"

python3 -IB - "$@" <<'EOF'
import importlib.util
import pathlib
import re
import sys

TABLE, WALKER, CLASSES = "src/kernel/boot/steps.tsv", "boot_run_steps", ("boot", "test")
KERNEL, WITNESSES = "src/kernel", "src/kernel/boot/witness"
SIGNATURES = ("() -> ()", "() -> u64")
want, errs, rows = sys.argv[1:], [], []
if not want or set(want) - set(CLASSES):
    sys.exit(f"gen-boot-steps: usage: gen-boot-steps.sh <class>..., each one of: {' '.join(CLASSES)}")

# One reading of a signature's rows, shared with the gate this check stands in for.
spec = importlib.util.spec_from_file_location("effect_rows", "tools/gates/verify-effect-rows.py")
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)

for n, line in enumerate(pathlib.Path(TABLE).read_text().splitlines(), 1):
    if not line.strip() or line.startswith("#"):
        continue
    f = line.split("\t")
    if len(f) != 2 or not re.fullmatch(r"[A-Za-z_]\w*", f[0]) or f[1] not in CLASSES:
        errs.append(f"{TABLE}:{n}: want symbol<TAB>class, class one of: {' '.join(CLASSES)}")
    else:
        rows.append((n, *f))

texts = {p: p.read_text(errors="replace") for d in (KERNEL, "tests/kernel") for p in pathlib.Path(d).rglob("*.pdx")}
names = "|".join(sorted({s for _, s, _ in rows} | {WALKER}))
decls = {}


def starts_line(text, at):
    """Only blanks before `at` on its line, so prose that quotes code does not count."""
    return not text[text.rfind("\n", 0, at) + 1:at].strip()


for path, text in texts.items():
    for m in re.finditer(rf"pub let ({names})\s*:([^=]*)=", text):
        if starts_line(text, m.start()):
            decls.setdefault(m[1], []).append((path, " ".join(re.sub(r"//[^\n]*", "", m[2]).split())))


def product(path):
    """Whether the product image links path (design/kernel/image-split.md section 2)."""
    return path.is_relative_to(KERNEL) and not path.is_relative_to(WITNESSES)


def rows_of(sym):
    """(signature, effects, capabilities) of sym's one declaration, or a sentence saying why there is none."""
    found = decls.get(sym, [])
    if len(found) != 1:
        return f"is declared in {', '.join(sorted(str(p) for p, _ in found))}" if found else "is not a `pub let` function"
    r = gate.ROWS.search(found[0][1])
    if not r:
        return "declares no effect and capability rows"
    return found[0][1][:r.start()].strip(), gate.items(r[1], True), gate.items(r[2], False)


walker = rows_of(WALKER)
if isinstance(walker, str):
    sys.exit(f"gen-boot-steps: {WALKER} {walker}")
for n, sym, cls in rows:
    d = rows_of(sym)
    if isinstance(d, str):
        errs.append(f"{TABLE}:{n}: {sym} {d}")
        continue
    if cls == "boot" and not product(decls[sym][0][0]):
        errs.append(f"{TABLE}:{n}: {sym} is declared in {decls[sym][0][0]}; a boot step lives in {KERNEL}, outside boot/witness")
    if d[0] not in SIGNATURES:
        errs.append(f"{TABLE}:{n}: {sym} has signature `{d[0]}`; a step is `{'` or `'.join(SIGNATURES)}`")
    for what, have, allowed in (("effects", d[1], walker[1]), ("capabilities", d[2], walker[2])):
        if have - allowed:
            errs.append(f"{TABLE}:{n}: {sym} needs {what} {', '.join(sorted(have - allowed))}, which {WALKER} lacks")

# The product image links no witness, so nothing a boot row names, directly or through what it names, may be
# declared outside the product files. Reached by name (call, lea, &): an over-approximation, which the tree satisfies.
# A label (`name:` opening a statement; not a `block:` key) names its own unsafe block's code, as in paideia-as.
WORD, UNSAFE, BRACE = re.compile(r"[A-Za-z_]\w*"), re.compile(r"\bunsafe\s*\{"), re.compile(r"[{}]")
LABEL = re.compile(r"(?:^|;)[ \t]*([A-Za-z_]\w*)[ \t]*:(?!:|[ \t]*[{\"])", re.M)


def named(body):
    """The symbols body names: its words, less each unsafe block's labels within that block."""
    words, at = set(), 0
    for m in UNSAFE.finditer(body):
        if m.start() < at:
            continue
        depth, end = 1, len(body)
        for b in BRACE.finditer(body, m.end()):
            depth += 1 if b[0] == "{" else -1
            if not depth:
                end = b.start()
                break
        block = body[m.end():end]
        words |= set(WORD.findall(body, at, m.start())) | (set(WORD.findall(block)) - set(LABEL.findall(block)))
        at = end
    return words | set(WORD.findall(body, at))


bodies = {}
for path, text in texts.items():
    marks = list(re.finditer(r"^[ \t]*pub let (?:mut )?(\w+)\s*:", text, re.M))
    for m, nxt in zip(marks, marks[1:] + [None]):
        body = re.sub(r"//[^\n]*", "", text[m.start():nxt.start() if nxt else len(text)])
        bodies.setdefault(m[1], []).append((path, re.sub(r'"(?:[^"\\\n]|\\.)*"', '""', body)))
roots = [s for _, s, c in rows if c == "boot"]
via, todo = dict.fromkeys(roots), list(roots)
while todo:
    sym = todo.pop()
    for path, body in bodies.get(sym, []):
        if product(path):
            for word in named(body):
                if word in bodies and word not in via:
                    via[word] = sym
                    todo.append(word)
for sym, parent in sorted(via.items()):
    if parent and not any(product(p) for p, _ in bodies[sym]):
        chain = [sym]
        while via[chain[-1]]:
            chain.append(via[chain[-1]])
        errs.append(f"{TABLE}: boot step {chain[-1]} reaches {sym}, declared in {bodies[sym][0][0]}, through {' <- '.join(chain)}")

# A boot witness nobody runs tests nothing, and no other gate would say so. A caller in tests/ does not run it at boot.
used = {s for _, s, _ in rows} | {m[1] for p, t in texts.items() if p.is_relative_to(KERNEL)
                                  for m in re.finditer(r"call +(witness_\w+)", t) if starts_line(t, m.start())}
for path, text in sorted(texts.items()):
    if path.is_relative_to(WITNESSES):
        for sym in re.findall(r"^[ \t]*pub let (witness_\w+)\s*:\s*\(\) ->", text, re.M):
            if sym not in used:
                errs.append(f"{path}: {sym} has no row in {TABLE} and no caller")

steps = [s for _, s, c in rows if c in want]
if not errs and not steps:
    errs.append(f"{TABLE}: no row of class {' or '.join(want)}")
if errs:
    sys.exit("\n".join(f"gen-boot-steps: {e}" for e in errs))

print(f"// Generated by tools/lib/gen-boot-steps.sh from {TABLE}, classes: {' '.join(want)}; do not edit.")
print()
print("module BootSteps = structure {")
print()
print(f"  // What {WALKER} calls, in order; 0 ends it.")
print(f"  pub let _boot_steps : [u64; {len(steps) + 1}] = [")
for s in steps:
    print(f"    &{s},")
print("    0")
print("  ]")
print("}")
EOF
