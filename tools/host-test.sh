#!/usr/bin/env bash
# L1 host tests: run a library's pure test functions natively on the host.
#   tools/host-test.sh <lib-dir> [tests/foo.pdx ...]
#   tools/host-test.sh [--any-row] [--xfail FILE] [--name N] --src <dir> [--src <dir>...] test.pdx...
#   tools/host-test.sh --gated [suite...]          the suites the push gate and build.sh run
# A test is `pub let <name> : () -> u64 !{} @{}` or `!{mem} @{}` returning 0 on pass, named `*_run_all`,
# else `*_case_*`, else `test_*`, else `*_witness` (design/testing/kernel-test-runner.md).
set -euo pipefail
REPO_ROOT="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
PAIDEIA_AS="${PAIDEIA_AS:-$("${REPO_ROOT}/tools/lib/find-paideia-as.sh")}"
PAIDEIA_AS_ID="$(stat -Lc '%n:%s:%Y' "${PAIDEIA_AS}")"
export PAIDEIA_AS PAIDEIA_AS_ID
RUNTIME_A="$("${REPO_ROOT}/tools/lib/find-sat-runtime.sh")"

# Libraries whose L1 suite is green and gated (push gate, build.sh).
L1_LIBS=(libpdx-unicode-tables cat libpdx-audit shell libpdx-pds-parser libpdx-pipeline-rt mv)
PFS_SUITES=("libpdx-volume" "mkfs.pdxfs libpdx-volume libpdx-argv libpdx-audit libpdx-elevate"
            "mount.pdxfs libpdx-volume libpdx-argv libpdx-audit libpdx-elevate"
            "umount.pdxfs libpdx-volume libpdx-argv libpdx-audit libpdx-elevate")
# --gated [name...]: run the gated libraries (only those named, if any).
if [[ "${1:-}" == --gated ]]; then
    shift; rc=0; logs=(); pids=()
    want() { [[ ${NAMES} -eq 0 || " ${ARGS} " == *" $1 "* ]]; }
    # Suites write to distinct build/host-test/<name> dirs, so they run concurrently.
    suite() { local log; log="$(mktemp)"; logs+=("${log}"); "$0" "$@" >"${log}" 2>&1 & pids+=($!); }
    NAMES=$#; ARGS="$*"
    # A satellite suite links the kernel interface its sources name (weak beside src/kernel: see below).
    KIF=(--src "${REPO_ROOT}/tools/user/kernel-iface/src")
    for l in "${L1_LIBS[@]}"; do want "${l}" && suite --src "${REPO_ROOT}/tools/user/${l}/src" "${KIF[@]}" "${REPO_ROOT}/tools/user/${l}"/tests/*.pdx; done
    # rm, cp and libpdx-elevate: only tests/test_*.pdx are host tests; the rest are boot witnesses.
    for l in cp libpdx-elevate; do want "${l}" && suite --src "${REPO_ROOT}/tools/user/${l}/src" "${KIF[@]}" "${REPO_ROOT}/tools/user/${l}"/tests/test_*.pdx; done
    want rm && suite --src "${REPO_ROOT}/tools/user/rm/src" --src "${REPO_ROOT}/tools/user/libpdx-elevate/src" "${KIF[@]}" "${REPO_ROOT}/tools/user/rm"/tests/test_*.pdx
    want elevate-broker && suite --src "${REPO_ROOT}/src/user/elevate_broker" "${REPO_ROOT}"/tests/user/elevate_broker/test_*.pdx
    want rpc-v2 && suite --src "${REPO_ROOT}/src/user/rpc_v2" "${REPO_ROOT}"/tests/user/rpc_v2/test_*.pdx
    # PFS satellites: the first name owns the tests, the rest are the libraries its image links.
    for row in "${PFS_SUITES[@]}"; do
        read -ra s <<<"${row}"; want "${s[0]}" || continue
        suite --any-row $(printf -- "--src ${REPO_ROOT}/tools/user/%s/src " "${s[@]}") "${KIF[@]}" "${REPO_ROOT}/tools/user/${s[0]}"/tests/*.pdx
    done
    # Shell-library tests that link the kernel or the unicode tables.
    P="${REPO_ROOT}/tools/user/libpdx-pds-parser"
    want pds-xtree && suite --any-row --name pds-kernel --src "${P}/src" --src "${REPO_ROOT}/src/kernel" "${P}"/tests/fs/*.pdx "${P}"/tests/term/*.pdx "${REPO_ROOT}"/tests/pipeline/*.pdx
    want pds-xtree && suite --name pds-render --src "${P}/src" --src "${REPO_ROOT}/tools/user/libpdx-unicode-tables/src" "${P}"/tests/render/*.pdx
    # Kernel-runner suites (design/testing/kernel-test-runner.md), run natively.
    want compositor && suite --src "${REPO_ROOT}/src/user/compositor" --src "${REPO_ROOT}/src/user/a11y" \
        --src "${REPO_ROOT}/src/user/input_server" "${REPO_ROOT}"/tests/kernel/compositor/test_*.pdx
    # The host formatter against the library it links and the kernel validators that must accept its images.
    want mkfs-pdxb && suite --any-row --name mkfs-pdxb --src "${REPO_ROOT}/src/tools/mkfs-pdxb" \
        --src "${REPO_ROOT}/tools/user/libpdx-volume/src" "${KIF[@]}" --src "${REPO_ROOT}/src/kernel" "${REPO_ROOT}"/tests/tools/mkfs_pdxb/*.pdx
    # The UEFI stub's firmware-free half. --any-row is off: nothing here may touch the machine.
    want uefi-boot && suite --name uefi-boot --src "${REPO_ROOT}/src/boot" "${REPO_ROOT}"/tests/boot/*_l1.pdx
    # Every kernel witness, linked against the whole kernel archive; the xfail file is a ratchet.
    want kernel && suite --any-row --xfail "${REPO_ROOT}/tools/gates/rules/l1-kernel-xfail.tsv" --src "${REPO_ROOT}/src/kernel" \
        $(find "${REPO_ROOT}/tests/kernel" -name '*.pdx' -not -path '*/drivers/elaborator/*' \
              -not -path '*/compositor/*' -not -path '*/postui-desktop/*' | sort)
    for i in "${!pids[@]}"; do
        wait "${pids[$i]}" || rc=1
        cat "${logs[$i]}"; rm -f "${logs[$i]}"
    done
    exit "${rc}"
fi

# --any-row: also run witnesses whose rows name sysreg/boot/cap; a privileged instruction faults,
# so such a test can fail but never pass falsely. --xfail <file>: "<test path>\t<reason>" lines
# expected to fail; one that passes must be removed from the file.
# --name N: the suite's name and object dir, for a second suite over the same first --src.
any_row=0; xfail_file=""; suite_name=""
while [[ "${1:-}" == --any-row || "${1:-}" == --xfail || "${1:-}" == --name ]]; do
    case "$1" in
        --any-row) any_row=1; shift ;;
        --xfail) xfail_file="$(realpath "${2:?}")"; shift 2 ;;
        --name) suite_name="${2:?}"; shift 2 ;;
    esac
done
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
# A satellite's sources all sit in <name>/src, so its directory names the suite and the object dir.
tag() { local b; b="$(basename "$1")"; [[ "${b}" == src ]] && b="$(basename "$(dirname "$1")")"; echo "${b}"; }
[[ -n "${suite_name}" ]] || suite_name="$(tag "${lib}")"
if [[ ${#tests[@]} -eq 0 ]]; then echo "[host-test] ${suite_name}: no tests"; exit 0; fi
out="${REPO_ROOT}/build/host-test/${suite_name}"
mkdir -p "${out}/src" "${out}/tests"

# Library objects -> archive, so each test links only what it calls.
for src in "${srcs[@]}"; do
    find "${src}" -name '*.pdx' -print0 \
      | BUILD_DIR="${out}/src/$(tag "${src}")" python3 -I "${REPO_ROOT}/tools/lib/stale-pdx.py" "${src}" \
      | PAIDEIA_AS="${PAIDEIA_AS}" BUILD_DIR="${out}/src/$(tag "${src}")" \
        xargs -0 -r -P "$(nproc)" -I{} "${REPO_ROOT}/tools/lib/compile-one.sh" "{}" "${src}" >/dev/null
done
# Beside src/kernel the module is weak: the kernel defines every name it mirrors, but not the syscall numbers
# (dispatch arms, not symbols), so the module is still pulled in and its copies defer to the kernel's.
kif_o="${out}/src/kernel-iface/kernel_iface.o"
if [[ " ${srcs[*]} " == *" $(cd "${REPO_ROOT}/src/kernel" && pwd) "* && -f "${kif_o}" && "$(nm "${kif_o}")" == *" R "* ]]; then
    objcopy --weaken "${kif_o}"
fi
# An object whose source was deleted or moved would otherwise stay in the archive beside its successor.
pruned=0
for src in "${srcs[@]}"; do
    objdir="${out}/src/$(tag "${src}")"
    while IFS= read -r -d '' o; do
        rel="${o#"${objdir}/"}"
        [[ -f "${src}/${rel%.o}.pdx" ]] && continue
        rm -f "${o}" "${o}.cc"; pruned=1
    done < <(find "${objdir}" -name '*.o' -print0 2>/dev/null)
done
# Rebuilt only when an object is newer, one was pruned, or the source set changed.
lib_objs() { for src in "${srcs[@]}"; do find "${out}/src/$(tag "${src}")" -name '*.o' "$@"; done; }
prev_srcs="$(cat "${out}/lib.srcs" 2>/dev/null || true)"
if [[ ! -f "${out}/lib.a" ]] || [[ ${pruned} -eq 1 ]] || [[ "${prev_srcs}" != "${srcs[*]}" ]] \
   || [[ -n "$(lib_objs -newer "${out}/lib.a" -print -quit)" ]]; then
    # P: members are matched by full path, so two sources with one basename (cap/table.pdx, syscall/table.pdx) both stay.
    rm -f "${out}/lib.a"; lib_objs -print0 | xargs -0 ar rcsP "${out}/lib.a"
    [[ "${prev_srcs}" == "${srcs[*]}" ]] || echo "${srcs[*]}" >"${out}/lib.srcs"
fi

# Witnesses log through klog: on the host each klog_* call is a weak no-op returning 0, and only
# the data-only key/subsystem objects (and the rdtsc reader) link.
KLOG="${REPO_ROOT}/src/kernel/core/klog"
klog_fns=$(grep -hoP '^\s*pub let \Kklog_\w+(?= : \()' "${KLOG}"/*.pdx | sort -u)
printf '%s\0' "${KLOG}"/{keys,subsys,file_ids,tsc}.pdx \
  | BUILD_DIR="${out}/klog" xargs -0 -P 4 -I{} "${REPO_ROOT}/tools/lib/compile-one.sh" "{}" "${KLOG}" >/dev/null
# Section-boundary symbols come from the kernel linker script; on the host they are 0, so code that
# uses them faults (a failure, never a pass).
ld_defsyms=$(grep -oP '^\s*\K[A-Za-z_]\w*(?=\s*=\s*[^=])' "${REPO_ROOT}/src/kernel/link.ld" | sort -u | sed 's/.*/--defsym=&=0/' | tr '\n' ' ')

# Boot banners and seed names live in src/kernel/boot/boot_stub.S beside 32-bit boot code; link only the strings.
STUB_S="${REPO_ROOT}/src/kernel/boot/boot_stub.S"
if [[ ! -f "${out}/klog/boot_msgs.o" || "${STUB_S}" -nt "${out}/klog/boot_msgs.o" ]]; then
    { echo '.section .rodata, "a", @progbits'
      grep -E '^[A-Za-z_][A-Za-z0-9_]*: *\.(ascii|asciz|string) ' "${STUB_S}" | sed -E 's/^([A-Za-z_][A-Za-z0-9_]*):/.global \1\n\1:/'
      # Address slots (`label:` then `.quad sym`) are 0 here: a use faults rather than passes.
      awk '/^[A-Za-z_][A-Za-z0-9_]*:$/ {l = substr($0, 1, length($0) - 1); next}
           l != "" && /^[ \t]*\.quad/ {print ".global " l; print l ": .quad 0"} {l = ""}' "${STUB_S}"
    } >"${out}/klog/boot_msgs.S"
    as --64 -o "${out}/klog/boot_msgs.o" "${out}/klog/boot_msgs.S"
fi
if [[ ! -f "${out}/klog.a" || -n "$(find "${out}/klog" -name '*.o' -newer "${out}/klog.a" -print -quit)" ]]; then
    rm -f "${out}/klog.a"; ar rcs "${out}/klog.a" "${out}"/klog/*.o
fi

# Test objects are cached like library objects, under their absolute source path.
mapfile -d '' -t tests < <(printf '%s\0' "${tests[@]}" | xargs -0 -r realpath -z)
printf '%s\0' "${tests[@]}" \
  | BUILD_DIR="${out}/tobj" python3 -I "${REPO_ROOT}/tools/lib/stale-pdx.py" "" \
  | BUILD_DIR="${out}/tobj" xargs -0 -r -P "$(nproc)" -I{} "${REPO_ROOT}/tools/lib/compile-one.sh" "{}" "" >/dev/null || true

sig='^\s*pub let ([A-Za-z_]\w*) : \(\) -> u64 !\{(mem)?\} @\{\}'
[[ ${any_row} -eq 1 ]] && sig='^\s*pub let ([A-Za-z_]\w*) : \(\) -> u64 !\{[^}]*\} @\{[^}]*\}'
# Test files without host-runnable functions are helpers: archived and linked into every test, grouped
# with lib.a so a wrapped call inside a kernel object can still reach a __wrap_ helper.
rm -f "${out}/helpers.a"; helpers=()
while IFS= read -r t; do
    [[ -f "${out}/tobj/${t#/}" ]] || continue; helpers+=("${out}/tobj/${t#/}")
done < <(grep -LP "${sig}" "${tests[@]}" | sed 's/\.pdx$/.o/')
ar rcs "${out}/helpers.a" ${helpers[@]+"${helpers[@]}"}

# One test: harness, link, run. Output goes to <slug>.res, status (0 pass, 1 fail, 2 skip) to <slug>.rc.
run_one() {
    local t="$1" name slug obj fns all c elf rc
    name="${t##*/}"; name="${name%.pdx}"
    slug="${t#"${REPO_ROOT}"/}"; slug="${slug%.pdx}"; slug="${slug//\//__}"
    obj="${out}/tobj/${t#/}"; obj="${obj%.pdx}.o"
    all=$(grep -oP "${sig}" "${t}" | awk '{print $3}' || true)
    fns=$(grep '_run_all$' <<<"${all}" || true)
    [[ -z "${fns}" ]] && fns=$(grep '_case_' <<<"${all}" || true)
    [[ -z "${fns}" ]] && fns=$(grep '^test_' <<<"${all}" || true)
    [[ -z "${fns}" ]] && fns=$(grep '_witness$' <<<"${all}" || true)
    rm -f "${out}/tests/${slug}.rc"
    exec >"${out}/tests/${slug}.res" 2>&1
    if [[ -z "${fns}" ]]; then
        echo "skip ${name}: no host-runnable test functions"; echo 2 >"${out}/tests/${slug}.rc"; return
    fi
    # `// host-test: prelude f...` runs the boot-order predecessors whose state the test reads.
    local pre pobj=()
    pre=$(grep -oP '^\s*// host-test: prelude \K.*' "${t}" | tr '\n' ' ' || true)
    for f in ${pre}; do
        local d; d=$(xargs -0 grep -lP "^\s*pub let ${f} :" <"${out}/tests.list" | head -1)
        [[ -n "${d}" && "${d}" != "${t}" ]] && { d="${out}/tobj/${d#/}"; pobj+=("${d%.pdx}.o"); }
    done
    # `// host-test: wrap f...` redirects callers of f to __wrap_f, so a test can observe a production
    # symbol without defining it (tests/kernel objects are linked into kernel.elf).
    local wrap=()
    for f in $(grep -oP '^\s*// host-test: wrap \K.*' "${t}" || true); do wrap+=("--wrap=${f}"); done
    c="${out}/tests/${slug}_main.c"
    {
        echo 'typedef unsigned long u64;'
        for f in ${pre} ${fns}; do echo "u64 ${f}(void);"; done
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
__attribute__((weak)) void uart_putc(u64 c) { (void)c; }
// The test image's klog policy; tools/build.sh generates each image's from tools/build/images.tsv.
__attribute__((weak)) u64 _kernel_build_mode = 0;
// The host runs as CPU 0 (the kernel reads the index from the GS base MSR).
__attribute__((weak)) u64 gs_base_read_cpu_idx(void) { return 0; }
static int check(const char *n, u64 r) { put(r ? "FAIL " : "ok   "); put(n); if (r) { put(" -> "); hex(r); } put("\n"); return r != 0; }
// The kernel enters _start with rsp % 16 == 0, not the 8 a call would leave.
__attribute__((force_align_arg_pointer)) void _start(void) {
    int bad = 0;
C
        for f in ${pre}; do echo "    bad += check(\"prelude::${f}\", ${f}());"; done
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
    elf="${out}/tests/${slug}.elf"
    # shellcheck disable=SC2086
    if ! ld -t -t -static -nostdlib ${ld_defsyms} ${wrap[@]+"${wrap[@]}"} -o "${elf}" "${c%.c}.o" "${obj}" ${pobj[@]+"${pobj[@]}"} --start-group "${out}/helpers.a" "${out}/lib.a" --end-group "${out}/klog.a" "${RUNTIME_A}" \
            >"${out}/tests/${slug}.deps" 2>"${out}/tests/${slug}.ld.log"; then
        echo "FAIL ${name}: link ($(grep -oP "undefined reference to \`\K[^']+" "${out}/tests/${slug}.ld.log" | sort -u | head -3 | tr '\n' ' ')...; see ${out#"${REPO_ROOT}"/}/tests/${slug}.ld.log)"
        echo 1 >"${out}/tests/${slug}.rc"; return
    fi
    rc=0; timeout 10 "${elf}" || rc=1
    echo "${rc}" >"${out}/tests/${slug}.rc"
}
printf '%s\0' "${tests[@]}" >"${out}/tests.list"
export -f run_one
export out sig klog_fns RUNTIME_A REPO_ROOT ld_defsyms
declare -A xfail=()
if [[ -n "${xfail_file}" ]]; then
    while IFS=$'\t' read -r path why; do
        [[ -z "${path}" || "${path}" == \#* ]] || xfail[${path}]="${why}"
    done <"${xfail_file}"
fi
# HOST_TEST_QUICK=1 (build.sh): skip expected link failures and reuse results whose linked inputs are
# unchanged (tools/lib/l1-select.py); the push gate runs everything.
run=()
for t in "${tests[@]}"; do
    why="${xfail[${t#"${REPO_ROOT}"/}]-}"
    if [[ -n "${HOST_TEST_QUICK:-}" && "${why}" == link:* ]]; then
        slug="${t#"${REPO_ROOT}"/}"; slug="${slug%.pdx}"; rm -f "${out}/tests/${slug//\//__}.rc"
    else
        run+=("${t}")
    fi
done
if [[ -n "${HOST_TEST_QUICK:-}" ]]; then
    mapfile -d '' -t run < <(printf '%s\0' ${run[@]+"${run[@]}"} | python3 -I "${REPO_ROOT}/tools/lib/l1-select.py" "${out}" "${REPO_ROOT}")
fi
printf '%s\0' ${run[@]+"${run[@]}"} | xargs -0 -r -P "$(nproc)" -I{} bash -c 'run_one "$1"' _ {}
pass=0; fail=0; xf=0
for t in "${tests[@]}"; do
    rel="${t#"${REPO_ROOT}"/}"; slug="${rel%.pdx}"; slug="${slug//\//__}"
    rc=1; [[ -f "${out}/tests/${slug}.rc" ]] && rc="$(<"${out}/tests/${slug}.rc")"
    if [[ -n "${xfail[${rel}]+set}" ]]; then
        if [[ "${rc}" == 0 ]]; then
            echo "XPASS ${rel}: now passes; remove it from ${xfail_file#"${REPO_ROOT}"/}"; fail=$((fail + 1))
        else
            xf=$((xf + 1))
        fi
        continue
    fi
    printf '%s\n' "$(<"${out}/tests/${slug}.res")"
    case "${rc}" in 0) pass=$((pass + 1)) ;; 1) fail=$((fail + 1)) ;; esac
done
echo "[host-test] ${suite_name}: ${pass} file(s) passed, ${fail} failed${xfail_file:+, ${xf} expected failures}"
[[ ${fail} -eq 0 ]]
