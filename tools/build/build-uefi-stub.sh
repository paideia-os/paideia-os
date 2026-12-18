#!/usr/bin/env bash
# Build build/uefi/uefi_stub.efi, the PE32+ boot stub paideia-as emits natively (--target uefi-x86_64).
# A PE image is built from one file, so src/boot/uefi_stub.pdx is a merged unit; its sibling .pdx
# files must still compile alone, which catches drift between them and the merged copy.
set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
PAIDEIA_AS="$("${REPO_ROOT}/tools/lib/find-paideia-as.sh")"
BOOT_SRC="${REPO_ROOT}/src/boot"
KERNEL_ELF="${REPO_ROOT}/build/kernel.elf"
# Keeps the source's basename: a module is named after its file (M0305).
STUB_GEN="${REPO_ROOT}/build/gen/uefi_stub.pdx"
STUB_EFI="${REPO_ROOT}/build/uefi/uefi_stub.efi"
die() { echo "[build-uefi-stub] FAIL: $*" >&2; exit 1; }

mkdir -p "${STUB_GEN%/*}" "${STUB_EFI%/*}"
[[ -f "${KERNEL_ELF}" ]] || bash "${REPO_ROOT}/tools/build.sh"
[[ -f "${KERNEL_ELF}" ]] || die "build.sh did not produce ${KERNEL_ELF}"

# The stub ends by jumping to kernel_main_uefi's physical address, its VA less link.ld's
# KERNEL_VMA_BASE. It is patched into a generated copy so the source keeps its placeholder.
VMA_BASE="$(sed -n 's/^KERNEL_VMA_BASE = \(0x[0-9A-Fa-f]*\);.*/\1/p' "${REPO_ROOT}/src/kernel/link.ld")"
[[ -n "${VMA_BASE}" ]] || die "KERNEL_VMA_BASE not found in src/kernel/link.ld"
# No `exit` in awk: closing the pipe early would kill nm with SIGPIPE under pipefail.
VA="$(nm --defined-only "${KERNEL_ELF}" | awk '$3 == "kernel_main_uefi" {print $1}' | head -n1)"
[[ -n "${VA}" ]] || die "kernel_main_uefi not found in ${KERNEL_ELF}"
LMA="$(printf '%016x' "$((0x${VA} - ${VMA_BASE}))")"
echo "[build-uefi-stub] kernel_main_uefi VA=0x${VA} LMA=0x${LMA}"
sed -e "s|_kernel_main_uefi_pa : u64 = 0x100000|_kernel_main_uefi_pa : u64 = 0x${LMA}|" \
    "${BOOT_SRC}/uefi_stub.pdx" >"${STUB_GEN}"
grep -qF "_kernel_main_uefi_pa : u64 = 0x${LMA}" "${STUB_GEN}" \
    || die "placeholder _kernel_main_uefi_pa = 0x100000 not found in src/boot/uefi_stub.pdx"

SMOKE_TMP="$(mktemp -d -t uefi-stub-smoke.XXXXXX)"
trap 'rm -rf "${SMOKE_TMP}"' EXIT
while IFS= read -r -d '' pdx; do
    [[ "${pdx}" == */uefi_stub.pdx ]] && continue
    "${PAIDEIA_AS}" build --target uefi-x86_64 "${pdx}" -o "${SMOKE_TMP}/$(basename "${pdx%.pdx}").efi" 2>&1 \
        || die "${pdx#"${REPO_ROOT}"/} does not compile alone"
    echo "[build-uefi-stub]   OK: ${pdx#"${REPO_ROOT}"/}"
done < <(find "${BOOT_SRC}" -maxdepth 1 -name '*.pdx' -print0 | sort -z)

"${PAIDEIA_AS}" build --target uefi-x86_64 "${STUB_GEN}" -o "${STUB_EFI}"
kind="$(file -b "${STUB_EFI}")"
[[ "${kind}" == *"PE32+ executable (EFI application) x86-64"* ]] || die "${STUB_EFI} is not a PE32+ EFI application: ${kind}"
# efi_main calls each discovery probe; fewer CALLs means that wiring was lost.
calls="$(objdump -d "${STUB_EFI}" 2>/dev/null | grep -cE $'\tcall ' || true)"
[[ "${calls}" -ge 8 ]] || die "expected >= 8 CALL sites in .text, found ${calls}"
echo "[ok] ${STUB_EFI} (${calls} CALL sites)"
