#!/usr/bin/env bash
# Build build/uefi/uefi_stub.efi, the PE32+ boot stub paideia-as emits natively (--target uefi-x86_64).
# A PE image is built from one file, so src/boot/uefi_stub.pdx is a merged unit: `// @splice FILE` lines
# are replaced here by the body of that module, which host tests compile alone, and `// @esp-path NAME SYMBOL`
# lines by the CHAR16 path of that row of src/boot/esp_paths.tsv. The other sibling .pdx files must still
# compile alone, which catches drift between them and the merged copy.
set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
PAIDEIA_AS="$("${REPO_ROOT}/tools/lib/find-paideia-as.sh")"
BOOT_SRC="${REPO_ROOT}/src/boot"
# Keeps the source's basename: a module is named after its file (M0305).
STUB_GEN="${REPO_ROOT}/build/gen/uefi_stub.pdx"
STUB_EFI="${REPO_ROOT}/build/uefi/uefi_stub.efi"
die() { echo "[build-uefi-stub] FAIL: $*" >&2; exit 1; }

mkdir -p "${STUB_GEN%/*}" "${STUB_EFI%/*}"
# The module body is everything between its `module X = structure {` line and the last `}`.
awk -v dir="${BOOT_SRC}" '
    function fail(why) { print why > "/dev/stderr"; exit 1 }
    BEGIN {
        for (i = 32; i < 127; i++) ord[sprintf("%c", i)] = i
        while ((getline line < (dir "/esp_paths.tsv")) > 0)
            if (line !~ /^#/ && split(line, f, "\t") == 2 && !(f[1] in esp)) esp[f[1]] = f[2]
    }
    $1 == "//" && $2 == "@esp-path" {
        if (NF != 4 || !($3 in esp)) fail("no path named " $3 " in esp_paths.tsv")
        path = esp[$3]; gsub("/", "\\", path); n = length(path); out = ""
        for (i = 1; i <= n; i++) {
            c = substr(path, i, 1)
            if (!(c in ord)) fail("path " $3 " is not printable ASCII")
            out = out ord[c] ", "
        }
        print "  pub let " $4 " : [u16; " n + 1 "] = [" out "0]"
        next
    }
    $1 == "//" && $2 == "@splice" {
        n = 0; inside = 0; path = dir "/" $3
        while ((getline line < path) > 0) {
            if (inside) body[++n] = line
            else if (line ~ /^module [A-Za-z0-9_]+ = structure \{$/) inside = 1
        }
        while (n > 0 && body[n] !~ /^\}/) n--
        if (n < 2) fail("cannot splice " path)
        for (i = 1; i < n; i++) print body[i]
        next
    }
    { print }' "${BOOT_SRC}/uefi_stub.pdx" >"${STUB_GEN}" || die "splicing ${BOOT_SRC}/uefi_stub.pdx"

SMOKE_TMP="$(mktemp -d -t uefi-stub-smoke.XXXXXX)"
trap 'rm -rf "${SMOKE_TMP}"' EXIT
while IFS= read -r -d '' pdx; do
    [[ "${pdx}" == */uefi_stub.pdx ]] && continue
    "${PAIDEIA_AS}" build --target uefi-x86_64 "${pdx}" -o "${SMOKE_TMP}/$(basename "${pdx%.pdx}").efi" 2>&1 \
        || die "${pdx#"${REPO_ROOT}"/} does not compile alone"
    echo "[build-uefi-stub]   OK: ${pdx#"${REPO_ROOT}"/}"
done < <(find "${BOOT_SRC}" -maxdepth 1 -name '*.pdx' -print0 | sort -z)

"${PAIDEIA_AS}" build --target uefi-x86_64 "${STUB_GEN}" -o "${STUB_EFI}" 2>&1 | tee "${SMOKE_TMP}/stub.log"
# B1709: firmware may spill SSE registers to the stack, so a misaligned call faults on some machines only.
# T0579: a message cut short of its NUL would print what follows it.
! grep -E '^warning\[(B1709|T0579)\]' "${SMOKE_TMP}/stub.log" || die "the stub has a misaligned call or a truncated string"
kind="$(file -b "${STUB_EFI}")"
[[ "${kind}" == *"PE32+ executable (EFI application) x86-64"* ]] || die "${STUB_EFI} is not a PE32+ EFI application: ${kind}"
# efi_main calls each discovery probe; fewer CALLs means that wiring was lost.
calls="$(objdump -d "${STUB_EFI}" 2>/dev/null | grep -cE $'\tcall ' || true)"
[[ "${calls}" -ge 8 ]] || die "expected >= 8 CALL sites in .text, found ${calls}"
echo "[ok] ${STUB_EFI} (${calls} CALL sites)"
