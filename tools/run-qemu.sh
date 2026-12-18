#!/usr/bin/env bash
# Interactive boot of build/kernel.elf under QEMU (the dev profile), serial on stdio.
# Usage: tools/run-qemu.sh [QEMU ARGS...]   e.g. tools/run-qemu.sh -d int,cpu_reset
# Environment knobs (NIC, hostfwd, VGA, KVM) are listed in tools/smoke/qemu.sh.
set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
# shellcheck source=smoke/qemu.sh
source "${REPO_ROOT}/tools/smoke/qemu.sh"

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    sed -n '2,4s/^# //p' "$0"
    sed -n '/^# Environment:/,/^$/s/^#//p' "${REPO_ROOT}/tools/smoke/qemu.sh"
    exit 0
fi

QEMU_KERNEL="${REPO_ROOT}/build/kernel.elf"
QEMU_MEM_MB=256
if [[ ! -f "${QEMU_KERNEL}" ]]; then
    echo "kernel not built; run tools/build.sh first" >&2
    exit 1
fi
qemu_cmd dev stdio || exit 2
exec "${QEMU_CMD[@]}" "$@"
