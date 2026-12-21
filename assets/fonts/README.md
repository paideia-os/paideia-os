# Console font

The kernel console font (`src/kernel/core/drivers/fb_font.pdx`) is two generated files; do not edit them:

    bash tools/lib/gen-console-font.sh glyphs  > assets/fonts/vga8x16.bin
    bash tools/lib/gen-console-font.sh unicode > assets/fonts/vga8x16-unicode.bin

`tools/gates/rules/generated.tsv` fails the build while either differs from that output.

`vga8x16.bin` holds the face's 512 glyphs in its own order, seven of them replaced by the overlay below.
`vga8x16-unicode.bin` maps a code point to a glyph through the face's Unicode table; code points it lacks map to its
replacement glyph. The C0 controls and DEL map to their CP437 pictures, as those bytes drew before the console decoded
UTF-8.

## Overlay

The face lacks U+2581..U+2587, the lower block elements that pds charts draw as bar levels. `gen-console-font.sh`
draws them; they are generated, not vendored, and `Uni2-VGA16.psf.gz` is left as it came. Each takes a slot whose
bitmap repeats an earlier glyph's, and that slot's code points map to the earlier glyph, so they draw as before.

## Source

`Uni2-VGA16.psf.gz` is console-setup's font of that name, byte for byte (Ubuntu `console-setup-linux`
1.226ubuntu1.1, `/usr/share/consolefonts/`, sha256 `4ba3319ee6d5ee41b00fa17ff4abb559614bf887f28a95a7728ffd0eb28905f8`).
console-setup builds its VGA16 fonts from the BDF faces `u_vga16_fix`, `u_vga16`, `legacy16c`, `legacy16k` and
`legacy16a` (its `Fonts/Makefile`). The face draws double-line box characters with the single-line glyphs.

## Licence

console-setup's copyright file: "All console fonts are public domain by nature." Of the BDF sources, `legacy16*` are
public domain (generated from console fonts). `u_vga16` carries this notice:

> Copyright © 2000, 2001 by Dmitry Bolkhovityanov. All Rights Reserved.
>
> Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
> documentation files (the "Software"), to deal in the Software without restriction, including without limitation the
> rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit
> persons to whom the Software is furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all copies or substantial portions of the
> Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
> WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE XFREE86
> PROJECT BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
> ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
>
> Except as contained in this notice, the name of Dmitry Bolkhovityanov shall not be used in advertising or otherwise
> to promote the sale, use or other dealings in this Software without prior written authorization from the Dmitry
> Bolkhovityanov.
