#!/usr/bin/env bash
# compile-one.sh SRC PREFIX: compile SRC to ${BUILD_DIR}/<SRC below PREFIX>.o; safe under xargs -P.
# Env: PAIDEIA_AS, BUILD_DIR, PAIDEIA_AS_ID, NO_INCREMENTAL (recompile), PAIDEIA_CAS (store; "off").
# A file compiles standalone but for what it embeds, so source, embedded files, compiler and this script
# (it holds the flags) are the whole key. The .cc stamp lists the embedded files (stale-pdx.py reads it).

set -euo pipefail

pdx="$1"
rel="${pdx#"$2"/}"
obj="${BUILD_DIR}/${rel%.pdx}.o"
mkdir -p "$(dirname "${obj}")"

# An object is reused only if the same compiler binary built it: switching to an
# older binary (release vs dev-opt, PAIDEIA_AS override) must still rebuild.
cc_id="${PAIDEIA_AS_ID:-$(stat -Lc '%n:%s:%Y' "${PAIDEIA_AS}")}"
built_by=""
[[ -f "${obj}.cc" ]] && read -r built_by <"${obj}.cc" || true
# @include_bytes/@include_str paths are relative to the source; one that names no file is the compiler's to report.
embeds=()
dir="$(cd "$(dirname "${pdx}")" && pwd)"
while IFS= read -r e; do
    [[ -f "${dir}/${e}" ]] && embeds+=("${dir}/${e}")
done < <(grep -oP '@include_(bytes|str)\("\K[^"]*' "${pdx}" || true)
embed_newer=0
for e in ${embeds[@]+"${embeds[@]}"}; do [[ "${e}" -nt "${obj}.cc" ]] && embed_newer=1; done
# A file the last build embedded and that is gone (or moved with its tree) must reach the compiler, which reports it.
if [[ -f "${obj}.cc" ]]; then
    { read -r _ || true; while IFS= read -r e; do [[ -z "${e}" || -f "${e}" ]] || embed_newer=1; done; } <"${obj}.cc"
fi
# Early cutoff: the .cc stamp marks when the object was last verified current; the
# object's own mtime changes only when its bytes do, so links and L1 selection skip it.
if [[ -z "${NO_INCREMENTAL:-}" \
      && -f "${obj}" \
      && "${built_by}" == "${cc_id}" \
      && ! "${pdx}" -nt "${obj}.cc" \
      && ! "${BASH_SOURCE[0]}" -nt "${obj}.cc" \
      && ${embed_newer} -eq 0 ]]; then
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
    key="$({ cat "${memo}" "${pdx}" "${BASH_SOURCE[0]}" ${embeds[@]+"${embeds[@]}"}; } | sha256sum | cut -c1-64)"
    ent="${cas}/${key:0:2}/${key}"
    if [[ -z "${NO_INCREMENTAL:-}" && -f "${ent}.o" && -f "${ent}.diag" ]]; then
        rm -f "${obj}.cc"
        cmp -s "${ent}.o" "${obj}" || { cp "${ent}.o" "${obj}.tmp.$$" && mv "${obj}.tmp.$$" "${obj}"; }
        sed "s|@SRC@|${pdx//|/\\|}|g" "${ent}.diag" >"${obj}.diag"
        touch "${ent}.o"
        printf '%s\n' "${cc_id}" ${embeds[@]+"${embeds[@]}"} >"${obj}.cc"
        exit 0
    fi
fi

echo "[build] paideia-as ${rel} -> ${obj#"${BUILD_DIR}"/}"
# Diagnostics are kept beside the object so cached objects keep them;
# stack-ABI warnings (B1709/B1710) are ratcheted by verify-stack-abi.py, not echoed.
rc=0
rm -f "${obj}.cc"
"${PAIDEIA_AS}" build --emit elf64 "${pdx}" -o "${obj}.new.$$" 2>"${obj}.diag" || rc=$?
# A failed compile must not leave an older object behind for the link to pick up.
if [[ ${rc} -eq 0 ]]; then
    if cmp -s "${obj}.new.$$" "${obj}"; then rm -f "${obj}.new.$$"; else mv "${obj}.new.$$" "${obj}"; fi
    printf '%s\n' "${cc_id}" ${embeds[@]+"${embeds[@]}"} >"${obj}.cc"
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
