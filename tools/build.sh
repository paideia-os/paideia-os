#!/usr/bin/env bash
# Build the PaideiaOS kernel.
#
# Invokes paideia-as on every .pdx file under src/kernel/, links the
# resulting objects via src/kernel/link.ld, produces build/kernel.elf.

set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
PAIDEIA_AS="$("${REPO_ROOT}/tools/lib/find-paideia-as.sh")"
# The runtime archive ships beside the compiler (release build or binary cache); a dev-opt build has none.
SAT_RUNTIME_A="$(dirname "${PAIDEIA_AS}")/libpaideia_satellite_runtime.a"
[[ -f "${SAT_RUNTIME_A}" ]] || SAT_RUNTIME_A="${REPO_ROOT}/tools/paideia-as/target/release/libpaideia_satellite_runtime.a"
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
    # compositor_selftest.elf (tools/build/build-user.sh) and must never share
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
    # Every input a build gate reads: src/ is embedded in kernel.elf, and the gates also scan
    # tests/ goldens and tools/, so an edit to either must not be reported as a no-op.
    NEWEST_DEP=$(find \
        "${REPO_ROOT}/src" \
        "${REPO_ROOT}/tests" \
        "${REPO_ROOT}"/tools/*.sh \
        "${REPO_ROOT}/tools/lib" \
        "${REPO_ROOT}/tools/build" \
        "${REPO_ROOT}/tools/image" \
        "${REPO_ROOT}/tools/gates" \
        "${REPO_ROOT}/tools/smoke" \
        "${REPO_ROOT}/tools/hw" \
        "${REPO_ROOT}/tools/dev" \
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
        "${REPO_ROOT}/tools/gates/verify-user-satellites.sh"
        # shellcheck disable=SC2086
        "${REPO_ROOT}/tools/host-test.sh" --gated ${CHANGED_SATS}
        printf '%s\n' "${PAIDEIA_AS_ID}" >"${STAMP}"
        echo "[ok] ${BUILD_DIR}/kernel.elf (kernel unaffected)"
        exit 0
    fi
fi

# ---------------------------------------------------------------------------
# Pre-compile gates read only the tree: they overlap the compile and are awaited before the link.
declare -A __PRE_GATE_LABEL
__PRE_GATE_LABEL[source-rules]="source rule violated (tools/gates/rules/)"
__PRE_GATE_LABEL[fingerprint-coverage]="printed OK marker asserted by no golden"
__PRE_GATE_LABEL[user-satellites]="satellite module under tools/user/ does not assemble"
__PRE_GATE_LABEL[call-clobber]="caller-saved register read after a clobbering call"
__PRE_GATE_LABEL[build-user]="tools/build/build-user.sh failed"
__PRE_GATE_LABEL[effect-rows]="asm call outside the caller's effect/capability rows"

declare -A __PRE_GATE_PID
python3 -I "${REPO_ROOT}/tools/gates/verify-rules.py" "${REPO_ROOT}" & __PRE_GATE_PID[source-rules]=$!
python3 -I "${REPO_ROOT}/tools/gates/verify-fingerprint-coverage.py" & __PRE_GATE_PID[fingerprint-coverage]=$!
"${REPO_ROOT}/tools/gates/verify-user-satellites.sh" & __PRE_GATE_PID[user-satellites]=$!
python3 -I "${REPO_ROOT}/tools/gates/verify-call-clobber.py" --cache "${BUILD_DIR}/.call-clobber.pickle" "${REPO_ROOT}/src" "${REPO_ROOT}/tests/kernel" & __PRE_GATE_PID[call-clobber]=$!
python3 -I "${REPO_ROOT}/tools/gates/verify-effect-rows.py" "${REPO_ROOT}" --cache "${BUILD_DIR}/.effect-rows.pickle" & __PRE_GATE_PID[effect-rows]=$!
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
#      so tools/build/userbin_embed.S's .incbin lines below can find them.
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
sat_run() { "$@" 2> >(awk '/^(warning|error)\[/ { skip = ($0 ~ /^warning\[B17(09|10|11)\]/) } !skip' >&2); }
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
    # from tools/build/user-sign-stub.pdx and dropped into libpdx-volume-link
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
    SIGN_STUB_SRC="${REPO_ROOT}/tools/build/user-sign-stub.pdx"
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
                --extra-archive "${SAT_RUNTIME_A}"
        ) & SAT_APP_PID[${app}]=$!
    done

    # A tool that fails to link is fatal unless listed here; a listed tool gets a 512 B stub so
    # tools/build/userbin_embed.S still resolves. mkfs.pdxfs exceeds the user page budget (#2741).
    SAT_APPS_STUB_OK=" mkfs.pdxfs "
    for app in "${SAT_APPS[@]}"; do
        if ! wait "${SAT_APP_PID[${app}]}"; then
            if [[ "${SAT_APPS_STUB_OK}" != *" ${app} "* ]]; then
                echo "[r64v2-tools] FAIL: ${app} did not link" >&2
                exit 1
            fi
            echo "[r64v2-tools] ${app}: stub (#2741)"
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
            echo "[r64v2-tools]   ${app}.elf -> 512 bytes (stub)"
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
# tools/build/userbin_embed.S's future .incbin lines (per R102.MON-003) can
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

echo "[boot-stub] src/kernel/boot/boot_stub.S -> boot_stub.o (32+64-bit, as --64)"
BOOT_STUB_OBJ="${BUILD_DIR}/boot_stub.o"
as --64 --noexecstack -o "${BOOT_STUB_OBJ}" "${REPO_ROOT}/src/kernel/boot/boot_stub.S"

echo "[userbin] tools/build/userbin_embed.S -> userbin_embed.o"
USERBIN_OBJ="${BUILD_DIR}/userbin_embed.o"
( cd "${REPO_ROOT}" && as --64 --noexecstack -o "${USERBIN_OBJ}" tools/build/userbin_embed.S )

# R18-M1-002 (#761): AP boot trampoline. Standalone-link the trampoline
# blob to VMA=0x8000, extract flat bytes via objcopy, then .incbin the
# result into kernel .rodata via tools/ap_trampoline_embed.S. See
# src/kernel/boot/ap_trampoline.S / src/kernel/boot/ap_trampoline.ld for the trampoline
# proper.
echo "[ap-tramp] src/kernel/boot/ap_trampoline.S -> ap_trampoline.bin (real->prot->long)"
AP_TRAMP_OBJ="${BUILD_DIR}/ap_trampoline.o"
AP_TRAMP_ELF="${BUILD_DIR}/ap_trampoline.elf"
AP_TRAMP_BIN="${BUILD_DIR}/ap_trampoline.bin"
as --64 --noexecstack -o "${AP_TRAMP_OBJ}" "${REPO_ROOT}/src/kernel/boot/ap_trampoline.S"
ld -T "${REPO_ROOT}/src/kernel/boot/ap_trampoline.ld" -o "${AP_TRAMP_ELF}" "${AP_TRAMP_OBJ}"
objcopy -O binary "${AP_TRAMP_ELF}" "${AP_TRAMP_BIN}"

echo "[ap-tramp-embed] src/kernel/boot/ap_trampoline_embed.S -> ap_trampoline_embed.o"
AP_TRAMP_EMBED_OBJ="${BUILD_DIR}/ap_trampoline_embed.o"
( cd "${REPO_ROOT}" && as --64 --noexecstack -o "${AP_TRAMP_EMBED_OBJ}" src/kernel/boot/ap_trampoline_embed.S )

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
# DO NOT EDIT. See src/kernel/boot/ap_trampoline.S for the source of truth.
.global _ap_trampoline_pml4_offset
.set    _ap_trampoline_pml4_offset,  0x${PML4_OFF}
.global _ap_trampoline_stack_offset
.set    _ap_trampoline_stack_offset, 0x${STACK_OFF}
.global _ap_trampoline_entry_offset
.set    _ap_trampoline_entry_offset, 0x${ENTRY_OFF}
EOF
as --64 --noexecstack -o "${AP_TRAMP_OFF_OBJ}" "${AP_TRAMP_OFF_SRC}"

# Parallel compile (perf #3): dispatch every .pdx → .o through
# tools/lib/compile-one.sh under xargs -P. Each invocation does its own
# incremental check (source, compiler, compile-one.sh). OBJECTS[] is
# populated by a post-pass find over the (now guaranteed-current) .o
# tree so link order is deterministic (sort -z).
#
# PARALLEL_JOBS overrides nproc. NO_INCREMENTAL forces full rebuild
# (passed through to compile-one.sh via env).
export PAIDEIA_AS BUILD_DIR
export NO_INCREMENTAL="${NO_INCREMENTAL:-}"
PARALLEL_JOBS="${PARALLEL_JOBS:-$(nproc)}"

# Object-store entries (compile-one.sh) unused for 30 days are pruned, at most once a day.
CAS="${PAIDEIA_CAS:-${HOME}/.cache/paideia/cas}"
if [[ "${CAS}" != off && -d "${CAS}" && -z "$(find "${CAS}/.pruned" -mtime -1 2>/dev/null)" ]]; then
    touch "${CAS}/.pruned"
    (find "${CAS}" -name '*.o' -mtime +30 -exec sh -c 'rm -f "$1" "${1%.o}.diag"' _ {} \; &) >/dev/null 2>&1
fi

find "${KERNEL_SRC}" -name '*.pdx' -print0 \
  | python3 -I "${REPO_ROOT}/tools/lib/stale-pdx.py" "${KERNEL_SRC}" \
  | xargs -0 -r -n1 -P "${PARALLEL_JOBS}" -I{} \
        "${REPO_ROOT}/tools/lib/compile-one.sh" "{}" "${KERNEL_SRC}"

# Host tools under src/tools (Linux ELF, used by the disk smokes): one
# directory per tool, linked static.
for tool_dir in "${REPO_ROOT}"/src/tools/*/; do
    tool="$(basename "${tool_dir}")"
    find "${tool_dir}" -name '*.pdx' -print0 \
      | BUILD_DIR="${BUILD_DIR}/tools-obj/${tool}" \
        xargs -0 -P "${PARALLEL_JOBS}" -I{} "${REPO_ROOT}/tools/lib/compile-one.sh" "{}" "${tool_dir%/}"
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
      | python3 -I "${REPO_ROOT}/tools/lib/stale-pdx.py" "${REPO_ROOT}" \
      | xargs -0 -r -n1 -P "${PARALLEL_JOBS}" -I{} \
            "${REPO_ROOT}/tools/lib/compile-one.sh" "{}" "${REPO_ROOT}"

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
# tools/gates/verify-elaborator-negatives.sh, wired into .githooks/pre-push
# as the `elaborator-negatives` step. The `-not -path` filter above
# excludes the whole directory; verification lives in the negatives
# script rather than the object-emitting build path.

# Object rules (confine, relocs, opcodes in tools/gates/rules/): one pass over every object.
python3 -I "${REPO_ROOT}/tools/gates/verify-rules.py" "${REPO_ROOT}" "${BUILD_DIR}" "${OBJECTS[@]}"
python3 -I "${REPO_ROOT}/tools/gates/verify-stack-abi.py" "${REPO_ROOT}" "${BUILD_DIR}"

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
echo "[post-link verify] gates in parallel"
declare -A __POST_GATE_LABEL
__POST_GATE_LABEL[canary]="kernel canaries failed (tools/gates/rules/canaries.tsv)"
__POST_GATE_LABEL[weak-conflicts]="weak symbol conflicts with another definition"
__POST_GATE_LABEL[l1-kernel]="L1 kernel witnesses failed (build/l1-kernel.log)"

declare -A __POST_GATE_PID
python3 -I "${REPO_ROOT}/tools/gates/canary.py" kernel & __POST_GATE_PID[canary]=$!
python3 -I "${REPO_ROOT}/tools/gates/verify-weak-conflicts.py" --cache "${BUILD_DIR}/.weak-conflicts.pickle" "${OBJECTS[@]}" & __POST_GATE_PID[weak-conflicts]=$!
{ HOST_TEST_QUICK=1 "${REPO_ROOT}/tools/host-test.sh" --gated kernel >"${BUILD_DIR}/l1-kernel.log" 2>&1 \
    || { grep -E '^(FAIL|XPASS)' "${BUILD_DIR}/l1-kernel.log" >&2; false; }; } & __POST_GATE_PID[l1-kernel]=$!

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
