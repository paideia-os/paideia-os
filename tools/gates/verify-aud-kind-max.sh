#!/usr/bin/env bash
# AUD_KIND_MAX must cover every KIND_* tag in kind.pdx, or aud_kind_valid
# rejects audit events for the newest kinds.
set -euo pipefail
REPO_ROOT="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
max_kind=$(grep -ohE 'pub let KIND_[A-Z0-9_]+ *: *u64 *= *0x[0-9A-Fa-f]+' "${REPO_ROOT}/src/kernel/core/cap/kind.pdx" \
    | awk '{print $NF}' | while read -r h; do echo $((h)); done | sort -n | tail -1)
aud_max=$(grep -oE 'pub let AUD_KIND_MAX *: *u64 *= *0x[0-9A-Fa-f]+' "${REPO_ROOT}/src/kernel/core/audit/audit_schema.pdx" | awk '{print $NF}')
if (( aud_max < max_kind )); then
    printf '[aud-kind-max] FAIL: AUD_KIND_MAX=%s < highest KIND_* tag %#x in kind.pdx\n' "${aud_max}" "${max_kind}" >&2
    exit 1
fi
printf '[aud-kind-max] OK (AUD_KIND_MAX=%s >= %#x)\n' "${aud_max}" "${max_kind}"
