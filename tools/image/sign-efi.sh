#!/usr/bin/env bash
# Signs a PE32+ UEFI loader by appending the .pdxsgn/.pdxpk/.pdxsig sections that
# src/kernel/boot/verify_self.pdx checks at boot. Layout: design/security/efi-signing.md.
# Run by tools/image/mkimage.sh.
#
# Usage: sign-efi.sh --in <unsigned.efi> --out <signed.efi> [--pk <1952-byte pk file>]
# Exit: 1 bad arguments or input, 2 objcopy failure, 3 input is not a PE32+ EFI application.
set -euo pipefail

# ML-DSA-65 sizes (FIPS 204 §5.4) and the fixed section VMAs verify_self.pdx hardcodes.
PDX_PK_BYTES=1952
PDX_SIG_BYTES=3309
PDX_TRAILER_BYTES=32
PDXSGN_VMA=0x20000
PDXPK_VMA=0x21000
PDXSIG_VMA=0x22000

REPO_ROOT="$(git rev-parse --show-toplevel)"
IN="" OUT="" PK="${REPO_ROOT}/assets/keys/paideia-root-dev.pub"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --in)  IN="${2:?}"; shift 2 ;;
        --out) OUT="${2:?}"; shift 2 ;;
        --pk)  PK="${2:?}"; shift 2 ;;
        -h|--help) sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "[sign-efi] unknown argument: $1" >&2; exit 1 ;;
    esac
done

fail() { local rc=$1; shift; echo "[sign-efi] FAIL: $*" >&2; exit "$rc"; }
[[ -n "${IN}" && -n "${OUT}" ]] || fail 1 "usage: $0 --in <unsigned.efi> --out <signed.efi> [--pk <pk-file>]"
[[ -f "${IN}" ]] || fail 1 "input .efi does not exist: ${IN}"
[[ -f "${PK}" ]] || fail 1 "public-key file does not exist: ${PK}"
command -v objcopy >/dev/null 2>&1 || fail 2 "objcopy not found (install binutils)"
case "$(file -b "${IN}")" in
    *"PE32+ executable (EFI application) x86-64"*) ;;
    *) fail 3 "${IN} is not a PE32+ EFI application: $(file -b "${IN}")" ;;
esac
# Sections loaded at the same address overwrite each other, and no tool objects.
IMAGE_END="$(objdump -p "${IN}" | awk '$1 == "SizeOfImage" {print $2}')"
(( 0x${IMAGE_END:-ffffffff} <= PDXSGN_VMA )) || fail 1 "${IN} ends at RVA 0x${IMAGE_END}, past .pdxsgn at ${PDXSGN_VMA}; move the three sections here and in verify_self.pdx"
PK_SIZE="$(stat -c %s "${PK}")"
[[ "${PK_SIZE}" -eq "${PDX_PK_BYTES}" ]] || fail 1 "PK file is ${PK_SIZE} bytes, expected ${PDX_PK_BYTES}"

TMP="$(mktemp -d -t sign-efi.XXXXXX)"
trap 'rm -rf "${TMP}"' EXIT
cp "${PK}" "${TMP}/pdxpk.bin"
# All-zero signature: the dev-bypass verify_self.pdx accepts until real ML-DSA-65 signing exists.
head -c "${PDX_SIG_BYTES}" /dev/zero > "${TMP}/pdxsig.bin"
INPUT_SIZE="$(stat -c %s "${IN}")"
python3 - "${TMP}/pdxsgn.bin" "${INPUT_SIZE}" "${PDX_PK_BYTES}" "${PDX_SIG_BYTES}" <<'PY'
import struct, sys
out, input_size, pk_size, sig_size = sys.argv[1], *map(int, sys.argv[2:5])
# version 1, hash SHA3-256 (1), sig ML-DSA-65 (1), sizes, signed_range_end = unsigned file size.
trailer = b"PDXSGN01" + struct.pack("<IIIIII", 1, 1, 1, pk_size, sig_size, input_size)
open(out, "wb").write(trailer)
PY

echo "[sign-efi] ${IN} (${INPUT_SIZE} bytes) -> ${OUT}, pk ${PK}"
mkdir -p "$(dirname "${OUT}")"
FLAGS=alloc,readonly,load,contents,data
# objcopy stamps the PE header with SOURCE_DATE_EPOCH (mkimage.sh sets it), else with the clock.
objcopy \
    --add-section .pdxsgn="${TMP}/pdxsgn.bin" --set-section-flags .pdxsgn="${FLAGS}" \
    --change-section-vma .pdxsgn="${PDXSGN_VMA}" --change-section-lma .pdxsgn="${PDXSGN_VMA}" \
    --add-section .pdxpk="${TMP}/pdxpk.bin" --set-section-flags .pdxpk="${FLAGS}" \
    --change-section-vma .pdxpk="${PDXPK_VMA}" --change-section-lma .pdxpk="${PDXPK_VMA}" \
    --add-section .pdxsig="${TMP}/pdxsig.bin" --set-section-flags .pdxsig="${FLAGS}" \
    --change-section-vma .pdxsig="${PDXSIG_VMA}" --change-section-lma .pdxsig="${PDXSIG_VMA}" \
    "${IN}" "${OUT}" || fail 2 "objcopy failed"

case "$(file -b "${OUT}")" in
    *"PE32+ executable"*) ;;
    *) fail 2 "output is not PE32+: $(file -b "${OUT}")" ;;
esac
check_section() {
    local name="$1" vma="$2" size="$3" line
    line="$(objdump -h "${OUT}" | awk -v n="${name}" '$2 == n')"
    [[ -n "${line}" ]] || fail 2 "section ${name} missing from ${OUT}"
    grep -q " $(printf '%016x' "${vma}") " <<<"${line}" || fail 2 "section ${name} not at VMA ${vma}: ${line}"
    [[ "$((0x$(awk '{print $3}' <<<"${line}")))" -eq "${size}" ]] || fail 2 "section ${name} size is not ${size}: ${line}"
}
check_section .pdxsgn "${PDXSGN_VMA}" "${PDX_TRAILER_BYTES}"
check_section .pdxpk  "${PDXPK_VMA}"  "${PDX_PK_BYTES}"
check_section .pdxsig "${PDXSIG_VMA}" "${PDX_SIG_BYTES}"
echo "[sign-efi] OK: ${OUT} ($(stat -c %s "${OUT}") bytes)"
