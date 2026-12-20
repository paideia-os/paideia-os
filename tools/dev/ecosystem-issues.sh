#!/usr/bin/env bash
# Open-issue counts per org repository into build/ecosystem-issues.md (the ECOTABLE refresh). Needs `gh`;
# never gated, so an offline push still works.
set -uo pipefail
root="$(git rev-parse --show-toplevel)"; out="${root}/build/ecosystem-issues.md"; mkdir -p "${root}/build"
{
    echo "# Open issues per repository ($(date -I))"; echo; echo "| Repository | Open | In tree |"; echo "|---|---:|:-:|"
    subs="$(git -C "${root}" submodule status | awk '{print $2}' | sed 's|.*/||')"
    gh repo list paideia-os --limit 100 --json name --jq '.[].name' | sort | while read -r r; do
        n="$(gh issue list -R "paideia-os/${r}" --state open --limit 500 --json number --jq length 2>/dev/null || echo '?')"
        t=""; grep -qx "${r}" <<<"${subs}" && t="●"; [[ "${r}" == paideia-os || "${r}" == paideia-as ]] && t="●"
        echo "| ${r} | ${n} | ${t} |"
    done
} >"${out}"
echo "[ecosystem-issues] wrote ${out#"${root}"/}"
