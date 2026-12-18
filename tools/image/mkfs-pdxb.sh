#!/usr/bin/env bash
# Creates a PDXB volume image by running build/tools/mkfs-pdxb on a zero-filled backing file
# (design/tooling/volume-lifecycle-mechanism.md §3.1). Run by tools/run-smoke.sh --with-disk and
# tests/tools/test-mkfs-pdxb.py.
#
# Usage: mkfs-pdxb.sh <image-path> [--force]
#   An existing image is reformatted in place; --force recreates the backing file first.
# Env:   PDXB_IMAGE_SIZE_MIB (default 64), PDXB_SIG_KEY (ML-DSA-65 private key; unset writes an unsigned
#        superblock), PDXB_UUID (32 hex; default derived from SOURCE_DATE_EPOCH and the image name).
# Exit:  0 ok, 2 bad arguments, 3 mkfs-pdxb not built, else the binary's status.
set -euo pipefail

usage() { sed -n '6,10p' "$0" | sed 's/^# \{0,1\}//'; }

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
"$MKFS_BIN" "${MKFS_ARGS[@]}"
# mkfs-pdxb still ignores --uuid (a stub in its argument parser): stamp the field while it is zero.
# The superblock is unsigned, so no signature covers it yet.
if [[ "$(od -An -tx1 -j8 -N16 -- "$IMAGE_PATH" | tr -d ' \n')" =~ ^0+$ ]]; then
  printf '%b' "$(sed 's/../\\x&/g' <<<"$UUID_HEX")" | dd of="$IMAGE_PATH" bs=1 seek=8 conv=notrunc status=none
fi
echo "MKFS PDXB WRAPPER OK"
