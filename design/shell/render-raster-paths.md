# Raster output paths: Sixel fallback, inline plots, kitty-probe (R129.M6-M8)

**Status:** Landed — 2c5f6f09, smoke `boot_r129_kitty_probe`

Issues: #2609 (M6), #2610 (M7), #2611 (M8). Umbrella #2478.

## Where the code is

The issues name a satellite `libpdx-kitty-gfx`; none exists. R129.M1-M5 landed as kernel modules in
`src/kernel/core/term/` that write straight to the UART. M6-M8 live in `tools/user/libpdx-pds-parser/src/`
beside the R229.M9 dispatcher (`renderer.pdx`), because they write into a caller's buffer and need no
kernel privilege:

| Module | Role |
|---|---|
| `render_buf.pdx` | bounded writer: bytes, decimal, padded base64; counts past capacity so the caller learns the size it needed |
| `kitty_tx.pdx` | Kitty APC commands: chunked transmit, place, delete, query (silent and answered) |
| `png_enc.pdx` | RGBA8 PNG: stored deflate blocks, Adler-32, CRC-32 |
| `sixel.pdx` | Sixel encoder over a fixed 6x6x6 palette |
| `chart.pdx` | sparkline, and line or bar raster charts |
| `kitty_probe.pdx` | emits every Kitty command above and re-parses the stream; asks the terminal and reads its answer |

`renderer.pdx` routes `_rd_render_raster` and `_rd_render_chart` by its capability record: Kitty when
`RD_CAP_FLAG_GRAPHICS` is set, else Sixel when `RD_CAP_FLAG_SIXEL` is set, else text (an `[image WxH]` placeholder,
or a sparkline). Installing an `RD_TERM_KITTY` record sets GRAPHICS; a terminal's answer replaces both flags.

## Why these choices

- **Stored deflate, not compression.** A correct PNG needs only zlib framing; stored blocks keep the encoder
  a short leaf with no tables, and the size is a closed form, so callers size buffers exactly. Kitty also
  accepts raw RGBA (`f=32`), which the raster route uses; PNG is for charts, where it is the portable form.
- **Fixed 216-colour Sixel palette.** Quantising per channel (`level = v*6 >> 8`) needs no colour search and
  no per-image state, and decodes identically everywhere. Only used colours are defined.
- **Silent Kitty commands.** Every command carrying an id sends `q=2`, since a reply nobody reads arrives as shell
  input. Id-less transmits get no reply anyway. The one exception is the detection query below, whose caller reads
  the answer.
- **Re-read, not echo.** `kitty-probe` cannot see a terminal's answer, so it checks the property it controls:
  the bytes it wrote parse as well-formed APCs, each feature recognised once, and chunk chains closed.

## Detection

`_kp_ask` writes the support query without `q` (`_kx_ask`), then DA1 (`ESC [ c`). Terminals answer in order and
all answer DA1, so the method Kitty's documentation gives follows: a DA1 answer with no `_G` answer before it means no
Kitty graphics, with no need to wait out a timeout. DA1's parameter 4 means Sixel.

- `_kp_reply(buf, len, id)` reads the bytes received so far. It returns `KP_R_*` bits and `RD_OK` once DA1 is
  complete, else `RD_REPLY_PENDING`. Garbage, other sequences and answers for other ids are skipped. A sequence cut
  off by the end of the buffer stays pending, so a split answer parses once it is whole.
- `_kp_await(read_fn, clock_fn, timeout_ms, buf, cap, id)` loops a read seam until the answer completes, the clock
  passes `timeout_ms` (`RD_REPLY_TIMEOUT`) or the buffer fills. The library makes no syscalls.
- `_rd_apply_reply(bits)` sets GRAPHICS for a Kitty OK and SIXEL for DA1's 4, and clears both otherwise, so no
  answer means text.

`KP_R_KITTY` and `KP_R_SIXEL` sit at the positions of the flags they set.

- `_kp_strip(buf, len)` removes complete answers (APCs, DA1) and any answer cut off at the end, keeping what the user
  typed, cursor keys included.

`/bin/sh` asks once, before `SHELL START`. A cooked tty would echo the answer and hold it until a newline, so the shell
switches fd 0 to raw with a deadline (`sys_tty_mode`, SC+ 148), asks, awaits `SHELL_PROBE_MS`, and switches back,
handing `_kp_strip`'s output to the kernel. The kernel accepts only bytes the raw reads returned, in order, and queues
them ahead of later input, so typeahead is echoed and read as if never taken. Raw mode belongs to one pid and skips
the line discipline and echo; every other reader stays cooked. Under QEMU nothing answers and the shell keeps text.

## kitty-probe

`/bin/kitty-probe` is the user image `src/user/kprobe.pdx`, seeded by `rootfs_seed.pdx`. It links the modules
above as object set `pds-render`, a row of `tools/build/user-sat-sets.tsv`; a change to one of them rebuilds
the image and is kernel-affecting for `tools/build.sh`. Smoke mode `boot_r129_kitty_probe`.

## Tests

- L1 `tests/test_render_codecs.pdx` (byte-exact goldens), `tests/test_kitty_reply.pdx` (a reply, no reply, garbage,
  a split reply) and `tests/render/test_render_routes.pdx` (needs `--src` for libpdx-unicode-tables, since
  `renderer.pdx` links `width_pass`).
- L2 `tools/l2/tests/render_codecs.rs`: miniz_oxide inflate, crc32fast, base64, and Rust Sixel, APC and
  chart references; a Rust reference for `_kp_reply`, compared on generated streams and on every split.
