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
FMT = REPO_ROOT / "src" / "kernel" / "core" / "fs" / "pdxfs" / "superblock_fmt.pdx"
SIG_KEY = REPO_ROOT / "tests" / "qemu" / "keys" / "pdxb-dev.mldsa65.priv"
SIZE_MIB = 8
REGIONS = ("ITABLE", "ALLOC", "JOURNAL", "DATA")

failures: list[str] = []


def fail(field: str, message: str) -> None:
    failures.append(f"FAIL {field}: {message}")


K = {m[1]: int(m[2], 0) for m in re.finditer(r"pub let (PDXB_SB_\w+)\s*:\s*u64\s*=\s*(0x[0-9A-Fa-f]+|\d+)",
                                             FMT.read_text())}


def field(name: str, fmt: str, sb: bytes) -> int:
    return struct.unpack_from(fmt, sb, K[f"PDXB_SB_{name}_OFFSET"])[0]


def span(sb: bytes, name: str) -> bytes:
    off = K[f"PDXB_SB_{name}_OFFSET"]
    return sb[off:off + K[f"PDXB_SB_{name}_LEN"]]


def mkfs(workdir: str) -> bytes:
    image = Path(workdir) / "scratch.img"
    env = {k: v for k, v in os.environ.items() if k != "PDXB_UUID"}  # exercise the derived UUID
    env.update(PDXB_IMAGE_SIZE_MIB=str(SIZE_MIB), PDXB_SIG_KEY=str(SIG_KEY))
    proc = subprocess.run(["bash", str(MKFS), str(image)], cwd=REPO_ROOT, env=env, capture_output=True, text=True)
    if proc.returncode != 0:
        print(f"FAIL wrapper: {MKFS.relative_to(REPO_ROOT)} exited {proc.returncode}\n{proc.stderr}", end="")
        sys.exit(1)
    return image.read_bytes()


with tempfile.TemporaryDirectory(prefix="mkfs-pdxb-a-") as a, tempfile.TemporaryDirectory(prefix="mkfs-pdxb-b-") as b:
    image, again = mkfs(a), mkfs(b)
sb = image[:K["PDXB_SB_SIZE"]]

if image != again:
    fail("reproducible", "two runs on the same tree gave different images")
if len(image) != SIZE_MIB << 20:
    fail("image_size", f"{len(image)} bytes, expected {SIZE_MIB << 20}")
for name, want in (("MAGIC", K["PDXB_SB_MAGIC"]), ("VERSION", K["PDXB_SB_VERSION"]),
                   ("BLOCK_SIZE", K["PDXB_SB_BLOCK_SIZE"])):
    if (got := field(name, "<I", sb)) != want:
        fail(name.lower(), f"got {got:#x}, expected {want:#x}")

uuid = sb[K["PDXB_SB_UUID_OFFSET"]:K["PDXB_SB_UUID_OFFSET"] + 16]
if not any(uuid):
    fail("uuid", "all zero; mkfs must assign one")
elif uuid[6] >> 4 != 4 or uuid[8] >> 6 != 0b10:
    fail("uuid", f"{uuid.hex()} lacks the RFC 4122 v4 version/variant bits")

defined = sum(v for k, v in K.items() if k.startswith("PDXB_SB_FLAG_"))
if (flags := field("FLAGS", "<I", sb)) & ~defined:
    fail("flags", f"{flags:#x} sets bits outside the defined {defined:#x}")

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
