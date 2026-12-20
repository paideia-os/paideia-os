#!/usr/bin/env bash
# Every tools/user submodule is at a tag, its CHANGELOG's first version heading names that tag,
# and any Unreleased section is empty. Run by the push gate; satellites may be ahead between pushes.
set -uo pipefail
root="$(git rev-parse --show-toplevel)"; fail=0
while read -r _ path _; do
    [[ "${path}" == tools/user/* ]] || continue
    if ! tag="$(git -C "${root}/${path}" describe --tags --exact-match HEAD 2>/dev/null)"; then
        echo "[satellite-tags] ${path}: HEAD is not tagged" >&2; fail=1; continue
    fi
    want="$(sed -E 's/^v//; s/^([0-9]+\.[0-9]+\.[0-9]+).*/\1/' <<<"${tag}")"
    have="$(grep -m1 -E '^## .*[0-9]+\.[0-9]+\.[0-9]+' "${root}/${path}/CHANGELOG.md" 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
    if [[ "${have}" != "${want}" ]]; then
        echo "[satellite-tags] ${path}: tag ${tag} but CHANGELOG top entry is '${have:-none}'" >&2; fail=1
    fi
    # Only the first heading matters; an italic placeholder line counts as empty.
    if ! awk -v p="${path}" '/^## /{ if (seen) exit 0; seen=1; if ($0 ~ /Unreleased/) { u=1; next } else exit 0 } u && NF && $0 !~ /^(_.*_|-+)$/ { print "[satellite-tags] " p ": Unreleased section is not empty: " $0 > "/dev/stderr"; exit 1 }' "${root}/${path}/CHANGELOG.md"; then
        fail=1
    fi
done < <(git -C "${root}" submodule status)
(( fail == 0 )) && echo "[satellite-tags] OK: every tools/user submodule is at its tag"
exit "${fail}"
