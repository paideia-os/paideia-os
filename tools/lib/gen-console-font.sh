#!/usr/bin/env bash
# Regenerate the kernel console font (256 glyphs, CP437 order) from the vendored PSF1 face; assets/fonts/README.md.
# Usage: bash tools/lib/gen-console-font.sh > assets/fonts/vga8x16.bin
# tools/gates/rules/generated.tsv fails the build while the checked-in font differs from this output.
set -euo pipefail
cd "$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"

python3 -I -c '
import gzip, sys

ROWS = 16
d = gzip.open(sys.argv[1]).read()
if d[:2] != b"\x36\x04" or d[3] != ROWS or not d[2] & 0x02:
    sys.exit("gen-console-font: not a PSF1 8x16 font with a Unicode table")
n = 512 if d[2] & 0x01 else 256
glyph = [d[4 + g * ROWS:4 + (g + 1) * ROWS] for g in range(n)]

# Each glyph lists its code points, then 0xFFFE-led sequences (unused here), then 0xFFFF.
of, i = {}, 4 + n * ROWS
for g in range(n):
    seq = False
    while (u := d[i] | d[i + 1] << 8) != 0xFFFF:
        seq |= u == 0xFFFE
        if not seq:
            of.setdefault(u, g)
        i += 2
    i += 2

# CP437 draws the C0 controls and DEL as symbols; Python decodes them as controls.
low = "\u263a\u263b\u2665\u2666\u2663\u2660\u2022\u25d8\u25cb\u25d9\u2642\u2640\u266a\u266b\u263c" \
      "\u25ba\u25c4\u2195\u203c\u00b6\u00a7\u25ac\u21a8\u2191\u2193\u2192\u2190\u221f\u2194\u25b2\u25bc"
cp437 = [None] + [ord(c) for c in low] + list(range(0x20, 0x7F)) + [0x2302] \
        + [ord(bytes([b]).decode("cp437")) for b in range(0x80, 0x100)]

# A code point the face lacks shows its replacement glyph, so the byte stays visible; 0x00 is blank.
out = bytearray(ROWS)
for u in cp437[1:]:
    out += glyph[of.get(u, of[0xFFFD])]
sys.stdout.buffer.write(out)
' assets/fonts/Lat15-VGA16.psf.gz
