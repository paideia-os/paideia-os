#!/usr/bin/env bash
# Builds the UEFI boot images. Run by hand, by tools/run-smoke.sh (uefi profile) and per tools/hw/README.md.
#   esp     build/uefi/paideia-esp.img: signed stub, kernel and a small PDXB rootfs volume
#           (mkfs-pdxb.sh), for the OVMF boot smokes.
#   build   build/mvp/T14G4.img (+ .gz, .sha256): the image flashed for real hardware
#           (tools/hw/README.md). Adds the firmware manifest and its blobs. It ships, so its kernel is the
#           product image (design/kernel/image-split.md).
#   verify  re-checks a built T14G4.img: ESP paths present, manifest header and blob fingerprints.
# Layout: design/boot/esp-layout.md. Manifest format: src/kernel/core/fw/loader.pdx.
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: tools/image/mkimage.sh <esp|build|verify> [options]

  --fw-dir=<dir>       Firmware tree: microcode/*.bin, gpu/guc_*.bin, gpu/huc_*.bin.
                       build requires it or --no-firmware.
  --no-firmware        Zero-entry manifest, no blobs (QEMU only, not for hardware).
  --skip-builds        Use build/ as is; do not run build.sh and build-uefi-stub.sh.
  --kernel=<elf>       Kernel the stub loads (default: esp build/kernel.elf, build build/kernel-product.elf).
  --rootfs-size=<mb>   PDXB rootfs size (default: esp 8, build 32).
  --img-size=<mb>      Image size (default: esp 64, build 96).
  --out=<path>         Image path (default build/uefi/paideia-esp.img or build/mvp/T14G4.img).
  --out-dir=<dir>      Write the image and every intermediate (signed stub, rootfs, manifest) here
                       instead of build/uefi and build/mvp.
  -v, --verbose        List the ESP after building.
Env: NO_SIGN=1 puts the unsigned stub on the ESP. SOURCE_DATE_EPOCH (default: the last commit time)
     sets every timestamp and volume ID, so a tree always gives the same image bytes.
Exit: 1 usage, 2 missing tool, 3 missing input, 4 manifest too large, 5 verify mismatch.
USAGE
}

REPO_ROOT="$(git rev-parse --show-toplevel)"
BUILD_DIR="${REPO_ROOT}/build"
STUB_EFI="${BUILD_DIR}/uefi/uefi_stub.efi"
MKFS_PDXB="${BUILD_DIR}/tools/mkfs-pdxb"

[[ $# -gt 0 ]] || { usage >&2; exit 1; }
CMD="$1"; shift
case "${CMD}" in
  esp|build|verify) ;;
  -h|--help) usage; exit 0 ;;
  *) echo "mkimage: unknown subcommand: ${CMD}" >&2; usage >&2; exit 1 ;;
esac

FW_DIR="" NO_FIRMWARE=0 SKIP_BUILDS=0 ROOTFS_SIZE_MB="" IMG_SIZE_MB="" IMG="" OUT_DIR="" VERBOSE=0 KERNEL_ELF=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --fw-dir=*)      FW_DIR="${1#*=}"; shift ;;
    --fw-dir)        FW_DIR="${2:?}"; shift 2 ;;
    --no-firmware)   NO_FIRMWARE=1; shift ;;
    --skip-builds)   SKIP_BUILDS=1; shift ;;
    --kernel=*)      KERNEL_ELF="${1#*=}"; shift ;;
    --kernel)        KERNEL_ELF="${2:?}"; shift 2 ;;
    --rootfs-size=*) ROOTFS_SIZE_MB="${1#*=}"; shift ;;
    --rootfs-size)   ROOTFS_SIZE_MB="${2:?}"; shift 2 ;;
    --img-size=*)    IMG_SIZE_MB="${1#*=}"; shift ;;
    --img-size)      IMG_SIZE_MB="${2:?}"; shift 2 ;;
    --out=*)         IMG="${1#*=}"; shift ;;
    --out)           IMG="${2:?}"; shift 2 ;;
    --out-dir=*)     OUT_DIR="${1#*=}"; shift ;;
    --out-dir)       OUT_DIR="${2:?}"; shift 2 ;;
    -v|--verbose)    VERBOSE=1; shift ;;
    -h|--help)       usage; exit 0 ;;
    *) echo "mkimage: unknown argument: $1" >&2; exit 1 ;;
  esac
done

UEFI_DIR="${OUT_DIR:-${BUILD_DIR}/uefi}"
MVP_DIR="${OUT_DIR:-${BUILD_DIR}/mvp}"
SIGNED_EFI="${UEFI_DIR}/uefi_stub.signed.efi"
MANIFEST="${MVP_DIR}/manifest.pdxsig"

log() { echo "[mkimage] $*"; }
die() { local rc=$1; shift; echo "[mkimage] FAIL: $*" >&2; exit "${rc}"; }

# The paths the stub opens; src/boot/esp_paths.tsv states them for both.
esp_path() {
  awk -F'\t' -v n="$1" '$1 == n { print $2; found = 1; exit } END { exit !found }' "${REPO_ROOT}/src/boot/esp_paths.tsv" \
    || die 1 "src/boot/esp_paths.tsv names no $1"
}
ESP_KERNEL="$(esp_path kernel)"
ESP_ROOTFS="$(esp_path rootfs)"
ESP_MANIFEST="$(esp_path manifest)"

# mtools stamps FAT entries and objcopy (sign-efi.sh) the PE header from SOURCE_DATE_EPOCH.
# mtools converts it to local time, so TZ is pinned too.
[[ -n "${SOURCE_DATE_EPOCH:-}" ]] || SOURCE_DATE_EPOCH="$(git -C "${REPO_ROOT}" log -1 --format=%ct)"
[[ "${SOURCE_DATE_EPOCH}" =~ ^[0-9]+$ ]] || die 1 "SOURCE_DATE_EPOCH must be a decimal Unix time"
export SOURCE_DATE_EPOCH TZ=UTC
# derive_hex <kind> <name> <hex-chars>: a volume ID fixed by the source date and the artifact's name.
derive_hex() { printf '%s\0%s\0%s' "$1" "${SOURCE_DATE_EPOCH}" "$2" | sha256sum | cut -c1-"$3"; }

need() {
  local t
  for t in "$@"; do
    command -v "${t}" >/dev/null 2>&1 || die 2 "missing tool: ${t} (Debian: apt install mtools python3 binutils gzip file)"
  done
}

# Brings the kernel images (build.sh links every row of tools/build/images.tsv) and the UEFI stub up to date.
build_components() {
  if [[ ${SKIP_BUILDS} -eq 1 ]]; then return 0; fi
  log "building kernel and UEFI stub"
  bash "${REPO_ROOT}/tools/build.sh"
  bash "${REPO_ROOT}/tools/build/build-uefi-stub.sh"
}

require_files() {
  local f
  for f in "$@"; do
    [[ -f "${f}" ]] || die 3 "missing ${f} (drop --skip-builds or build it)"
  done
}

# Sets STUB to the loader that goes on the ESP.
sign_stub() {
  if [[ "${NO_SIGN:-0}" == "1" ]]; then
    echo "[mkimage] WARN: NO_SIGN=1, unsigned stub; the kernel logs it as unsigned" >&2
    STUB="${STUB_EFI}"
  else
    bash "${REPO_ROOT}/tools/image/sign-efi.sh" --in "${STUB_EFI}" --out "${SIGNED_EFI}"
    STUB="${SIGNED_EFI}"
  fi
  case "$(file -b "${STUB}")" in
    *"PE32+ executable (EFI application) x86-64"*) ;;
    *) die 3 "${STUB} is not a PE32+ EFI application: $(file -b "${STUB}")" ;;
  esac
  # The stub carries the paths it was built with; --skip-builds can pair it with a newer esp_paths.tsv.
  python3 -I - "${STUB}" "${ESP_KERNEL}" "${ESP_ROOTFS}" "${ESP_MANIFEST}" <<'PY' || die 3 "${STUB} opens other paths than src/boot/esp_paths.tsv names: rebuild it with build-uefi-stub.sh"
import sys
stub = open(sys.argv[1], "rb").read()
sys.exit(0 if all(p.replace("/", "\\").encode("utf-16-le") + b"\0\0" in stub for p in sys.argv[2:]) else 1)
PY
}

# make_rootfs <dir> <size-mb>: an empty PDXB volume, under its ESP name. Sets ROOTFS_IMG.
make_rootfs() {
  require_files "${MKFS_PDXB}"
  ROOTFS_IMG="$1/$(basename "${ESP_ROOTFS}")"
  PDXB_IMAGE_SIZE_MIB="$2" bash "${REPO_ROOT}/tools/image/mkfs-pdxb.sh" "${ROOTFS_IMG}" --force
}

# author_esp <img> <size-mb> <dir>... -- <src> <dst> [<src> <dst>]...
# Creates a partitionless FAT32 volume. Directories and files are written in argument order,
# which fixes the FAT layout.
author_esp() {
  local img="$1" size="$2"; shift 2
  log "authoring ${img} (${size} MiB FAT32, kernel ${KERNEL_ELF})"
  mkdir -p "$(dirname "${img}")"
  rm -f "${img}"
  truncate -s "${size}M" "${img}"
  mformat -F -N "$(derive_hex fat "$(basename "${img}")" 8)" -v PAIDEIA -i "${img}" ::
  while [[ "$1" != "--" ]]; do mmd -i "${img}" "::$1"; shift; done
  shift
  while [[ $# -gt 0 ]]; do mcopy -i "${img}" "$1" "::$2"; shift 2; done
  if [[ ${VERBOSE} -eq 1 ]]; then mdir -/ -i "${img}" ::; fi
}

# Fills FW_SRC/FW_DST/FW_KIND in manifest order: every microcode blob, then GuC, then HuC.
# Kind codes match FW_KIND_* in src/kernel/core/fw/loader.pdx.
FW_SRC=() FW_DST=() FW_KIND=()
discover_firmware() {
  [[ ${NO_FIRMWARE} -eq 1 ]] && { log "no firmware: zero-entry manifest"; return 0; }
  [[ -d "${FW_DIR}/microcode" ]] || die 3 "${FW_DIR}/microcode missing"
  [[ -d "${FW_DIR}/gpu" ]] || die 3 "${FW_DIR}/gpu missing"
  local blob
  while IFS= read -r -d '' blob; do
    FW_SRC+=("${blob}"); FW_DST+=("/paideia/firmware/microcode/$(basename "${blob}")"); FW_KIND+=(1)
  done < <(find "${FW_DIR}/microcode" -maxdepth 1 -type f -name '*.bin' -print0 | sort -z)
  [[ ${#FW_SRC[@]} -gt 0 ]] || die 3 "${FW_DIR}/microcode has no *.bin"
  local kind=2 pattern
  for pattern in 'guc_*.bin' 'huc_*.bin'; do
    blob="$(find "${FW_DIR}/gpu" -maxdepth 1 -type f -name "${pattern}" -print0 | sort -z | head -z -n1 | tr -d '\0')"
    [[ -n "${blob}" ]] || die 3 "${FW_DIR}/gpu has no ${pattern}"
    FW_SRC+=("${blob}"); FW_DST+=("/paideia/firmware/gpu/$(basename "${blob}")"); FW_KIND+=("${kind}")
    kind=$((kind + 1))
  done
  log "firmware: ${#FW_SRC[@]} blob(s) from ${FW_DIR}"
}

# Manifest: 16 B header, 32 B entries {kind, offset, size, sha256[:20]}, blob bodies, 64 B zero
# signature tail (the loader's dev-bypass accepts an all-zero tail).
emit_manifest() {
  local args=() i
  for i in "${!FW_SRC[@]}"; do args+=("${FW_KIND[$i]}" "${FW_SRC[$i]}"); done
  mkdir -p "$(dirname "${MANIFEST}")"
  python3 - "${MANIFEST}" "${args[@]}" <<'PY' || die 4 "manifest emitter failed"
import hashlib, struct, sys
out, pairs = sys.argv[1], sys.argv[2:]
MAGIC, VERSION, HDR, ENTRY, TAIL, U32 = 0x464D4450, 1, 16, 32, 64, (1 << 32) - 1
blobs = [(int(pairs[i]), open(pairs[i + 1], "rb").read()) for i in range(0, len(pairs), 2)]
cursor = HDR + len(blobs) * ENTRY
entries = b""
for kind, body in blobs:
    if cursor + len(body) > U32:
        sys.exit("[mkimage] FAIL: blob region exceeds u32")
    entries += struct.pack("<III", kind, cursor, len(body)) + hashlib.sha256(body).digest()[:20]
    cursor += len(body)
buf = struct.pack("<IIII", MAGIC, VERSION, len(blobs), 0) + entries + b"".join(b for _, b in blobs) + bytes(TAIL)
open(out, "wb").write(buf)
print(f"[mkimage] manifest: {len(blobs)} entries, {len(buf)} bytes -> {out}")
PY
}

cmd_esp() {
  need mformat mmd mcopy truncate file python3 objcopy sha256sum
  IMG="${IMG:-${UEFI_DIR}/paideia-esp.img}"
  KERNEL_ELF="${KERNEL_ELF:-${BUILD_DIR}/kernel.elf}"
  build_components
  require_files "${KERNEL_ELF}" "${STUB_EFI}"
  make_rootfs "${UEFI_DIR}" "${ROOTFS_SIZE_MB:-8}"
  sign_stub
  author_esp "${IMG}" "${IMG_SIZE_MB:-64}" /EFI /EFI/BOOT /EFI/PAIDEIA -- \
    "${STUB}" /EFI/BOOT/BOOTX64.EFI \
    "${STUB}" /EFI/PAIDEIA/PAIDEIA.EFI \
    "${KERNEL_ELF}" "${ESP_KERNEL}" \
    "${ROOTFS_IMG}" "${ESP_ROOTFS}"
  log "OK: ${IMG} ($(stat -c %s "${IMG}") bytes)"
}

cmd_build() {
  [[ -z "${FW_DIR}" || ${NO_FIRMWARE} -eq 0 ]] || { echo "mkimage: --fw-dir and --no-firmware are exclusive" >&2; exit 1; }
  [[ -n "${FW_DIR}" || ${NO_FIRMWARE} -eq 1 ]] || { echo "mkimage: build needs --fw-dir=<dir> (or --no-firmware for QEMU)" >&2; exit 1; }
  need mformat mmd mcopy truncate file python3 objcopy sha256sum gzip
  IMG="${IMG:-${MVP_DIR}/T14G4.img}"
  KERNEL_ELF="${KERNEL_ELF:-${BUILD_DIR}/kernel-product.elf}"
  discover_firmware
  build_components
  require_files "${KERNEL_ELF}" "${STUB_EFI}"
  make_rootfs "${MVP_DIR}" "${ROOTFS_SIZE_MB:-32}"
  sign_stub
  emit_manifest
  rm -f "${IMG}.gz" "${IMG}.sha256"
  local copies=() i
  for i in "${!FW_SRC[@]}"; do copies+=("${FW_SRC[$i]}" "${FW_DST[$i]}"); done
  author_esp "${IMG}" "${IMG_SIZE_MB:-96}" \
    /EFI /EFI/BOOT /EFI/PAIDEIA /paideia /paideia/firmware /paideia/firmware/microcode /paideia/firmware/gpu -- \
    "${STUB}" /EFI/BOOT/BOOTX64.EFI \
    "${STUB}" /EFI/PAIDEIA/PAIDEIA.EFI \
    "${KERNEL_ELF}" "${ESP_KERNEL}" \
    "${ROOTFS_IMG}" "${ESP_ROOTFS}" \
    ${copies[@]+"${copies[@]}"} \
    "${MANIFEST}" "${ESP_MANIFEST}"
  ( cd "$(dirname "${IMG}")" && sha256sum "$(basename "${IMG}")" > "$(basename "${IMG}").sha256" )
  gzip -k -f -n "${IMG}"   # -n: no name or mtime in the header
  log "OK: ${IMG} ($(stat -c %s "${IMG}") bytes), ${IMG}.gz, ${IMG}.sha256"
}

cmd_verify() {
  need mtype mattrib python3
  IMG="${IMG:-${MVP_DIR}/T14G4.img}"
  [[ -f "${IMG}" ]] || die 5 "no image at ${IMG}"
  local p
  for p in /EFI/BOOT/BOOTX64.EFI /EFI/PAIDEIA/PAIDEIA.EFI "${ESP_KERNEL}" "${ESP_ROOTFS}" "${ESP_MANIFEST}"; do
    mattrib -i "${IMG}" "::${p}" >/dev/null 2>&1 || die 5 "ESP path missing: ${p}"
  done
  TMP_MANIFEST="$(mktemp -t mkimage-manifest.XXXXXX)"
  trap 'rm -f "${TMP_MANIFEST}"' EXIT
  mtype -i "${IMG}" "::${ESP_MANIFEST}" > "${TMP_MANIFEST}"
  python3 - "${TMP_MANIFEST}" <<'PY' || die 5 "manifest check failed"
import hashlib, struct, sys
buf = open(sys.argv[1], "rb").read()
MAGIC, VERSION, HDR, ENTRY, TAIL = 0x464D4450, 1, 16, 32, 64
if len(buf) < HDR + TAIL:
    sys.exit(f"manifest is {len(buf)} bytes, below the {HDR + TAIL}-byte minimum")
magic, version, count, reserved = struct.unpack_from("<IIII", buf)
if (magic, version, reserved) != (MAGIC, VERSION, 0):
    sys.exit(f"bad header: magic=0x{magic:08x} version={version} reserved={reserved}")
if len(buf) < HDR + count * ENTRY + TAIL:
    sys.exit(f"manifest too short for {count} entries")
bad = 0
for i in range(count):
    kind, off, size = struct.unpack_from("<III", buf, HDR + i * ENTRY)
    want = buf[HDR + i * ENTRY + 12:HDR + (i + 1) * ENTRY]
    ok = off + size <= len(buf) and hashlib.sha256(buf[off:off + size]).digest()[:20] == want
    print(f"[mkimage]   entry[{i}] kind={kind} off={off} size={size} {'OK' if ok else 'MISMATCH'}")
    bad += not ok
tail = "zero" if not any(buf[-TAIL:]) else "non-zero"
print(f"[mkimage]   {count} entries, signature tail {tail}")
sys.exit(1 if bad else 0)
PY
  log "verify OK: ${IMG}"
}

"cmd_${CMD}"
