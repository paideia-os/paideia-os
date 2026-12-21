#!/usr/bin/env bash
# Build the kernel images of tools/build/images.tsv and the user images they embed, running every gate that needs
# only the tree.
# Phases: no-op check, gate launch, satellites, boot assembly, compile, link, post-link gates.
# Usage: tools/build.sh [--compositor-tests]
set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
PAIDEIA_AS="$("${REPO_ROOT}/tools/lib/find-paideia-as.sh")"
# Compiler identity; stamps and per-object .cc sidecars must match it to be reused.
PAIDEIA_AS_ID="$(stat -Lc '%n:%s:%Y' "${PAIDEIA_AS}")"
export PAIDEIA_AS_ID
SAT_RUNTIME_A="$(PAIDEIA_AS="${PAIDEIA_AS}" "${REPO_ROOT}/tools/lib/find-sat-runtime.sh")"
export SAT_RUNTIME_A
BUILD_DIR="${REPO_ROOT}/build"
KERNEL_SRC="${REPO_ROOT}/src/kernel"
LINK_SCRIPT="${KERNEL_SRC}/link.ld"
STAMP="${BUILD_DIR}/.verified-stamp"
# Satellites (tools/user submodules) the kernel embeds: libraries, then the tools linked against them.
SAT_DIR="${REPO_ROOT}/tools/user"
SAT_LIBS=(libpdx-volume libpdx-audit libpdx-elevate libpdx-argv)
SAT_APPS=(mkfs.pdxfs mount.pdxfs umount.pdxfs)

COMPOSITOR_TESTS=0
for arg in "$@"; do
    case "${arg}" in
        --compositor-tests) COMPOSITOR_TESTS=1 ;;
        *) echo "usage: tools/build.sh [--compositor-tests]" >&2; exit 2 ;;
    esac
done
# Kernel images, one row each: name, step classes, klog policy, gc. kernel.elf is the test image every gate reads.
mapfile -t IMAGES < <(awk -F'\t' '!/^#/ && NF' "${REPO_ROOT}/tools/build/images.tsv")
images_present=1
for row in "${IMAGES[@]}"; do
    IFS=$'\t' read -r img classes klog gc <<<"${row}"
    [[ "${img}" == *.elf && "${classes}" =~ ^[a-z0-9]+(,[a-z0-9]+)*$ && "${klog}" =~ ^(test|release)$ && "${gc}" =~ ^(yes|no)$ ]] \
        || { echo "tools/build/images.tsv: bad row '${row//$'\t'/ | }'" >&2; exit 1; }
    [[ -f "${BUILD_DIR}/${img}" ]] || images_present=0
done
mkdir -p "${BUILD_DIR}"

# stamp_fresh FILE: FILE names this compiler and NO_INCREMENTAL is unset.
stamp_fresh() {
    local id=""
    [[ -f "$1" ]] && read -r id <"$1" || true
    [[ -z "${NO_INCREMENTAL:-}" && "${id}" == "${PAIDEIA_AS_ID}" ]]
}

# The compositor test runner (design/testing/compositor-test-runner.md). It runs before the no-op
# check, so a fresh stamp never skips it, and it writes only build/tests/.
compositor_tests() {
    local out="${BUILD_DIR}/tests" harness="${REPO_ROOT}/tests/kernel/compositor/test_harness"
    local srcs=() objs=() pdx obj
    # selftest.pdx has its own _start (compositor_selftest.elf).
    mapfile -d '' -t srcs < <(find "${REPO_ROOT}/src/user/compositor" -maxdepth 1 -name '*.pdx' ! -name selftest.pdx -print0 | sort -z)
    mapfile -d '' -t -O "${#srcs[@]}" srcs < <(find "${REPO_ROOT}/tests/kernel/compositor" -maxdepth 1 -name 'test_*.pdx' -print0 | sort -z)
    # Modules outside the compositor that the tests call.
    srcs+=("${REPO_ROOT}/src/user/a11y/tree_kind.pdx" "${REPO_ROOT}/src/user/input_server/focus_router.pdx"
           "${REPO_ROOT}/src/user/input_server/seat_kind.pdx" "${REPO_ROOT}/src/user/input_server/route_kind.pdx")
    mkdir -p "${out}"
    for pdx in "${srcs[@]}"; do
        obj="${out}/$(basename "${pdx%.pdx}").o"
        "${PAIDEIA_AS}" build --emit elf64 "${pdx}" -o "${obj}"
        objs+=("${obj}")
    done
    "${PAIDEIA_AS}" build --emit elf64 "${harness}/main.pdx" -o "${out}/compositor_test_harness_main.o"
    ld -nostdlib --warn-common --fatal-warnings -T "${harness}/test.ld" -o "${out}/compositor-runner.elf" \
        "${objs[@]}" "${out}/compositor_test_harness_main.o"
    echo "[ok] ${out}/compositor-runner.elf"
}
if [[ ${COMPOSITOR_TESTS} -eq 1 ]]; then compositor_tests; fi

if [[ "$(git -C "${REPO_ROOT}" config --get core.hooksPath 2>/dev/null)" != ".githooks" ]]; then
    echo "[warn] push gate inactive; run tools/setup-dev.sh" >&2
fi

# ---------------------------------------------------------------------------
# No-op check. The stamp is written only after every gate passed, so while no gate input is newer
# the verdict still holds.
if stamp_fresh "${STAMP}" && (( images_present )); then
    # Gates read src/, tests/ and tools/, not only what the kernel links.
    newest=$(find "${REPO_ROOT}/src" "${REPO_ROOT}/tests" "${REPO_ROOT}"/tools/*.sh \
        "${REPO_ROOT}"/tools/{lib,build,image,gates,smoke,hw,dev} -type f -newer "${STAMP}" -print -quit 2>/dev/null)
    # A satellite the kernel does not embed needs only its own compile and host tests.
    changed_sats=$(find "${SAT_DIR}" -type f -newer "${STAMP}" -not -path '*/build-out/*' -print 2>/dev/null \
        | sed -E "s|^${SAT_DIR}/([^/]+)/.*|\1|" | sort -u)
    kernel_sat_changed=0
    for sat in ${changed_sats}; do
        [[ " ${SAT_LIBS[*]} ${SAT_APPS[*]} " == *" ${sat} "* ]] && kernel_sat_changed=1
    done
    # Satellite modules a user image links (tools/build/user-sat-sets.tsv) reach the kernel through init.elf.
    img_sat_srcs=$(awk -F'\t' -v d="${SAT_DIR}" '!/^#/ && NF == 3 { n = split($3, m, ",")
        for (i = 1; i <= n; i++) print d "/" $2 "/src/" m[i] ".pdx" }' "${REPO_ROOT}/tools/build/user-sat-sets.tsv")
    # shellcheck disable=SC2086
    if [[ -n "${img_sat_srcs}" && -n "$(find ${img_sat_srcs} -newer "${STAMP}" -print -quit 2>/dev/null)" ]]; then
        kernel_sat_changed=1
    fi
    if [[ -z "${newest}" && -z "${changed_sats}" ]]; then
        echo "[ok] ${BUILD_DIR}/kernel.elf (no-op, stamp fresh)"
        exit 0
    fi
    if [[ -z "${newest}" && ${kernel_sat_changed} -eq 0 ]]; then
        echo "[satellite-only] changed: ${changed_sats//$'\n'/ }"
        "${REPO_ROOT}/tools/gates/verify-user-satellites.sh"
        # shellcheck disable=SC2086
        "${REPO_ROOT}/tools/host-test.sh" --gated ${changed_sats}
        printf '%s\n' "${PAIDEIA_AS_ID}" >"${STAMP}"
        echo "[ok] ${BUILD_DIR}/kernel.elf (kernel unaffected)"
        exit 0
    fi
fi

# Until the klog policy became an images.tsv column, build.sh wrote this source; a stale copy would define it twice.
rm -f "${KERNEL_SRC}/core/config/build_mode.pdx"

# Each image's generated modules in build/gen/<image>/ (design/kernel/image-split.md): its boot table and its klog
# policy, which the emit paths read. Generated on every build, since src/ can break a row that did not change, and
# rewritten only on change, so their objects stay current. They overlap the gates and are awaited before the compile.
gen_image() {
    local dir="$1" classes="$2" value=0 f
    [[ "$3" == release ]] && value=1
    mkdir -p "${dir}"
    # shellcheck disable=SC2086
    bash "${REPO_ROOT}/tools/lib/gen-boot-steps.sh" ${classes//,/ } >"${dir}/boot_steps.pdx.tmp" || return 1
    printf '// Generated by tools/build.sh from tools/build/images.tsv; do not edit.\n\nmodule KlogPolicy = structure {\n  pub let mut _kernel_build_mode : u64 = %s\n}\n' \
        "${value}" >"${dir}/klog_policy.pdx.tmp"
    for f in boot_steps klog_policy; do
        cmp -s "${dir}/${f}.pdx.tmp" "${dir}/${f}.pdx" && rm -f "${dir}/${f}.pdx.tmp" || mv "${dir}/${f}.pdx.tmp" "${dir}/${f}.pdx"
    done
}
declare -A GEN_PID
for row in "${IMAGES[@]}"; do
    IFS=$'\t' read -r img classes klog _ <<<"${row}"
    gen_image "${BUILD_DIR}/gen/${img%.elf}" "${classes}" "${klog}" & GEN_PID[${img}]=$!
done

# ---------------------------------------------------------------------------
# Pre-compile gates read only the tree: they overlap the compile and are awaited before the link.
declare -A __PRE_GATE_LABEL
__PRE_GATE_LABEL[source-rules]="source rule violated (tools/gates/rules/)"
__PRE_GATE_LABEL[fingerprint-coverage]="printed OK marker asserted by no golden"
__PRE_GATE_LABEL[user-satellites]="satellite module under tools/user/ does not assemble"
__PRE_GATE_LABEL[call-clobber]="caller-saved register read after a clobbering call"
__PRE_GATE_LABEL[build-user]="tools/build/build-user.sh failed"
__PRE_GATE_LABEL[effect-rows]="asm call outside the caller's effect/capability rows"
__PRE_GATE_LABEL[smoke-lint]="tools/smoke/modes.tsv does not lint (build/smoke-lint.log)"
__PRE_GATE_LABEL[boot-steps]="tools/lib/gen-boot-steps.sh accepts a step it must refuse"
__PRE_GATE_LABEL[aml]="AML interpreter behaviour (build/aml.log)"

declare -A __PRE_GATE_PID
python3 -I "${REPO_ROOT}/tools/gates/verify-rules.py" "${REPO_ROOT}" & __PRE_GATE_PID[source-rules]=$!
python3 -I "${REPO_ROOT}/tools/gates/verify-fingerprint-coverage.py" & __PRE_GATE_PID[fingerprint-coverage]=$!
"${REPO_ROOT}/tools/gates/verify-user-satellites.sh" & __PRE_GATE_PID[user-satellites]=$!
python3 -I "${REPO_ROOT}/tools/gates/verify-call-clobber.py" --cache "${BUILD_DIR}/.call-clobber.pickle" "${REPO_ROOT}/src" "${REPO_ROOT}/tests/kernel" & __PRE_GATE_PID[call-clobber]=$!
python3 -I "${REPO_ROOT}/tools/gates/verify-effect-rows.py" "${REPO_ROOT}" --cache "${BUILD_DIR}/.effect-rows.pickle" & __PRE_GATE_PID[effect-rows]=$!
python3 -I "${REPO_ROOT}/tests/tools/test-gen-boot-steps.py" & __PRE_GATE_PID[boot-steps]=$!
# The lint self-test re-lints the table once per planted row; it runs when the lint or the table changed.
smoke_lint=(--lint)
[[ ! -f "${STAMP}" || -n "$(find "${REPO_ROOT}/tools/run-smoke.sh" "${REPO_ROOT}/tools/smoke" -newer "${STAMP}" -print -quit)" ]] \
    && smoke_lint+=(--self-test)
{ bash "${REPO_ROOT}/tools/run-smoke.sh" "${smoke_lint[@]}" >"${BUILD_DIR}/smoke-lint.log" 2>&1 \
    || { cat "${BUILD_DIR}/smoke-lint.log" >&2; false; }; } & __PRE_GATE_PID[smoke-lint]=$!
# Not a gate, but independent of them: build the userland (build/user) alongside.
"${REPO_ROOT}/tools/build/build-user.sh"             & __PRE_GATE_PID[build-user]=$!

echo "[pre-compile lints] ${#__PRE_GATE_PID[@]} jobs in parallel (source gates + build-user)"

# userbin_embed.S embeds build/user, so build-user is awaited here. The source gates
# overlap the compile and are awaited before the link.
if ! wait "${__PRE_GATE_PID[build-user]}"; then
    echo "[FAIL] ${__PRE_GATE_LABEL[build-user]}" >&2
    exit 1
fi
unset '__PRE_GATE_PID[build-user]'
# The AML harnesses link build-user's objects.
{ bash "${REPO_ROOT}/tools/gates/verify-aml.sh" >"${BUILD_DIR}/aml.log" 2>&1 \
    || { tail -n 30 "${BUILD_DIR}/aml.log" >&2; false; }; } & __PRE_GATE_PID[aml]=$!

# ---------------------------------------------------------------------------
# Satellites, staged into build/user for userbin_embed.S. Every library builds, linked or not, so
# symbol drift fails here. Tools link libpdx-elevate's ring-3 client, build-out/*.o; its src/kernel/
# set (build-out/kernel/) calls kernel-only symbols and stays out of every image.
SAT_LINK_LIBS=(libpdx-volume libpdx-audit libpdx-argv libpdx-elevate)
SAT_STAMP="${BUILD_DIR}/user/.satellites-stamp"
sat_stale=1
if stamp_fresh "${SAT_STAMP}"; then
    sat_newest=$(find "${SAT_LIBS[@]/#/${SAT_DIR}/}" "${SAT_APPS[@]/#/${SAT_DIR}/}" "${REPO_ROOT}/tools/build/user-sign-stub.pdx" "${SAT_DIR}/kernel-iface/src" \
        -type f -newer "${SAT_STAMP}" -print -quit 2>/dev/null)
    if [[ -z "${sat_newest}" ]]; then
        sat_stale=0
        for app in "${SAT_APPS[@]}"; do [[ -f "${BUILD_DIR}/user/${app}.elf" ]] || sat_stale=1; done
    fi
fi

# Satellite stack-ABI warnings (B1709/B1710) are not ratcheted yet; keep them out of the log.
sat_run() { "$@" 2> >(awk '/^(warning|error)\[/ { skip = ($0 ~ /^warning\[B17(09|10|11)\]/) } !skip' >&2); }
if [[ ${sat_stale} -eq 1 ]]; then
    for lib in "${SAT_LIBS[@]}"; do
        echo "[satellites] ${lib}"
        sat_run "${SAT_DIR}/${lib}/tools/build.sh"
    done
    sat_link_args=()
    for lib in "${SAT_LINK_LIBS[@]}"; do
        dir="${BUILD_DIR}/user/${lib}-link"
        mkdir -p "${dir}"
        rm -f "${dir}"/*.o
        shopt -s nullglob
        for obj in "${SAT_DIR}/${lib}/build-out"/*.o; do
            case "${obj##*/}" in
                tests-*.o) continue ;;      # each defines `run`
                *_satellite.o) continue ;;  # duplicate the broker symbols; libpdx-audit-satellite.a only
                pdxb_sign.o) continue ;;    # calls an ML-DSA thunk only the Rust runtime has; see user-sign-stub.pdx
            esac
            ln -sf "${obj}" "${dir}/${obj##*/}"
        done
        shopt -u nullglob
        sat_link_args+=(--extra-obj-dir "${dir}")
    done
    "${PAIDEIA_AS}" build --emit elf64 "${REPO_ROOT}/tools/build/user-sign-stub.pdx" -o "${BUILD_DIR}/user/libpdx-volume-link/user-sign-stub.o"
    # The libraries name the kernel interface; its module is linked once, beside them.
    mkdir -p "${BUILD_DIR}/user/kernel-iface-link"
    "${PAIDEIA_AS}" build --emit elf64 "${SAT_DIR}/kernel-iface/src/kernel_iface.pdx" -o "${BUILD_DIR}/user/kernel-iface-link/kernel_iface.o"
    sat_link_args+=(--extra-obj-dir "${BUILD_DIR}/user/kernel-iface-link")

    declare -A sat_pid
    for app in "${SAT_APPS[@]}"; do
        echo "[satellites] ${app}"
        sat_run "${SAT_DIR}/${app}/tools/build.sh" "${sat_link_args[@]}" --extra-archive "${SAT_RUNTIME_A}" & sat_pid[${app}]=$!
    done
    for app in "${SAT_APPS[@]}"; do
        wait "${sat_pid[${app}]}" || { echo "[satellites] FAIL: ${app} did not link" >&2; exit 1; }
    done
    for app in "${SAT_APPS[@]}"; do
        cp "${SAT_DIR}/${app}/build-out/${app}.elf" "${BUILD_DIR}/user/${app}.elf"
    done
    printf '%s\n' "${PAIDEIA_AS_ID}" >"${SAT_STAMP}"
else
    echo "[satellites] up to date"
fi

# ---------------------------------------------------------------------------
# Boot assembly. userbin_embed.S .incbins build/user, so it runs from the repository root. The AP
# trampoline links alone at its real-mode address and is embedded as flat bytes.
BOOT_STUB_OBJ="${BUILD_DIR}/boot_stub.o"
USERBIN_OBJ="${BUILD_DIR}/userbin_embed.o"
AP_TRAMP_ELF="${BUILD_DIR}/ap_trampoline.elf"
AP_TRAMP_EMBED_OBJ="${BUILD_DIR}/ap_trampoline_embed.o"
as --64 --noexecstack -o "${BOOT_STUB_OBJ}" "${REPO_ROOT}/src/kernel/boot/boot_stub.S"
( cd "${REPO_ROOT}" && as --64 --noexecstack -o "${USERBIN_OBJ}" tools/build/userbin_embed.S )
# The trampoline's parameter block and record search use the kernel's constants, read from their .pdx.
ap_tramp_syms=()
for spec in ap_boot:AP_TRAMPOLINE_PA ap_boot:AP_PARAMS_VA ap_boot:AP_PARAM_PML4 ap_boot:AP_PARAM_ENTRY \
            ap_boot:AP_PARAM_TABLE ap_boot:AP_PARAM_COUNT ap_boot:AP_PARAM_MISSES \
            ap_launch:AP_REC_BYTES ap_launch:AP_REC_APIC ap_launch:AP_REC_STACK; do
    f="${REPO_ROOT}/src/kernel/core/smp/${spec%%:*}.pdx"; c="${spec#*:}"
    v=$(grep -oP "^\s*pub let ${c}\s*:\s*u64\s*=\s*\K(0x[0-9A-Fa-f]+|[0-9]+)(?=\s*(//.*)?$)" "${f}") \
        || { echo "[boot] ${c} not found as a u64 constant in ${f}" >&2; exit 1; }
    ap_tramp_syms+=(--defsym "${c}=${v}")
done
as --64 --noexecstack "${ap_tramp_syms[@]}" -o "${BUILD_DIR}/ap_trampoline.o" "${REPO_ROOT}/src/kernel/boot/ap_trampoline.S"
ld "${ap_tramp_syms[@]}" -T "${REPO_ROOT}/src/kernel/boot/ap_trampoline.ld" -o "${AP_TRAMP_ELF}" "${BUILD_DIR}/ap_trampoline.o"
objcopy -O binary "${AP_TRAMP_ELF}" "${BUILD_DIR}/ap_trampoline.bin"
( cd "${REPO_ROOT}" && as --64 --noexecstack -o "${AP_TRAMP_EMBED_OBJ}" src/kernel/boot/ap_trampoline_embed.S )

echo "[boot] boot_stub.o userbin_embed.o ap_trampoline_embed.o"

# ---------------------------------------------------------------------------
# Compile. Each file compiles standalone, so an object depends only on its source and the compiler.
# PARALLEL_JOBS overrides nproc; NO_INCREMENTAL=1 recompiles everything.
export PAIDEIA_AS BUILD_DIR
export NO_INCREMENTAL="${NO_INCREMENTAL:-}"
PARALLEL_JOBS="${PARALLEL_JOBS:-$(nproc)}"

# Object-store entries (compile-one.sh) unused for 30 days are pruned, at most once a day.
CAS="${PAIDEIA_CAS:-${HOME}/.cache/paideia/cas}"
if [[ "${CAS}" != off && -d "${CAS}" && -z "$(find "${CAS}/.pruned" -mtime -1 2>/dev/null)" ]]; then
    touch "${CAS}/.pruned"
    (find "${CAS}" -name '*.o' -mtime +30 -exec sh -c 'rm -f "$1" "${1%.o}.diag"' _ {} \; &) >/dev/null 2>&1
fi

# compile PREFIX OUT: compile the stale .pdx files named on stdin (NUL-separated) to OUT/<path below PREFIX>.o.
compile() {
    BUILD_DIR="$2" python3 -I "${REPO_ROOT}/tools/lib/stale-pdx.py" "$1" \
      | BUILD_DIR="$2" xargs -0 -r -P "${PARALLEL_JOBS}" -I{} "${REPO_ROOT}/tools/lib/compile-one.sh" "{}" "$1"
}
# kernel_tree ARRAY PREFIX DIR [FIND-TESTS...]: compile DIR's .pdx files and append their objects to ARRAY
# in sorted order, so the link order is stable and a deleted source's object is never linked.
kernel_tree() {
    local -n into="$1"
    local prefix="$2" dir="$3" srcs pdx rel
    shift 3
    mapfile -d '' -t srcs < <(find "${dir}" -name '*.pdx' "$@" -print0 | sort -z)
    printf '%s\0' "${srcs[@]}" | compile "${prefix}" "${BUILD_DIR}"
    for pdx in "${srcs[@]}"; do
        rel="${pdx#"${prefix}"/}"
        into+=("${BUILD_DIR}/${rel%.pdx}.o")
    done
}
for img in "${!GEN_PID[@]}"; do
    wait "${GEN_PID[${img}]}" || { echo "[FAIL] ${img}: tools/lib/gen-boot-steps.sh refused src/kernel/boot/steps.tsv" >&2; exit 1; }
done
SRC_OBJS=() GEN_OBJS=() TEST_OBJS=()
kernel_tree SRC_OBJS "${KERNEL_SRC}" "${KERNEL_SRC}"
for row in "${IMAGES[@]}"; do kernel_tree GEN_OBJS "${BUILD_DIR}" "${BUILD_DIR}/gen/${row%%.elf*}"; done
# The test image's witnesses, except elaborator fixtures (paideia-as must reject them;
# tools/gates/rules/diagnostics.tsv) and tests that call user-space symbols (--compositor-tests).
kernel_tree TEST_OBJS "${REPO_ROOT}" "${REPO_ROOT}/tests/kernel" \
    -not -path '*/drivers/elaborator/*' -not -path '*/compositor/*' -not -path '*/postui-desktop/*'

# Host tools under src/tools/<tool>/: static Linux ELFs the disk smokes run. A tool's `links` file names the
# satellite sources it also links; the runtime archive supplies their crypto thunks.
mkdir -p "${BUILD_DIR}/tools"
for dir in "${REPO_ROOT}"/src/tools/*/; do
    tool="$(basename "${dir}")"
    find "${dir}" -name '*.pdx' -print0 | compile "${dir%/}" "${BUILD_DIR}/tools-obj/${tool}"
    links=()
    if [[ -f "${dir}links" ]]; then
        mapfile -t links < <(sed -e '/^#/d' -e '/^$/d' "${dir}links")
        printf '%s\0' "${links[@]/#/${REPO_ROOT}/}" | compile "${REPO_ROOT}" "${BUILD_DIR}/tools-obj/${tool}/links"
        links=("${links[@]/#/${BUILD_DIR}/tools-obj/${tool}/links/}")
        links=("${links[@]/%.pdx/.o}")
    fi
    ld -static -nostdlib -o "${BUILD_DIR}/tools/${tool}" "${BUILD_DIR}/tools-obj/${tool}"/*.o ${links[@]+"${links[@]}"} "${SAT_RUNTIME_A}"
done

# Object rules (confine, relocs, opcodes in tools/gates/rules/): one pass over every object, AML's included.
python3 -I "${REPO_ROOT}/tools/gates/verify-rules.py" "${REPO_ROOT}" "${BUILD_DIR}" "${SRC_OBJS[@]}" "${GEN_OBJS[@]}" "${TEST_OBJS[@]}" \
    "${BUILD_DIR}"/user-obj/aml/*.o
python3 -I "${REPO_ROOT}/tools/gates/verify-stack-abi.py" "${REPO_ROOT}" "${BUILD_DIR}"

# Tests that wrap production functions (`// host-test: wrap`, or a shared `__wrap_` helper) only
# make sense under the host harness's --wrap: in the kernel their stubs collide and __real_ is unbound.
mapfile -t HOST_ONLY < <(grep -rlE '^\s*(// host-test: wrap |pub let __wrap_)' "${REPO_ROOT}/tests/kernel" --include='*.pdx' \
    | sed -e "s|^${REPO_ROOT}/|${BUILD_DIR}/|" -e 's|\.pdx$|.o|')
LINK_TESTS=()
for o in "${TEST_OBJS[@]}"; do [[ " ${HOST_ONLY[*]} " == *" ${o} "* ]] || LINK_TESTS+=("${o}"); done

# image_objects IMAGE CLASSES: IMAGE_OBJS becomes its link inputs. Only an image with test rows links the witnesses
# and tests/kernel (design/kernel/image-split.md section 2).
image_objects() {
    local stem="${1%.elf}" tests=0 o
    if [[ ",$2," == *,test,* ]]; then tests=1; fi
    IMAGE_OBJS=("${BOOT_STUB_OBJ}" "${USERBIN_OBJ}" "${AP_TRAMP_EMBED_OBJ}")
    for o in "${SRC_OBJS[@]}"; do
        if (( tests )) || [[ "${o}" != "${BUILD_DIR}/boot/witness/"* ]]; then IMAGE_OBJS+=("${o}"); fi
    done
    for o in "${GEN_OBJS[@]}"; do
        if [[ "${o}" == "${BUILD_DIR}/gen/${stem}/"* ]]; then IMAGE_OBJS+=("${o}"); fi
    done
    if (( tests )); then IMAGE_OBJS+=(${LINK_TESTS[@]+"${LINK_TESTS[@]}"}); fi
}

# ---------------------------------------------------------------------------
# Link, once the source gates have passed.
__PRE_GATE_FAIL=0
for gate in "${!__PRE_GATE_PID[@]}"; do
    if ! wait "${__PRE_GATE_PID[$gate]}"; then
        echo "[FAIL] ${__PRE_GATE_LABEL[$gate]}" >&2
        __PRE_GATE_FAIL=1
    fi
done
if [[ ${__PRE_GATE_FAIL} -ne 0 ]]; then
    exit 1
fi
echo "[pre-compile lints] all source gates passed"

# The runtime archive supplies the BLAKE3 thunks kernel code calls; it resolves its own symbols.
for row in "${IMAGES[@]}"; do
    IFS=$'\t' read -r img classes _ gc <<<"${row}"
    image_objects "${img}" "${classes}"
    gc_args=()
    if [[ "${gc}" == yes ]]; then gc_args=(--gc-sections); fi
    echo "[link] ${img}"
    ld -nostdlib --warn-common --fatal-warnings ${gc_args[@]+"${gc_args[@]}"} -T "${LINK_SCRIPT}" -o "${BUILD_DIR}/${img}" \
        "${IMAGE_OBJS[@]}" "${SAT_RUNTIME_A}"
    if [[ "${img}" == kernel.elf ]]; then OBJECTS=("${IMAGE_OBJS[@]}"); fi
done

echo "[audit] R_X86_64_32 relocations must not target high-VA (>= 0xffff800000000000) symbols"

NM_MAP="${BUILD_DIR}/.nm.map"
SEC_MAP="${BUILD_DIR}/.sec.map"

nm "${BUILD_DIR}/kernel.elf" | awk 'NF>=3 {print $3, $1}' > "${NM_MAP}"
readelf -SW "${BUILD_DIR}/kernel.elf" \
    | awk '$2 ~ /^[0-9]+\]$/ && $3 != "NULL" {print $3, $5}' > "${SEC_MAP}"

# One readelf pass over all objects, one awk join against the two maps.
AUDIT_FAIL=0
if ! printf '%s\0' "${OBJECTS[@]}" | xargs -0 readelf -rW 2>/dev/null \
    | awk -v sec="${SEC_MAP}" -v nm="${NM_MAP}" -v bd="${BUILD_DIR}/" '
        BEGIN {
            while ((getline l < sec) > 0) { split(l, a, " "); if (!(a[1] in S)) S[a[1]] = a[2] }
            while ((getline l < nm)  > 0) { split(l, a, " "); if (!(a[1] in N)) N[a[1]] = a[2] }
        }
        /^File: / { f = $2; if (index(f, bd) == 1) f = substr(f, length(bd) + 1); next }
        $3 == "R_X86_64_32" || $3 == "R_X86_64_32S" {
            t = $5; k = f SUBSEP t
            if (t == "" || (k in seen)) next
            seen[k] = 1
            v = (substr(t, 1, 1) == ".") ? S[t] : N[t]
            if (v ~ /^ffff8/) { printf "[audit] FAIL: %s: R_X86_64_32 -> %s @ 0x%s\n", f, t, v > "/dev/stderr"; bad = 1 }
        }
        END { exit bad }'; then
    AUDIT_FAIL=1
fi

if [[ ${AUDIT_FAIL} -ne 0 ]]; then
    echo "[audit] R_X86_64_32 high-VA audit failed — see #490 census, #494 policy" >&2
    exit 1
fi
echo "[audit] R_X86_64_32 relocations clean (all targets low-VA)"

# Post-link gates read the linked kernel and the staged user images; they are independent.
echo "[post-link verify] gates in parallel"
declare -A __POST_GATE_LABEL
__POST_GATE_LABEL[canary]="kernel or product canaries failed (tools/gates/rules/canaries.tsv)"
__POST_GATE_LABEL[weak-conflicts]="weak symbol conflicts with another definition"
__POST_GATE_LABEL[l1-kernel]="L1 kernel witnesses failed (build/l1-kernel.log)"
__POST_GATE_LABEL[user-images]="a user image or src/user/*.ld breaks a loader policy"
__POST_GATE_LABEL[uefi-stub]="UEFI stub does not build (build/uefi-stub.log)"
__POST_GATE_LABEL[mkfs-pdxb]="tools/image/mkfs-pdxb.sh output breaks the PDXB superblock contract or is not reproducible"

declare -A __POST_GATE_PID
# The kernel rows hold on the product image too: gc must keep every function they name.
{ python3 -I "${REPO_ROOT}/tools/gates/canary.py" kernel product \
    && { python3 -I "${REPO_ROOT}/tools/gates/canary.py" kernel --artifact build/kernel.elf="${BUILD_DIR}/kernel-product.elf" >/dev/null \
         || { echo "[canary] the kernel rows above fail on build/kernel-product.elf" >&2; false; }; }; } & __POST_GATE_PID[canary]=$!
python3 -I "${REPO_ROOT}/tools/gates/verify-weak-conflicts.py" --cache "${BUILD_DIR}/.weak-conflicts.pickle" "${OBJECTS[@]}" & __POST_GATE_PID[weak-conflicts]=$!
{ HOST_TEST_QUICK=1 "${REPO_ROOT}/tools/host-test.sh" --gated kernel >"${BUILD_DIR}/l1-kernel.log" 2>&1 \
    || { grep -E '^(FAIL|XPASS)' "${BUILD_DIR}/l1-kernel.log" >&2; false; }; } & __POST_GATE_PID[l1-kernel]=$!
python3 -I "${REPO_ROOT}/tools/gates/verify-user-images.py" & __POST_GATE_PID[user-images]=$!
{ bash "${REPO_ROOT}/tools/build/build-uefi-stub.sh" >"${BUILD_DIR}/uefi-stub.log" 2>&1 \
    || { tail -n 30 "${BUILD_DIR}/uefi-stub.log" >&2; false; }; } & __POST_GATE_PID[uefi-stub]=$!
python3 -I "${REPO_ROOT}/tests/tools/test-mkfs-pdxb.py" & __POST_GATE_PID[mkfs-pdxb]=$!

__POST_GATE_FAIL=0
for gate in "${!__POST_GATE_PID[@]}"; do
    if ! wait "${__POST_GATE_PID[$gate]}"; then
        echo "[FAIL] ${__POST_GATE_LABEL[$gate]}" >&2
        __POST_GATE_FAIL=1
    fi
done
if [[ ${__POST_GATE_FAIL} -ne 0 ]]; then
    exit 1
fi

# Written last: the no-op check trusts only a run in which every gate passed.
printf '%s\n' "${PAIDEIA_AS_ID}" >"${STAMP}"

echo "[ok] ${IMAGES[*]%%$'\t'*}"
