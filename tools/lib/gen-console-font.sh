#!/usr/bin/env bash
# The kernel console font (src/kernel/core/drivers/fb_font.pdx), from the vendored PSF1 face and an overlay of glyphs
# it lacks; assets/fonts/README.md.
# Usage: bash tools/lib/gen-console-font.sh glyphs  > assets/fonts/vga8x16.bin
#        bash tools/lib/gen-console-font.sh unicode > assets/fonts/vga8x16-unicode.bin
# tools/gates/rules/generated.tsv fails the build while a checked-in file differs from this output.
set -euo pipefail
cd "$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"

python3 -I -c '
import gzip, struct, sys

ROWS, GLYPHS, PAGE = 16, 512, 64
d = gzip.open(sys.argv[1]).read()
if d[:2] != b"\x36\x04" or d[3] != ROWS or d[2] & 0x03 != 0x03:
    sys.exit("gen-console-font: not a 512-glyph PSF1 8x16 font with a Unicode table")
if sys.argv[2] not in ("glyphs", "unicode"):
    sys.exit("gen-console-font: glyphs or unicode")
glyphs = [d[4 + g * ROWS:4 + (g + 1) * ROWS] for g in range(GLYPHS)]

# Each glyph lists its code points, then 0xFFFE-led sequences (unused here), then 0xFFFF.
of, i = {}, 4 + GLYPHS * ROWS
for g in range(GLYPHS):
    seq = False
    while (u := d[i] | d[i + 1] << 8) != 0xFFFF:
        seq |= u == 0xFFFE
        if not seq:
            of.setdefault(u, g)
        i += 2
    i += 2

# Overlay: U+2581..U+2587, n/8 of the cell inked from the bottom, for pds charts. Every slot has code points, so each
# takes a slot whose bitmap repeats an earlier glyph, and the code points of that slot move to the earlier glyph.
first = {}
spare = [g for g in range(GLYPHS) if first.setdefault(glyphs[g], g) != g]
if len(spare) < 7:
    sys.exit("gen-console-font: fewer than 7 duplicate glyph slots for the U+2581..U+2587 overlay")
for n, s in enumerate(spare[:7], 1):
    of.update((u, first[glyphs[s]]) for u, g in list(of.items()) if g == s)
    glyphs[s] = bytes(ROWS - 2 * n) + b"\xff" * (2 * n)
    of[0x2580 + n] = s
if sys.argv[2] == "glyphs":
    sys.stdout.buffer.write(b"".join(glyphs))
    sys.exit()

if 0xFFFD not in of:
    sys.exit("gen-console-font: the face has no U+FFFD replacement glyph")
rep = of[0xFFFD]
if any(of.get(c) != c for c in range(0x20, 0x7F)):
    sys.exit("gen-console-font: printable ASCII must be glyphs 0x20..0x7E (fb_console.pdx FB_CELL_DEFAULT)")

# The C0 controls and DEL draw their CP437 pictures, as these bytes did before the console decoded UTF-8; NUL is blank.
low = "\u263a\u263b\u2665\u2666\u2663\u2660\u2022\u25d8\u25cb\u25d9\u2642\u2640\u266a\u266b\u263c" \
      "\u25ba\u25c4\u2195\u203c\u00b6\u00a7\u25ac\u21a8\u2191\u2193\u2192\u2190\u221f\u2194\u25b2\u25bc"
for c, u in enumerate([0x20] + [ord(x) for x in low]):
    of[c] = of.get(u, rep)
of[0x7F] = of.get(0x2302, rep)

# Byte k of the first 1024 names the page of code points 64k..64k+63, a row of 64 u16 glyphs after them.
# Page 0 is all replacement glyphs.
pages, top = [[rep] * PAGE], bytearray()
for k in range(0x10000 // PAGE):
    p = [of.get(k * PAGE + j, rep) for j in range(PAGE)]
    if p not in pages:
        pages.append(p)
    top.append(pages.index(p))
if len(pages) > 256:
    sys.exit("gen-console-font: more than 256 pages")
sys.stdout.buffer.write(bytes(top) + b"".join(struct.pack("<64H", *p) for p in pages))
' assets/fonts/Uni2-VGA16.psf.gz "${1:?usage: gen-console-font.sh glyphs|unicode}"
