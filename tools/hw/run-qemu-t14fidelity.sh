#!/usr/bin/env bash
# Boots build/mvp/T14G4.img under OVMF on a QEMU machine shaped like the ThinkPad T14 G4 (q35, VT-d,
# xHCI with the image as a USB stick and a USB keyboard, NVMe, HDA) and scores the serial log
# against tests/expected-t14-fidelity.golden, whose lines only the test kernel prints (tools/hw/README.md §1).
# Pre-flight for the hardware run: the same golden, so a QEMU pass with a hardware failure isolates a
# real-hardware regression.
#
# Usage: run-qemu-t14fidelity.sh [--wipe] [extra QEMU args...]   (--wipe recreates the NVMe image)
# Env:   PAIDEIA_OVMF / PAIDEIA_OVMF_VARS (firmware; default: distro paths), PAIDEIA_T14_IMG,
#        PAIDEIA_T14_CPU (default max; use host with -enable-kvm on a Raptor/Alder Lake host),
#        PAIDEIA_T14_TIMEOUT (default 60 s), PAIDEIA_T14_NVME_IMG.
# Exit:  0 pass, 1 shell reached but a golden line missing, 2 missing qemu/image/golden,
#        77 no OVMF, 124 shell never reached.
set -uo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
BUILD_DIR="${REPO_ROOT}/build"
IMG_PATH="${PAIDEIA_T14_IMG:-${BUILD_DIR}/mvp/T14G4.img}"
LOG_PATH="${BUILD_DIR}/t14fidelity-serial.log"
GOLDEN_PATH="${REPO_ROOT}/tests/expected-t14-fidelity.golden"
TIMEOUT_SEC="${PAIDEIA_T14_TIMEOUT:-60}"
T14_CPU="${PAIDEIA_T14_CPU:-max}"
NVME_IMG="${PAIDEIA_T14_NVME_IMG:-${BUILD_DIR}/t14fidelity-nvme.img}"

WIPE=0 PASSTHROUGH=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --wipe)    WIPE=1; shift ;;
        -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *)         PASSTHROUGH+=("$1"); shift ;;
    esac
done

say() { echo "[t14-fidelity] $*"; }
command -v qemu-system-x86_64 >/dev/null 2>&1 || { say "FAIL: qemu-system-x86_64 not installed" >&2; exit 2; }
[[ -f "${IMG_PATH}" ]] || { say "FAIL: no image at ${IMG_PATH}; run: bash tools/image/mkimage.sh build --no-firmware --kernel=build/kernel.elf" >&2; exit 2; }
[[ -f "${GOLDEN_PATH}" ]] || { say "FAIL: golden missing at ${GOLDEN_PATH}" >&2; exit 2; }

mkdir -p "${BUILD_DIR}"
source "${REPO_ROOT}/tools/smoke/qemu.sh"
rc=0; qemu_ovmf_args "${BUILD_DIR}/OVMF_VARS-t14fidelity-run.fd" || rc=$?
(( rc == 77 )) && { say "SKIP: no OVMF (apt install ovmf, or set PAIDEIA_OVMF)" >&2; exit 77; }
(( rc == 0 )) || exit 2
FIRMWARE_ARGS=("${QEMU_FIRMWARE[@]}")

# A blank NVMe disk gives the storage attach path a real controller; it persists across runs.
mkdir -p "${BUILD_DIR}"
[[ ${WIPE} -eq 1 ]] && rm -f "${NVME_IMG}"
[[ -f "${NVME_IMG}" ]] || truncate -s 16M "${NVME_IMG}"

QEMU_ARGS=(
    # S3 off for the reason tools/smoke/qemu.sh gives.
    -machine q35 -global ICH9-LPC.disable_s3=1 -cpu "${T14_CPU}" -smp 4 -m 8G "${FIRMWARE_ARGS[@]}"
    -display none -serial stdio -no-reboot
    # intremap=on so the kernel's MSI-X interrupt-remapping path finds a DMAR to use.
    -device "intel-iommu,intremap=on,caching-mode=on"
    -device "qemu-xhci,id=xhci"
    -drive "if=none,file=${IMG_PATH},format=raw,id=usb0"
    -device "usb-storage,bus=xhci.0,drive=usb0,bootindex=1"
    -device "usb-kbd,bus=xhci.0"
    -drive "if=none,file=${NVME_IMG},format=raw,id=nvme0"
    -device "nvme,drive=nvme0,serial=PDXT14FIDELITY0"
    -device intel-hda -device hda-duplex
    "${PASSTHROUGH[@]}"
)

say "booting ${IMG_PATH} (cpu ${T14_CPU}, firmware ${OVMF_CODE}, timeout ${TIMEOUT_SEC}s)"
timeout -k 3 "${TIMEOUT_SEC}" qemu-system-x86_64 "${QEMU_ARGS[@]}" </dev/null >"${LOG_PATH}" 2>&1

if ! grep -qF -- "SHELL START" "${LOG_PATH}"; then
    say "FAIL: shell never started within ${TIMEOUT_SEC}s; last 40 lines of ${LOG_PATH}:" >&2
    tail -n 40 "${LOG_PATH}" >&2
    exit 124
fi
bash "${REPO_ROOT}/tools/hw/capture-t14-boot.sh" --replay "${LOG_PATH}"
