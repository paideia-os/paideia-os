#!/usr/bin/env python3
# Formats a scratch image with tools/image/mkfs-pdxb.sh and checks its superblock against the PDXB
# contract (design/filesystem/volume-fs-substrate.md §2.1), reading every constant from the kernel's
# superblock_fmt.pdx. A second run must give the same bytes. Run by tools/build.sh; fails closed.
import os
import re
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

REPO_ROOT = Path(subprocess.run(["git", "rev-parse", "--show-toplevel"], cwd=Path(__file__).resolve().parent,
                                check=True, capture_output=True, text=True).stdout.strip())
MKFS = REPO_ROOT / "tools" / "image" / "mkfs-pdxb.sh"
MKFS_BIN = REPO_ROOT / "build" / "tools" / "mkfs-pdxb"
FMT = REPO_ROOT / "src" / "kernel" / "core" / "fs" / "pdxfs" / "superblock_fmt.pdx"
ITABLE = REPO_ROOT / "src" / "kernel" / "core" / "fs" / "pdxfs" / "inode_table.pdx"
SIG_KEY = REPO_ROOT / "tests" / "qemu" / "keys" / "pdxb-dev.mldsa65.priv"
SIZE_MIB = 8
REGIONS = ("ITABLE", "ALLOC", "JOURNAL", "SCRATCH", "DATA")

failures: list[str] = []


def fail(field: str, message: str) -> None:
    failures.append(f"FAIL {field}: {message}")


K = {m[1]: int(m[2], 0) for m in re.finditer(r"pub let (PDXB_SB_\w+)\s*:\s*u64\s*=\s*(0x[0-9A-Fa-f]+|\d+)",
                                             FMT.read_text())}


INODE = {m[1]: int(m[2], 0) for m in re.finditer(r"pub let (INODE_ROOT\w*|ITABLE_ROW_BYTES)\s*:\s*u64\s*=\s*(0x[0-9A-Fa-f]+|\d+)",
                                                 ITABLE.read_text())}


def field(name: str, fmt: str, sb: bytes) -> int:
    return struct.unpack_from(fmt, sb, K[f"PDXB_SB_{name}_OFFSET"])[0]


def span(sb: bytes, name: str) -> bytes:
    off = K[f"PDXB_SB_{name}_OFFSET"]
    return sb[off:off + K[f"PDXB_SB_{name}_LEN"]]


def mkfs(workdir: str, uuid: str | None = None) -> bytes:
    image = Path(workdir) / "scratch.img"
    env = {k: v for k, v in os.environ.items() if k != "PDXB_UUID"}  # exercise the derived UUID
    env.update(PDXB_IMAGE_SIZE_MIB=str(SIZE_MIB), PDXB_SIG_KEY=str(SIG_KEY))
    if uuid is not None:
        env["PDXB_UUID"] = uuid
    proc = subprocess.run(["bash", str(MKFS), str(image)], cwd=REPO_ROOT, env=env, capture_output=True, text=True)
    if proc.returncode != 0:
        print(f"FAIL wrapper: {MKFS.relative_to(REPO_ROOT)} exited {proc.returncode}\n{proc.stderr}", end="")
        sys.exit(1)
    return image.read_bytes()


def mkfs_bin(workdir: str, *args: str) -> tuple[subprocess.CompletedProcess, Path]:
    image = Path(workdir) / "direct.img"
    image.unlink(missing_ok=True)
    proc = subprocess.run([str(MKFS_BIN), "--file", str(image), "--size-mib", str(SIZE_MIB), *args],
                          cwd=REPO_ROOT, capture_output=True, text=True)
    return proc, image


def uuid_of(sb: bytes) -> bytes:
    return sb[K["PDXB_SB_UUID_OFFSET"]:K["PDXB_SB_UUID_OFFSET"] + 16]


def expected_flags(args: tuple[str, ...]) -> int:
    # Only bits an option asks for: mkfs-pdxb has none for quota or encryption.
    root = K["PDXB_SB_FLAG_ROOT_VOLUME"] if "--set-root-flag" in args else 0
    return K["PDXB_SB_FLAG_CLEAN_UNMOUNT"] | root


with tempfile.TemporaryDirectory(prefix="mkfs-pdxb-a-") as a, tempfile.TemporaryDirectory(prefix="mkfs-pdxb-b-") as b:
    image, again = mkfs(a), mkfs(b)
    # Already v4-shaped, so the wrapper passes it through unchanged and mkfs-pdxb must stamp it.
    given = "0123456789ab4def8123456789abcdef"
    if uuid_of(mkfs(b, given)) != bytes.fromhex(given):
        fail("uuid", "PDXB_UUID did not reach the superblock verbatim")
    for value in ("00112233-4455-6677-8899-AABBCCDDEEFF", "00112233445566778899aabbccddeeff"):
        proc, direct = mkfs_bin(a, "--uuid", value, "--set-root-flag")
        if proc.returncode != 0:
            fail("uuid", f"--uuid {value} exited {proc.returncode}")
            continue
        sb_direct = direct.read_bytes()
        if uuid_of(sb_direct) != bytes.fromhex(value.replace("-", "")):
            fail("uuid", f"--uuid {value} stamped {uuid_of(sb_direct).hex()}")
        if (got := field("FLAGS", "<I", sb_direct)) != (want := expected_flags(("--set-root-flag",))):
            fail("flags", f"--set-root-flag gave {got:#x}, expected {want:#x}")
    # Wrong length, a 33rd digit, bad digits, misplaced or doubled dashes, trailing text, an over-long tail.
    malformed = ("00112233445566778899aabbccddeefg", "00112233-4455-6677-8899aabbccddeeff", "0011", "",
                 "00112233445566778899aabbccddeeff0", "00112233-4455-6677-8899-AABBCCDDEEFF0",
                 "0011223-34455-6677-8899-AABBCCDDEEFF", "00112233--455-6677-8899-AABBCCDDEEFF",
                 "00112233-4455-6677-8899-AABBCCDDEEF-", "0x112233445566778899aabbccddeeff00",
                 " 0112233445566778899aabbccddeeff00", "00112233445566778899aabbccddeeff" + "0" * 200)
    for value in malformed:
        proc, direct = mkfs_bin(a, "--uuid", value)
        if proc.returncode != 2 or "UUID PARSE ERROR" not in proc.stderr or direct.exists():
            fail("uuid", f"malformed --uuid {value!r} not refused (exit {proc.returncode})")
sb = image[:K["PDXB_SB_SIZE"]]

if image != again:
    fail("reproducible", "two runs on the same tree gave different images")
if len(image) != SIZE_MIB << 20:
    fail("image_size", f"{len(image)} bytes, expected {SIZE_MIB << 20}")
for name, want in (("MAGIC", K["PDXB_SB_MAGIC"]), ("VERSION", K["PDXB_SB_VERSION"]),
                   ("BLOCK_SIZE", K["PDXB_SB_BLOCK_SIZE"])):
    if (got := field(name, "<I", sb)) != want:
        fail(name.lower(), f"got {got:#x}, expected {want:#x}")

uuid = uuid_of(sb)
if not any(uuid):
    fail("uuid", "all zero; mkfs must assign one")
elif uuid[6] >> 4 != 4 or uuid[8] >> 6 != 0b10:
    fail("uuid", f"{uuid.hex()} lacks the RFC 4122 v4 version/variant bits")

if (flags := field("FLAGS", "<I", sb)) != (want := expected_flags(())):
    fail("flags", f"{flags:#x}, expected exactly {want:#x} for the wrapper's options")

total = field("TOTAL_BLOCKS", "<Q", sb)
if total != (SIZE_MIB << 20) // K["PDXB_SB_BLOCK_SIZE"]:
    fail("total_blocks", f"got {total} for a {SIZE_MIB} MiB image")
extents = sorted((field(f"{r}_LBA", "<Q", sb), field(f"{r}_BCOUNT", "<Q", sb), r) for r in REGIONS)
for lba, count, name in extents:
    if lba < 1 or count < 1 or lba + count > total:
        fail(name.lower(), f"lba={lba} bcount={count} outside blocks [1, {total})")
for (lba, count, name), (next_lba, _, next_name) in zip(extents, extents[1:]):
    if lba + count > next_lba:
        fail("regions", f"{name.lower()} overlaps {next_name.lower()}")

if (root := field("ROOT_INODE", "<Q", sb)) != K["PDXB_SB_ROOT_INODE_DEFAULT"]:
    fail("root_inode", f"got {root}, expected {K['PDXB_SB_ROOT_INODE_DEFAULT']}")
# Inode 1 is the empty root directory the superblock names (inode_table.pdx inode_root_row_fill).
row_bytes = INODE["ITABLE_ROW_BYTES"]
row_at = field("ITABLE_LBA", "<Q", sb) * K["PDXB_SB_BLOCK_SIZE"] + root * row_bytes
header, inode_no, byte_len, _, _, refcount, extent0 = struct.unpack_from("<7Q", image, row_at)
if (header, inode_no, byte_len, refcount, extent0) != (INODE["INODE_ROOT_DIR_HEADER"], INODE["INODE_ROOT"], 0, 1, 0) \
        or any(image[row_at + 56:row_at + row_bytes]):
    fail("root_inode_row", f"header={header:#x} inode_no={inode_no} refcount={refcount}; not an empty root directory")
if field("SNAP_HEAD", "<Q", sb) != 0:
    fail("snap_head", "non-zero at mkfs")
if any(span(sb, "RESERVED")):
    fail("_reserved", "non-zero bytes; mount refuses them")
# An all-zero signature is the unsigned dev image; a signature must name its signer.
if any(span(sb, "SIG")) and not any(span(sb, "SIG_KEY_HASH")):
    fail("sig", "signature present but sig_key_hash is all zero")

if failures:
    print("\n".join(failures))
    sys.exit(1)
print("MKFS PDXB LAYOUT OK")
