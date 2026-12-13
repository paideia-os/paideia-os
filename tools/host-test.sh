#!/usr/bin/env bash
# L1 host tests: run a library's pure test functions natively on the host.
#
#   tools/host-test.sh <lib-dir> [tests/foo.pdx ...]
#
# A test is `pub let <name> : () -> u64 !{} @{}` or `!{mem} @{}` named
# `*_run_all` (suite driver) or, in a file with no driver, `*_case_*`.
# 0 = pass. Other effect rows need a kernel and belong in L3.
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PAIDEIA_AS="${PAIDEIA_AS:-$("${REPO_ROOT}/tools/find-paideia-as.sh")}"
RUNTIME_A="$(dirname "${PAIDEIA_AS}")/libpaideia_satellite_runtime.a"

# Libraries whose L1 suite is green and gated (push gate, build.sh).
L1_LIBS=(libpdx-unicode-tables)
# --gated [name...]: run the gated libraries (only those named, if any).
if [[ "${1:-}" == --gated ]]; then
    shift; rc=0
    for l in "${L1_LIBS[@]}"; do
        if [[ $# -eq 0 || " $* " == *" ${l} "* ]]; then
            "$0" "${REPO_ROOT}/tools/user/${l}" || rc=1
        fi
    done
    exit "${rc}"
fi

lib="$(cd "${1:?usage: host-test.sh <lib-dir> [test.pdx...] | --gated [name...]}" && pwd)"; shift
tests=("$@")
if [[ ${#tests[@]} -eq 0 ]]; then
    shopt -s nullglob; tests=("${lib}"/tests/*.pdx); shopt -u nullglob
fi
out="${REPO_ROOT}/build/host-test/$(basename "${lib}")"
mkdir -p "${out}/src" "${out}/tests"

# Library objects -> archive, so each test links only what it calls.
find "${lib}/src" -name '*.pdx' -print0 \
  | PAIDEIA_AS="${PAIDEIA_AS}" BUILD_DIR="${out}/src" \
    xargs -0 -P "$(nproc)" -I{} "${REPO_ROOT}/tools/compile-one.sh" "{}" "${lib}/src" >/dev/null
rm -f "${out}/lib.a"
find "${out}/src" -name '*.o' -print0 | xargs -0 ar rcs "${out}/lib.a"

pass=0; fail=0
for t in "${tests[@]}"; do
    name="$(basename "${t}" .pdx)"
    obj="${out}/tests/${name}.o"
    "${PAIDEIA_AS}" build --emit elf64 "${t}" -o "${obj}" 2>/dev/null
    sig='^\s*pub let ([A-Za-z_]\w*) : \(\) -> u64 !\{(mem)?\} @\{\}'
    fns=$(grep -oP "${sig}" "${t}" | awk '{print $3}' | grep '_run_all$' || true)
    [[ -z "${fns}" ]] && fns=$(grep -oP "${sig}" "${t}" | awk '{print $3}' | grep '_case_' || true)
    if [[ -z "${fns}" ]]; then
        echo "skip ${name}: no host-runnable test functions"; continue
    fi
    c="${out}/tests/${name}_main.c"
    {
        echo 'typedef unsigned long u64;'
        for f in ${fns}; do echo "u64 ${f}(void);"; done
        cat <<'C'
static long sys3(long n, long a, long b, long c) {
    long r; __asm__ volatile ("syscall" : "=a"(r) : "a"(n), "D"(a), "S"(b), "d"(c) : "rcx", "r11", "memory");
    return r;
}
static void put(const char *s) { long n = 0; while (s[n]) n++; sys3(1, 1, (long)s, n); }
static void hex(u64 v) { char b[19] = "0x"; for (int i = 0; i < 16; i++) b[2 + i] = "0123456789abcdef"[(v >> (60 - 4 * i)) & 15]; b[18] = 0; put(b); }
static int check(const char *n, u64 r) { put(r ? "FAIL " : "ok   "); put(n); if (r) { put(" -> "); hex(r); } put("\n"); return r != 0; }
void _start(void) {
    int bad = 0;
C
        for f in ${fns}; do echo "    bad += check(\"${name}::${f}\", ${f}());"; done
        echo '    sys3(60, bad, 0, 0); for (;;) {}'
        echo '}'
    } > "${c}"
    gcc -c -O1 -ffreestanding -fno-stack-protector -fno-pie -mno-red-zone -o "${c%.c}.o" "${c}"
    elf="${out}/tests/${name}.elf"
    if ! ld -static -nostdlib -o "${elf}" "${c%.c}.o" "${obj}" "${out}/lib.a" "${RUNTIME_A}" 2>"${out}/tests/${name}.ld.log"; then
        echo "FAIL ${name}: link ($(grep -oP "undefined reference to \`\K[^']+" "${out}/tests/${name}.ld.log" | sort -u | head -3 | tr '\n' ' ')...; see ${out#"${REPO_ROOT}"/}/tests/${name}.ld.log)"
        fail=$((fail + 1)); continue
    fi
    if timeout 10 "${elf}"; then pass=$((pass + 1)); else fail=$((fail + 1)); fi
done
echo "[host-test] $(basename "${lib}"): ${pass} file(s) passed, ${fail} failed"
[[ ${fail} -eq 0 ]]
