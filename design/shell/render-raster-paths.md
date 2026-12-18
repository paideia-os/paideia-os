# Raster output paths: Sixel fallback, inline plots, kitty-probe (R129.M6-M8)

Issues: #2609 (M6), #2610 (M7), #2611 (M8). Umbrella #2478.

## Where the code is

The issues name a satellite `libpdx-kitty-gfx`; none exists. R129.M1-M5 landed as kernel modules in
`src/kernel/core/term/` that write straight to the UART. M6-M8 live in `tools/user/libpdx-pds-parser/src/`
beside the R229.M9 dispatcher (`renderer.pdx`), because they write into a caller's buffer and need no
kernel privilege:

| Module | Role |
|---|---|
| `render_buf.pdx` | bounded writer: bytes, decimal, padded base64; counts past capacity so the caller learns the size it needed |
| `kitty_tx.pdx` | Kitty APC commands: chunked transmit, place, delete, query |
| `png_enc.pdx` | RGBA8 PNG: stored deflate blocks, Adler-32, CRC-32 |
| `sixel.pdx` | Sixel encoder over a fixed 6x6x6 palette |
| `chart.pdx` | sparkline, and line or bar raster charts |
| `kitty_probe.pdx` | emits every Kitty command above and re-parses the stream |

`renderer.pdx` routes `_rd_render_raster` and `_rd_render_chart` by its capability record: Kitty, else
Sixel when `RD_CAP_FLAG_SIXEL` is set, else text (an `[image WxH]` placeholder, or a sparkline).

## Why these choices

- **Stored deflate, not compression.** A correct PNG needs only zlib framing; stored blocks keep the encoder
  a short leaf with no tables, and the size is a closed form, so callers size buffers exactly. Kitty also
  accepts raw RGBA (`f=32`), which the raster route uses; PNG is for charts, where it is the portable form.
- **Fixed 216-colour Sixel palette.** Quantising per channel (`level = v*6 >> 8`) needs no colour search and
  no per-image state, and decodes identically everywhere. Only used colours are defined.
- **Silent Kitty commands.** Nothing here reads the tty, so every command carrying an id sends `q=2`; a reply
  would otherwise arrive as shell input. Id-less transmits get no reply anyway.
- **Re-read, not echo.** `kitty-probe` cannot see a terminal's answer, so it checks the property it controls:
  the bytes it wrote parse as well-formed APCs, each feature recognised once, and chunk chains closed.

## kitty-probe

`/bin/kitty-probe` is the user image `src/user/kprobe.pdx`, seeded by `rootfs_seed.pdx`. It links the modules
above as object set `pds-render`, a row of `tools/build/user-sat-sets.tsv`; a change to one of them rebuilds
the image and is kernel-affecting for `tools/build.sh`. Smoke mode `boot_r129_kitty_probe`.

## Tests

- L1 `tests/test_render_codecs.pdx` (byte-exact goldens) and `tests/render/test_render_routes.pdx`
  (needs `--src` for libpdx-unicode-tables, since `renderer.pdx` links `width_pass`).
- L2 `tools/l2/tests/render_codecs.rs`: miniz_oxide inflate, crc32fast, base64, and Rust Sixel, APC and
  chart references.
