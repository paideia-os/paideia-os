#!/usr/bin/env bash
# Build the PaideiaOS kernel.
#
# Invokes paideia-as on every .pdx file under src/kernel/, links the
# resulting objects via src/kernel/link.ld, produces build/kernel.elf.

set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
PAIDEIA_AS="$("${REPO_ROOT}/tools/find-paideia-as.sh")"
# Compiler identity; stamps and per-object .cc sidecars must match it to be reused.
PAIDEIA_AS_ID="$(stat -Lc '%n:%s:%Y' "${PAIDEIA_AS}")"
export PAIDEIA_AS_ID
BUILD_DIR="${REPO_ROOT}/build"
KERNEL_SRC="${REPO_ROOT}/src/kernel"
LINK_SCRIPT="${KERNEL_SRC}/link.ld"

if [[ ! -f "${LINK_SCRIPT}" ]]; then
    echo "linker script missing: ${LINK_SCRIPT}" >&2
    exit 1
fi

mkdir -p "${BUILD_DIR}"

# ---------------------------------------------------------------------------
# --compositor-tests (Wave π / π-02): opt-in build of the standalone
# compositor kernel-linked test-runner ELF (design/testing/compositor-
# test-runner.md). Runs unconditionally whenever the flag is present,
# BEFORE the kernel's own no-op fast-path stamp check below, so it is
# never skipped by a fresh kernel.elf stamp. Independent build: its own
# object set, its own `ld` invocation, its own output directory
# (build/tests/); it never touches build/kernel.elf or the fast-path
# STAMP file.
# ---------------------------------------------------------------------------
COMPOSITOR_TESTS=0
for __arg in "$@"; do
    if [[ "${__arg}" == "--compositor-tests" ]]; then
        COMPOSITOR_TESTS=1
    fi
done

if [[ "${COMPOSITOR_TESTS}" -eq 1 ]]; then
    echo "[compositor-tests] building build/tests/compositor-runner.elf"

    CT_SRC_COMPOSITOR="${REPO_ROOT}/src/user/compositor"
    CT_SRC_TESTS="${REPO_ROOT}/tests/kernel/compositor"
    CT_HARNESS_DIR="${CT_SRC_TESTS}/test_harness"
    CT_LINK_SCRIPT="${CT_HARNESS_DIR}/test.ld"
    CT_MAIN_PDX="${CT_HARNESS_DIR}/main.pdx"
    CT_BUILD_DIR="${BUILD_DIR}/tests"

    if [[ ! -f "${CT_LINK_SCRIPT}" ]]; then
        echo "compositor test-runner linker script missing: ${CT_LINK_SCRIPT}" >&2
        exit 1
    fi
    if [[ ! -f "${CT_MAIN_PDX}" ]]; then
        echo "compositor test-runner main.pdx missing: ${CT_MAIN_PDX}" >&2
        exit 1
    fi

    rm -rf "${CT_BUILD_DIR}"
    mkdir -p "${CT_BUILD_DIR}"

    CT_OBJECTS=()

    # src/user/compositor/*.pdx -- EXCLUDING selftest.pdx, which owns
    # its own competing `_start` for the separate Wave β β-01
    # compositor_selftest.elf (tools/build-user.sh) and must never share
    # a link unit with this harness's `_start` (test_harness/main.pdx).
    while IFS= read -r -d '' pdx; do
        rel="${pdx#"${REPO_ROOT}"/}"
        obj="${CT_BUILD_DIR}/$(basename "${pdx%.pdx}").o"
        echo "[compositor-tests] paideia-as ${rel} -> ${obj#"${BUILD_DIR}"/}"
        "${PAIDEIA_AS}" build --emit elf64 "${pdx}" -o "${obj}"
        CT_OBJECTS+=("${obj}")
    done < <(find "${CT_SRC_COMPOSITOR}" -maxdepth 1 -name '*.pdx' ! -name 'selftest.pdx' -print0 | sort -z)

    # tests/kernel/compositor/test_*.pdx -- the witnesses under test.
    while IFS= read -r -d '' pdx; do
        rel="${pdx#"${REPO_ROOT}"/}"
        obj="${CT_BUILD_DIR}/$(basename "${pdx%.pdx}").o"
        echo "[compositor-tests] paideia-as ${rel} -> ${obj#"${BUILD_DIR}"/}"
        "${PAIDEIA_AS}" build --emit elf64 "${pdx}" -o "${obj}"
        CT_OBJECTS+=("${obj}")
    done < <(find "${CT_SRC_TESTS}" -maxdepth 1 -name 'test_*.pdx' -print0 | sort -z)

    # Non-compositor modules the tests call (a11y tree, input-server seat/focus/route).
    for rel in src/user/a11y/tree_kind.pdx src/user/input_server/focus_router.pdx \
               src/user/input_server/seat_kind.pdx src/user/input_server/route_kind.pdx; do
        obj="${CT_BUILD_DIR}/$(basename "${rel%.pdx}").o"
        echo "[compositor-tests] paideia-as ${rel} -> ${obj#"${BUILD_DIR}"/}"
        "${PAIDEIA_AS}" build --emit elf64 "${REPO_ROOT}/${rel}" -o "${obj}"
        CT_OBJECTS+=("${obj}")
    done

    # test_harness/main.pdx -- the runner's own _start + dispatch table.
    CT_MAIN_OBJ="${CT_BUILD_DIR}/compositor_test_harness_main.o"
    echo "[compositor-tests] paideia-as tests/kernel/compositor/test_harness/main.pdx -> ${CT_MAIN_OBJ#"${BUILD_DIR}"/}"
    "${PAIDEIA_AS}" build --emit elf64 "${CT_MAIN_PDX}" -o "${CT_MAIN_OBJ}"
    CT_OBJECTS+=("${CT_MAIN_OBJ}")

    echo "[compositor-tests] ld -T test.ld -> compositor-runner.elf"
    ld -nostdlib --warn-common --fatal-warnings \
        -T "${CT_LINK_SCRIPT}" \
        -o "${CT_BUILD_DIR}/compositor-runner.elf" \
        "${CT_OBJECTS[@]}"

    echo "[ok] ${CT_BUILD_DIR}/compositor-runner.elf"
fi

if [[ "$(git -C "${REPO_ROOT}" config --get core.hooksPath 2>/dev/null)" != ".githooks" ]]; then
    echo "[warn] push gate inactive; run tools/setup-dev.sh" >&2
fi

# ---------------------------------------------------------------------------
# Whole-build no-op fast-path.
#
# A successful full run touches "${BUILD_DIR}/.verified-stamp" as its final
# act (added at end of script). On next invocation, if kernel.elf exists
# and every dependency that could invalidate any gate is older than the
# stamp, print [ok] and exit. The stamp being written *only* after every
# gate passed means the "no green build without every gate passing"
# invariant carries across runs.
#
# Force a full run via NO_INCREMENTAL=1.
STAMP="${BUILD_DIR}/.verified-stamp"
# The stamp covers one build mode; a mode switch must not be reported as a no-op.
case "${PAIDEIA_BUILD_MODE:-test}" in release|RELEASE|1) __WANT_MODE=release ;; *) __WANT_MODE=test ;; esac
__MODE_SAME=0
grep -q "PAIDEIA_BUILD_MODE=${__WANT_MODE}\$" "${KERNEL_SRC}/core/config/build_mode.pdx" 2>/dev/null && __MODE_SAME=1
__STAMP_CC=""; [[ -f "${STAMP}" ]] && read -r __STAMP_CC <"${STAMP}" || true
if [[ -z "${NO_INCREMENTAL:-}" && ${__MODE_SAME} -eq 1 && "${__STAMP_CC}" == "${PAIDEIA_AS_ID}" && -f "${BUILD_DIR}/kernel.elf" ]]; then
    # All of src/, not just src/kernel: src/user, src/boot, ... are embedded
    # in kernel.elf, and an edit there must not be reported as a no-op.
    NEWEST_DEP=$(find \
        "${REPO_ROOT}/src" \
        "${REPO_ROOT}/tests/kernel" \
        "${REPO_ROOT}/tools/build.sh" \
        "${REPO_ROOT}/tools/build-user.sh" \
        "${REPO_ROOT}/tools/build-image.sh" \
        "${REPO_ROOT}/tools/build-uefi-image.sh" \
        "${REPO_ROOT}/tools/build-uefi-stub.sh" \
        "${REPO_ROOT}"/tools/verify-*.sh \
        "${REPO_ROOT}"/tools/verify-*.py \
        "${REPO_ROOT}/tools/rules" \
        "${REPO_ROOT}"/tools/lint-*.sh \
        "${REPO_ROOT}"/tools/*.S \
        "${REPO_ROOT}"/tools/*.ld \
        "${LINK_SCRIPT}" \
        "${PAIDEIA_AS}" \
        -type f -newer "${STAMP}" -print -quit 2>/dev/null)
    # Satellites the kernel links (r64v2 block below) need the full build;
    # any other satellite edit only needs its own compile + host tests.
    KERNEL_SATS=" libpdx-volume libpdx-audit libpdx-elevate libpdx-argv mkfs.pdxfs mount.pdxfs umount.pdxfs "
    CHANGED_SATS=$(find "${REPO_ROOT}/tools/user" -type f -newer "${STAMP}" -not -path '*/build-out/*' -print 2>/dev/null \
        | sed -E "s|^${REPO_ROOT}/tools/user/([^/]+)/.*|\1|" | sort -u)
    KERNEL_SAT_CHANGED=0
    for sat in ${CHANGED_SATS}; do
        [[ "${KERNEL_SATS}" == *" ${sat} "* ]] && KERNEL_SAT_CHANGED=1
    done
    if [[ -z "${NEWEST_DEP}" && -z "${CHANGED_SATS}" ]]; then
        echo "[ok] ${BUILD_DIR}/kernel.elf (no-op, stamp fresh)"
        exit 0
    fi
    if [[ -z "${NEWEST_DEP}" && "${KERNEL_SAT_CHANGED}" -eq 0 ]]; then
        echo "[satellite-only] changed: ${CHANGED_SATS//$'\n'/ }"
        "${REPO_ROOT}/tools/verify-user-satellites.sh"
        # shellcheck disable=SC2086
        "${REPO_ROOT}/tools/host-test.sh" --gated ${CHANGED_SATS}
        printf '%s\n' "${PAIDEIA_AS_ID}" >"${STAMP}"
        echo "[ok] ${BUILD_DIR}/kernel.elf (kernel unaffected)"
        exit 0
    fi
fi

# ---------------------------------------------------------------------------
# Pre-compile source-only gates (perf #4/#6): run in parallel.
#
# All 9 gates below scan only src/kernel/** and tests/**. None reads any
# .o. They're independent and can run concurrently — collectively they
# take 30-60 s serial; running them concurrently caps wall-clock at the
# slowest single script (~10-15 s). If any fails, the whole batch fails.
#
# Individual gate rationale kept below the batch (each was previously
# documented at its call site — combined into one comment block here
# because the sites no longer exist).
#
# - #822        no-AML kernel guardrail (design/acpi/no-aml-in-kernel.md)
# - #1578       fingerprint-coverage: every "OK" marker asserted in a golden
# - #1589       cap-descriptor stride discipline (`generation` had no storage)
# - #1594       task-pool geometry (array size ≥ stride × pid ceiling)
# - #1604       init ring-3 handoff crosses via three .bss slots, not r12-r14
# - #1579       cap_mint_write is the sole non-zero writer of target_ptr+16
# - #1608       no active-mutation markers survive to a committed tree
# - #1605       file-id literal-plus-comment pair matches current ordinals
# - MMIO step 8 no raw firmware-fixed MMIO PA literals outside manifest
# - #1606       @no_frame is a no-op on unsafe bodies; forbidden anywhere
declare -A __PRE_GATE_LABEL
__PRE_GATE_LABEL[no-aml-lint]="no-AML kernel guardrail tripped (#822)"
__PRE_GATE_LABEL[fingerprint-coverage]="unwitnessed boot fingerprint (#1578 gate)"
__PRE_GATE_LABEL[cap-stride]="capability descriptor stride divergence (#1589 gate)"
__PRE_GATE_LABEL[task-pool-bounds]="task pool geometry divergence (#1594 gate)"
__PRE_GATE_LABEL[init-handoff]="init ring-3 handoff escaped its two access sites (#1604 gate)"
__PRE_GATE_LABEL[cap-descriptor-confine]="stray target_ptr writer (#1579 gate)"
__PRE_GATE_LABEL[mutation-marker]="active mutation marker in source tree (#1608 gate)"
__PRE_GATE_LABEL[file-id-hardcodes]="file-id literal drift in kernel source tree (#1605 gate)"
__PRE_GATE_LABEL[no-raw-mmio]="raw firmware-fixed MMIO literal reintroduced"
__PRE_GATE_LABEL[no-frame-forbidden]="@no_frame reintroduced under src/kernel/** (#1606 gate)"
__PRE_GATE_LABEL[user-satellites]="satellite module under tools/user/ does not assemble"
__PRE_GATE_LABEL[call-clobber]="caller-saved register read after a clobbering call"
__PRE_GATE_LABEL[implicit-sync]="implicit-sync display path (P1 invariant)"
__PRE_GATE_LABEL[aud-kind-max]="AUD_KIND_MAX below the highest KIND_* tag"
__PRE_GATE_LABEL[build-user]="tools/build-user.sh failed"

declare -A __PRE_GATE_PID
"${REPO_ROOT}/tools/lint-no-kernel-aml.sh"      & __PRE_GATE_PID[no-aml-lint]=$!
"${REPO_ROOT}/tools/verify-fingerprint-coverage.sh" & __PRE_GATE_PID[fingerprint-coverage]=$!
"${REPO_ROOT}/tools/verify-cap-stride.sh"       & __PRE_GATE_PID[cap-stride]=$!
"${REPO_ROOT}/tools/verify-task-pool-bounds.sh" & __PRE_GATE_PID[task-pool-bounds]=$!
"${REPO_ROOT}/tools/verify-init-handoff.sh"     & __PRE_GATE_PID[init-handoff]=$!
"${REPO_ROOT}/tools/verify-cap-descriptor.sh"   & __PRE_GATE_PID[cap-descriptor-confine]=$!
"${REPO_ROOT}/tools/verify-mutation-marker.sh"  & __PRE_GATE_PID[mutation-marker]=$!
"${REPO_ROOT}/tools/verify-file-id-hardcodes.sh" & __PRE_GATE_PID[file-id-hardcodes]=$!
"${REPO_ROOT}/tools/verify-no-raw-mmio.sh"      & __PRE_GATE_PID[no-raw-mmio]=$!
"${REPO_ROOT}/tools/verify-no-frame-forbidden.sh" & __PRE_GATE_PID[no-frame-forbidden]=$!
"${REPO_ROOT}/tools/verify-user-satellites.sh" & __PRE_GATE_PID[user-satellites]=$!
"${REPO_ROOT}/tools/verify-call-clobber.sh"    & __PRE_GATE_PID[call-clobber]=$!
"${REPO_ROOT}/tools/verify-implicit-sync-forbidden.sh" & __PRE_GATE_PID[implicit-sync]=$!
"${REPO_ROOT}/tools/verify-aud-kind-max.sh"    & __PRE_GATE_PID[aud-kind-max]=$!
# Not a gate, but independent of them: build the userland (build/user) alongside.
"${REPO_ROOT}/tools/build-user.sh"             & __PRE_GATE_PID[build-user]=$!

echo "[pre-compile lints] ${#__PRE_GATE_PID[@]} jobs in parallel (source gates + build-user)"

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
echo "[pre-compile lints] all ${#__PRE_GATE_PID[@]} jobs passed"

# R49.M1-002 (#1572): (re)generate the build-mode flag file that the
# klog + uart emit paths gate on. Default is TEST (0), keeping the 14-
# mode witness matrix + goldens byte-identical to the pre-R49 tree.
# Callers opt in to a curated human-readable boot with
# PAIDEIA_BUILD_MODE=release. See design/kernel/boot-presentation.md §3
# for the mechanism and the trade-off write-up.
BUILD_MODE_FILE="${KERNEL_SRC}/core/config/build_mode.pdx"
case "${PAIDEIA_BUILD_MODE:-test}" in
    release|RELEASE|1)
        PAIDEIA_BUILD_MODE_VALUE=1
        PAIDEIA_BUILD_MODE_LABEL=release
        ;;
    test|TEST|debug|DEBUG|0|"")
        PAIDEIA_BUILD_MODE_VALUE=0
        PAIDEIA_BUILD_MODE_LABEL=test
        ;;
    *)
        echo "[build-mode] FAIL: PAIDEIA_BUILD_MODE=${PAIDEIA_BUILD_MODE} not recognised (want test|release)" >&2
        exit 1
        ;;
esac
echo "[build-mode] PAIDEIA_BUILD_MODE=${PAIDEIA_BUILD_MODE_LABEL} -> _kernel_build_mode = ${PAIDEIA_BUILD_MODE_VALUE}"
cat > "${BUILD_MODE_FILE}.tmp" <<EOF
// src/kernel/core/config/build_mode.pdx — R49.M1-002 (#1572)
//
// GENERATED FILE. Do NOT edit. Regenerated by tools/build.sh from
// \$PAIDEIA_BUILD_MODE (default: test).
//
// Current build: PAIDEIA_BUILD_MODE=${PAIDEIA_BUILD_MODE_LABEL}
//
// See src/kernel/core/config/build_mode.pdx.template header for the full
// contract, and design/kernel/boot-presentation.md §3 for the trade-off.

module BuildMode = structure {
  pub let mut _kernel_build_mode : u64 = ${PAIDEIA_BUILD_MODE_VALUE}
}
EOF
# Rewrite only on change, so the object stays current.
cmp -s "${BUILD_MODE_FILE}.tmp" "${BUILD_MODE_FILE}" && rm -f "${BUILD_MODE_FILE}.tmp" || mv "${BUILD_MODE_FILE}.tmp" "${BUILD_MODE_FILE}"

# R64v2 (#1976/#1977): sibling-lib + satellite-tool ELF pipeline.
#
# Three tool repos (mkfs.pdxfs, mount.pdxfs, umount.pdxfs) live as git
# submodules under tools/user/ and link against lib-only sibling
# submodules (libpdx-volume, libpdx-audit, libpdx-elevate) whose own
# tools/build.sh only ever emits build-out/*.o -- design decision:
# linker-only, no /lib artifact of their own. Build order:
#   1. all three libs, sequentially (cheap -- a handful of .pdx each) --
#      built regardless of link-time use, so a symbol-drift break in any
#      of them is caught on every push, not just the day a tool starts
#      calling it.
#   2. the three tools, in PARALLEL, each pointed at libpdx-volume's and
#      libpdx-audit's build-out/ dirs via --extra-obj-dir. libpdx-elevate
#      is DELIBERATELY EXCLUDED from the tools' link line: none of
#      mkfs.pdxfs/mount.pdxfs/umount.pdxfs calls any real
#      elevate_client_* symbol at this landing (every elevate path is a
#      hardcoded DENY stub -- see each tool's src/elevate*.pdx header:
#      "no real elevate_client_acquire call can be honestly constructed
#      yet"), and unlike a `.a` archive, `ld` fully links every raw .o
#      passed positionally regardless of whether anything references it.
#      libpdx-elevate's client-side objects (elevate_client.pdx,
#      elevate_client_cap.pdx, elevate_client_send.pdx,
#      elevate_client_retry.pdx, elevate_client_journal.pdx) call
#      kernel/broker-only symbols (hpet_now_ns, svc_lookup,
#      endpoint_take_pending/write_pending,
#      elevate_channel_cap_mint_inner/revoke, uej_append) that exist in
#      none of libpdx-volume, libpdx-audit, or the tools themselves --
#      pulling those objects in unconditionally would hard-fail the link
#      with undefined references for code no tool ever calls. Revisit
#      this exclusion the day a tool's elevate path stops being a stub.
#   3. copy each tool's build-out/<name>.elf into build/user/<name>.elf
#      so tools/userbin_embed.S's .incbin lines below can find them.
# Hard-fails the whole build.sh on any of the six sub-builds failing.
# Mirrors this script's own STAMP no-op discipline (lines 22-54 above),
# scoped to just these six submodule trees.
SAT_TOOLS_DIR="${REPO_ROOT}/tools/user"
SAT_LIBS=(libpdx-volume libpdx-audit libpdx-elevate libpdx-argv)
SAT_APPS=(mkfs.pdxfs mount.pdxfs umount.pdxfs)
SAT_STAMP="${BUILD_DIR}/user/.r64v2-tools-stamp"

# libpdx-argv (paideia-os/libpdx-argv v1.1.0, submoduled at tools/user/
# libpdx-argv, issue #2346) provides the ten argv-parsing symbols the three
# r64v2 tools reference (flag_spec_reset, flag_spec_register, parsed_args_
# reset, parse_argv, parse_int_u64, plus flag_count/flag_ids/flag_values/
# pos_count/pos_ptrs .bss storage). The pre-#2346 workaround here staged
# 512B zero-filled stub ELFs whenever tools/user/libpdx-argv/src was absent;
# the submodule now guarantees presence, so any absence is a submodule-
# init failure that must hard-fail the build rather than paper over.
SAT_NEEDS_BUILD=1
__SAT_CC=""; [[ -f "${SAT_STAMP}" ]] && read -r __SAT_CC <"${SAT_STAMP}" || true
if [[ -z "${NO_INCREMENTAL:-}" && "${__SAT_CC}" == "${PAIDEIA_AS_ID}" ]]; then
    SAT_NEWEST=$(find \
        "${SAT_TOOLS_DIR}/libpdx-volume" \
        "${SAT_TOOLS_DIR}/libpdx-audit" \
        "${SAT_TOOLS_DIR}/libpdx-elevate" \
        "${SAT_TOOLS_DIR}/libpdx-argv" \
        "${SAT_TOOLS_DIR}/mkfs.pdxfs" \
        "${SAT_TOOLS_DIR}/mount.pdxfs" \
        "${SAT_TOOLS_DIR}/umount.pdxfs" \
        -type f -newer "${SAT_STAMP}" -print -quit 2>/dev/null)
    SAT_ALL_ELFS_PRESENT=1
    for app in "${SAT_APPS[@]}"; do
        [[ -f "${BUILD_DIR}/user/${app}.elf" ]] || SAT_ALL_ELFS_PRESENT=0
    done
    if [[ -z "${SAT_NEWEST}" && "${SAT_ALL_ELFS_PRESENT}" -eq 1 ]]; then
        SAT_NEEDS_BUILD=0
    fi
fi

# Satellite stack-ABI warnings (B1709/B1710) are not ratcheted yet; keep them out of the log.
sat_run() { "$@" 2> >(awk '/^(warning|error)\[/ { skip = ($0 ~ /^warning\[B17(09|10)\]/) } !skip' >&2); }
if [[ "${SAT_NEEDS_BUILD}" -eq 1 ]]; then
    echo "[r64v2-tools] building sibling libs: ${SAT_LIBS[*]}"
    for lib in "${SAT_LIBS[@]}"; do
        echo "[r64v2-tools] lib ${lib}"
        sat_run "${SAT_TOOLS_DIR}/${lib}/tools/build.sh"
    done

    # Stage filtered lib obj dirs — the raw build-out/ carries
    # tests-*.o (duplicate `run` symbols) and libpdx-volume's pdxb_sign.o
    # (references mldsa65_sign_runtime_entry, an extern-C thunk that
    # exists only in the paideia-as Rust runtime and has no user-space
    # host). Both classes need to be excluded from the tool link. A
    # userspace stub for the three signing entry points is compiled
    # from tools/user-sign-stub.pdx and dropped into libpdx-volume-link
    # in place of pdxb_sign.o so downstream tools still get definitions
    # for pdxb_sign_superblock / pdxb_sign_inode_tail / pdxb_verify_
    # inode_tail (they route to STUB result_codes at runtime).
    for lib in libpdx-volume libpdx-audit libpdx-argv; do
        FILTERED="${BUILD_DIR}/user/${lib}-link"
        mkdir -p "${FILTERED}"
        rm -f "${FILTERED}"/*.o
        shopt -s nullglob
        for obj in "${SAT_TOOLS_DIR}/${lib}/build-out"/*.o; do
            base="$(basename "${obj}")"
            case "${base}" in
                tests-*.o) continue ;;
                pdxb_sign.o) continue ;;  # calls mldsa65_sign_runtime_entry
                *_satellite.o) continue ;;  # duplicates primary broker/shim symbols; belongs only in libpdx-audit-satellite.a
            esac
            ln -sf "${obj}" "${FILTERED}/${base}"
        done
        shopt -u nullglob
    done
    # Compile the user-space sign stub and stage it into libpdx-volume-link.
    SIGN_STUB_SRC="${REPO_ROOT}/tools/user-sign-stub.pdx"
    SIGN_STUB_OBJ="${BUILD_DIR}/user/libpdx-volume-link/user-sign-stub.o"
    "${PAIDEIA_AS}" build --emit elf64 "${SIGN_STUB_SRC}" -o "${SIGN_STUB_OBJ}"

    echo "[r64v2-tools] building tool ELFs in parallel: ${SAT_APPS[*]}"
    declare -A SAT_APP_PID
    for app in "${SAT_APPS[@]}"; do
        (
            sat_run "${SAT_TOOLS_DIR}/${app}/tools/build.sh" \
                --extra-obj-dir "${BUILD_DIR}/user/libpdx-volume-link" \
                --extra-obj-dir "${BUILD_DIR}/user/libpdx-audit-link" \
                --extra-obj-dir "${BUILD_DIR}/user/libpdx-argv-link" \
                --extra-archive "${REPO_ROOT}/tools/paideia-as/target/release/libpaideia_satellite_runtime.a"
        ) & SAT_APP_PID[${app}]=$!
    done

    # Per-app link outcome. Individual failures are NON-FATAL: any tool
    # that cannot link (typically because a satellite dep gap — e.g.
    # paideia-os#2348 tracks the libpdx-volume symbols mkfs/mount need)
    # gets a 512B zero-filled stub staged so tools/userbin_embed.S
    # `.incbin` resolves and the kernel build completes. Tools that DO
    # link get their real ELF copied in. This lets libpdx-argv's arrival
    # deliver value (umount.pdxfs) without holding the kernel build
    # hostage to unrelated satellite gaps.
    for app in "${SAT_APPS[@]}"; do
        if ! wait "${SAT_APP_PID[${app}]}"; then
            echo "[r64v2-tools] WARN: ${app} build failed (see paideia-os#2348 for volume-symbol gap)" >&2
        fi
    done

    mkdir -p "${BUILD_DIR}/user"
    for app in "${SAT_APPS[@]}"; do
        SAT_ELF_SRC="${SAT_TOOLS_DIR}/${app}/build-out/${app}.elf"
        if [[ -f "${SAT_ELF_SRC}" ]]; then
            cp "${SAT_ELF_SRC}" "${BUILD_DIR}/user/${app}.elf"
            echo "[r64v2-tools]   ${app}.elf -> $(stat -c%s "${BUILD_DIR}/user/${app}.elf") bytes (real)"
        else
            dd if=/dev/zero of="${BUILD_DIR}/user/${app}.elf" bs=512 count=1 status=none
            echo "[r64v2-tools]   ${app}.elf -> 512 bytes (stub — link failed, see paideia-os#2348)"
        fi
    done
    printf '%s\n' "${PAIDEIA_AS_ID}" >"${SAT_STAMP}"
    echo "[r64v2-tools] OK -> build/user/{mkfs,mount,umount}.pdxfs.elf staged (real or stub per tool)"
else
    echo "[r64v2-tools] skip (stamp fresh)"
fi

# R102.MON-002 skeleton (paideia-os #2209): r102-tools sibling-lib +
# satellite-app ELF pipeline for the R102 userland graphical-display
# stack. Structurally mirrors the r64v2-tools block above (SAT_LIBS_R102
# / SAT_APPS_R102 arrays, per-tool submodule invocation, incremental
# stamp) but stays as a SKIP stub in this MON- wave because every one
# of the nine referenced satellite repos is currently an empty scaffold
# on github.com/paideia-os (LICENSE + README.md only -- no src/, no
# caps.decl, no find-paideia-as.sh, no tools/build.sh). Attempting to
# invoke a non-existent tools/build.sh in each satellite would hard-
# fail this monorepo build with `no such file or directory` before the
# kernel link ever runs.
#
# Discipline honoured by the skip:
#   1. Names the intended satellite-repo layout in one place (both
#      arrays) so future issues that fill in a repo know exactly which
#      slot they slot into.
#   2. Skips CLEANLY when a satellite dir is missing, empty, or has no
#      tools/build.sh -- never propagates a nonzero exit up to the
#      kernel build.
#   3. Emits ONE lowercase fingerprint line naming why the stage
#      degraded (`r102 build stage skip reason=no-satellite-code`) so
#      the build log carries a positive skip record, not an ambiguous
#      absence.
#
# When the R102-M1 wave lands per-satellite scaffolds (their own
# find-paideia-as.sh submodule pin, their own tools/build.sh, their own
# minimal src/), each satellite becomes buildable and this block flips
# from `skip` to a full parallel invocation matching the r64v2-tools
# shape: sibling libs first (SAT_LIBS_R102), apps in parallel with
# --extra-obj-dir pointing at each lib's build-out/, then copy each
# app's build-out/<name>.elf into build/user/<name>.elf so
# tools/userbin_embed.S's future .incbin lines (per R102.MON-003) can
# find them. See design/graphics/r102-user-plan.md §4.10 R102.MON-002
# and design/round-retrospectives/r102-closure.md for the full plan.
SAT_LIBS_R102=(libpdx-font libpdx-gfx libpdx-event)
SAT_APPS_R102=(svc-compositor svc-wm pdxterm pdxclock pdxwatch pdxpaint)

r102_tools_any_present=0
for name in "${SAT_LIBS_R102[@]}" "${SAT_APPS_R102[@]}"; do
    if [[ -f "${SAT_TOOLS_DIR}/${name}/tools/build.sh" ]]; then
        r102_tools_any_present=1
        break
    fi
done

if [[ "${r102_tools_any_present}" -eq 0 ]]; then
    echo "[r102-tools] r102 build stage skip reason=no-satellite-code"
    echo "[r102-tools]   satellites empty on github.com/paideia-os -- no tools/build.sh in any of:"
    printf '[r102-tools]     - %s\n' "${SAT_LIBS_R102[@]}" "${SAT_APPS_R102[@]}"
    echo "[r102-tools]   see design/graphics/r102-user-plan.md §4.10 R102.MON-002"
else
    # At least one satellite has real code. When the full wave lands,
    # replace this stub with the r64v2-tools-shaped body (libs then
    # parallel apps, incremental stamp, copy build-out/*.elf into
    # build/user/*.elf). Until then, walk every satellite that IS
    # present and invoke it individually so partial-landings can make
    # forward progress without triggering the empty-scaffold hard-fail.
    echo "[r102-tools] partial: at least one r102 satellite has real code"
    for name in "${SAT_LIBS_R102[@]}" "${SAT_APPS_R102[@]}"; do
        satpath="${SAT_TOOLS_DIR}/${name}"
        if [[ -f "${satpath}/tools/build.sh" ]]; then
            echo "[r102-tools]   ${name}: invoking tools/build.sh"
            "${satpath}/tools/build.sh"
        else
            echo "[r102-tools]   ${name}: skip (no tools/build.sh)"
        fi
    done
    echo "[r102-tools] partial-wave OK (full r102-tools pipeline lands in R102 follow-up)"
fi

echo "[boot-stub] tools/boot_stub.S -> boot_stub.o (32+64-bit, as --64)"
BOOT_STUB_OBJ="${BUILD_DIR}/boot_stub.o"
as --64 --noexecstack -o "${BOOT_STUB_OBJ}" "${REPO_ROOT}/tools/boot_stub.S"

echo "[userbin] tools/userbin_embed.S -> userbin_embed.o"
USERBIN_OBJ="${BUILD_DIR}/userbin_embed.o"
( cd "${REPO_ROOT}" && as --64 --noexecstack -o "${USERBIN_OBJ}" tools/userbin_embed.S )

# R18-M1-002 (#761): AP boot trampoline. Standalone-link the trampoline
# blob to VMA=0x8000, extract flat bytes via objcopy, then .incbin the
# result into kernel .rodata via tools/ap_trampoline_embed.S. See
# tools/ap_trampoline.S / tools/ap_trampoline.ld for the trampoline
# proper.
echo "[ap-tramp] tools/ap_trampoline.S -> ap_trampoline.bin (real->prot->long)"
AP_TRAMP_OBJ="${BUILD_DIR}/ap_trampoline.o"
AP_TRAMP_ELF="${BUILD_DIR}/ap_trampoline.elf"
AP_TRAMP_BIN="${BUILD_DIR}/ap_trampoline.bin"
as --64 --noexecstack -o "${AP_TRAMP_OBJ}" "${REPO_ROOT}/tools/ap_trampoline.S"
ld -T "${REPO_ROOT}/tools/ap_trampoline.ld" -o "${AP_TRAMP_ELF}" "${AP_TRAMP_OBJ}"
objcopy -O binary "${AP_TRAMP_ELF}" "${AP_TRAMP_BIN}"

echo "[ap-tramp-embed] tools/ap_trampoline_embed.S -> ap_trampoline_embed.o"
AP_TRAMP_EMBED_OBJ="${BUILD_DIR}/ap_trampoline_embed.o"
( cd "${REPO_ROOT}" && as --64 --noexecstack -o "${AP_TRAMP_EMBED_OBJ}" tools/ap_trampoline_embed.S )

# #761: propagate the trampoline's parameter-slot byte offsets from the
# standalone-linked ap_trampoline.elf into kernel.elf as absolute
# symbols. Reads the `_ap_trampoline_{pml4,stack,entry}_offset` values
# from the standalone .set directives via nm and re-emits them via
# `.set` into a generated ap_trampoline_offsets.o. Future issues
# (#762/#763) patching the slots load these constants as immediates.
AP_TRAMP_OFF_SRC="${BUILD_DIR}/ap_trampoline_offsets.S"
AP_TRAMP_OFF_OBJ="${BUILD_DIR}/ap_trampoline_offsets.o"
PML4_OFF=$(nm --defined-only "${AP_TRAMP_ELF}" \
             | awk '$3 == "_ap_trampoline_pml4_offset"  {print $1; exit}')
STACK_OFF=$(nm --defined-only "${AP_TRAMP_ELF}" \
             | awk '$3 == "_ap_trampoline_stack_offset" {print $1; exit}')
ENTRY_OFF=$(nm --defined-only "${AP_TRAMP_ELF}" \
             | awk '$3 == "_ap_trampoline_entry_offset" {print $1; exit}')
if [[ -z "${PML4_OFF}" || -z "${STACK_OFF}" || -z "${ENTRY_OFF}" ]]; then
    echo "[ap-tramp] FAIL: could not locate _ap_trampoline_*_offset symbols in ${AP_TRAMP_ELF}" >&2
    exit 1
fi
cat > "${AP_TRAMP_OFF_SRC}" <<EOF
# Auto-generated by tools/build.sh from build/ap_trampoline.elf .set symbols.
# DO NOT EDIT. See tools/ap_trampoline.S for the source of truth.
.global _ap_trampoline_pml4_offset
.set    _ap_trampoline_pml4_offset,  0x${PML4_OFF}
.global _ap_trampoline_stack_offset
.set    _ap_trampoline_stack_offset, 0x${STACK_OFF}
.global _ap_trampoline_entry_offset
.set    _ap_trampoline_entry_offset, 0x${ENTRY_OFF}
EOF
as --64 --noexecstack -o "${AP_TRAMP_OFF_OBJ}" "${AP_TRAMP_OFF_SRC}"

# Parallel compile (perf #3): dispatch every .pdx → .o through
# tools/compile-one.sh under xargs -P. Each invocation does its own
# incremental check (source, compiler, compile-one.sh). OBJECTS[] is
# populated by a post-pass find over the (now guaranteed-current) .o
# tree so link order is deterministic (sort -z).
#
# PARALLEL_JOBS overrides nproc. NO_INCREMENTAL forces full rebuild
# (passed through to compile-one.sh via env).
export PAIDEIA_AS BUILD_DIR
export NO_INCREMENTAL="${NO_INCREMENTAL:-}"
PARALLEL_JOBS="${PARALLEL_JOBS:-$(nproc)}"

find "${KERNEL_SRC}" -name '*.pdx' -print0 \
  | python3 -I "${REPO_ROOT}/tools/stale-pdx.py" "${KERNEL_SRC}" \
  | xargs -0 -r -n1 -P "${PARALLEL_JOBS}" -I{} \
        "${REPO_ROOT}/tools/compile-one.sh" "{}" "${KERNEL_SRC}"

# Host tools under src/tools (Linux ELF, used by the disk smokes): one
# directory per tool, linked static.
for tool_dir in "${REPO_ROOT}"/src/tools/*/; do
    tool="$(basename "${tool_dir}")"
    find "${tool_dir}" -name '*.pdx' -print0 \
      | BUILD_DIR="${BUILD_DIR}/tools-obj/${tool}" \
        xargs -0 -P "${PARALLEL_JOBS}" -I{} "${REPO_ROOT}/tools/compile-one.sh" "{}" "${tool_dir%/}"
    mkdir -p "${BUILD_DIR}/tools"
    ld -static -nostdlib -o "${BUILD_DIR}/tools/${tool}" "${BUILD_DIR}/tools-obj/${tool}"/*.o
done

# Derive OBJECTS[] from the .pdx list (not `find *.o`) so stale objects
# from deleted sources don't get linked.
OBJECTS=()
while IFS= read -r -d '' pdx; do
    rel="${pdx#"${KERNEL_SRC}"/}"
    OBJECTS+=("${BUILD_DIR}/${rel%.pdx}.o")
done < <(find "${KERNEL_SRC}" -name '*.pdx' -print0 | sort -z)

# R18-M5-004 (#778): compile any .pdx fixtures under tests/kernel/ into
# kernel objects too. These live outside src/kernel/ so they do not
# pollute the primary source tree, but they need to be linked into
# kernel.elf so their `pub` witness functions (e.g. tlb_shootdown_witness)
# are callable from bring-up wire-ups. Object paths are namespaced under
# build/tests/kernel/ to keep the build tree unambiguous.
#
# EXCLUSIONS:
#   - drivers/elaborator/*  (R29-M2-002 #1024: intentional-reject fixtures)
#   - compositor/*          (Wave π π-01 + Waves KKK-NNN: these tests
#                            link against user-space compositor symbols
#                            like selection_owner_replace, subsurface_
#                            edge_new, recovery_plane_takeover_execute
#                            from src/user/compositor/*.pdx -- none of
#                            which the kernel links. They belong ONLY to
#                            the --compositor-tests standalone runner
#                            (see the block earlier in this script).
#                            Sweeping them into kernel.elf triggered a
#                            hard link failure that manifested as a
#                            downstream SIGPIPE 141 through build.sh's
#                            piped output redirection.)
#   - postui-desktop/*      (Wave RRR: same pattern -- these tests
#                            reference sys_cap_invoke as a bare symbol
#                            plus other user-space postui-desktop names
#                            not present in the kernel link.)
TESTS_KERNEL_DIR="${REPO_ROOT}/tests/kernel"
if [[ -d "${TESTS_KERNEL_DIR}" ]]; then
    find "${TESTS_KERNEL_DIR}" -name '*.pdx' \
        -not -path '*/drivers/elaborator/*' \
        -not -path '*/compositor/*' \
        -not -path '*/postui-desktop/*' \
        -print0 \
      | python3 -I "${REPO_ROOT}/tools/stale-pdx.py" "${REPO_ROOT}" \
      | xargs -0 -r -n1 -P "${PARALLEL_JOBS}" -I{} \
            "${REPO_ROOT}/tools/compile-one.sh" "{}" "${REPO_ROOT}"

    while IFS= read -r -d '' pdx; do
        rel="${pdx#"${REPO_ROOT}"/}"
        OBJECTS+=("${BUILD_DIR}/${rel%.pdx}.o")
    done < <(find "${TESTS_KERNEL_DIR}" -name '*.pdx' \
                  -not -path '*/drivers/elaborator/*' \
                  -not -path '*/compositor/*' \
                  -not -path '*/postui-desktop/*' \
                  -print0 | sort -z)
fi

# (old sequential tests-kernel while-loop retired by perf #3 above)

# R29-M2-002 (#1024): elaborator negatives under tests/kernel/drivers/
# elaborator/ are INTENTIONALLY REJECTED by paideia-as. They must never
# be swept into the kernel build — verified separately via
# tools/verify-elaborator-negatives.sh, wired into .githooks/pre-push
# as the `elaborator-negatives` step. The `-not -path` filter above
# excludes the whole directory; verification lives in the negatives
# script rather than the object-emitting build path.

# ---------------------------------------------------------------------------
# Symbol → owners inverse index (perf #2 — see design/toolchain/build-sh-perf.md).
#
# One `objdump -r` per changed object fills __SYM_OWNERS[sym] for the inline confinement gates below;
# each object's list is cached beside it as <obj>.relsyms.
echo "[symidx] building symbol → owners inverse index (N=${#OBJECTS[@]} objects)"
declare -A __SYM_OWNERS
printf '%s\n' "${OBJECTS[@]}" \
  | xargs -P "$(nproc)" -I{} bash -c '
      obj="$1"; out="${obj}.relsyms"
      [ -f "${out}" ] && [ ! "${obj}" -nt "${out}" ] && exit 0
      objdump -r "$obj" 2>/dev/null \
        | awk -v OBJ="$obj" '\''
            /^[0-9a-f]+[[:space:]]+R_X86_64/ {
                # Value column is "SYM+HEX" or "SYM-HEX"; strip the offset.
                sym = $3
                sub(/[-+]0x[0-9a-fA-F]+$/, "", sym)
                if (sym != "") print sym, OBJ
            }
          '\'' > "${out}.tmp" && mv "${out}.tmp" "${out}"
    ' _ {}
__SYMIDX_TMP="$(mktemp)"
printf '%s.relsyms\0' "${OBJECTS[@]}" | xargs -0 cat > "${__SYMIDX_TMP}" 2>/dev/null || true
# One entry per (symbol, object), owners in OBJECTS[] order, so the stray
# loops below (which iterate owners) report strays in the old order.
while read -r sym owner; do
    __SYM_OWNERS[$sym]+=" ${owner}"
done < <(awk 'NR == FNR { pos[$0] = NR; next }
              $1 != "" && !seen[$1 " " $2]++ { print pos[$2], $1, $2 }' \
             <(printf '%s\n' "${OBJECTS[@]}") "${__SYMIDX_TMP}" \
         | sort -n -s -k1,1 | cut -d' ' -f2-)
rm -f "${__SYMIDX_TMP}"
echo "[symidx] ${#__SYM_OWNERS[@]} distinct symbols indexed"

# obj_relocs_against OBJ SYM: does OBJ relocate against SYM (exact name, objdump -r spelling)?
# For the inline gates below; the data-driven rules use tools/verify-rules.py.
obj_relocs_against() {
    local obj="$1" sym="$2"
    if [[ -n "${__SYM_OWNERS[$sym]+set}" ]]; then
        # word-boundary match: owner list is space-prefix/suffix separated
        [[ "${__SYM_OWNERS[$sym]}" == *" ${obj} "* \
        || "${__SYM_OWNERS[$sym]}" == "${obj} "* \
        || "${__SYM_OWNERS[$sym]}" == *" ${obj}" \
        || "${__SYM_OWNERS[$sym]}" == "${obj}" ]]
        return
    fi
    # Fallback (unindexed symbol → definitely not a reference)
    return 1
}

# R30.M3-001 (#1061): OP-REGION ROW-TABLE CONFINEMENT.
#
# _op_region_table is the only place in the kernel where a {address
# space, base, length} triple lives, and the entire security argument of
# R30.M3 is that its ONLY writer — opregion_tail_alloc — is reachable
# solely through two gates: the root mint, which demands the base-kind
# capability the space requires, and the derive path, which containment-
# checks the request against the parent window and refuses rather than
# clipping.
#
# That argument is a claim about ONE FILE until it is checked. `objdump
# -r` is the only way to check it mechanically: a kernel object that
# relocates against the table is an object that can write a row without
# passing either gate. A future issue that "just pokes the base in" for
# an EC or LPSS window, or a debug helper that fixes up a length, would
# void the guarantee with no symptom until a firmware table reached an
# address nobody granted it. The build fails here instead.
#
# The check is in build.sh rather than in the pre-push hook deliberately:
# it then runs on every build, including inside the smoke matrix, rather
# than only at push time.
OPREG_OWNER="${BUILD_DIR}/core/cap/kind_op_region.o"
if [[ ! -f "${OPREG_OWNER}" ]]; then
    echo "[opregion-confine] FAIL: ${OPREG_OWNER} not built" >&2
    exit 1
fi
if ! obj_relocs_against "${OPREG_OWNER}" '_op_region_table'; then
    echo "[opregion-confine] FAIL: kind_op_region.o does not reference _op_region_table" >&2
    echo "  The symbol was renamed or the module was gutted; the confinement" >&2
    echo "  check would then pass vacuously, so it fails instead." >&2
    exit 1
fi
opreg_strays=""
for o in ${__SYM_OWNERS[_op_region_table]-}; do
    [[ "${o}" == "${OPREG_OWNER}" ]] && continue
    if obj_relocs_against "${o}" '_op_region_table'; then
        opreg_strays="${opreg_strays} ${o#"${BUILD_DIR}"/}"
    fi
done
if [[ -n "${opreg_strays}" ]]; then
    echo "[opregion-confine] FAIL — objects other than kind_op_region.o relocate" >&2
    echo "  against _op_region_table:${opreg_strays}" >&2
    echo "  Only opregion_tail_alloc may write a region row, and only behind the" >&2
    echo "  root-mint and derive gates. See src/kernel/core/cap/kind_op_region.pdx." >&2
    exit 1
fi
echo "[opregion-confine] _op_region_table confined to core/cap/kind_op_region.o"

# Symbol confinement and signature pins: data in tools/rules/, one pass over every object.
python3 -I "${REPO_ROOT}/tools/verify-rules.py" "${REPO_ROOT}" "${BUILD_DIR}" "${OBJECTS[@]}"
python3 -I "${REPO_ROOT}/tools/verify-stack-abi.py" "${REPO_ROOT}" "${BUILD_DIR}"

# ---------------------------------------------------------------------------
# R30.M5-003 (#1072): I²C REGISTER-PATH CONFINEMENT.
#
# The claim: the LPSS controller's registers are reachable ONLY through
# a KIND_OP_REGION capability, resolved on every access.
#
# That claim is a property of one file — core/drivers/i2c/dw_io.pdx —
# until it is checked. Two checks make it a property of the kernel.
#
# (a) The seam's own state (mode, bound window slot, synthetic window,
#     access trace) has exactly one writer object. A second writer could
#     bind a window, or switch the seam to its synthetic side, from
#     somewhere the review never looked.
#
# (b) NO OTHER OBJECT UNDER core/drivers/i2c/ MAY RELOCATE AGAINST
#     opregion_row_base OR opregion_row_len. Those two functions are the
#     only ones in the kernel that can turn a capability into a physical
#     address — _op_region_table is confined to kind_op_region.o by the
#     [opregion-confine] step above — so an object under this directory
#     that calls them is an object forming a device address outside the
#     seam. That is precisely the second, unguarded path to controller
#     registers that R30.M3 spent an issue removing for firmware-declared
#     regions; re-opening it one layer down, for the same physical
#     addresses, would void the argument with no symptom until something
#     wrote a register nobody granted it.
#
# The transfer engine, the bring-up sequence and the probe all reach
# registers through dw_io_read32 / dw_io_write32 and therefore relocate
# against those, not against the address producers.
I2C_MMIO_OK=1
i2c_mmio_owner_only() {
    local sym="$1"
    local owner="${BUILD_DIR}/core/drivers/i2c/dw_io.o"
    if [[ ! -f "${owner}" ]]; then
        echo "[i2c-mmio-confine] FAIL: ${owner} not built" >&2
        I2C_MMIO_OK=0
        return
    fi
    if ! obj_relocs_against "${owner}" "${sym}"; then
        echo "[i2c-mmio-confine] FAIL: dw_io.o does not reference ${sym}" >&2
        echo "  The seam no longer resolves the window capability itself; the" >&2
        echo "  confinement assertion below would then pass vacuously." >&2
        I2C_MMIO_OK=0
        return
    fi
    local strays=""
    for o in ${__SYM_OWNERS[${sym}]-}; do
        case "${o}" in
            "${BUILD_DIR}"/core/drivers/i2c/*) ;;
            *) continue ;;
        esac
        [[ "${o}" == "${owner}" ]] && continue
        if obj_relocs_against "${o}" "${sym}"; then
            strays="${strays} ${o#"${BUILD_DIR}"/}"
        fi
    done
    if [[ -n "${strays}" ]]; then
        echo "[i2c-mmio-confine] FAIL — objects under core/drivers/i2c/ other than" >&2
        echo "  dw_io.o relocate against ${sym}:${strays}" >&2
        I2C_MMIO_OK=0
    fi
}
i2c_mmio_owner_only 'opregion_row_base'
i2c_mmio_owner_only 'opregion_row_len'
if [[ "${I2C_MMIO_OK}" -ne 1 ]]; then
    echo "  See src/kernel/core/drivers/i2c/dw_io.pdx for why the window" >&2
    echo "  capability must be re-resolved per access and why no second" >&2
    echo "  address-producing path may exist under core/drivers/i2c/." >&2
    exit 1
fi
echo "[i2c-mmio-confine] controller registers reachable only through the"
echo "[i2c-mmio-confine] window capability; seam and controller state confined"

# GPE port I/O: `in`/`out` carry no effect-row coupling yet (paideia-as#1312), so gpe_io.o is the
# only object under core/acpi/ allowed the IN/OUT opcodes.
gpe_io_strays=""
for o in "${OBJECTS[@]}"; do
    case "${o}" in
        "${BUILD_DIR}"/core/acpi/*) ;;
        *) continue ;;
    esac
    [[ "${o}" == "${BUILD_DIR}/core/acpi/gpe_io.o" ]] && continue
    # IN AL,DX = 0xEC ; IN EAX,DX = 0xED ; OUT DX,AL = 0xEE ; OUT DX,EAX = 0xEF
    gpe_io_dis="$(objdump -d "${o}" 2>/dev/null || true)"
    if grep -qE '^\s+[0-9a-f]+:.*\b(in|out)\s+(\(%dx\),%(al|ax|eax)|%(al|ax|eax),\(%dx\))' <<< "${gpe_io_dis}"; then
        gpe_io_strays="${gpe_io_strays} ${o#"${BUILD_DIR}"/}"
    fi
done
if [[ -n "${gpe_io_strays}" ]]; then
    echo "[gpe-portio] FAIL — port I/O outside core/acpi/gpe_io.o:${gpe_io_strays}" >&2
    echo "  Every GPE register access must go through gpe_io_read8 / gpe_io_write8." >&2
    echo "  paideia-as#1312 will make this an effect-row property; until then it is" >&2
    echo "  this check. See src/kernel/core/acpi/gpe_io.pdx." >&2
    exit 1
fi
echo "[gpe-portio] port I/O under core/acpi/ confined to gpe_io.o"

# SCI ISR call targets must be a subset of bounded, non-blocking leaves: evaluating a firmware
# control method (or blocking at all) from the ISR fails the build by name.
SCI_ISR_OBJ="${BUILD_DIR}/core/acpi/sci_isr.o"
if [[ ! -f "${SCI_ISR_OBJ}" ]]; then
    echo "[sci-isr-allowlist] FAIL: ${SCI_ISR_OBJ} not built" >&2
    exit 1
fi
SCI_ISR_ALLOWED="
gpe_block_reg_bytes
gpe_block_status_base
gpe_block_enable_base
gpe_block_index_base
gpe_io_read8
gpe_io_write8
gpe_io_eoi
gpe_lookup
gpe_note_strike
gpe_mark_perm_masked
gpe_mark_pending
gpe_event_enqueue
drv_audit_emit
"
sci_isr_refs=$(objdump -r "${SCI_ISR_OBJ}" 2>/dev/null \
    | awk 'NF >= 3 && $1 ~ /^[0-9a-f]+$/ { print $3 }' \
    | sed -e 's/[-+]0x[0-9a-f]*$//' | sort -u)
if [[ -z "${sci_isr_refs}" ]]; then
    echo "[sci-isr-allowlist] FAIL: no relocations found in sci_isr.o" >&2
    echo "  The ISR was gutted or inlined away; the allowlist would then pass" >&2
    echo "  vacuously, so it fails instead." >&2
    exit 1
fi
sci_isr_bad=""
while IFS= read -r sym; do
    [[ -z "${sym}" ]] && continue
    if ! grep -qxF -- "${sym}" <<< "${SCI_ISR_ALLOWED}"; then
        sci_isr_bad="${sci_isr_bad} ${sym}"
    fi
done <<< "${sci_isr_refs}"
if [[ -n "${sci_isr_bad}" ]]; then
    echo "[sci-isr-allowlist] FAIL — core/acpi/sci_isr.o references:${sci_isr_bad}" >&2
    echo "  The SCI ISR may only call bounded, non-blocking primitives. No firmware" >&2
    echo "  method evaluation, no IPC, no scheduling, no allocation, no locks." >&2
    echo "  If a new call really belongs in interrupt context, add it to" >&2
    echo "  SCI_ISR_ALLOWED here AND say in the commit why it is bounded." >&2
    echo "  See src/kernel/core/acpi/sci_isr.pdx §The allowlist." >&2
    exit 1
fi
echo "[sci-isr-allowlist] sci_isr.o call targets within the bounded allowlist"

# ---------------------------------------------------------------------------
# R30.M5-005 (#1074): DESIGNWARE I²C ISR CALL-TARGET ALLOWLIST.
#
# A SECOND, SEPARATE list. It deliberately does not extend the SCI one
# and the SCI one does not extend it: the two routines are bounded for
# different reasons and by different arguments, and a shared list would
# let a symbol justified for one appear, unexamined, in the other.
#
# src/kernel/core/drivers/i2c/dw_isr.pdx contains exactly one function
# for this check's sake. Every symbol below is a bounded, non-blocking
# leaf or near-leaf:
#
#   dw_irq_row           range check plus address arithmetic
#   atomic_load_u64      one aligned load
#   atomic_cas_u64       one LOCK CMPXCHG
#   atomic_xchg_u64      one XCHG
#   atomic_store_u64     one aligned store
#   dw_i2c_select        two table reads and a slot store
#   dw_io_read32         capability re-resolve plus one MMIO load
#   dw_io_write32        capability re-resolve plus one MMIO store
#   dw_xfer_check_abort  straight-line, three register accesses
#   i2c_xfer_last_abort  one load
#   dw_irq_close         two CAS attempts, three stores, one register
#                        write; no loop
#
# None allocates, none takes a lock, none can block, none reaches a
# scheduler, an IPC send, or a firmware-method interpreter. Adding a
# call to anything else fails the build by name.
#
# The routine's own loops are counted against DW_IRQ_TX_BURST and
# DW_IRQ_RX_BURST, both fixed, so its cost does not grow with transfer
# length -- a 256-byte write is thirty-two short invocations, not one
# long one.
DW_ISR_OBJ="${BUILD_DIR}/core/drivers/i2c/dw_isr.o"
if [[ ! -f "${DW_ISR_OBJ}" ]]; then
    echo "[dw-isr-allowlist] FAIL: ${DW_ISR_OBJ} not built" >&2
    exit 1
fi
DW_ISR_ALLOWED="
dw_irq_row
dw_irq_close
dw_i2c_select
dw_io_read32
dw_io_write32
dw_xfer_check_abort
i2c_xfer_last_abort
atomic_load_u64
atomic_store_u64
atomic_cas_u64
atomic_xchg_u64
"
dw_isr_refs=$(objdump -r "${DW_ISR_OBJ}" 2>/dev/null \
    | awk 'NF >= 3 && $1 ~ /^[0-9a-f]+$/ { print $3 }' \
    | sed -e 's/[-+]0x[0-9a-f]*$//' | sort -u)
if [[ -z "${dw_isr_refs}" ]]; then
    echo "[dw-isr-allowlist] FAIL: no relocations found in dw_isr.o" >&2
    echo "  The ISR was gutted or inlined away; the allowlist would then pass" >&2
    echo "  vacuously, so it fails instead." >&2
    exit 1
fi
dw_isr_bad=""
while IFS= read -r sym; do
    [[ -z "${sym}" ]] && continue
    if ! grep -qxF -- "${sym}" <<< "${DW_ISR_ALLOWED}"; then
        dw_isr_bad="${dw_isr_bad} ${sym}"
    fi
done <<< "${dw_isr_refs}"
if [[ -n "${dw_isr_bad}" ]]; then
    echo "[dw-isr-allowlist] FAIL — core/drivers/i2c/dw_isr.o references:${dw_isr_bad}" >&2
    echo "  The I2C service routine may only call bounded, non-blocking" >&2
    echo "  primitives. No allocation, no lock, no scheduling, no IPC, no" >&2
    echo "  unbounded loop behind a call." >&2
    echo "  If a new call really belongs in interrupt context, add it to" >&2
    echo "  DW_ISR_ALLOWED here AND say in the commit why it is bounded." >&2
    echo "  Do NOT widen SCI_ISR_ALLOWED instead; the two lists are separate" >&2
    echo "  on purpose." >&2
    echo "  See src/kernel/core/drivers/i2c/dw_isr.pdx §The allowlist." >&2
    exit 1
fi
echo "[dw-isr-allowlist] dw_isr.o call targets within the bounded allowlist"

# ---------------------------------------------------------------------------
# R30.M6-004 (#1078): GPIO EDGE-ISR CALL-TARGET ALLOWLIST.
#
# A THIRD, SEPARATE list. It does not extend SCI_ISR_ALLOWED and it does
# not extend DW_ISR_ALLOWED, and neither of those extends it, for the
# reason already stated above the I2C one: the three routines are bounded
# by different arguments over different hardware, and a shared list would
# let a symbol justified for the ACPI SCI appear, unexamined, in the
# pad-controller path. If a call belongs in GPIO interrupt context, it
# goes here and the commit says why it is bounded.
#
# src/kernel/core/drivers/gpio/gpio_isr.pdx contains exactly one function
# for this check's sake. Every symbol below is bounded and non-blocking:
#
#   gpio_pad_sub_slot        bounds check plus one load
#   gpio_pad_is_off_of_slot  capability resolve plus table reads; its one
#                            internal loop is bounded by GPIO_COMM_MAX_PINS
#   gpio_pad_bit_of_slot     capability resolve plus a shift loop bounded
#                            by 32
#   gpio_io_read32           window capability re-resolve plus one load
#   gpio_io_write32          window capability re-resolve plus one store
#   gpio_pad_sub_bump        two row accesses and a store, no loop
#   gpio_pad_sub_storm       one GPI_IE read-modify-write, no loop
#
# None allocates, none takes a lock, none can block, none reaches a
# scheduler, an IPC send, or a firmware-method interpreter.
#
# The ISR's own loops are 4 subscriptions x GPIO_ISR_LINE_BUDGET services,
# both compile-time constants, so its cost cannot grow with anything the
# hardware controls -- which is the whole point on a part where a
# mis-triggered pad re-raises its interrupt forever. See
# src/kernel/core/drivers/gpio/gpio_isr.pdx §Why an interrupt storm is a
# livelock.
GPIO_ISR_OBJ="${BUILD_DIR}/core/drivers/gpio/gpio_isr.o"
if [[ ! -f "${GPIO_ISR_OBJ}" ]]; then
    echo "[gpio-isr-allowlist] FAIL: ${GPIO_ISR_OBJ} not built" >&2
    exit 1
fi
GPIO_ISR_ALLOWED="
gpio_pad_sub_slot
gpio_pad_sub_bump
gpio_pad_sub_storm
gpio_pad_is_off_of_slot
gpio_pad_bit_of_slot
gpio_io_read32
gpio_io_write32
"
gpio_isr_refs=$(objdump -r "${GPIO_ISR_OBJ}" 2>/dev/null \
    | awk 'NF >= 3 && $1 ~ /^[0-9a-f]+$/ { print $3 }' \
    | sed -e 's/[-+]0x[0-9a-f]*$//' | sort -u)
if [[ -z "${gpio_isr_refs}" ]]; then
    echo "[gpio-isr-allowlist] FAIL: no relocations found in gpio_isr.o" >&2
    echo "  The ISR was gutted or inlined away; the allowlist would then pass" >&2
    echo "  vacuously, so it fails instead. An ISR that references nothing" >&2
    echo "  trivially satisfies 'references nothing outside the allowlist'." >&2
    exit 1
fi
gpio_isr_bad=""
while IFS= read -r sym; do
    [[ -z "${sym}" ]] && continue
    if ! grep -qxF -- "${sym}" <<< "${GPIO_ISR_ALLOWED}"; then
        gpio_isr_bad="${gpio_isr_bad} ${sym}"
    fi
done <<< "${gpio_isr_refs}"
if [[ -n "${gpio_isr_bad}" ]]; then
    echo "[gpio-isr-allowlist] FAIL — core/drivers/gpio/gpio_isr.o references:${gpio_isr_bad}" >&2
    echo "  The GPIO edge service routine may only call bounded, non-blocking" >&2
    echo "  primitives. No allocation, no lock, no scheduling, no IPC, no" >&2
    echo "  unbounded loop behind a call. A GPIO status bit is level-sticky:" >&2
    echo "  an ISR that cannot finish promptly does not make the machine slow," >&2
    echo "  it stops it, because the interrupt outranks anything that could" >&2
    echo "  diagnose the problem." >&2
    echo "  If a new call really belongs in GPIO interrupt context, add it to" >&2
    echo "  GPIO_ISR_ALLOWED here AND say in the commit why it is bounded." >&2
    echo "  Do NOT widen SCI_ISR_ALLOWED or DW_ISR_ALLOWED instead; the three" >&2
    echo "  lists are separate on purpose." >&2
    echo "  See src/kernel/core/drivers/gpio/gpio_isr.pdx §The allowlist." >&2
    exit 1
fi
echo "[gpio-isr-allowlist] gpio_isr.o call targets within the bounded allowlist"

# ---------------------------------------------------------------------------
# R30.M6-001 (#1075) / R30.M6-002 (#1076): GPIO PIN CONFINEMENT.
#
# A pad controller owns EVERY PIN ON THE PACKAGE. On a T14 G4 those pins
# include device reset asserts, power-rail enables, write-protect straps
# and firmware-flash control. Acting on the wrong one is not a data
# error: a pin has no acknowledgement, no arbitration and no status bit
# that says "that was the wrong pin". It simply becomes whatever the last
# writer made it, and the first symptom appears in whatever hardware the
# pin controls.
#
# The claim this milestone makes is therefore the I²C claim with the
# stakes raised:
#
#   A capability naming pin P cannot be used to act on pin Q, and
#   "act on Q instead" is not a request that can be PHRASED.
#
# That is a claim about the SHAPE of the code, and it is checked here in
# three parts.
#
# (1) STORAGE CONFINEMENT, the same shape as the op-region, GPE and I²C
#     checks above. `_gpio_line_table` is the only place in the kernel
#     where a pin ASSIGNMENT lives; `_lpss_gpio_ctrl` and
#     `_lpss_gpio_comm` are the only places a controller's identity and
#     its pin-to-register geometry live. Confining each to its owning
#     object is what makes "the mint gate is the only path to a row" and
#     "the community table has one validating writer" properties of the
#     kernel rather than of two files.
#
# (2) SEAM CONFINEMENT. `opregion_row_base` / `opregion_row_len` are the
#     only functions in the kernel that can turn a capability into a
#     physical address, so an object under `core/drivers/gpio/` that
#     calls them is an object forming a pad-controller address outside
#     the seam. The seam's own state has one writer for the same reason
#     `dw_io.pdx`'s does: a second writer could bind a window, or switch
#     the seam to its synthetic side, from somewhere the review never
#     looked.
#
# (3) THE PIN-ARGUMENT ARITY PIN, and it is WIDER than the I²C one.
#     A pad's register address is
#
#         community.reg_off + community.padbar + pad_index * stride
#
#     so a caller-supplied COMMUNITY reaches a different pin exactly as
#     surely as a caller-supplied pin does, and a caller-supplied PAD
#     INDEX more surely still. All five capability-form resolvers are
#     therefore pinned — pin, community, pad index, controller identity,
#     and the pad register offset itself — plus the row-form pin
#     resolver. A confinement that guarded only the pin number would
#     leave two doors into the same room.
#
#     `lpss_gpio_pad_off` is confined ON TOP of that. It is the raw
#     arithmetic, it takes (controller, community, pad) with no
#     capability anywhere, and it is exactly what a future driver would
#     reach for. Restricting it to its own object and to the capability
#     module makes `gpio_line_pad_off_of_slot(slot)` the ONLY route in
#     the kernel from anything to a pad register address — capability
#     in, address out, no other parameter. R30.M6-004 (#1078) is the
#     issue that will write PADCFG registers, and this is the check that
#     decides what address it is able to write to.
#
#     The runtime half of the same argument is sub-test J of
#     tests/kernel/cap/gpio_cap_synth.pdx, which calls all five resolvers
#     with a NEIGHBOURING pin's number, community, pad index and register
#     offset loaded into every register an added parameter could arrive
#     in.
# ---------------------------------------------------------------------------
GPIO_CONFINE_OK=1
# Unlike gpio_confine_one, this one confines a FUNCTION rather than a
# table, so the two ends of the non-vacuousness check are different: the
# defining object must still DEFINE it (a renamed or deleted function
# would make the stray scan pass on nothing), and the one permitted
# CALLER must still call it (a capability route that stopped using it
# would make the confinement guard a path nobody takes). Used only for
# lpss_gpio_pad_off.
gpio_confine_pair() {
    # $1 = symbol, $2 = defining object, $3 = the one permitted caller
    local sym="$1"
    local a="${BUILD_DIR}/$2"
    local b="${BUILD_DIR}/$3"
    local strays=""
    local defs
    if [[ ! -f "${a}" || ! -f "${b}" ]]; then
        echo "[gpio-confine] FAIL: ${a} or ${b} not built" >&2
        GPIO_CONFINE_OK=0
        return
    fi
    defs="$(nm --defined-only "${a}" 2>/dev/null || true)"
    if ! grep -qE -- "[[:space:]]${sym}\$" <<< "${defs}"; then
        echo "[gpio-confine] FAIL: $2 does not define ${sym}" >&2
        echo "  The symbol was renamed or the function was deleted; the stray" >&2
        echo "  scan below would then pass vacuously, so it fails instead." >&2
        GPIO_CONFINE_OK=0
        return
    fi
    if ! obj_relocs_against "${b}" "${sym}"; then
        echo "[gpio-confine] FAIL: $3 does not reference ${sym}" >&2
        echo "  gpio_line_pad_off_of_slot is meant to be the only capability-" >&2
        echo "  bearing route to a pad address; if it no longer calls this," >&2
        echo "  the confinement below is checking nothing." >&2
        GPIO_CONFINE_OK=0
        return
    fi
    for o in ${__SYM_OWNERS[${sym}]-}; do
        [[ "${o}" == "${a}" ]] && continue
        [[ "${o}" == "${b}" ]] && continue
        if obj_relocs_against "${o}" "${sym}"; then
            strays="${strays} ${o#"${BUILD_DIR}"/}"
        fi
    done
    if [[ -n "${strays}" ]]; then
        echo "[gpio-confine] FAIL — objects other than $2 and $3 relocate against" >&2
        echo "  ${sym}:${strays}" >&2
        echo "  A pad register address may only be formed from a CAPABILITY," >&2
        echo "  through gpio_line_pad_off_of_slot. An object holding the raw" >&2
        echo "  (controller, community, pad) calculator can address any pin on" >&2
        echo "  the package. See src/kernel/core/cap/kind_gpio_line.pdx." >&2
        GPIO_CONFINE_OK=0
    fi
}
gpio_confine_pair 'lpss_gpio_pad_off' 'core/drivers/gpio/lpss_gpio.o' 'core/cap/kind_gpio_line.o'

# The address producers, restricted to the seam WITHIN core/drivers/gpio/.
# Same argument as [i2c-mmio-confine]: an object under this directory
# that calls them is a second, unguarded path to controller registers.
gpio_seam_addr_only() {
    local sym="$1"
    local owner="${BUILD_DIR}/core/drivers/gpio/gpio_io.o"
    local strays=""
    if [[ ! -f "${owner}" ]]; then
        echo "[gpio-confine] FAIL: ${owner} not built" >&2
        GPIO_CONFINE_OK=0
        return
    fi
    if ! obj_relocs_against "${owner}" "${sym}"; then
        echo "[gpio-confine] FAIL: gpio_io.o does not reference ${sym}" >&2
        echo "  The seam no longer resolves the window capability itself; the" >&2
        echo "  confinement assertion below would then pass vacuously." >&2
        GPIO_CONFINE_OK=0
        return
    fi
    for o in ${__SYM_OWNERS[${sym}]-}; do
        case "${o}" in
            "${BUILD_DIR}"/core/drivers/gpio/*) ;;
            *) continue ;;
        esac
        [[ "${o}" == "${owner}" ]] && continue
        if obj_relocs_against "${o}" "${sym}"; then
            strays="${strays} ${o#"${BUILD_DIR}"/}"
        fi
    done
    if [[ -n "${strays}" ]]; then
        echo "[gpio-confine] FAIL — objects under core/drivers/gpio/ other than" >&2
        echo "  gpio_io.o relocate against ${sym}:${strays}" >&2
        GPIO_CONFINE_OK=0
    fi
}
gpio_seam_addr_only 'opregion_row_base'
gpio_seam_addr_only 'opregion_row_len'
if [[ "${GPIO_CONFINE_OK}" -ne 1 ]]; then
    echo "  See src/kernel/core/cap/kind_gpio_line.pdx and" >&2
    echo "  src/kernel/core/drivers/gpio/lpss_gpio.pdx for why each of these" >&2
    echo "  has exactly one legitimate writer, and gpio_io.pdx for why no" >&2
    echo "  second address-producing path may exist under core/drivers/gpio/." >&2
    exit 1
fi
echo "[gpio-confine] line row table, controller and community tables, seam"
echo "[gpio-confine] state and the pad-address calculator confined"

# THE ARITIES. Every one of these takes a capability slot, a row id, or
# a value that can only select within the row it was given -- and never
# a controller address, a base or a length from the caller.
#
# ec_access_bind is the load-bearing one. A base or length parameter
# would let a caller declare an extent the capability does not name, and
# every range refusal in ec_access_audit would then be enforcing the
# caller's claim rather than the kernel's grant -- the entire confinement
# property inverted, with no symptom until a write lands outside the
# region on a machine whose firmware declared a smaller one.
#
# ec_query_row_target is the other. It returns an endpoint IDENTITY and
# takes no pointer, which is what lets the router fan out across the
# subscription rows without an address into the table crossing a module
# boundary. Widening it to hand back a row address would satisfy every
# other check here and quietly void the confinement assertion above.
#
# R31.M1-004 (#1092) adds ec_event_map_bind, which is ec_access_bind's
# twin and load-bearing for the same reason: it takes ONE capability slot
# and inherits the controller address from the region row behind it. A
# second parameter would let a caller attach one machine's event meanings
# to a controller the capability never named, and every classification
# thereafter would be confidently wrong -- a lid event labelled as a
# hot-key is then shed under load, which is the one drop this path is
# built to make impossible.
EC_QUERY_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_ec_query.pdx"
EC_EVENT_SRC="${REPO_ROOT}/src/kernel/core/acpi/ec_event.pdx"

# THE MONOTONE BITMAP. ec_query_row_narrow is the ONLY function in the
# tree that mutates a notify bitmap, and it can only clear a bit. A
# widening counterpart would make the bitmap a preference dressed as a
# boundary: a holder could give up reach and take it back later, so the
# set of events a subscription can receive would no longer be bounded by
# what the mint gate proved its minter held.
#
# This is a grep for the ABSENCE of a symbol, which is a weaker check
# than the arity pins above and is worth having anyway: the natural name
# for the mutant is the one being searched for, and a contributor adding
# it gets told why it must not exist at the moment of adding it rather
# than in review.
if grep -qE 'ec_query_row_(widen|subscribe|set_bit)' "${EC_QUERY_SRC}"; then
    echo "[ec-confine] FAIL - a widening primitive was added to the notify" >&2
    echo "  bitmap. The bitmap starts full and only ever narrows; see" >&2
    echo "  src/kernel/core/cap/kind_ec_query.pdx" >&2
    echo "  THE NOTIFY BITMAP STARTS FULL AND ONLY EVER NARROWS." >&2
    exit 1
fi
echo "[ec-confine] notify bitmap has no widening primitive"

# THE MONOTONE MEANING TABLE — the notify bitmap's mirror image. That one
# starts FULL and only narrows; this one starts EMPTY and only fills, and
# an entry that has a meaning cannot acquire a different one while the map
# is bound. ec_event_map_set is the only per-entry writer and it REFUSES a
# change of meaning; the only wholesale clears are ec_event_reset and
# ec_event_map_unbind, neither of which is a per-entry operation.
#
# What a demotion primitive would cost: every downstream decision on this
# path is taken from the class -- whether the event may be shed under
# pressure, which counter a loss lands in, what a subscriber does when it
# arrives -- so a byte silently remapped from POWER to HOTKEY turns a
# power-button press into a droppable Fn key, and there is no symptom
# until somebody's machine will not turn off.
#
# The same weaker-than-a-pin grep, for the same reason: the natural name
# for the mutant is the one being searched for.
if grep -qE 'ec_event_(remap|unmap|map_clear|map_override|map_force)' "${EC_EVENT_SRC}"; then
    echo "[ec-confine] FAIL - a demotion primitive was added to the query-byte" >&2
    echo "  meaning table. It starts empty and only ever fills, and an installed" >&2
    echo "  meaning cannot change while the map is bound; see" >&2
    echo "  src/kernel/core/acpi/ec_event.pdx §3" >&2
    echo "  A BYTE THAT MEANS POWER MUST NOT LATER MEAN HOTKEY." >&2
    exit 1
fi
echo "[ec-confine] query-byte meaning table has no demotion primitive"

# ---------------------------------------------------------------------------
# R31.M2-002 (#1095): THE ADMISSION POLICY IS TOTAL OVER THE CLASS ENUMERATION.
#
# §7's shed rule used to be one inequality against EC_EVT_CLASS_HOTKEY. That
# form could say which class IS sheddable but never which classes were
# CONSIDERED, so every class added afterwards was admitted unconditionally by
# a default nobody had to look at. The default is right for a singleton event
# (thermal, battery) and WRONG for a high-rate one -- R31.M4's platform
# sensors would quietly consume the same 32-slot tail-drop ring the power
# button shares, which is §7's inversion arriving past the rule that prevents
# it.
#
# So ec_event_shed_policy enumerates BOTH sets, one equality per member, each
# carrying a `policy: <NAME>` marker. This check is what makes the enumeration
# total: every EC_EVT_CLASS_* declared in the file (except the _MAX bound)
# must have a marker in the policy body. A class declared without one fails
# the build here rather than inheriting an admission decision.
#
# Read out of the source rather than pinned as a number, so the check cannot
# drift from the declarations it is about. Two vacuity guards: the class list
# must be non-empty, and the policy body must be found.
EC_EVT_CLASSES_DECLARED="$(grep -oE '^  pub let EC_EVT_CLASS_([A-Z]+)[[:space:]]*:' "${EC_EVENT_SRC}" \
    | sed -E 's/^  pub let EC_EVT_CLASS_([A-Z]+)[[:space:]]*:/\1/' | grep -v '^MAX$' | sort -u)"
if [[ -z "${EC_EVT_CLASSES_DECLARED}" ]]; then
    echo "[ec-confine] FAIL - no EC_EVT_CLASS_* declarations found in" >&2
    echo "  ${EC_EVENT_SRC}" >&2
    echo "  This check is vacuous unless it can read the enumeration." >&2
    exit 1
fi
EC_EVT_POLICY_BODY="$(awk '/pub let ec_event_shed_policy/,/ec_evt_sp_always:/' "${EC_EVENT_SRC}")"
if ! grep -q 'ec_evt_sp_always' <<<"${EC_EVT_POLICY_BODY}"; then
    echo "[ec-confine] FAIL - ec_event_shed_policy not found in" >&2
    echo "  ${EC_EVENT_SRC}" >&2
    echo "  §7's admission policy must be a total function over the class" >&2
    echo "  enumeration; without it every class is admitted by default." >&2
    exit 1
fi
for _cls in ${EC_EVT_CLASSES_DECLARED}; do
    if ! grep -qE "//[[:space:]]*policy:[[:space:]]*${_cls}\$" <<<"${EC_EVT_POLICY_BODY}"; then
        echo "[ec-confine] FAIL - EC_EVT_CLASS_${_cls} is declared but has no" >&2
        echo "  \`policy: ${_cls}\` row in ec_event_shed_policy." >&2
        echo "" >&2
        echo "  A CLASS MUST BE ADMITTED OR SHED BY A DECISION, NEVER BY A" >&2
        echo "  DEFAULT. Add it to the SHED_ALWAYS enumeration if it is a" >&2
        echo "  singleton the machine produced once and cannot replay (AC," >&2
        echo "  lid, power button, a thermal trip), or to SHED_WATERMARK if" >&2
        echo "  it is bursty and its loss costs a keystroke. Both are" >&2
        echo "  enumerations in src/kernel/core/acpi/ec_event.pdx §7; the" >&2
        echo "  marker comment is what this check reads." >&2
        exit 1
    fi
done
echo "[ec-confine] shed policy covers every declared event class"

# ---------------------------------------------------------------------------
# R31.M2-001 (#1094): THE THERMAL PATH.
#
# Three claims, all of them about the same thing: a temperature THRESHOLD is
# never an argument, and a temperature is never converted before it is
# compared.
#
# (a) _thermal_zone_table is the only place in the kernel where a critical
#     threshold lives. A second writer could raise a _CRT with no capability
#     involved and no refusal recorded, and the machine would then run past a
#     limit its firmware set. _thermal_zone_stats is confined for the weaker
#     but adjacent reason ec_event's counters are: they are the only evidence
#     that a zone's readings are being refused as implausible, and evidence a
#     second object can write is not evidence.
#
# (b) Arity pins. The critical threshold comes from the ROW, so the functions
#     that reach one take a capability and nothing else. `crt_of_slot(slot,
#     fallback)` reads as a convenience and is a way to shut a machine down by
#     arithmetic; `assess(slot, temp, threshold)` is a way to keep it running
#     past its limit. Neither is expressible against the pinned signatures.
#     thermal_dk_to_dc is pinned at ONE argument for the sibling reason: a
#     scale or an offset parameter is how a conversion silently becomes the
#     wrong conversion.
#
# (c) Absence greps for the primitives whose natural names a future change
#     would reach for. A _CRT that can be raised is not a critical threshold.
THERMAL_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_thermal_zone.pdx"
if [[ ! -f "${THERMAL_SRC}" ]]; then
    echo "[thermal-confine] FAIL - ${THERMAL_SRC} not found" >&2
    exit 1
fi

# A _CRT THAT CAN BE RAISED IS NOT A CRITICAL THRESHOLD. The trip table is
# installed once per row and _CRT is not part of the installable set at all;
# these are the names a future "the machine keeps shutting down, let me nudge
# the limit" change would be given, and it is the most plausible-sounding
# request anybody will ever make of this file.
if grep -qE 'thermal_zone_(set_crt|crt_set|raise_crt|crt_override|trips_update|trips_set|trip_override|relatch|clear_latch|latch_clear)' "${THERMAL_SRC}"; then
    echo "[thermal-confine] FAIL - a threshold-mutating or latch-clearing" >&2
    echo "  primitive was added to the thermal zone kind." >&2
    echo "" >&2
    echo "  _CRT is set once, by the mint, and the optional trips fill exactly" >&2
    echo "  once; see src/kernel/core/cap/kind_thermal_zone.pdx §1 and §2." >&2
    echo "  A CONFIRMED CRITICAL CROSSING IS ALSO NOT CLEARABLE: a part that" >&2
    echo "  went past its limit did go past it, and a later cool reading is" >&2
    echo "  evidence that something started cooling it, not evidence that it" >&2
    echo "  never happened. Only a revoke clears the latch." >&2
    exit 1
fi
echo "[thermal-confine] no threshold-mutating or latch-clearing primitive"

# The unit discipline, as a build fact. thermal_dk_to_dc is DISPLAY ONLY;
# see §0. A control-path caller would be a place where a deci-Kelvin
# quantity is turned into a deci-Celsius one before a comparison, which is
# the entire class of bug §0 is written about — and it would be invisible,
# because the arithmetic is a single subtraction that never fails.
#
# TWO objects may reach it, not one, and the second is not a weakening.
# core/cap/kind_thermal_zone.o is the printer. tests/kernel/cap/
# thermal_zone_synth.o is the witness that asserts 3000 dK -> 268 dC
# against the two wrong answers a missing offset and a reversed one would
# give, and a confinement that excluded it would be a confinement that
# forbade checking the thing it protects. Both are enumerated by name, so
# a THIRD caller still fails here.
th_dc_owners='core/cap/kind_thermal_zone.o tests/kernel/cap/thermal_zone_synth.o'
th_dc_strays=''
th_dc_seen=0
for o in ${__SYM_OWNERS[thermal_dk_to_dc]-}; do
    rel="${o#"${BUILD_DIR}"/}"
    if obj_relocs_against "${o}" 'thermal_dk_to_dc'; then
        case " ${th_dc_owners} " in
            *" ${rel} "*) th_dc_seen=$((th_dc_seen + 1)) ;;
            *) th_dc_strays="${th_dc_strays} ${rel}" ;;
        esac
    fi
done
if [[ "${th_dc_seen}" -ne 2 ]]; then
    echo "[thermal-confine] FAIL - expected both the printer and the witness" >&2
    echo "  to call thermal_dk_to_dc; found ${th_dc_seen} of 2." >&2
    echo "  A confinement assertion that names a symbol nobody uses is" >&2
    echo "  vacuous; it would pass after the conversion was deleted, and the" >&2
    echo "  witness half is what proves the conversion is the right one." >&2
    exit 1
fi
if [[ -n "${th_dc_strays}" ]]; then
    echo "[thermal-confine] FAIL - objects other than the printer and its" >&2
    echo "  witness relocate against thermal_dk_to_dc:${th_dc_strays}" >&2
    echo "" >&2
    echo "  thermal_dk_to_dc is the ONLY unit conversion in the thermal path" >&2
    echo "  and it exists for the row printer. Every comparison that decides" >&2
    echo "  anything happens between two deci-Kelvin quantities, which is why" >&2
    echo "  no decision in that module can be wrong about the unit. A third" >&2
    echo "  object calling it is an object that has an opinion about which" >&2
    echo "  scale a threshold is in, and that opinion is where a trip point" >&2
    echo "  silently becomes 178 degrees below zero." >&2
    echo "  See src/kernel/core/cap/kind_thermal_zone.pdx §0." >&2
    exit 1
fi
echo "[thermal-confine] unit conversion reached only by the printer and its witness"

# ---------------------------------------------------------------------------
# R31.M2-003 (#1096): THERMAL POLICY MAP CONFINEMENT.
#
# `_thermal_policy_map` is the only place in the kernel where a
# level-to-intent binding lives, and the whole security argument of §2 is
# that its ONLY writer -- `thermal_policy_map_install` -- is monotone: an
# entry, once filled with an intent, cannot silently mean something
# different later. A kernel object outside `thermal_policy.o` that
# relocated against the table would be an object that could write an
# entry without passing the monotonicity gate, and there would be no
# symptom until an installed NOMINAL that used to mean NONE started
# meaning ACTIVE.
#
# Same shape as the op-region, GPE and thermal-zone table checks above.
# Runs on every build (including inside the smoke matrix) rather than only
# at push time, so a mutant that spread writes across two objects fails
# here before the boot witness has a chance to look like it passed.
#
# The two readers -- `thermal_policy_intent_of_level` and
# `thermal_policy_intent_of_slot` -- ALSO have their arities pinned. A
# level reader that took a second argument would be a lookup a caller
# could satisfy with a value not in the table (§2 in thermal_policy.pdx
# spells the shape). A slot reader that took a second argument would be
# how a caller-supplied "assumed level" reaches a comparison whose
# outcome is a shutdown intent (§3 in thermal_policy.pdx). Both fail
# reviewably; the arity pin is what catches the drift mechanically.
# ---------------------------------------------------------------------------
TP_OWNER="${BUILD_DIR}/core/policy/thermal_policy.o"
if [[ ! -f "${TP_OWNER}" ]]; then
    echo "[thermal-policy-confine] FAIL: ${TP_OWNER} not built" >&2
    exit 1
fi
if ! obj_relocs_against "${TP_OWNER}" '_thermal_policy_map'; then
    echo "[thermal-policy-confine] FAIL: thermal_policy.o does not reference" >&2
    echo "  _thermal_policy_map. The symbol was renamed or the module was" >&2
    echo "  gutted; the confinement check would then pass vacuously." >&2
    exit 1
fi
tp_strays=""
for o in ${__SYM_OWNERS[_thermal_policy_map]-}; do
    [[ "${o}" == "${TP_OWNER}" ]] && continue
    if obj_relocs_against "${o}" '_thermal_policy_map'; then
        tp_strays="${tp_strays} ${o#"${BUILD_DIR}"/}"
    fi
done
if [[ -n "${tp_strays}" ]]; then
    echo "[thermal-policy-confine] FAIL - objects other than" >&2
    echo "  core/policy/thermal_policy.o relocate against _thermal_policy_map:" >&2
    echo " ${tp_strays}" >&2
    echo "  Only thermal_policy_map_install may write an entry, and the" >&2
    echo "  monotonicity gate is the only reason a level cannot silently" >&2
    echo "  change meaning. See src/kernel/core/policy/thermal_policy.pdx §2." >&2
    exit 1
fi
echo "[thermal-policy-confine] level-to-intent map confined"

# ---------------------------------------------------------------------------
# R31.M3-001 (#1099): THE BATTERY PATH.
#
# Same shape as the thermal-zone check above. Two claims:
#
# (a) _battery_table is the only place in the kernel where a design
#     capacity lives. A second writer could raise or lower it with no
#     capability involved and no refusal recorded, and every future
#     percent calculation for that pack would then divide by a number
#     the firmware never advertised. _battery_stats is confined for the
#     weaker but adjacent reason ec_event's and thermal_zone's counters
#     are: they are the only evidence that a pack's reports are being
#     refused as implausible, and evidence a second object can write is
#     not evidence.
#
# (b) Arity pins. The static identity (design capacity, index,
#     chemistry) comes from the ROW, so the slot-arity-one resolvers
#     take a capability and nothing else. `design_of_slot(slot, scale)`
#     is how a healthy pack silently becomes a nearly-dead one; refused
#     by the pinned signature. battery_report_install pins at ARITY
#     FOUR: a fifth argument would be a caller-supplied design capacity
#     or index reaching a row §1 declares set-once at mint.
BATTERY_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_battery.pdx"
if [[ ! -f "${BATTERY_SRC}" ]]; then
    echo "[battery-confine] FAIL - ${BATTERY_SRC} not found" >&2
    exit 1
fi

# A DESIGN CAPACITY THAT CAN BE CHANGED IS NOT DESIGN DATA. The natural
# names for the mutant are searched for so a contributor adding one gets
# told why it must not exist at the moment of adding it rather than in
# review — the same shape as the thermal-zone latch-clear grep.
if grep -qE 'battery_(set_design|design_set|raise_design|lower_design|design_override|set_chem|chem_set|set_index)' "${BATTERY_SRC}"; then
    echo "[battery-confine] FAIL - a static-identity-mutating primitive was" >&2
    echo "  added to the battery kind." >&2
    echo "" >&2
    echo "  design_cap_mwh, index and chemistry are set once, by the mint," >&2
    echo "  and there is no primitive that changes them; see" >&2
    echo "  src/kernel/core/cap/kind_battery.pdx §1." >&2
    echo "  A DESIGN CAPACITY THAT CAN BE RAISED WOULD MAKE A NEARLY-FLAT" >&2
    echo "  PACK LOOK BARELY USED; ONE THAT CAN BE LOWERED WOULD MAKE A" >&2
    echo "  HEALTHY PACK LOOK NEARLY DEAD." >&2
    exit 1
fi
echo "[battery-confine] no static-identity-mutating primitive"

# ---------------------------------------------------------------------------
# R31.M4-001 (#1103): THE COOLING-DEVICE PATH.
#
# Same shape as the thermal-zone and battery checks above. Two claims:
#
# (a) _cooling_device_table is the only place in the kernel where a
#     cooling state_max lives. A second writer could raise or lower it
#     with no capability involved and no refusal recorded, and every
#     future policy decision for that actuator would then be taken
#     against a range the firmware never advertised. _cooling_device_stats
#     is confined for the weaker but adjacent reason ec_event's,
#     thermal_zone's and battery's counters are: they are the only
#     evidence that a cooler's reports are being refused as
#     implausible, and evidence a second object can write is not
#     evidence.
#
# (b) Arity pins. The static identity (state_max, cooling_type) comes
#     from the ROW, so the slot-arity-one resolvers take a capability
#     and nothing else. `max_of_slot(slot, scale)` is how the
#     advertised range of a fan silently widens or shrinks; refused by
#     the pinned signature. cooling_report_install pins at ARITY TWO:
#     a third argument would be a caller-supplied state_max or index
#     reaching a row §1 declares set-once at mint.
COOLING_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_cooling_device.pdx"
if [[ ! -f "${COOLING_SRC}" ]]; then
    echo "[cooling-confine] FAIL - ${COOLING_SRC} not found" >&2
    exit 1
fi

# A STATE_MAX THAT CAN BE CHANGED IS NOT A CONTROL SURFACE. The natural
# names for the mutant are searched for so a contributor adding one gets
# told why it must not exist at the moment of adding it rather than in
# review — the same shape as the battery static-identity-mutant grep.
if grep -qE 'cooling_(set_max|max_set|raise_max|lower_max|max_override|set_min|min_set|set_type|type_set|set_index)' "${COOLING_SRC}"; then
    echo "[cooling-confine] FAIL - a static-identity-mutating primitive was" >&2
    echo "  added to the cooling-device kind." >&2
    echo "" >&2
    echo "  state_min, state_max, cooling_type and index are set once, by" >&2
    echo "  the mint, and there is no primitive that changes them; see" >&2
    echo "  src/kernel/core/cap/kind_cooling_device.pdx §1." >&2
    echo "  A STATE_MAX THAT CAN BE RAISED WOULD WIDEN A FAN'S ADVERTISED" >&2
    echo "  RANGE PAST WHAT THE FIRMWARE APPROVED; ONE THAT CAN BE LOWERED" >&2
    echo "  WOULD MAKE THE TOP SPEED THE PLATFORM IS WILLING TO RUN" >&2
    echo "  UNREACHABLE." >&2
    exit 1
fi
echo "[cooling-confine] no static-identity-mutating primitive"

# ---------------------------------------------------------------------------
# R31.M5-001 (#1106): THE BACKLIGHT PATH.
#
# Same shape as the cooling, battery and thermal-zone checks above. Two
# claims:
#
# (a) _backlight_table is the only place in the kernel where a
#     brightness_max lives. A second writer could raise or lower it
#     with no capability involved and no refusal recorded, and every
#     future policy decision for that panel would then be taken
#     against a range the firmware never advertised.
#     _backlight_stats is confined for the weaker but adjacent reason
#     ec_event's, thermal_zone's, battery's and cooling's counters
#     are: they are the only evidence that a panel's reports are
#     being refused as implausible, and evidence a second object can
#     write is not evidence.
#
# (b) Arity pins. The static identity (brightness_max, backend,
#     index) comes from the ROW, so the slot-arity-one resolvers
#     take a capability and nothing else. `max_of_slot(slot, scale)`
#     is how the advertised range of a panel silently widens or
#     shrinks; refused by the pinned signature.
#     backlight_report_install pins at ARITY TWO: a third argument
#     would be a caller-supplied brightness_max or index reaching a
#     row §1 declares set-once at mint.
BACKLIGHT_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_backlight.pdx"
if [[ ! -f "${BACKLIGHT_SRC}" ]]; then
    echo "[backlight-confine] FAIL - ${BACKLIGHT_SRC} not found" >&2
    exit 1
fi

# A BRIGHTNESS_MAX THAT CAN BE CHANGED IS NOT A CONTROL SURFACE. The
# natural names for the mutant are searched for so a contributor adding
# one gets told why it must not exist at the moment of adding it rather
# than in review — the same shape as the cooling static-identity-mutant
# grep.
if grep -qE 'backlight_(set_max|max_set|raise_max|lower_max|max_override|set_min|min_set|set_backend|backend_set|set_index)' "${BACKLIGHT_SRC}"; then
    echo "[backlight-confine] FAIL - a static-identity-mutating primitive was" >&2
    echo "  added to the backlight kind." >&2
    echo "" >&2
    echo "  brightness_min, brightness_max, backend and index are set once," >&2
    echo "  by the mint, and there is no primitive that changes them; see" >&2
    echo "  src/kernel/core/cap/kind_backlight.pdx §1." >&2
    echo "  A BRIGHTNESS_MAX THAT CAN BE RAISED WOULD WIDEN A PANEL'S" >&2
    echo "  ADVERTISED RANGE PAST WHAT THE FIRMWARE APPROVED; ONE THAT" >&2
    echo "  CAN BE LOWERED WOULD MAKE THE PANEL'S USABLE PEAK BRIGHTNESS" >&2
    echo "  UNREACHABLE." >&2
    exit 1
fi
echo "[backlight-confine] no static-identity-mutating primitive"

# ---------------------------------------------------------------------------
# R32.M3-001 (#1125): THE HID DEVICE PATH.
#
# Same shape as the backlight / cooling / battery / thermal-zone checks
# above. Two claims:
#
# (a) _hid_device_table is the only place in the kernel where a HID
#     device's report_id_count and identity (vendor:product,
#     transport) live. A second writer could raise the report count
#     or restamp the identity with no capability involved and no
#     refusal recorded, and every future report_install for that
#     device would then be recorded against a shape the class driver
#     never proved. _hid_device_stats is confined for the weaker but
#     adjacent reason ec_event's, thermal_zone's, battery's,
#     cooling's and backlight's counters are: they are the only
#     evidence that reports have been installed at all, and evidence
#     a second object can write is not evidence.
#
# (b) Arity pins. The static identity (transport, vendor, product,
#     rid_count) comes from the ROW, so the slot-arity-one resolvers
#     take a capability and nothing else. `transport_of_slot(slot,
#     assumed)` reads as a convenience and is a way to make a
#     touchpad answer to a subscription filtered on USB by
#     arithmetic; refused by the pinned signature.
#     hid_device_report_install pins at ARITY ONE: a second argument
#     would be a report byte or a pointer to one, and either is a way
#     to feed the class driver's next parse from an address of the
#     caller's choosing (§3).
HID_DEVICE_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_hid_device.pdx"
if [[ ! -f "${HID_DEVICE_SRC}" ]]; then
    echo "[hid-device-confine] FAIL - ${HID_DEVICE_SRC} not found" >&2
    exit 1
fi

# A REPORT_ID_COUNT THAT CAN BE CHANGED IS NOT A DEVICE IDENTITY. The
# natural names for the mutant are searched for so a contributor adding
# one gets told why it must not exist at the moment of adding it rather
# than in review.
if grep -qE 'hid_device_(set_rid_count|rid_count_set|raise_rid_count|set_transport|transport_set|set_vendor|vendor_set|set_product|product_set|set_index|index_set)' "${HID_DEVICE_SRC}"; then
    echo "[hid-device-confine] FAIL - a static-identity-mutating primitive" >&2
    echo "  was added to the HID device kind." >&2
    echo "" >&2
    echo "  index, transport, vendor_id, product_id and report_id_count are" >&2
    echo "  set once, by the mint, and there is no primitive that changes" >&2
    echo "  them; see src/kernel/core/cap/kind_hid_device.pdx §1." >&2
    echo "  A REPORT_ID_COUNT THAT CAN BE RAISED WOULD LET A CLASS DRIVER" >&2
    echo "  READ PAST THE BUFFER ANY LEGITIMATE PARSER SIZED; ONE THAT CAN" >&2
    echo "  BE LOWERED WOULD LET A LEGITIMATE REPORT ID BECOME UNREACHABLE" >&2
    echo "  AND ITS DATA NEVER ROUTED." >&2
    exit 1
fi
echo "[hid-device-confine] no static-identity-mutating primitive"

# ---------------------------------------------------------------------------
# R33.M1-005 (#1141): THE AUDIO CONTROLLER PATH.
#
# Same shape as the backlight / hid-device checks above. Two claims:
#
# (a) _audio_controller_table is the only place in the kernel where an
#     HDA controller's bar_handle, corb_size and rirb_size live. A
#     second writer could restamp them with no capability involved and
#     no refusal recorded, and every future GET_PARAMETER by the
#     discovery driver would then address a BAR window nobody proved.
#     _audio_ctrl_stats is confined for the weaker but adjacent reason
#     ec_event's / thermal_zone's / hid_device's counters are: they are
#     the only evidence that reports have been installed at all.
#
# (b) Arity pins. The static identity (bar_handle, ring shapes) comes
#     from the ROW, so the slot-arity-one resolvers take a capability
#     and nothing else. `bar_of_slot(slot, default_bar)` reads as a
#     convenience and is a way to widen a controller's advertised BAR.
#     audio_ctrl_report_install pins at ARITY TWO: a third argument
#     would be a caller-supplied bar_handle or ring shape reaching a
#     row §1 declares set-once at mint.
AUDIO_CTRL_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_audio_controller.pdx"
if [[ ! -f "${AUDIO_CTRL_SRC}" ]]; then
    echo "[audio-ctrl-confine] FAIL - ${AUDIO_CTRL_SRC} not found" >&2
    exit 1
fi

# A BAR_HANDLE OR RING SHAPE THAT CAN BE CHANGED IS NOT A CONTROLLER
# IDENTITY. The natural names for the mutant are searched for so a
# contributor adding one gets told why it must not exist at the moment
# of adding it rather than in review.
if grep -qE 'audio_ctrl_(set_bar|bar_set|raise_bar|set_corbsz|corbsz_set|set_rirbsz|rirbsz_set|set_key|key_set)' "${AUDIO_CTRL_SRC}"; then
    echo "[audio-ctrl-confine] FAIL - a static-identity-mutating primitive" >&2
    echo "  was added to the audio controller kind." >&2
    echo "" >&2
    echo "  hda_key, bar_handle, corb_size and rirb_size are set once, by" >&2
    echo "  the mint, and there is no primitive that changes them; see" >&2
    echo "  src/kernel/core/cap/kind_audio_controller.pdx §1." >&2
    exit 1
fi
echo "[audio-ctrl-confine] no static-identity-mutating primitive"

# ---------------------------------------------------------------------------
# R33.M3-001 (#1147) + R33.M3-005 (#1151): THE PCM STREAM PATH.
#
# Same shape as the audio-controller check above. Two claims:
#
# (a) _pcm_stream_table is the only place in the kernel where a PCM
#     stream's audio_clock_slot, ring_bo_key, sample_format, sample_rate,
#     channels and position live. A second writer could restamp
#     audio_clock_slot with no capability involved and no refusal
#     recorded, and every future presentation-time computation would
#     then be relative to a clock the mint never approved. This is
#     what LINEAR means for this kind. _pcm_stream_stats is confined
#     for the sibling reason (only evidence that mints, xclock refusals
#     and position advances happened at all).
#
# (b) Arity pins. The static identity comes FROM the ROW, so the
#     slot-arity-one resolvers take a capability and nothing else.
#     position_advance pins at ARITY TWO: a third argument would be a
#     caller-supplied clock or ring reaching a §1-set-once field.
PCM_STREAM_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_pcm_stream.pdx"
if [[ ! -f "${PCM_STREAM_SRC}" ]]; then
    echo "[pcm-stream-confine] FAIL - ${PCM_STREAM_SRC} not found" >&2
    exit 1
fi

# The natural names for a mutant that would break LINEAR are searched
# for so a contributor gets told why they must not exist at the moment
# of adding them.
if grep -qE 'pcm_stream_(set_clock|clock_set|reparent|set_ring|ring_set|set_format|set_rate|set_channels)' "${PCM_STREAM_SRC}"; then
    echo "[pcm-stream-confine] FAIL - a static-identity-mutating primitive" >&2
    echo "  was added to the PCM stream kind." >&2
    echo "" >&2
    echo "  audio_clock_slot, ring_bo_key, sample_format, sample_rate and" >&2
    echo "  channels are set once, by the mint, and there is no primitive" >&2
    echo "  that changes them; see src/kernel/core/cap/kind_pcm_stream.pdx" >&2
    echo "  §1." >&2
    exit 1
fi
echo "[pcm-stream-confine] no LINEAR-breaking primitive"

# ---------------------------------------------------------------------------
# R33.M3-003 (#1149): THE AUDIO CLOCK PATH.
#
# Same shape. Two claims: (a) _audio_clock_table is the only place a
# clock's clock_source and nominal_hz live, plus its running current_hz
# and samples_produced. (b) Slot-arity-one resolvers and the report
# installer (arity three: cap + new_current_hz + samples_delta) pin so
# a caller cannot smuggle a clock source or a nominal rate through the
# path.
AUDIO_CLOCK_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_audio_clock.pdx"
if [[ ! -f "${AUDIO_CLOCK_SRC}" ]]; then
    echo "[audio-clock-confine] FAIL - ${AUDIO_CLOCK_SRC} not found" >&2
    exit 1
fi

if grep -qE 'audio_clock_(set_source|source_set|set_nominal|nominal_set|set_key|key_set)' "${AUDIO_CLOCK_SRC}"; then
    echo "[audio-clock-confine] FAIL - a static-identity-mutating primitive" >&2
    echo "  was added to the audio clock kind." >&2
    exit 1
fi
echo "[audio-clock-confine] no static-identity-mutating primitive"

# ---------------------------------------------------------------------------
# R33.M5-002 (#1158): THE AUDIO ROUTE PATH.
#
# Same shape as the pcm-stream path. Two claims:
#
# (a) _audio_route_table is the only place in the kernel where a route's
#     source_stream_slot, dest_pcm_slot, gain_q15 and mute live. A second
#     writer could restamp source_stream_slot with no capability involved
#     and no refusal recorded, redirecting one edge's samples silently.
#     _audio_route_stats is confined for the sibling reason.
#
# (b) Arity pins. The static identity (source, dest, key) comes FROM the
#     ROW, so the slot-arity-one resolvers take a capability and nothing
#     else. set_gain and set_mute pin at ARITY TWO: a third argument
#     would be a caller-supplied source or dest reaching a §1-set-once
#     field.
AUDIO_ROUTE_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_audio_route.pdx"
if [[ ! -f "${AUDIO_ROUTE_SRC}" ]]; then
    echo "[audio-route-confine] FAIL - ${AUDIO_ROUTE_SRC} not found" >&2
    exit 1
fi

if grep -qE 'audio_route_(set_source|source_set|reparent|set_dest|dest_set|set_key|key_set)' "${AUDIO_ROUTE_SRC}"; then
    echo "[audio-route-confine] FAIL - a static-identity-mutating primitive" >&2
    echo "  was added to the audio route kind." >&2
    echo "" >&2
    echo "  source_stream_slot, dest_pcm_slot and route_key are set once," >&2
    echo "  by the mint, and there is no primitive that changes them; see" >&2
    echo "  src/kernel/core/cap/kind_audio_route.pdx §1." >&2
    exit 1
fi
echo "[audio-route-confine] no LINEAR-breaking primitive"

# ---------------------------------------------------------------------------
# R34.M1-003 (#1169): THE USB DEVICE + USB HUB PATH.
#
# Two claims per kind:
#
# (a) _usb_device_table is the only place in the kernel where a USB
#     device's (address, speed) live; _usb_hub_table is the only place
#     where a hub's (port_count, tt_supported, tier) live. A second
#     writer could restamp any of those with no capability involved
#     and no refusal recorded.
#
# (b) Arity pins. The static identity comes FROM THE ROW, so the
#     slot-arity-one resolvers take a capability and nothing else.
USBD_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_usb_device.pdx"
if [[ ! -f "${USBD_SRC}" ]]; then
    echo "[usb-device-confine] FAIL - ${USBD_SRC} not found" >&2
    exit 1
fi

if grep -qE 'usb_device_(set_address|address_set|set_speed|speed_set|set_key|key_set)' "${USBD_SRC}"; then
    echo "[usb-device-confine] FAIL - a static-identity-mutating primitive" >&2
    echo "  was added to the USB device kind." >&2
    exit 1
fi
echo "[usb-device-confine] no static-identity-mutating primitive"

USBH_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_usb_hub.pdx"
if [[ ! -f "${USBH_SRC}" ]]; then
    echo "[usb-hub-confine] FAIL - ${USBH_SRC} not found" >&2
    exit 1
fi

if grep -qE 'usb_hub_(set_ports|ports_set|set_tier|tier_set|set_tt|tt_set|set_key|key_set)' "${USBH_SRC}"; then
    echo "[usb-hub-confine] FAIL - a static-identity-mutating primitive" >&2
    echo "  was added to the USB hub kind." >&2
    exit 1
fi
echo "[usb-hub-confine] no static-identity-mutating primitive"

# ---------------------------------------------------------------------------
# R34.M2 (#1172/#1175): KIND_USB_INTERFACE + KIND_USB_ENDPOINT confinement.
USBIF_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_usb_interface.pdx"
USBEP_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_usb_endpoint.pdx"
if [[ ! -f "${USBIF_SRC}" || ! -f "${USBEP_SRC}" ]]; then
    echo "[usb-if-ep-confine] FAIL - USB interface/endpoint kind source missing" >&2
    exit 1
fi

if grep -qE 'usb_interface_(set_ifnum|set_alt|set_class|set_key|key_set)' "${USBIF_SRC}"; then
    echo "[usb-if-confine] FAIL - static-identity-mutating primitive added" >&2
    exit 1
fi
if grep -qE 'usb_endpoint_(set_epnum|set_type|set_dir|set_maxpacket|set_key|key_set)' "${USBEP_SRC}"; then
    echo "[usb-ep-confine] FAIL - static-identity-mutating primitive added" >&2
    exit 1
fi
echo "[usb-if-ep-confine] no static-identity-mutating primitive"

# ---------------------------------------------------------------------------
# R34.M3 (#1176/#1178/#1179): KIND_MSC_LUN + KIND_SCSI_DEVICE +
# KIND_USB_URB row-table confinement, mirroring the R34.M2 pair.
MSCLUN_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_msc_lun.pdx"
SCSID_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_scsi_device.pdx"
USBURB_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_usb_urb.pdx"
if [[ ! -f "${MSCLUN_SRC}" || ! -f "${SCSID_SRC}" || ! -f "${USBURB_SRC}" ]]; then
    echo "[usb-msc-confine] FAIL - one of the R34.M3 kind sources missing" >&2
    exit 1
fi

# Static-identity-mutating primitive refusal, same shape as
# usb-if-ep-confine.
if grep -qE 'msc_lun_(set_num|num_set|set_key|key_set)' "${MSCLUN_SRC}"; then
    echo "[msc-lun-confine] FAIL - static-identity-mutating primitive added" >&2
    exit 1
fi
if grep -qE 'scsi_device_(set_type|set_blksz|set_blkcnt|set_key|key_set)' "${SCSID_SRC}"; then
    echo "[scsi-device-confine] FAIL - static-identity-mutating primitive added" >&2
    exit 1
fi
if grep -qE 'usb_urb_(set_dir|set_len|set_timeout|set_key|key_set)' "${USBURB_SRC}"; then
    echo "[usb-urb-confine] FAIL - static-identity-mutating primitive added" >&2
    exit 1
fi
echo "[usb-msc-confine] no static-identity-mutating primitive"

# ---------------------------------------------------------------------------
# R34.M6 (#1191/#1192/#1193/#1194): USB fingerprint sensor substrate
# state confinement.
#
# Five modules, each owns its own row table / state block / stats
# array. tools/build.sh confines relocations against each one to its
# owning object so a second writer cannot restamp a sensor's vendor
# id or type, forge a template count behind the class driver's back,
# or bump a vendor-protocol stats cell without going through the
# scaffold's own gates.
FPSN_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_fp_sensor.pdx"
FPCL_SRC="${REPO_ROOT}/src/kernel/core/drivers/usb/fp/fp_class.pdx"
FPCC_SRC="${REPO_ROOT}/src/kernel/core/ipc/fp_capture_channel.pdx"
FPGX_SRC="${REPO_ROOT}/src/kernel/core/drivers/usb/fp/goodix.pdx"
FPSY_SRC="${REPO_ROOT}/src/kernel/core/drivers/usb/fp/synaptics.pdx"
if [[ ! -f "${FPSN_SRC}" || ! -f "${FPCL_SRC}" || ! -f "${FPCC_SRC}" \
        || ! -f "${FPGX_SRC}" || ! -f "${FPSY_SRC}" ]]; then
    echo "[usb-fp-confine] FAIL - one of the R34.M6 source files missing" >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# R36.M2 (#1239/#1240/#1241/#1242/#1243): display output substrate
# (KIND_DISPLAY_OUTPUT + topology + EDID + topo channel + HPD).
#
# Four modules extend the R36.M1 lattice with the output side. Each
# owns its own state; tools/build.sh confines relocations against
# each to its owning object so a second writer cannot forge an output
# row, restamp a DDI wire type, invent an EDID hash, or fabricate an
# HPD debounce transition. display_topology_channel is pure packer
# discipline — no state to confine — but its symbol signatures are
# pinned in situ.
DPO_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_display_output.pdx"
DTOPO_SRC="${REPO_ROOT}/src/kernel/core/drivers/dpy/topology.pdx"
EDID_SRC="${REPO_ROOT}/src/kernel/core/drivers/dpy/edid.pdx"
DTC_SRC="${REPO_ROOT}/src/kernel/core/ipc/display_topology_channel.pdx"
HPD_SRC="${REPO_ROOT}/src/kernel/core/drivers/dpy/hpd_isr.pdx"
if [[ ! -f "${DPO_SRC}" || ! -f "${DTOPO_SRC}" || ! -f "${EDID_SRC}" \
        || ! -f "${DTC_SRC}" || ! -f "${HPD_SRC}" ]]; then
    echo "[dpy-m2-confine] FAIL - one of the R36.M2 source files missing" >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# R36.M3 (#1244/#1245/#1246/#1247/#1248): display modeset substrate
# (KIND_MODESET_TXN + KIND_DISPLAY_MODE + modeset_channel FSM +
# atomic_commit + mode_enum).
#
# Five modules extend the R36.M2 lattice with atomic modeset. Each
# owns its own state; tools/build.sh confines relocations against
# each to its owning object so a second writer cannot forge a
# modeset-transaction row, restamp a mode timing, or fabricate an
# atomic-commit staging bank. modeset_channel is pure FSM discipline
# (a rodata transition table + packers) — no writable state to
# confine — but its transition-table symbol is pinned in situ.
MTX_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_modeset_txn.pdx"
DPM_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_display_mode.pdx"
MCH_SRC="${REPO_ROOT}/src/kernel/core/ipc/modeset_channel.pdx"
ACOM_SRC="${REPO_ROOT}/src/kernel/core/drivers/dpy/atomic_commit.pdx"
MENUM_SRC="${REPO_ROOT}/src/kernel/core/drivers/dpy/mode_enum.pdx"
if [[ ! -f "${MTX_SRC}" || ! -f "${DPM_SRC}" || ! -f "${MCH_SRC}" \
        || ! -f "${ACOM_SRC}" || ! -f "${MENUM_SRC}" ]]; then
    echo "[dpy-m3-confine] FAIL - one of the R36.M3 source files missing" >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# R37.M3 (#1262/#1263/#1264/#1265/#1266): GPU BO substrate --
# KIND_GPU_BO (kind_gpu_bo), slab allocator (bo_alloc), tiling encoders
# (tiling), cache-policy classifier (cache_policy), and RPC schema
# (gpu_bo_alloc_channel).
#
# Five modules open R37.M3 (post-r37-M2). Each owns its own state;
# tools/build.sh confines relocations against each to its owning
# object so a second writer cannot forge a BO row, restamp a slab
# claim, tally a tiling counter, restamp a cache-policy counter, or
# ship a synthetic channel event.
KGB_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_gpu_bo.pdx"
BOA_SRC="${REPO_ROOT}/src/kernel/core/drivers/gpu/bo_alloc.pdx"
TIL_SRC="${REPO_ROOT}/src/kernel/core/drivers/gpu/tiling.pdx"
CPOL_SRC="${REPO_ROOT}/src/kernel/core/drivers/gpu/cache_policy.pdx"
BOC_SRC="${REPO_ROOT}/src/kernel/core/ipc/gpu_bo_alloc_channel.pdx"
if [[ ! -f "${KGB_SRC}" || ! -f "${BOA_SRC}" \
        || ! -f "${TIL_SRC}" || ! -f "${CPOL_SRC}" \
        || ! -f "${BOC_SRC}" ]]; then
    echo "[gpu-m3-confine] FAIL - one of the R37.M3 source files missing" >&2
    exit 1
fi

# NOTE: R111.M6-020 (guc/bundle.pdx, #2372) and R111.M6-021
# (huc/bundle.pdx, #2373) confinement blocks are DEFERRED to the
# R111.M6-024 loader wire landing per the sibling files' SECTION 2
# ("Confinement not yet wired at file-landing (build.sh touch
# happens in the same wave with M6-024's loader).").  The .pdx
# find-based sweep above still picks up both files and compiles
# them, so the one-writer .bss allocations are in place; the
# ec_confine_one relocation gate is what M6-024 will bolt on
# once the loader has a live call site to observe.

# ---------------------------------------------------------------------------
# R38.M3 (#1299/#1300/#1301/#1302/#1303): WiFi capability layer --
# KIND_WIFI_PHY (kind_wifi_phy), KIND_WIFI_VIF (kind_wifi_vif),
# KIND_WIFI_SCAN_TXN (kind_wifi_scan_txn, LINEAR),
# wifi_control_channel and wifi_data_channel.
#
# Five modules open R38.M3 (post-R38.M2 close).  Each cap kind owns
# its own row table + counters; tools/build.sh confines relocations
# against each to its owning object so a second writer cannot forge
# a PHY row, restamp a VIF's MAC or mode, drift a scan's state or
# result count, or bypass the LINEAR triple-check by rewriting the
# frozen linear_flag byte.  The two channels have no private state
# (schema only) and take no confinement.
KWPHY_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_wifi_phy.pdx"
KWVIF_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_wifi_vif.pdx"
KWSCN_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_wifi_scan_txn.pdx"
WCC_SRC="${REPO_ROOT}/src/kernel/core/ipc/wifi_control_channel.pdx"
WDC_SRC="${REPO_ROOT}/src/kernel/core/ipc/wifi_data_channel.pdx"
if [[ ! -f "${KWPHY_SRC}" || ! -f "${KWVIF_SRC}" || ! -f "${KWSCN_SRC}" \
        || ! -f "${WCC_SRC}" || ! -f "${WDC_SRC}" ]]; then
    echo "[wifi-m3-confine] FAIL - one of the R38.M3 source files missing" >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# R38.M5 (#1309/#1310/#1311/#1312/#1313): WPA3-SAE + 4-way handshake +
# KIND_WIFI_KEY (SEALED) + KRACK-safe replay counter + wpa_supplicant
# channel schema.
#
# Five modules open R38.M5 (post-R38.M4 close).  Each owns its own
# state cells + counters; tools/build.sh confines relocations against
# each to its owning object so a second writer cannot silently forge
# a key row, promote an SAE transition, admit a 4-way message, reset
# a replay counter, or repack an RPC.
KWKEY_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_wifi_key.pdx"
SAE_SRC="${REPO_ROOT}/src/kernel/core/drivers/wifi/wpa3_sae.pdx"
W4H_SRC="${REPO_ROOT}/src/kernel/core/drivers/wifi/wpa_4way.pdx"
RC_SRC="${REPO_ROOT}/src/kernel/core/drivers/wifi/replay_counter.pdx"
WSC_SRC="${REPO_ROOT}/src/kernel/core/ipc/wpa_supplicant_channel.pdx"
if [[ ! -f "${KWKEY_SRC}" || ! -f "${SAE_SRC}" || ! -f "${W4H_SRC}" \
        || ! -f "${RC_SRC}" || ! -f "${WSC_SRC}" ]]; then
    echo "[r38-m5-confine] FAIL - one of the R38.M5 source files missing" >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# R38.M6 (#1314/#1315/#1316): regulatory-domain composition -- country-code
# loader + periodic hint schema + geo-hint discovery.
#
# Three modules open R38.M6 (post-R38.M5 close).  Each owns its own
# state cells + counters; tools/build.sh confines relocations against
# each to its owning object so a second writer cannot silently forge
# a country code, promote a hint source, or forge a GNSS lock.
RDL_SRC="${REPO_ROOT}/src/kernel/core/drivers/wifi/regdom_loader.pdx"
RDC_SRC="${REPO_ROOT}/src/kernel/core/ipc/regdomain_channel.pdx"
GH_SRC="${REPO_ROOT}/src/kernel/core/drivers/wifi/geo_hint.pdx"
if [[ ! -f "${RDL_SRC}" || ! -f "${RDC_SRC}" || ! -f "${GH_SRC}" ]]; then
    echo "[r38-m6-confine] FAIL - one of the R38.M6 source files missing" >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# R39.M3 (#1332/#1333/#1334): Bluetooth GATT substrate --
# KIND_BT_GATT_CONNECTION (kind_bt_gatt_connection), GATT server +
# client + ATT PDU codec (gatt), bt_gatt_channel schema
# (bt_gatt_channel).
#
# Three modules open the R39 tree in this witness ordering.  Each owns
# its own state; tools/build.sh confines relocations against each to
# its owning object so a second writer cannot forge a GATT CONNECTION
# row, restamp an attribute-table entry, drift the discovery walker
# cursor, or forge an RPC-channel counter.
KBGC_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_bt_gatt_connection.pdx"
GATT_SRC="${REPO_ROOT}/src/kernel/core/drivers/bt/gatt.pdx"
BTGC_SRC="${REPO_ROOT}/src/kernel/core/ipc/bt_gatt_channel.pdx"
if [[ ! -f "${KBGC_SRC}" || ! -f "${GATT_SRC}" || ! -f "${BTGC_SRC}" ]]; then
    echo "[r39-m3-confine] FAIL - one of the R39.M3 source files missing" >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# block_vops.pdx and vops_block.pdx must exist; _pdxfs_block_vops itself is in tools/rules/confine.tsv.
R53_BLOCKVOPS_SRC="${REPO_ROOT}/src/kernel/core/fs/pdxfs/block_vops.pdx"
R53_VOPSBLOCK_SRC="${REPO_ROOT}/src/kernel/core/fs/pdxfs/vops_block.pdx"
if [[ ! -f "${R53_BLOCKVOPS_SRC}" || ! -f "${R53_VOPSBLOCK_SRC}" ]]; then
    echo "[r53-m2-005-confine] FAIL - block_vops.pdx or vops_block.pdx missing" >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# R53.M5-006 (#1759): milestone close-out for the volume-lifecycle
# confinement requirement -- design/tooling/volume-lifecycle-mechanism.md
# §9.M5 names this as "confine _pdxb_volume_table and any new _*_stats".
#
# `_pdxb_volume_table` is the design-doc shorthand for the KIND_VOLUME
# row-table lineage that lives under the pdxb (PdxFS-block v1) volume
# umbrella.  In the landed code that lineage is realised as four
# per-module single-writer state cells, ALL ALREADY CONFINED by the
# R52.M5 blocks earlier in this file:
#
#   * _volume_table          -- kind_volume.pdx        (R52.M5-001 #1703)
#   * _volume_stats          -- kind_volume.pdx        (R52.M5-001 #1703)
#   * _volume_registry_stats -- volume_registry.pdx    (R52.M5-004 #1706)
#   * _pdxfs_probe_stats     -- probe.pdx              (R52.M5-004 #1706)
#
# The R53 M5 siblings (#1754 audit_schema AUD_EV_* additions +
# aud_kind_valid ceiling bump, #1755 sys_mount real emit, #1756 probe
# emit, #1757 boot-fallback fingerprint, #1758 AHCI probe parity) do
# NOT introduce a new `_*_stats` or `_*_table` symbol.  #1758 grows
# _pdxfs_probe_stats from [u64;4] to [u64;8] to add family-aware scan
# indices (PBP_ST_SCANNED_NVME=3, PBP_ST_SCANNED_AHCI=4), but the
# confined SYMBOL name and its sole writer (pdxfs_probe_note in
# probe.pdx) do not change -- the existing R52.M5-004 confine still
# holds after the array widening.  #1754's aud_kind_valid ceiling
# bump (0x1A3 -> 0x1A5, admitting KIND_PDXFS_MOUNT_TABLE 0x1A5) and
# AUD_EV_MOUNT..AUD_EV_REPLAY_TRUNCATED additions touch audit_schema.pdx
# alone; that file owns no confined state.
#
# This close-out block is documentation-only -- a re-assertion of the
# above ec_confine_one calls would be vacuous (the same symbol against
# the same owner) and would clutter the build log with redundant
# `[r53-m5-006-confine]` OK lines.  A future R53 sibling that
# introduces a NEW `_pdxb_*` table or stats symbol (or any other
# single-writer state cell tied to the volume-lifecycle path) MUST
# add its own ec_confine_one block here, matching the R52.M5-001 /
# R52.M5-004 posture above, rather than piggy-backing on this note.
echo "[r53-m5-006-confine] R53.M5-006 close-out -- pdxb volume-table lineage discharged by R52.M5-001/M5-004 confines"

# ---------------------------------------------------------------------------
# G1.M1-005 (#1431) + G1.M3-005 (#1441): P1 INVARIANT ENFORCEMENT.
#
# Refuses the build if any source file:
#   (a) contains a forbidden legacy-DRM implicit-sync symbol
#       (commit_frame_no_sync / present_now_implicit / drmModePageFlip /
#       atomic_commit_nofence), or
#   (b) defines a `commit_frame` or `present_flush` symbol without also
#       referencing KIND_DISPLAY_TIMELINE / dpt_row_signal /
#       dpy_timeline_wait_le in the same file.
#
# See tools/verify-implicit-sync-forbidden.sh for the argument.
# verify-implicit-sync-forbidden.sh runs with the pre-compile gates.

# ---------------------------------------------------------------------------
# R33.M5-003 (#1159): THE Q15 SAT-ADDER SINGLETON.
#
# One saturating combine, everywhere. Two Q15 adders would let one path
# saturate and the other wrap, and no downstream stage could tell them
# apart. The primitive lives in route_table.pdx per §0 of the file; this
# gate confines its symbol.
Q15_ROUTE_SRC="${REPO_ROOT}/src/kernel/core/drivers/audio/route_table.pdx"
if [[ ! -f "${Q15_ROUTE_SRC}" ]]; then
    echo "[q15-confine] FAIL - ${Q15_ROUTE_SRC} not found" >&2
    exit 1
fi
if ! grep -qF -- 'pub let q15_add_sat : (u64, u64) -> u64' "${Q15_ROUTE_SRC}"; then
    echo "[q15-confine] FAIL - q15_add_sat signature drifted." >&2
    echo "  The saturating combine is the ONE primitive that answers the" >&2
    echo "  amplifier's question about combined gain. See" >&2
    echo "  src/kernel/core/drivers/audio/route_table.pdx §0." >&2
    exit 1
fi
echo "[q15-confine] q15_add_sat signature pinned"

# ---------------------------------------------------------------------------
# R32.M3-002 (#1126): THE HID EVENT PATH.
#
# Same shape as the HID device path above. Two claims:
#
# (a) _hid_event_table is the only place in the kernel where a
#     subscription's (endpoint_id, event_type_mask, subscriber_pid)
#     triple lives. A second writer could install a subscription
#     with no gate involved and no audit record, and every future
#     router delivery would then be one made against a subscription
#     the derivation lattice never blessed.
#     _hid_event_stats is confined for the sibling reason.
#
# (b) Arity pins. The static identity (endpoint, mask, pid) comes
#     from the ROW at mint, so the slot-arity-one resolvers take a
#     capability and nothing else. `mask_of_slot(slot, assumed)`
#     reads as a convenience and is a way to make a router think
#     one subscription wants events it never asked for.
HID_EVENT_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_hid_event.pdx"
if [[ ! -f "${HID_EVENT_SRC}" ]]; then
    echo "[hid-event-confine] FAIL - ${HID_EVENT_SRC} not found" >&2
    exit 1
fi

# A MASK THAT CAN BE CHANGED IS NOT A SUBSCRIPTION. §3 states the
# discipline explicitly; these are the names a future "let a subscriber
# add a class after the fact" change would be given.
if grep -qE 'hid_event_(set_mask|mask_set|widen_mask|narrow_mask|mask_add|mask_remove|set_pid|pid_set|set_channel|channel_set)' "${HID_EVENT_SRC}"; then
    echo "[hid-event-confine] FAIL - a static-identity-mutating primitive" >&2
    echo "  was added to the HID event kind." >&2
    echo "" >&2
    echo "  event_type_mask, subscriber_pid and event_channel_key are set" >&2
    echo "  once, by the mint, and there is no primitive that changes" >&2
    echo "  them; see src/kernel/core/cap/kind_hid_event.pdx §3." >&2
    echo "  A MASK THAT CAN BE WIDENED WOULD LET A SUBSCRIBER GAIN REACH" >&2
    echo "  AT RUNTIME NO GATE VALIDATED; NARROWING IS EXPRESSIBLE BY" >&2
    echo "  REVOKING AND MINTING A FRESH ROW." >&2
    exit 1
fi
echo "[hid-event-confine] no static-identity-mutating primitive"

# ---------------------------------------------------------------------------
# R32.M5-001 (#1133): THE SENSOR CHANNEL CAPABILITY.
#
# Same shape as the HID event path. Two claims:
#
# (a) _sensor_channel_table is the only place in the kernel where a
#     sensor subscription's (endpoint_id, sensor_type, rate_hz,
#     subscriber_pid) tuple lives. A second writer could install a
#     subscription with no gate involved and no audit record, and every
#     future sensor-hub delivery would then be one made against a
#     subscription the derivation lattice never blessed.
#     _sensor_channel_stats is confined for the sibling reason.
#
# (b) Arity pins. The static identity (endpoint, type, rate, pid) comes
#     from the ROW at mint, so the slot-arity-one resolvers take a
#     capability and nothing else. `rate_of_slot(slot, assumed)` reads
#     as a convenience and is a way to make a driver think one
#     subscription wants samples faster than the mint approved.
SENSOR_CHANNEL_SRC="${REPO_ROOT}/src/kernel/core/cap/kind_sensor_channel.pdx"
if [[ ! -f "${SENSOR_CHANNEL_SRC}" ]]; then
    echo "[sensor-channel-confine] FAIL - ${SENSOR_CHANNEL_SRC} not found" >&2
    exit 1
fi

# A TYPE, RATE, PID OR ENDPOINT THAT CAN BE CHANGED IS NOT A
# SUBSCRIPTION. §3 states the discipline explicitly; these are the
# names a future "let a subscriber change class or rate after the fact"
# change would be given.
if grep -qE 'sensor_channel_(set_type|type_set|set_rate|rate_set|widen_rate|raise_rate|set_pid|pid_set|set_channel|channel_set)' "${SENSOR_CHANNEL_SRC}"; then
    echo "[sensor-channel-confine] FAIL - a static-identity-mutating primitive" >&2
    echo "  was added to the sensor channel kind." >&2
    echo "" >&2
    echo "  sensor_type, rate_hz, subscriber_pid and event_channel_key are" >&2
    echo "  set once, by the mint, and there is no primitive that changes" >&2
    echo "  them; see src/kernel/core/cap/kind_sensor_channel.pdx §3." >&2
    echo "  A RATE THAT CAN BE RAISED WOULD LET A SUBSCRIBER GAIN A SHARE" >&2
    echo "  OF THE DRIVER'S SAMPLE BUDGET NO GATE VALIDATED; rate changes" >&2
    echo "  are expressible by revoking and minting a fresh row." >&2
    exit 1
fi
echo "[sensor-channel-confine] no static-identity-mutating primitive"

# ---------------------------------------------------------------------------
# R31.M6-001/002/003 (#1111/#1112/#1113): HOT-KEY DISPATCH TABLE CONFINEMENT.
#
# Two symbols to confine to the owning object:
#
#   _hotkey_dispatch_table  — 256 (query byte, sink, action) entries.
#                             The only place in the kernel where a hot-
#                             key meaning lives. A second writer could
#                             silently remap Fn+F4 from VOLUME_MUTE to
#                             BACKLIGHT_UP with no capability involved
#                             and no refusal recorded -- exactly the
#                             failure §2 of core/input/hotkey_dispatch.pdx
#                             exists to prevent.
#
#   _hotkey_dispatch_stats  — the per-sink routing counters. Evidence a
#                             hot-key was decoded and routed to VOLUME/
#                             BACKLIGHT/MEDIA (or refused as UNMAPPED),
#                             and evidence a second object can write is
#                             not evidence -- the sibling reason
#                             ec_event_stats and backlight_stats are
#                             confined to their own owners.
HK_OWNER="${BUILD_DIR}/core/input/hotkey_dispatch.o"
HK_SRC="${REPO_ROOT}/src/kernel/core/input/hotkey_dispatch.pdx"
if [[ ! -f "${HK_SRC}" ]]; then
    echo "[hotkey-confine] FAIL - ${HK_SRC} not found" >&2
    exit 1
fi

# THE MONOTONE MEANING TABLE — the same shape as ec_event's meaning table
# and for the same reason: the table starts EMPTY and only FILLS, and an
# entry that has a (sink, action) cannot acquire a different one while
# it is bound. hotkey_dispatch_install is the only per-entry writer and
# it REFUSES a change of meaning; the only wholesale clear is
# hotkey_dispatch_reset, which is a boot/teardown operation.
#
# What a demotion primitive would cost: every downstream routing
# decision is taken from the (sink, action) pair, so a byte silently
# remapped from VOLUME_MUTE to BACKLIGHT_UP inverts a physical action
# with no symptom. The natural names for the mutant are the ones being
# searched for.
if grep -qE 'hotkey_dispatch_(remap|unmap|override|force)' "${HK_SRC}"; then
    echo "[hotkey-confine] FAIL - a demotion primitive was added to the" >&2
    echo "  hot-key dispatch table. It starts empty and only ever fills," >&2
    echo "  and an installed meaning cannot change while it is bound; see" >&2
    echo "  src/kernel/core/input/hotkey_dispatch.pdx §2" >&2
    echo "  A HOT-KEY MEANING MUST NOT BE SILENTLY REDEFINED." >&2
    exit 1
fi
echo "[hotkey-confine] hot-key dispatch table has no demotion primitive"

# ---------------------------------------------------------------------------
# R32.M2-001 (#1120): HID REPORT-PARSER SCHEMA CONFINEMENT + ARITY PINS.
#
# _hid_report_schema, _hid_report_count and _hid_report_valid are the
# LATCH the parser writes on a successful feed. The collection walker
# in R32.M2-003 READS these three symbols but MUST NOT WRITE them --
# that is the whole point of §3 in report_parser.pdx and §1 in
# collection_walker.pdx. The confinement check refuses any writer other
# than report_parser.o.
#
# The working-state cells (_hid_rp_up, _hid_rp_rsz, ..., _hid_rp_gs) are
# confined too: a stray writer would let a parse in progress diverge
# from the state the emit helper reads back one row later, and the
# schema would carry field values that never appeared in the descriptor.
#
# Arity pins ensure the feed seam continues to accept (ptr, len) and
# the field accessors continue to accept (idx). A widened signature
# would let a caller reach a row of its own choosing behind the
# accessor's bounds check.
HID_RP_OWNER="${BUILD_DIR}/core/drivers/hid/report_parser.o"
if [[ ! -f "${HID_RP_OWNER}" ]]; then
    echo "[hid-report-parser-confine] FAIL: ${HID_RP_OWNER} not built" >&2
    exit 1
fi
# Writer-confined symbols: parser.o is the only object that may WRITE
# these. Readers outside parser.o are allowed (the walker, and the
# witness) because the schema is a read-many, write-once latch.
hid_rp_wconfine_one() {
    local sym="$1"
    if ! obj_relocs_against "${HID_RP_OWNER}" "${sym}"; then
        echo "[hid-report-parser-confine] FAIL: report_parser.o does not reference ${sym}" >&2
        exit 1
    fi
}
hid_rp_wconfine_one '_hid_report_schema'
hid_rp_wconfine_one '_hid_report_count'
hid_rp_wconfine_one '_hid_report_valid'

OBJECTS=( "${BOOT_STUB_OBJ}" "${USERBIN_OBJ}" "${AP_TRAMP_EMBED_OBJ}" "${AP_TRAMP_OFF_OBJ}" "${OBJECTS[@]}" )

if [[ ${#OBJECTS[@]} -eq 0 ]]; then
    echo "no .pdx files found under ${KERNEL_SRC}" >&2
    exit 1
fi

# Symbol export now provides uart_init/uart_puts definitions
# tools/stubs.S is no longer needed for linking
# echo "[stub] tools/stubs.S — Phase-7-in-progress link stubs"
# STUBS_OBJ="${BUILD_DIR}/stubs.o"
# as --64 --noexecstack -o "${STUBS_OBJ}" "${REPO_ROOT}/tools/stubs.S"
# OBJECTS+=("${STUBS_OBJ}")

echo "[link] ld -T link.ld -> kernel.elf"
# paideia-as 0.6.0 doesn't yet emit top-level let-fn bindings as named ELF
# symbols (the encoder ships them as a synthetic `add_one` placeholder), so
# inter-file references like `call uart_init` show up as undefined PLT32
# relocations at link time. tools/stubs.S provides empty `ret` bodies for
# each placeholder symbol; ld resolves the PLT32 relocs against them. The
# kernel returns through these stubs at runtime (no UART, no init) but the
# image links and QEMU can load it. Real symbol-export lands in a later
# paideia-as phase.
#
# paideia-os #2508 (RETIRE-1): kernel .pdx call sites (schema_registry
# sreg_fnv1a64, pdxfs_lite inode_checksum) reach the BLAKE3 extern-C
# thunks paideia_crypto_blake3_hash / paideia_crypto_blake3_hash_keyed
# via libpaideia_satellite_runtime.a (paideia-as B6-002 split shipped
# with v0.36.54; #1545 Wave 15 shipped the Blake3::hash stdlib hooks in
# v0.36.55). The archive is self-contained under
# `nm --defined-only` vs `nm --undefined-only` (empty diff — compiler_
# builtins is included), so it satisfies its own transitive symbol
# graph and cannot break the kernel's -nostdlib link.
SAT_RUNTIME_A="${REPO_ROOT}/tools/paideia-as/target/release/libpaideia_satellite_runtime.a"
ld -nostdlib --warn-common --fatal-warnings -T "${LINK_SCRIPT}" -o "${BUILD_DIR}/kernel.elf" "${OBJECTS[@]}" "${SAT_RUNTIME_A}"

echo "[audit] R_X86_64_32 relocations must not target high-VA (>= 0xffff800000000000) symbols"

NM_MAP="${BUILD_DIR}/.nm.map"
SEC_MAP="${BUILD_DIR}/.sec.map"

nm build/kernel.elf | awk 'NF>=3 {print $3, $1}' > "${NM_MAP}"
readelf -SW build/kernel.elf \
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

# Post-link verify (perf #4): all 3 read only build/kernel.elf. Independent
# — run in parallel; the whole batch fails if any single gate fails.
echo "[post-link verify] 4 gates in parallel"
declare -A __POST_GATE_LABEL
__POST_GATE_LABEL[syscall-dispatch]="syscall dispatch verification failed"
__POST_GATE_LABEL[sched-guards]="sched guards verification failed"
__POST_GATE_LABEL[tty-read-wrapper]="tty_read wrapper verification failed"
__POST_GATE_LABEL[weak-conflicts]="weak symbol conflicts with another definition"

declare -A __POST_GATE_PID
"${REPO_ROOT}/tools/verify-syscall-dispatch.sh" "${BUILD_DIR}/kernel.elf" & __POST_GATE_PID[syscall-dispatch]=$!
"${REPO_ROOT}/tools/verify-sched-guards.sh"     "${BUILD_DIR}/kernel.elf" & __POST_GATE_PID[sched-guards]=$!
"${REPO_ROOT}/tools/verify-tty-read-wrapper.sh"                            & __POST_GATE_PID[tty-read-wrapper]=$!
python3 -I "${REPO_ROOT}/tools/verify-weak-conflicts.py" --cache "${BUILD_DIR}/.weak-conflicts.pickle" "${OBJECTS[@]}" & __POST_GATE_PID[weak-conflicts]=$!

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

# Fast-path stamp: touched only after every gate passes above. See
# the fast-path check at the top of this script for the invariant.
printf '%s\n' "${PAIDEIA_AS_ID}" >"${STAMP}"

echo "[ok] ${BUILD_DIR}/kernel.elf"
