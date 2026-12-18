#!/usr/bin/env bash
# Checks a directory of ACPI tables captured from real hardware (tools/hw/README.md, "Capture
# fixtures"): each expected table file must start with its signature. Run by hand after a capture.
# It does not run the kernel parsers on the tables yet.
#
# Usage: parse-acpi-fixture.sh [FIXTURE_DIR]   (default tests/kernel/acpi/fixtures/t14g4)
# Exit:  0 all present tables match (or none captured yet), 1 no such directory,
#        2 some tables missing, 3 a signature mismatch.
set -uo pipefail

case "${1:-}" in -h|--help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;; esac
FIXTURE_DIR="${1:-$(git rev-parse --show-toplevel)/tests/kernel/acpi/fixtures/t14g4}"
[[ -d "${FIXTURE_DIR}" ]] || { echo "[parse-acpi-fixture] FAIL: no directory ${FIXTURE_DIR}" >&2; exit 1; }

NAMES=(rsdp xsdt apic mcfg facp hpet)
SIGS=("RSD PTR " XSDT APIC MCFG FACP HPET)   # RSDP's signature is 8 bytes, the rest 4
MISSING=0 MISMATCH=0 PRESENT=0
for i in "${!NAMES[@]}"; do
    file="${FIXTURE_DIR}/${NAMES[$i]}.bin" sig="${SIGS[$i]}"
    if [[ ! -f "${file}" ]]; then
        echo "[parse-acpi-fixture] MISSING: ${NAMES[$i]}.bin"
        MISSING=$((MISSING + 1))
        continue
    fi
    PRESENT=$((PRESENT + 1))
    if [[ "$(head -c "${#sig}" "${file}")" != "${sig}" ]]; then
        echo "[parse-acpi-fixture] MISMATCH: ${NAMES[$i]}.bin want '${sig}', got hex $(head -c "${#sig}" "${file}" | od -An -tx1 | tr -d ' \n')" >&2
        MISMATCH=$((MISMATCH + 1))
        continue
    fi
    echo "[parse-acpi-fixture] OK: ${NAMES[$i]}.bin ($(stat -c %s "${file}") bytes)"
done

echo "[parse-acpi-fixture] ${PRESENT}/${#NAMES[@]} present, ${MISMATCH} mismatched"
[[ ${MISMATCH} -eq 0 ]] || exit 3
if [[ ${PRESENT} -eq 0 ]]; then
    echo "[parse-acpi-fixture] no tables captured yet" >&2
    exit 0
fi
[[ ${MISSING} -eq 0 ]] || exit 2
