#!/usr/bin/env bash
# tools/compile-one.sh — one paideia-as invocation, safe under xargs -P.
#
# Called by tools/build.sh's parallel compile loop (perf #3). Arguments:
#   $1  absolute path to source .pdx
#   $2  path prefix to strip when computing the .o location
#       (KERNEL_SRC for kernel .pdx, REPO_ROOT for tests/kernel .pdx)
#
# Environment (inherited from parent build.sh):
#   PAIDEIA_AS       — compiler binary
#   BUILD_DIR        — build output root
#   NO_INCREMENTAL   — if non-empty, always compile
#   PAIDEIA_CAS      — object store shared by worktrees (default ~/.cache/paideia/cas; "off" disables)
#
# Rebuild key: source, compiler binary, and this script (which holds the
# compile flags). Files compile standalone (no imports), so that is complete.
# Exit non-zero on any failure; parent xargs propagates that.

set -euo pipefail

pdx="$1"
strip_prefix="$2"

rel="${pdx#"${strip_prefix}"/}"
obj="${BUILD_DIR}/${rel%.pdx}.o"

mkdir -p "$(dirname "${obj}")"

# An object is reused only if the same compiler binary built it: switching to an
# older binary (release vs dev-opt, PAIDEIA_AS override) must still rebuild.
# In-tree kernel and user code binds private data LOCAL (T3.2); satellites migrate later.
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
flags=""
case "${pdx}" in "${root}"/src/* | "${root}"/tests/kernel/*) flags="--strict-binding" ;; esac
cc_id="${PAIDEIA_AS_ID:-$(stat -Lc '%n:%s:%Y' "${PAIDEIA_AS}")}${flags:+ ${flags}}"
built_by=""
[[ -f "${obj}.cc" ]] && read -r built_by <"${obj}.cc" || true
# Early cutoff: the .cc stamp marks when the object was last verified current; the
# object's own mtime changes only when its bytes do, so links and L1 selection skip it.
if [[ -z "${NO_INCREMENTAL:-}" \
      && -f "${obj}" \
      && "${built_by}" == "${cc_id}" \
      && ! "${pdx}" -nt "${obj}.cc" \
      && ! "${BASH_SOURCE[0]}" -nt "${obj}.cc" ]]; then
    exit 0
fi

# Content-addressed store: objects are path-independent, so any worktree or compiler switch that saw
# these bytes before reuses them. Diagnostics carry the source path, stored as @SRC@.
cas="${PAIDEIA_CAS:-${HOME}/.cache/paideia/cas}"
key=""
if [[ "${cas}" != off ]]; then
    memo="${cas}/cc/$(printf '%s' "${cc_id}" | sha256sum | cut -c1-32)"
    if [[ ! -s "${memo}" ]]; then
        mkdir -p "${cas}/cc"
        sha256sum <"${PAIDEIA_AS}" | cut -c1-64 >"${memo}.$$" && mv "${memo}.$$" "${memo}"
    fi
    key="$({ cat "${memo}" "${pdx}" "${BASH_SOURCE[0]}"; printf '%s' "${flags}"; } | sha256sum | cut -c1-64)"
    ent="${cas}/${key:0:2}/${key}"
    if [[ -z "${NO_INCREMENTAL:-}" && -f "${ent}.o" && -f "${ent}.diag" ]]; then
        rm -f "${obj}.cc"
        cmp -s "${ent}.o" "${obj}" || { cp "${ent}.o" "${obj}.tmp.$$" && mv "${obj}.tmp.$$" "${obj}"; }
        sed "s|@SRC@|${pdx//|/\\|}|g" "${ent}.diag" >"${obj}.diag"
        touch "${ent}.o"
        printf '%s\n' "${cc_id}" >"${obj}.cc"
        exit 0
    fi
fi

echo "[build] paideia-as ${rel} -> ${obj#"${BUILD_DIR}"/}"
# Diagnostics are kept beside the object so cached objects keep them;
# stack-ABI warnings (B1709/B1710) are ratcheted by verify-stack-abi.py, not echoed.
rc=0
rm -f "${obj}.cc"
"${PAIDEIA_AS}" build --emit elf64 ${flags} "${pdx}" -o "${obj}.new.$$" 2>"${obj}.diag" || rc=$?
# A failed compile must not leave an older object behind for the link to pick up.
if [[ ${rc} -eq 0 ]]; then
    if cmp -s "${obj}.new.$$" "${obj}"; then rm -f "${obj}.new.$$"; else mv "${obj}.new.$$" "${obj}"; fi
    printf '%s\n' "${cc_id}" >"${obj}.cc"
    if [[ -n "${key}" ]]; then
        mkdir -p "${cas}/${key:0:2}"
        cp "${obj}" "${ent}.o.$$" && mv "${ent}.o.$$" "${ent}.o"
        sed "s|${pdx//|/\\|}|@SRC@|g" "${obj}.diag" >"${ent}.diag.$$" && mv "${ent}.diag.$$" "${ent}.diag"
    fi
else
    rm -f "${obj}" "${obj}.new.$$"
fi
awk '/^(warning|error)\[/ { skip = ($0 ~ /^warning\[B17(09|10|11)\]/) } !skip' "${obj}.diag" >&2
exit "${rc}"
