#!/usr/bin/env python3
# Runs tools/run-smoke.sh in a scratch repository whose QEMU and tools/build.sh are stand-ins: the "kernel" prints its
# build mode. A release row must boot its own release image and leave build/ a test build; a test row must refuse a
# release build/kernel.elf. Run by tools/build.sh.
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(subprocess.run(["git", "rev-parse", "--show-toplevel"], cwd=Path(__file__).resolve().parent,
                           check=True, capture_output=True, text=True).stdout.strip())
TOOLS = ("tools/run-smoke.sh", "tools/smoke/qemu.sh", "tools/smoke/kernel-mode.py")
# A git hook's GIT_DIR names the real tree; the caller's smoke and build knobs are not this test's.
ENV = {k: v for k, v in os.environ.items() if not k.startswith(("GIT_", "SMOKE_", "PAIDEIA_"))}
MODES = "# scratch\nsmoke_test\t-\t5\tfake/test.txt\t-\t-\nsmoke_release\trelease\t5\tfake/release.txt\t-\t-\n"
STUB = """    .data
    .globl {name}
    .type {name}, @object
    .size {name}, 8
{name}:
    .quad {value}
    .text
    .globl _start
_start:
    hlt
"""
QEMU = """#!/usr/bin/env bash
while (( $# )); do
    case "$1" in -kernel) kernel="$2" ;; -serial) log="${{2#file:}}" ;; esac
    shift
done
echo "${{kernel}}" >>"{repo}/build/boots"
echo "kernel mode: $(python3 -I "{repo}/tools/smoke/kernel-mode.py" mode "${{kernel}}")" >"${{log}}"
"""
BUILD = """#!/usr/bin/env bash
m="${{PAIDEIA_BUILD_MODE:-test}}" b="{repo}/build"
echo "${{m}}" >>"${{b}}/builds"
cp "${{b}}/stub-${{m}}.elf" "${{b}}/k.tmp" && mv "${{b}}/k.tmp" "${{b}}/kernel.elf"
"""

failures = []


def expect(ok, name, detail=""):
    if not ok:
        failures.append(name)
    if not ok or "-v" in sys.argv:
        print(f"{'ok  ' if ok else 'FAIL'} {name}{': ' + detail.strip() if detail else ''}")


def stub(path, value, name="_kernel_build_mode"):
    path.parent.mkdir(parents=True, exist_ok=True)
    src = path.parent / "stub.s"  # one source name, so the two modes' images differ only in the qword
    src.write_text(STUB.format(name=name, value=value))
    subprocess.run(["as", "--64", "--noexecstack", "-o", f"{src}.o", str(src)], check=True)
    subprocess.run(["ld", "-nostdlib", "-o", str(path), f"{src}.o"], check=True)


def write(path, text, mode=0o644):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    path.chmod(mode)


def kernel_mode(repo, *args):
    return subprocess.run([sys.executable, "-I", str(repo / "tools/smoke/kernel-mode.py"), *args],
                          capture_output=True, text=True)


def smoke(repo, mode, **env):
    return subprocess.Popen(["bash", "tools/run-smoke.sh", mode], cwd=repo, text=True, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, env={**ENV, "PATH": f"{repo}/bin:{ENV['PATH']}", **env})


def done(procs):
    outs = [p.communicate(timeout=60)[0] for p in procs]
    return [(p.returncode, out) for p, out in zip(procs, outs)]


def lines(path):
    return path.read_text().split() if path.exists() else []


with tempfile.TemporaryDirectory() as tmp:
    repo = Path(tmp).resolve()  # the path git rev-parse gives run-smoke.sh
    for rel in TOOLS:
        (repo / rel).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(ROOT / rel, repo / rel)
    write(repo / "tools/smoke/modes.tsv", MODES)
    write(repo / "tools/smoke/blocked.tsv", "# none\n")
    write(repo / "tests/fake/test.txt", "kernel mode: test\n")
    write(repo / "tests/fake/release.txt", "kernel mode: release\n")
    write(repo / "tools/build.sh", BUILD.format(repo=repo), 0o755)
    write(repo / "bin/qemu-system-x86_64", QEMU.format(repo=repo), 0o755)
    subprocess.run(["git", "init", "-q", str(repo)], check=True, env=ENV)
    build, kernel = repo / "build", repo / "build/kernel.elf"
    build.mkdir()
    stub(build / "stub-test.elf", 0)
    stub(build / "stub-release.elf", 1)

    # The helper: a patched test image is the release link, byte for byte; anything else fails closed.
    p = kernel_mode(repo, "release", str(build / "stub-test.elf"), str(repo / "out/patched.elf"))
    expect(p.returncode == 0 and (repo / "out/patched.elf").read_bytes() == (build / "stub-release.elf").read_bytes(),
           "a patched test image equals the release image", p.stderr)
    stub(repo / "out/odd.elf", 7)
    stub(repo / "out/bare.elf", 0, name="_other_qword")
    for name, path, want in (("a value outside the modes", "out/odd.elf", "holds 7"),
                             ("no build-mode symbol", "out/bare.elf", "no _kernel_build_mode"),
                             ("not an ELF", "tools/smoke/modes.tsv", "not an ELF64")):
        p = kernel_mode(repo, "mode", str(repo / path))
        expect(p.returncode == 2 and want in p.stderr and not p.stdout, name, p.stderr)

    # A release row beside a test row, then a test row that skips the build: each boots its own mode.
    shutil.copy(build / "stub-test.elf", kernel)
    runs = done([smoke(repo, "smoke_release", SMOKE_SKIP_BUILD="1"), smoke(repo, "smoke_test")])
    runs += done([smoke(repo, "smoke_test", SMOKE_SKIP_BUILD="1")])
    for rc, out in runs:
        expect(rc == 0, "a release row beside and before test rows", out)
    expect(kernel_mode(repo, "mode", str(kernel)).stdout.strip() == "test" and "release" not in lines(build / "builds"),
           "build/ stays a test build", " ".join(lines(build / "builds")))
    expect(sorted(lines(build / "boots")) == sorted([str(build / "smoke/smoke_release.kernel.elf"), str(kernel), str(kernel)]),
           "the release row boots its own image", " ".join(lines(build / "boots")))

    # The guard: a release build/kernel.elf (a hand-run release build) is refused by every row, not booted.
    shutil.copy(build / "stub-release.elf", kernel)
    booted = len(lines(build / "boots"))
    for mode in ("smoke_test", "smoke_release"):
        [(rc, out)] = done([smoke(repo, mode, SMOKE_SKIP_BUILD="1")])
        expect(rc == 2 and "build/kernel.elf is a release build" in out, f"{mode} refuses a release build/kernel.elf", out)
    expect(len(lines(build / "boots")) == booted, "a refused row boots nothing")

    # A row that builds asks for a test build, whatever the caller exported.
    [(rc, out)] = done([smoke(repo, "smoke_release", PAIDEIA_BUILD_MODE="release")])
    expect(rc == 0 and lines(build / "builds")[-1:] == ["test"], "a release row builds in test mode", out)

if failures:
    sys.exit(f"[kernel-mode] {len(failures)} case(s) failed: {', '.join(failures)}")
print("[kernel-mode] PASS: release rows boot their own image; test rows refuse a release build")
