#!/usr/bin/env bash
# Builds the PdxFS-lite v0 boot rootfs (design/filesystem/pdxfs-lite-format.md) that mkimage.sh puts
# on the ESP: /etc/hello and /bin/sh. Run by tools/image/mkimage.sh.
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: tools/image/mkfs-pdxfs-lite.sh --output <file> --shell-elf <file> --uuid <hex> [--size <mb>]

  --shell-elf <file>    ELF installed as /bin/sh.
  --uuid <hex>          32 hex chars, dashes optional. A fixed UUID keeps the image reproducible.
  --size <mb>           Image size in MiB (default 128).
USAGE
}

OUT_PATH="" SIZE_MB=128 UUID_HEX="" SHELL_ELF=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --output)     OUT_PATH="${2:?}"; shift 2 ;;
    --size)       SIZE_MB="${2:?}"; shift 2 ;;
    --uuid)       UUID_HEX="${2:?}"; shift 2 ;;
    --shell-elf)  SHELL_ELF="${2:?}"; shift 2 ;;
    -h|--help)    usage; exit 0 ;;
    *) echo "mkfs-pdxfs-lite: unknown argument: $1" >&2; usage >&2; exit 1 ;;
  esac
done

fail() { echo "mkfs-pdxfs-lite: $*" >&2; exit 1; }
[[ -n "$OUT_PATH" && -n "$SHELL_ELF" && -n "$UUID_HEX" ]] || fail "--output, --shell-elf and --uuid are required"
[[ "$SIZE_MB" =~ ^[0-9]+$ ]] && (( SIZE_MB >= 1 )) || fail "--size must be a positive integer (MiB)"
UUID_HEX="${UUID_HEX//-/}"
[[ "$UUID_HEX" =~ ^[0-9a-fA-F]{32}$ ]] || fail "--uuid must be 32 hex chars (dashes optional)"
[[ -d "$(dirname -- "$OUT_PATH")" ]] || fail "output directory does not exist: $(dirname -- "$OUT_PATH")"
[[ -f "$SHELL_ELF" ]] || fail "shell ELF not found: $SHELL_ELF"

python3 - "$OUT_PATH" "$SIZE_MB" "$UUID_HEX" "$SHELL_ELF" <<'PY'
import struct, sys

# Layout constants mirror src/kernel/core/fs/pdxfs_lite/{superblock,inode,readdir}.pdx.
BS = 4096
SB_MAGIC, SB_VERSION = 0x4C584450, 1            # "PDXL"
ITABLE_LBA, ITABLE_BCOUNT = 1, 8                # 256 inodes
EA_LBA, EA_BCOUNT = 9, 1                        # extent bitmap
FIRST_DATA_LBA = 10
ROOT_INO = 1
IN_SIZE, IN_EXTENTS = 128, 8
DENT_SIZE, DENT_NAME_MAX = 256, 240
TYPE_REG, TYPE_DIR = 0x1, 0x2                   # mode top nibble
DT_REG, DT_DIR = 1, 2                           # dirent type byte
HASH_INIT, HASH_MIX = 0xCBF29CE484222325, 0x9E3779B97F4A7C15
M64 = (1 << 64) - 1

out_path, size_mb, uuid_hex, shell_path = sys.argv[1:5]
HELLO = b"hello from paideia\n"
image_bytes = int(size_mb) << 20

def checksum(ino):
    # inode.pdx inode_checksum: rot-left-5 mix over the 31 u32 words before the checksum field.
    acc = HASH_INIT
    for (w,) in struct.iter_unpack("<I", ino[:124]):
        acc ^= w
        acc = ((acc << 5) | (acc >> 59)) & M64
        acc = (acc + HASH_MIX) & M64
    return acc & 0xFFFFFFFF

def runs(lbas):
    # read.pdx extent_translate: each slot is a {start_lba u32, len_lba u32} run.
    out = []
    for lba in lbas:
        if out and out[-1][0] + out[-1][1] == lba:
            out[-1][1] += 1
        else:
            out.append([lba, 1])
    return out

def inode(type_nibble, perm, size, lbas, links):
    extents = runs(lbas)
    if len(extents) > IN_EXTENTS:
        sys.exit(f"mkfs-pdxfs-lite: file needs {len(extents)} runs; v0 inline extents hold {IN_EXTENTS}")
    ino = bytearray(IN_SIZE)
    struct.pack_into("<HHHxxQ", ino, 0, (type_nibble << 12) | perm, 0, 0, size)
    for i, (start, count) in enumerate(extents):
        struct.pack_into("<II", ino, 40 + 8 * i, start, count)
    struct.pack_into("<H", ino, 112, links)
    struct.pack_into("<I", ino, 124, checksum(ino))
    return bytes(ino)

def dir_block(entries):
    buf = bytearray(BS)
    for i, (ino, name, kind) in enumerate(entries):
        assert 1 <= len(name) <= DENT_NAME_MAX
        struct.pack_into("<QHB", buf, i * DENT_SIZE, ino, len(name), kind)
        buf[i * DENT_SIZE + 16:i * DENT_SIZE + 16 + len(name)] = name.encode("ascii")
    return bytes(buf)

def padded(data):
    return [data[i:i + BS].ljust(BS, b"\0") for i in range(0, len(data), BS)]

# Superblock. sig[3400] at +696 stays zero: the kernel's dev-key bypass accepts it.
sb = bytearray(BS)
uuid = bytearray.fromhex(uuid_hex)
uuid[6] = 0x40 | (uuid[6] & 0x0F)               # RFC 4122 v4
uuid[8] = 0x80 | (uuid[8] & 0x3F)               # RFC 4122 variant
struct.pack_into("<II16sI", sb, 0, SB_MAGIC, SB_VERSION, bytes(uuid), BS)
struct.pack_into("<QQQQQ", sb, 32, ITABLE_LBA, ITABLE_BCOUNT, EA_LBA, EA_BCOUNT, ROOT_INO)

shell = open(shell_path, "rb").read()
root_lba, etc_lba, hello_lba, bin_lba = range(FIRST_DATA_LBA, FIRST_DATA_LBA + 4)
shell_blocks = padded(shell)
shell_lbas = list(range(bin_lba + 1, bin_lba + 1 + len(shell_blocks)))
# Root carries no "."/".." (format §2.5.2); other directories do (§2.5.1).
blocks = {                                       # lba -> 4 KiB block
    root_lba: dir_block([(2, "etc", DT_DIR), (4, "bin", DT_DIR)]),
    etc_lba: dir_block([(2, ".", DT_DIR), (1, "..", DT_DIR), (3, "hello", DT_REG)]),
    hello_lba: HELLO.ljust(BS, b"\0"),
    bin_lba: dir_block([(4, ".", DT_DIR), (1, "..", DT_DIR), (5, "sh", DT_REG)]),
    **dict(zip(shell_lbas, shell_blocks)),
}
inodes = {                                       # inode slot -> 128 B inode
    ROOT_INO: inode(TYPE_DIR, 0o755, 2 * DENT_SIZE, [root_lba], 2),
    2: inode(TYPE_DIR, 0o755, 3 * DENT_SIZE, [etc_lba], 2),
    3: inode(TYPE_REG, 0o644, len(HELLO), [hello_lba], 1),
    4: inode(TYPE_DIR, 0o755, 3 * DENT_SIZE, [bin_lba], 2),
    5: inode(TYPE_REG, 0o755, len(shell), shell_lbas, 1),
}

itable = bytearray(ITABLE_BCOUNT * BS)          # slot 0 stays zero: invalid-inode sentinel
for slot, ino in inodes.items():
    itable[slot * IN_SIZE:(slot + 1) * IN_SIZE] = ino

bitmap = bytearray(EA_BCOUNT * BS)              # bit i = block i allocated
for lba in list(range(FIRST_DATA_LBA)) + list(blocks):
    bitmap[lba // 8] |= 1 << (lba & 7)

if (max(blocks) + 1) * BS > image_bytes:
    sys.exit(f"mkfs-pdxfs-lite: --size {size_mb} MiB cannot hold the seeded files")
with open(out_path, "wb") as f:
    f.write(sb + itable + bitmap)
    for lba, blk in sorted(blocks.items()):
        f.seek(lba * BS)
        f.write(blk)
    f.truncate(image_bytes)                     # sparse zero tail
print(f"mkfs-pdxfs-lite: wrote {out_path} ({size_mb} MiB, /bin/sh {len(shell)} B)", file=sys.stderr)
PY
