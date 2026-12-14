#!/usr/bin/env bash
#
# verify-user-satellites.sh -- compile-gate for the user-space satellite
# libraries under tools/user/.
#
# WHY THIS EXISTS
#
# tools/build.sh builds the kernel and the user binaries under src/user/.
# It has never built the user-space satellite libraries under tools/user/.
# That gap went unnoticed for ~24 waves of parser-tier work (R221..R229):
# every wave reported "19/19 verifications pass" and committed, while none
# of the 62 modules in tools/user/libpdx-pds-parser/src had ever been fed
# to paideia-as. When the library was first compiled end-to-end, 13 of the
# 62 modules failed outright, across five distinct classes:
#
#   P0100 x6  a parameter named `record` -- `record` is a reserved word.
#   B1705 x3  `cmp reg, [mem]` -- the encoder supports reg,reg / reg,imm64
#             / [base+disp],reg, but not reg,[mem].
#   U1606 x2  `mov rN, -1` -- negative immediates do not parse; and
#             `[reg + 0 * 1]` -- a literal-zero index with a scale.
#   E0008 x1  `\|` / `\'` in a justification string literal.
#   M0305 x1  module name not matching the file basename in PascalCase.
#
# A green kernel build says nothing about any of that. This gate closes the
# hole: the library is compiled on every build, so a module that does not
# assemble can no longer reach a commit.
#
# SCOPE
#
# Covers every satellite under tools/user/ that assembles clean. When the
# gate was first written only libpdx-pds-parser was listed, because
# libpdx-unicode-tables/src/lib.pdx carried the same M0305 that lib.pdx here
# did (module name must match the file basename in PascalCase). That was a
# one-line fix, so it is now covered too, along with libpdx-argv,
# libpdx-audit and libpdx-elevate, which were already clean.
#
# Per-module log files are keyed by LIBRARY and basename, not basename alone:
# several satellites contain a lib.pdx, and keying on the basename would have
# them overwrite each other's diagnostics.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PAS="$("${REPO_ROOT}/tools/find-paideia-as.sh")"

# Satellite libraries covered by this gate. Every satellite whose tree
# currently assembles clean is listed; a satellite left out is a satellite
# nothing verifies, so additions here are the point of the file.
#
# libpdx-volume is NOT yet listed -- it is under active concurrent edit as of
# Wave 137 (PFS-03/05/14b). Add it, and any newly created satellite such as
# libpdx-pipeline-rt, once that work lands.
LIBS=(
    "tools/user/libpdx-pds-parser"
    "tools/user/libpdx-argv"
    "tools/user/libpdx-audit"
    "tools/user/libpdx-elevate"
    "tools/user/libpdx-unicode-tables"
    "tools/user/libpdx-volume"
    "tools/user/shell"
    "tools/user/cat"
    "tools/user/cp"
    "tools/user/doc"
    "tools/user/mkdir"
    "tools/user/mv"
    "tools/user/rm"
    "tools/user/pdxsock"
    "tools/user/mkfs.pdxfs"
    "tools/user/mount.pdxfs"
    "tools/user/umount.pdxfs"
)

# Fail closed. A missing assembler means the gate cannot verify anything, and
# a gate that passes when it verified nothing is worse than no gate at all --
# that is precisely how ~24 waves of parser-tier work shipped uncompiled.
# Unreachable under build.sh (it resolves paideia-as under `set -e` first), so
# this only governs standalone runs, where silence was the hazard.
if [[ ! -x "${PAS}" ]]; then
    echo "[user-satellites] FAIL -- paideia-as not built at ${PAS#"${REPO_ROOT}"/}" >&2
    echo "[user-satellites]        build it first: cargo build --release --manifest-path tools/paideia-as/Cargo.toml" >&2
    exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

total=0
failed=0
declare -a FAILURES=()

for lib in "${LIBS[@]}"; do
    src="${REPO_ROOT}/${lib}/src"
    # A listed library whose src/ is missing is a typo or a rename, not a
    # reason to pass: skipping it silently would leave it unverified.
    if [[ ! -d "${src}" ]]; then
        echo "[user-satellites] FAIL -- listed satellite has no src/: ${lib}" >&2
        exit 1
    fi

    # Slug the library path so two satellites' same-named modules get
    # distinct log and object files.
    slug="${lib//\//_}"

    for f in "${src}"/*.pdx; do
        [[ -e "${f}" ]] || continue
        base="$(basename "${f}" .pdx)"
        key="${slug}__${base}"
        total=$((total + 1))

        if ! "${PAS}" build --emit elf64 "${f}" -o "${WORK}/${key}.o" \
                >"${WORK}/${key}.log" 2>&1; then
            failed=$((failed + 1))
            # First diagnostic code, e.g. P0100 / B1705 / U1606.
            code="$(grep -oE '\b[A-Z][0-9]{4}\b' "${WORK}/${key}.log" | head -1 || true)"
            FAILURES+=("${lib}/src/${base}.pdx|${code:-?}|${key}")
        elif grep -q '^warning\[B1710\]' "${WORK}/${key}.log"; then
            # An unbalanced ret returns through a saved register: always a crash here.
            failed=$((failed + 1))
            FAILURES+=("${lib}/src/${base}.pdx|B1710|${key}")
        fi
    done
done

if [[ ${total} -eq 0 ]]; then
    # Vacuous pass guard: zero modules compiled means the gate verified nothing.
    echo "[user-satellites] FAIL -- no .pdx modules found under any listed satellite" >&2
    exit 1
fi

if [[ ${failed} -ne 0 ]]; then
    echo "[user-satellites] FAIL -- ${failed}/${total} modules do not assemble:" >&2
    for entry in "${FAILURES[@]}"; do
        IFS='|' read -r path code key <<<"${entry}"
        echo "  ${path}  [${code}]" >&2
        # Replay the compiler's own diagnostic so the failure is actionable
        # from the build log alone, without a second manual invocation.
        sed -n '1,12p' "${WORK}/${key}.log" | sed 's/^/      /' >&2
    done
    exit 1
fi

echo "[user-satellites] ${total} satellite modules assemble clean"
python3 -I "${REPO_ROOT}/tools/verify-stack-abi.py" "${REPO_ROOT}" "${WORK}" --satellites ${STACK_ABI_UPDATE:+--update}
