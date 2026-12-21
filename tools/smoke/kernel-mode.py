#!/usr/bin/env python3
"""Read or set a kernel image's build mode, the .data qword _kernel_build_mode (design/kernel/boot-presentation.md).

usage: kernel-mode.py mode KERNEL           print test or release
       kernel-mode.py release KERNEL OUT    write KERNEL with the qword set to release, atomically, to OUT
Exit 2 on a usage error or when KERNEL holds no such qword. Retires with the variable (image-split.md slice 8).
"""
import os
import struct
import sys
import tempfile

SYMBOL = b"_kernel_build_mode"
MODES = ("test", "release")  # the qword's values, in order
SHT_PROGBITS, SHT_SYMTAB = 1, 2


def qword_offset(data):
    """File offset of SYMBOL's 8 initialised bytes."""
    if data[:5] != b"\x7fELF\x02":
        raise ValueError("not an ELF64 file")
    (shoff,) = struct.unpack_from("<Q", data, 0x28)
    shentsize, shnum = struct.unpack_from("<HH", data, 0x3A)
    shdrs = [struct.unpack_from("<IIQQQQIIQQ", data, shoff + i * shentsize) for i in range(shnum)]
    for symtab in (h for h in shdrs if h[1] == SHT_SYMTAB):
        strtab = shdrs[symtab[6]][4]
        syms = data[symtab[4]:symtab[4] + symtab[5]]
        for name, _, _, shndx, value, size in struct.iter_unpack("<IBBHQQ", syms):
            if data[strtab + name:strtab + name + len(SYMBOL) + 1] != SYMBOL + b"\0":
                continue
            if size != 8 or not 0 < shndx < shnum or shdrs[shndx][1] != SHT_PROGBITS:
                raise ValueError(f"{SYMBOL.decode()} is not an initialised qword")
            _, _, _, addr, offset, *_ = shdrs[shndx]
            return offset + value - addr
    raise ValueError(f"no {SYMBOL.decode()} symbol")


def main(argv):
    if not ((len(argv) == 3 and argv[1] == "mode") or (len(argv) == 4 and argv[1] == "release")):
        print(__doc__.strip(), file=sys.stderr)
        return 2
    kernel = argv[2]
    try:
        with open(kernel, "rb") as f:
            data = bytearray(f.read())
        off = qword_offset(data)
        (value,) = struct.unpack_from("<Q", data, off)
        if value >= len(MODES):
            raise ValueError(f"{SYMBOL.decode()} holds {value}, not a build mode")
        if argv[1] == "mode":
            print(MODES[value])
            return 0
        struct.pack_into("<Q", data, off, MODES.index("release"))
        out_dir = os.path.dirname(os.path.abspath(argv[3]))
        os.makedirs(out_dir, exist_ok=True)
        # A rename, so a concurrent run of the same mode never boots a half-written image.
        fd, tmp = tempfile.mkstemp(dir=out_dir, prefix=".kernel-mode-")
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        os.replace(tmp, argv[3])
        return 0
    except (OSError, ValueError, struct.error, IndexError) as e:
        print(f"kernel-mode: {kernel}: {e}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
