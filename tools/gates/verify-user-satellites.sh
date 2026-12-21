#!/usr/bin/env bash
# Compile every module of the user-space satellites under tools/user/ and ratchet their stack-ABI
# warnings. The kernel build never compiles them, and a library nothing compiles ships modules that
# do not assemble while every other gate stays green.
set -euo pipefail

REPO_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
PAS="$("${REPO_ROOT}/tools/lib/find-paideia-as.sh")"

# A satellite left out of this list is one nothing verifies.
LIBS=(
    "tools/user/libpdx-pds-parser"
    "tools/user/libpdx-argv"
    "tools/user/libpdx-audit"
    "tools/user/libpdx-elevate"
    "tools/user/libpdx-unicode-tables"
    "tools/user/libpdx-volume"
    "tools/user/libpdx-pipeline-rt"
    "tools/user/kernel-iface"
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

if [[ ! -x "${PAS}" ]]; then
    echo "[user-satellites] FAIL -- paideia-as not built at ${PAS#"${REPO_ROOT}"/}" >&2
    echo "[user-satellites]        build it first: cargo build --release --manifest-path tools/paideia-as/Cargo.toml" >&2
    exit 1
fi

# Persistent object dir: compile-one.sh's cache skips unchanged modules (same compiler only).
WORK="${REPO_ROOT}/build/user-satellites"
export PAIDEIA_AS="${PAS}"
export PAIDEIA_AS_ID="${PAIDEIA_AS_ID:-$(stat -Lc '%n:%s:%Y' "${PAS}")}"

total=0
failed=0
declare -a FAILURES=()

for lib in "${LIBS[@]}"; do
    src="${REPO_ROOT}/${lib}/src"
    # A missing src/ is a typo or a rename; skipping it would leave the library unverified.
    if [[ ! -d "${src}" ]]; then
        echo "[user-satellites] FAIL -- listed satellite has no src/: ${lib}" >&2
        exit 1
    fi

    # Several satellites have a lib.pdx; one object directory per library keeps them apart.
    # Every module under src/ is compiled, a subdirectory's too (libpdx-elevate's src/kernel/).
    out="${WORK}/${lib//\//_}"
    mapfile -d '' -t mods < <(find "${src}" -name '*.pdx' -print0 | sort -z)
    printf '%s\0' "${mods[@]}" \
      | BUILD_DIR="${out}" python3 -I "${REPO_ROOT}/tools/lib/stale-pdx.py" "${src}" \
      | BUILD_DIR="${out}" xargs -0 -r -P "$(nproc)" -I{} "${REPO_ROOT}/tools/lib/compile-one.sh" "{}" "${src}" \
          >/dev/null 2>&1 || true

    for f in "${mods[@]}"; do
        rel="${f#"${src}"/}"
        base="${rel%.pdx}"
        diag="${out}/${base}.o.diag"
        total=$((total + 1))

        if [[ ! -f "${out}/${base}.o" ]]; then
            failed=$((failed + 1))
            # First diagnostic code, e.g. P0100 / B1705 / U1606.
            code="$(grep -oE '\b[A-Z][0-9]{4}\b' "${diag}" 2>/dev/null | head -1 || true)"
            FAILURES+=("${lib}/src/${base}.pdx|${code:-?}|${diag}")
        elif grep -q '^warning\[B1710\]' "${diag}"; then
            # An unbalanced ret returns through a saved register: always a crash here.
            failed=$((failed + 1))
            FAILURES+=("${lib}/src/${base}.pdx|B1710|${diag}")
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
        sed -n '1,12p' "${key}" | sed 's/^/      /' >&2
    done
    exit 1
fi

echo "[user-satellites] ${total} satellite modules assemble clean"
# A module compiles alone, so a misspelt KernelIface name is an extern until an image links it.
python3 -I "${REPO_ROOT}/tools/gates/verify-kernel-iface-names.py" --self-test
python3 -I "${REPO_ROOT}/tools/gates/verify-kernel-iface-names.py" "${WORK}"
python3 -I "${REPO_ROOT}/tools/gates/verify-stack-abi.py" "${REPO_ROOT}" "${WORK}" --satellites ${STACK_ABI_UPDATE:+--update}
