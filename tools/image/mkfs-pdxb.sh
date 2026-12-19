#!/usr/bin/env bash
# Creates a PDXB volume image by running build/tools/mkfs-pdxb on a zero-filled backing file
# (design/tooling/volume-lifecycle-mechanism.md §3.1). Run by tools/run-smoke.sh --with-disk and
# tests/tools/test-mkfs-pdxb.py.
#
# Usage: mkfs-pdxb.sh <image-path> [--force] [--encrypt --passphrase-file <path>]
#   An existing image is reformatted in place; --force recreates the backing file first.
#   --encrypt writes a version-2 volume whose DEK is wrapped under the file's first line.
# Env:   PDXB_IMAGE_SIZE_MIB (default 64), PDXB_SIG_KEY (ML-DSA-65 private key; unset writes an unsigned
#        superblock), PDXB_UUID (32 hex; default derived from SOURCE_DATE_EPOCH and the image name).
# Exit:  0 ok, 2 bad arguments, 3 mkfs-pdxb not built, else the binary's status.
set -euo pipefail

usage() { sed -n '6,11p' "$0" | sed 's/^# \{0,1\}//'; }

IMAGE_PATH="" FORCE=0 ENCRYPT=0 PASS_FILE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --force)   FORCE=1; shift ;;
    --encrypt) ENCRYPT=1; shift ;;
    --passphrase-file)
      [[ $# -ge 2 ]] || { echo "mkfs-pdxb.sh: --passphrase-file needs a path" >&2; exit 2; }
      PASS_FILE="$2"; shift 2 ;;
    --)        shift; break ;;
    --*)       echo "mkfs-pdxb.sh: unknown flag: $1" >&2; usage >&2; exit 2 ;;
    *)
      [[ -z "$IMAGE_PATH" ]] || { echo "mkfs-pdxb.sh: unexpected extra argument: $1" >&2; exit 2; }
      IMAGE_PATH="$1"; shift ;;
  esac
done
[[ -n "$IMAGE_PATH" ]] || { echo "mkfs-pdxb.sh: <image-path> is required" >&2; usage >&2; exit 2; }

SIZE_MIB="${PDXB_IMAGE_SIZE_MIB:-64}"
if ! [[ "$SIZE_MIB" =~ ^[0-9]+$ ]] || (( SIZE_MIB < 1 )); then
  echo "mkfs-pdxb.sh: PDXB_IMAGE_SIZE_MIB must be a positive integer (got '$SIZE_MIB')" >&2
  exit 2
fi
if [[ -n "${PDXB_SIG_KEY:-}" && ! -r "${PDXB_SIG_KEY}" ]]; then
  echo "mkfs-pdxb.sh: PDXB_SIG_KEY is not readable: ${PDXB_SIG_KEY}" >&2
  exit 2
fi
if [[ ${ENCRYPT} -eq 1 && -z "${PASS_FILE}" ]] || [[ ${ENCRYPT} -eq 0 && -n "${PASS_FILE}" ]]; then
  echo "mkfs-pdxb.sh: --encrypt and --passphrase-file go together" >&2
  exit 2
fi
if [[ -n "${PASS_FILE}" && ! -r "${PASS_FILE}" ]]; then
  echo "mkfs-pdxb.sh: passphrase file is not readable: ${PASS_FILE}" >&2
  exit 2
fi

REPO_ROOT="$(git rev-parse --show-toplevel)"
MKFS_BIN="${REPO_ROOT}/build/tools/mkfs-pdxb"
if [[ ! -x "$MKFS_BIN" ]]; then
  echo "mkfs-pdxb.sh: ${MKFS_BIN} not built; run 'bash tools/build.sh'" >&2
  exit 3
fi

# The same tree and image name give the same UUID, so the image is reproducible.
[[ -n "${SOURCE_DATE_EPOCH:-}" ]] || SOURCE_DATE_EPOCH="$(git -C "${REPO_ROOT}" log -1 --format=%ct)"
UUID_HEX="${PDXB_UUID:-$(printf 'pdxb\0%s\0%s' "${SOURCE_DATE_EPOCH}" "$(basename -- "$IMAGE_PATH")" | sha256sum | cut -c1-32)}"
UUID_HEX="${UUID_HEX//-/}"
if ! [[ "$UUID_HEX" =~ ^[0-9a-fA-F]{32}$ ]]; then
  echo "mkfs-pdxb.sh: PDXB_UUID must be 32 hex chars, dashes optional (got '${PDXB_UUID:-}')" >&2
  exit 2
fi
# RFC 4122 v4 version and variant bits, as design/filesystem/volume-fs-substrate.md §2.1 requires.
UUID_HEX="${UUID_HEX,,}"
UUID_HEX="${UUID_HEX:0:12}4${UUID_HEX:13:3}$(printf '%x' $(( (0x${UUID_HEX:16:1} & 0x3) | 0x8 )))${UUID_HEX:17}"

mkdir -p -- "$(dirname -- "$IMAGE_PATH")"
[[ ${FORCE} -eq 1 ]] && rm -f -- "$IMAGE_PATH"
[[ -f "$IMAGE_PATH" ]] || dd if=/dev/zero of="$IMAGE_PATH" bs=1M count="$SIZE_MIB" status=none

MKFS_ARGS=(--file "$IMAGE_PATH" --size-mib "$SIZE_MIB" --uuid "$UUID_HEX")
[[ -n "${PDXB_SIG_KEY:-}" ]] && MKFS_ARGS+=(--sig-key "$PDXB_SIG_KEY")
(( ENCRYPT )) && MKFS_ARGS+=(--encrypt --passphrase-file "$PASS_FILE")
"$MKFS_BIN" "${MKFS_ARGS[@]}"
echo "MKFS PDXB WRAPPER OK"
