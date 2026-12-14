#!/usr/bin/env bash
# L1 host tests: run a library's pure test functions natively on the host.
#
#   tools/host-test.sh <lib-dir> [tests/foo.pdx ...]
#   tools/host-test.sh --src <dir> [--src <dir>...] tests/kernel/<subsystem>/test_*.pdx
#
# A test is `pub let <name> : () -> u64 !{} @{}` or `!{mem} @{}` named
# `*_run_all` (suite driver), else `*_case_*`, else `test_*`, else `*_witness`
# (design/testing/kernel-test-runner.md).
# 0 = pass. Other effect rows need a kernel and belong in L3.
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PAIDEIA_AS="${PAIDEIA_AS:-$("${REPO_ROOT}/tools/find-paideia-as.sh")}"
PAIDEIA_AS_ID="$(stat -Lc '%n:%s:%Y' "${PAIDEIA_AS}")"
export PAIDEIA_AS PAIDEIA_AS_ID
RUNTIME_A="$(dirname "${PAIDEIA_AS}")/libpaideia_satellite_runtime.a"
# The runtime archive is built by the release profile; a dev-opt compiler has none beside it.
[[ -f "${RUNTIME_A}" ]] || RUNTIME_A="${REPO_ROOT}/tools/paideia-as/target/release/libpaideia_satellite_runtime.a"

# Libraries whose L1 suite is green and gated (push gate, build.sh).
L1_LIBS=(libpdx-unicode-tables cat libpdx-audit shell)
# --gated [name...]: run the gated libraries (only those named, if any).
if [[ "${1:-}" == --gated ]]; then
    shift; rc=0; logs=(); pids=()
    want() { [[ ${NAMES} -eq 0 || " ${ARGS} " == *" $1 "* ]]; }
    # Suites write to distinct build/host-test/<name> dirs, so they run concurrently.
    suite() { local log; log="$(mktemp)"; logs+=("${log}"); "$0" "$@" >"${log}" 2>&1 & pids+=($!); }
    NAMES=$#; ARGS="$*"
    for l in "${L1_LIBS[@]}"; do want "${l}" && suite "${REPO_ROOT}/tools/user/${l}"; done
    # Kernel-runner suites (design/testing/kernel-test-runner.md), run natively.
    want compositor && suite --src "${REPO_ROOT}/src/user/compositor" --src "${REPO_ROOT}/src/user/a11y" \
        --src "${REPO_ROOT}/src/user/input_server" "${REPO_ROOT}"/tests/kernel/compositor/test_*.pdx
    # ACPI table parsers against synthetic tables; global_lock runs against the real EC driver.
    want acpi && suite --src "${REPO_ROOT}/src/kernel/acpi" --src "${REPO_ROOT}/src/kernel/core/smp" \
        --src "${REPO_ROOT}/src/kernel/core/drivers/ec" --src "${REPO_ROOT}/src/kernel/core/cap" \
        --src "${REPO_ROOT}/src/kernel/core/driver" \
        "${REPO_ROOT}"/tests/kernel/acpi/{fadt,hpet,mcfg,rsdp,xsdt,madt,global_lock}_synth.pdx
    if want kernel-misc; then
        suite --src "${REPO_ROOT}/src/kernel/mm" "${REPO_ROOT}/tests/kernel/mm/uefi_physmap_synthetic.pdx"
        suite --src "${REPO_ROOT}/src/kernel/core/syscall/handlers" \
            "${REPO_ROOT}/tests/kernel/syscall/sched_affinity_synth.pdx"
    fi
    for i in "${!pids[@]}"; do
        wait "${pids[$i]}" || rc=1
        cat "${logs[$i]}"; rm -f "${logs[$i]}"
    done
    exit "${rc}"
fi

srcs=()
while [[ "${1:-}" == --src ]]; do
    srcs+=("$(cd "${2:?--src needs a directory}" && pwd)"); shift 2
done
if [[ ${#srcs[@]} -gt 0 ]]; then
    lib="${srcs[0]}"
else
    lib="$(cd "${1:?usage: host-test.sh <lib-dir> [test.pdx...] | --src <dir>... test.pdx... | --gated [name...]}" && pwd)"; shift
    srcs=("${lib}/src")
fi
tests=("$@")
if [[ ${#tests[@]} -eq 0 ]]; then
    shopt -s nullglob; tests=("${lib}"/tests/*.pdx); shopt -u nullglob
fi
out="${REPO_ROOT}/build/host-test/$(basename "${lib}")"
mkdir -p "${out}/src" "${out}/tests"

# Library objects -> archive, so each test links only what it calls.
for src in "${srcs[@]}"; do
    find "${src}" -name '*.pdx' -print0 \
      | BUILD_DIR="${out}/src/$(basename "${src}")" python3 -I "${REPO_ROOT}/tools/stale-pdx.py" "${src}" \
      | PAIDEIA_AS="${PAIDEIA_AS}" BUILD_DIR="${out}/src/$(basename "${src}")" \
        xargs -0 -r -P "$(nproc)" -I{} "${REPO_ROOT}/tools/compile-one.sh" "{}" "${src}" >/dev/null
done
rm -f "${out}/lib.a"
for src in "${srcs[@]}"; do
    find "${out}/src/$(basename "${src}")" -name '*.o' -print0
done | xargs -0 ar rcs "${out}/lib.a"

# Witnesses log through klog: on the host each klog_* call is a weak no-op returning 0, and only
# the data-only key/subsystem objects (and the rdtsc reader) link.
KLOG="${REPO_ROOT}/src/kernel/core/klog"
klog_fns=$(grep -hoP '^\s*pub let \Kklog_\w+(?= : \()' "${KLOG}"/*.pdx | sort -u)
printf '%s\0' "${KLOG}"/{keys,subsys,file_ids,tsc}.pdx \
  | BUILD_DIR="${out}/klog" xargs -0 -P 4 -I{} "${REPO_ROOT}/tools/compile-one.sh" "{}" "${KLOG}" >/dev/null
rm -f "${out}/klog.a"; ar rcs "${out}/klog.a" "${out}"/klog/*.o

# Test objects are cached like library objects, under their absolute source path.
tobj() { local a; a="$(realpath "$1")"; echo "${out}/tobj/${a#/}"; }
printf '%s\0' "${tests[@]}" | xargs -0 realpath -z \
  | BUILD_DIR="${out}/tobj" xargs -0 -P "$(nproc)" -I{} "${REPO_ROOT}/tools/compile-one.sh" "{}" "" >/dev/null || true

sig='^\s*pub let ([A-Za-z_]\w*) : \(\) -> u64 !\{(mem)?\} @\{\}'
# Test files without host-runnable functions are helpers: archived and linked into every test.
rm -f "${out}/helpers.a"
for t in "${tests[@]}"; do
    o="$(tobj "${t}")"; o="${o%.pdx}.o"
    if ! grep -qP "${sig}" "${t}" && [[ -f "${o}" ]]; then ar rcs "${out}/helpers.a" "${o}"; fi
done
[[ -f "${out}/helpers.a" ]] || ar rcs "${out}/helpers.a"

pass=0; fail=0
for t in "${tests[@]}"; do
    name="$(basename "${t}" .pdx)"
    obj="$(tobj "${t}")"; obj="${obj%.pdx}.o"
    fns=$(grep -oP "${sig}" "${t}" | awk '{print $3}' | grep '_run_all$' || true)
    [[ -z "${fns}" ]] && fns=$(grep -oP "${sig}" "${t}" | awk '{print $3}' | grep '_case_' || true)
    [[ -z "${fns}" ]] && fns=$(grep -oP "${sig}" "${t}" | awk '{print $3}' | grep '^test_' || true)
    [[ -z "${fns}" ]] && fns=$(grep -oP "${sig}" "${t}" | awk '{print $3}' | grep '_witness$' || true)
    if [[ -z "${fns}" ]]; then
        echo "skip ${name}: no host-runnable test functions"; continue
    fi
    c="${out}/tests/${name}_main.c"
    {
        echo 'typedef unsigned long u64;'
        for f in ${fns}; do echo "u64 ${f}(void);"; done
        for f in ${klog_fns}; do echo "__attribute__((weak)) u64 ${f}(void) { return 0; }"; done
        cat <<'C'
static long sys3(long n, long a, long b, long c) {
    long r; __asm__ volatile ("syscall" : "=a"(r) : "a"(n), "D"(a), "S"(b), "d"(c) : "rcx", "r11", "memory");
    return r;
}
static void put(const char *s) { long n = 0; while (s[n]) n++; sys3(1, 1, (long)s, n); }
static void hex(u64 v) { char b[19] = "0x"; for (int i = 0; i < 16; i++) b[2 + i] = "0123456789abcdef"[(v >> (60 - 4 * i)) & 15]; b[18] = 0; put(b); }
// Kernel witnesses log through uart_puts; on the host the log is dropped.
__attribute__((weak)) void uart_puts(const char *s) { (void)s; }
static int check(const char *n, u64 r) { put(r ? "FAIL " : "ok   "); put(n); if (r) { put(" -> "); hex(r); } put("\n"); return r != 0; }
// The kernel enters _start with rsp % 16 == 0, not the 8 a call would leave.
__attribute__((force_align_arg_pointer)) void _start(void) {
    int bad = 0;
C
        for f in ${fns}; do echo "    bad += check(\"${name}::${f}\", ${f}());"; done
        echo '    sys3(60, bad, 0, 0); for (;;) {}'
        echo '}'
    } > "${c}.new"
    # The harness only changes when the test's function list does.
    if [[ -f "${c%.c}.o" ]] && cmp -s "${c}.new" "${c}"; then
        rm -f "${c}.new"
    else
        mv "${c}.new" "${c}"
        gcc -c -O1 -ffreestanding -fno-stack-protector -fno-pie -mno-red-zone -o "${c%.c}.o" "${c}" \
            || rm -f "${c%.c}.o" "${c}"
    fi
    elf="${out}/tests/${name}.elf"
    if ! ld -static -nostdlib -o "${elf}" "${c%.c}.o" "${obj}" "${out}/helpers.a" "${out}/lib.a" "${out}/klog.a" "${RUNTIME_A}" 2>"${out}/tests/${name}.ld.log"; then
        echo "FAIL ${name}: link ($(grep -oP "undefined reference to \`\K[^']+" "${out}/tests/${name}.ld.log" | sort -u | head -3 | tr '\n' ' ')...; see ${out#"${REPO_ROOT}"/}/tests/${name}.ld.log)"
        fail=$((fail + 1)); continue
    fi
    if timeout 10 "${elf}"; then pass=$((pass + 1)); else fail=$((fail + 1)); fi
done
echo "[host-test] $(basename "${lib}"): ${pass} file(s) passed, ${fail} failed"
[[ ${fail} -eq 0 ]]
