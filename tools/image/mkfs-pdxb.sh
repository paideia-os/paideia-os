#!/usr/bin/env bash
# Creates a PDXB volume image for the disk smokes by running build/tools/mkfs-pdxb on a zero-filled
# backing file (design/tooling/volume-lifecycle-mechanism.md §3.1). Run by tools/run-smoke.sh --with-disk.
#
# Usage: mkfs-pdxb.sh <image-path> [--force]
#   An existing image is reformatted in place; --force recreates the backing file first.
# Env:   PDXB_IMAGE_SIZE_MIB (default 64), PDXB_UUID (32 hex), PDXB_SIG_KEY (ML-DSA-65 private key;
#        unset writes an unsigned superblock).
# Exit:  0 ok, 2 bad arguments, 3 mkfs-pdxb not built, else the binary's status.
set -euo pipefail

usage() { sed -n '5,9p' "$0" | sed 's/^# \{0,1\}//'; }

IMAGE_PATH="" FORCE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --force)   FORCE=1; shift ;;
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

MKFS_BIN="$(git rev-parse --show-toplevel)/build/tools/mkfs-pdxb"
if [[ ! -x "$MKFS_BIN" ]]; then
  echo "mkfs-pdxb.sh: ${MKFS_BIN} not built; run 'bash tools/build.sh'" >&2
  exit 3
fi

mkdir -p -- "$(dirname -- "$IMAGE_PATH")"
[[ ${FORCE} -eq 1 ]] && rm -f -- "$IMAGE_PATH"
[[ -f "$IMAGE_PATH" ]] || dd if=/dev/zero of="$IMAGE_PATH" bs=1M count="$SIZE_MIB" status=none

MKFS_ARGS=(--file "$IMAGE_PATH" --size-mib "$SIZE_MIB")
[[ -n "${PDXB_UUID:-}" ]] && MKFS_ARGS+=(--uuid "$PDXB_UUID")
[[ -n "${PDXB_SIG_KEY:-}" ]] && MKFS_ARGS+=(--sig-key "$PDXB_SIG_KEY")
"$MKFS_BIN" "${MKFS_ARGS[@]}"
echo "MKFS PDXB WRAPPER OK"
