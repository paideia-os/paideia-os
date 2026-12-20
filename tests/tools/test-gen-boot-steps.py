#!/usr/bin/env python3
# Runs tools/lib/gen-boot-steps.sh in a scratch repository: a clean table generates what it should, and each planted
# violation is refused by name. Run by tools/build.sh.
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TOOLS = ("tools/lib/gen-boot-steps.sh", "tools/gates/verify-effect-rows.py")
ENV = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}  # a git hook's GIT_DIR names the real tree
TABLE = "src/kernel/boot/steps.tsv"
WITNESS = "src/kernel/boot/witness/w.pdx"


def fn(name, sig="() -> ()", rows="!{mem} @{boot}"):
    return f"  pub let {name} : {sig} {rows} =\n    fn () -> unsafe {{\n"


TREE = {
    "src/kernel/boot/run_steps.pdx": fn("boot_run_steps", rows="!{sysreg, mem} @{boot, cap}"),
    "src/kernel/core/poll.pdx": fn("poll", "() -> u64", "!{Mem} @{}"),
    WITNESS: fn("witness_a", rows="!{sysreg, mem} @{boot, cap}") + fn("witness_b") + "  // call witness_c;\n",
    "src/kernel/boot/main.pdx": "      call witness_b;\n",
    "tests/kernel/t.pdx": fn("probe_t"),
    TABLE: "# a comment\n\nwitness_a\ttest\npoll\tboot\nprobe_t\ttest\npoll\tboot\n",
}
CASES = [  # (name, {path: text appended}, what the refusal must say)
    ("no such symbol", {TABLE: "witness_gone\ttest\n"}, f"{TABLE}:7: witness_gone is not a `pub let` function"),
    ("declared twice", {TABLE: "poll2\tboot\n", WITNESS: fn("poll2"), "src/kernel/core/poll.pdx": fn("poll2")},
     "poll2 is declared in src/kernel/boot/witness/w.pdx, src/kernel/core/poll.pdx"),
    ("takes an argument", {TABLE: "arg\tboot\n", WITNESS: fn("arg", "(u64) -> ()")}, "arg has signature `(u64) -> ()`"),
    ("returns a pair", {TABLE: "two\tboot\n", WITNESS: fn("two", "() -> (u64, u64)")}, "two has signature"),
    ("no rows", {TABLE: "bare\tboot\n", WITNESS: fn("bare", rows="")}, "bare declares no effect and capability rows"),
    ("effect past the walker's", {TABLE: "port\tboot\n", WITNESS: fn("port", rows="!{mem, PortIo} @{}")},
     "port needs effects portio, which boot_run_steps lacks"),
    ("capability past the walker's", {TABLE: "sch\ttest\n", WITNESS: fn("sch", rows="!{} @{boot, sched}")},
     "sch needs capabilities sched, which boot_run_steps lacks"),
    ("unknown class", {TABLE: "poll\tt14\n"}, f"{TABLE}:7: want symbol<TAB>class"),
    ("spaces for the tab", {TABLE: "poll boot\n"}, f"{TABLE}:7: want symbol<TAB>class"),
    ("a witness without a row", {WITNESS: fn("witness_c")}, f"{WITNESS}: witness_c has no row in {TABLE} and no caller"),
    ("a witness only a test calls", {WITNESS: fn("witness_c"), "tests/kernel/t.pdx": "      call witness_c;\n"},
     f"{WITNESS}: witness_c has no row in {TABLE} and no caller"),
    ("a boot step among the witnesses", {TABLE: "witness_b\tboot\n"},
     f"{TABLE}:7: witness_b is declared in {WITNESS}; a boot step lives in src/kernel, outside boot/witness"),
    ("a boot step reaching a witness",
     {"src/kernel/core/poll.pdx": "      call helper;\n", "src/kernel/boot/main.pdx": fn("helper") + "      call witness_b;\n"},
     f"{TABLE}: boot step poll reaches witness_b, declared in {WITNESS}, through witness_b <- helper <- poll"),
    ("a boot step in tests/", {TABLE: "probe_t\tboot\n"},
     f"{TABLE}:7: probe_t is declared in tests/kernel/t.pdx; a boot step lives in src/kernel, outside boot/witness"),
    ("a boot step tail-calling a test", {"src/kernel/core/poll.pdx": "        jmp probe_t;\n"},
     f"{TABLE}: boot step poll reaches probe_t, declared in tests/kernel/t.pdx, through probe_t <- poll"),
    ("a tail call named like a label of the next block",  # the label shadows only its own block
     {"src/kernel/core/poll.pdx": "        jmp probe_t;\n      }\n    }\n  let poll_b : () -> () !{mem} @{} =\n"
                                  "    fn () -> unsafe {\n      probe_t: jmp probe_t;\n"},
     f"{TABLE}: boot step poll reaches probe_t, declared in tests/kernel/t.pdx, through probe_t <- poll"),
]
ACCEPTED = [  # (name, {path: text appended}): a jump to its own block's label reaches nothing, whatever it is named
    ("a label named like a test function",
     {"src/kernel/core/poll.pdx": "      prd_copy:\n        jae prd_done;\n        jmp prd_copy;\n      prd_done:\n",
      "tests/kernel/t.pdx": fn("prd_copy")}),
    ("two functions sharing a label named like a test function",
     {"src/kernel/core/poll.pdx": "        call helper;\n        jne pl_out;\n      pl_out:\n",
      "src/kernel/boot/main.pdx": fn("helper") + "        jmp pl_out;\n      pl_out:  ret;\n",
      "tests/kernel/t.pdx": fn("pl_out")}),
]


def generate(extra, classes):
    with tempfile.TemporaryDirectory() as tmp:
        for rel, text in TREE.items():
            path = Path(tmp, rel)
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text + extra.get(rel, ""))
        for rel in TOOLS:
            Path(tmp, rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(ROOT / rel, Path(tmp, rel))
        subprocess.run(["git", "init", "-q", tmp], check=True, env=ENV)
        return subprocess.run(["bash", str(Path(tmp, TOOLS[0])), *classes], env=ENV, capture_output=True, text=True)


failures = []


def expect(ok, name, proc):
    if not ok:
        failures.append(name)
    if not ok or "-v" in sys.argv:
        print(f"{'ok  ' if ok else 'FAIL'} {name}: rc={proc.returncode} {(proc.stderr or proc.stdout).strip()}")


CLEAN = "[u64; 5] = [\n    &witness_a,\n    &poll,\n    &probe_t,\n    &poll,\n    0\n  ]"
for classes, body in ((["boot", "test"], CLEAN), (["boot"], "[u64; 3] = [\n    &poll,\n    &poll,\n    0\n  ]")):
    p = generate({}, classes)
    expect(p.returncode == 0 and f"pub let _boot_steps : {body}" in p.stdout, f"clean table, {' '.join(classes)}", p)
for name, extra in ACCEPTED:
    p = generate(extra, ["boot", "test"])
    expect(p.returncode == 0 and f"pub let _boot_steps : {CLEAN}" in p.stdout, name, p)
for name, extra, want in CASES:
    p = generate(extra, ["boot", "test"])
    expect(p.returncode != 0 and want in p.stderr and not p.stdout, name, p)
for name, classes in (("no class named", []), ("class nobody defines", ["boot", "t14"])):
    p = generate({}, classes)
    expect(p.returncode != 0 and "usage:" in p.stderr and not p.stdout, name, p)

if failures:
    sys.exit(f"[gen-boot-steps] {len(failures)} case(s) failed: {', '.join(failures)}")
print(f"[gen-boot-steps] PASS: {len(ACCEPTED) + 2} clean tables, {len(CASES) + 2} refusals")
