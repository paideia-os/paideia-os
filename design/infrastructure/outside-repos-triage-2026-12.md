# Outside repositories: triage, December 2026

**Status:** Open — #2817 (archiving waits for the maintainer)

The 30 org repositories that are not submodules, measured against paideia-os 9e87a3e2 and paideia-as v0.43.10.
Admission follows P5 of design/roadmap/ecosystem-plan-2026-12.md. Read-only evidence; nothing was archived.

## Table

| Repo | Verdict | Confidence | src files | code lines | test files | Compile src (pass/fail) | Compile tests | Links | Functions (constant-return) | Last commit | Latest tag | Main reason |
|---|---|---|--:|--:|--:|---|---|---|---|---|---|---|
| edit | admit | high | 4 | 1223 | 0 | 4/0 | 0/0 | yes | 25 (0) | 2026-09-13 | v0.6.0 | Real editor, no stubs; plan calls it a scaffold. Load loop truncates files. |
| line | admit | high | 4 | 1580 | 0 | 4/0 | 0/0 | yes | 27 (8) | 2026-09-13 | v1.2.0 | Real ed-style REPL; one dead stub module. |
| libpdx-config | admit | high | 4 | 697 | 3 | 3/1 | 2/1 | lib | 3 (0) | 2026-09-14 | v1.0.0-src | Real parser and key-value store; parser.pdx fails on its module name. |
| libpdx-url | admit | high | 3 | 630 | 2 | 3/0 | 2/0 | lib | 7 (1) | 2026-09-13 | v1.0.0-src | Real URL parser; nothing in the tree does this. |
| libpdx-font | admit | high | 6 | 233 | 3 | 6/0 | 3/0 | lib | 8 (2) | 2026-09-13 | v1.0.1-src | Real 8x16 and 16x32 glyphs; better coverage than the kernel font. |
| libpdx-net | admit | high | 19 | 2037 | 1 | 19/0 | 1/0 | no | 52 (6) | 2026-09-14 | v0.6.0 | Real TCP, DNS, HKDF, AEAD; HTTP, resolve and TLS entry points are stubs. |
| pdxcurl | admit | medium | 7 | 1496 | 5 | 7/0 | 5/0 | yes | 5 (0) | 2026-09-14 | v1.5.0 | Real HTTP GET/POST; https sends plaintext in TLS-shaped records. |
| pdxping | admit | medium | 7 | 828 | 3 | 7/0 | 3/0 | yes | 16 (3) | 2026-09-14 | v1.3.0 | Real argv, loop, statistics; permission gate and echo are stubs. |
| postui | admit | high | 33 | 8396 | 6 | 33/0 | 7/0 | lib | 160 (19) | 2026-09-08 | postui-v1.0.0 | Only widget library the three postui apps link; postui-desktop is not a replacement. |
| postui-top | admit | high | 6 | 872 | 1 | 6/0 | 1/0 | with postui | 14 (0) | 2026-09-07 | none | Real poller and views; no entry point. |
| postui-dmesg | admit | high | 5 | 833 | 1 | 5/0 | 1/0 | with postui | 17 (0) | 2026-09-09 | none | Real klog poller and filter; no entry point. |
| postui-hex | admit | medium | 5 | 736 | 1 | 5/0 | 1/0 | with postui | 12 (0) | 2026-09-09 | none | Real hexdump view; no entry point, file size always 0. |
| pdxterm | admit | medium | 11 | 1364 | 7 | 11/0 | 7/0 | no | 40 (1) | 2026-09-14 | v1.4.0 | Real ANSI state machine, grid, PTY spawn; draws nothing, no loop. |
| pdxwatch | admit | medium | 6 | 1562 | 3 | 6/0 | 3/0 | yes | 33 (1) | 2026-09-14 | v1.3.0 | Real collectors and widgets; renders to a private buffer only. |
| libpdx-gfx | scaffold | medium | 9 | 833 | 3 | 0/9 | 2/1 | n/a | 0 (0) | 2026-09-13 | v1.0.0-src | 0 of 9 files compile; commits to a wire nobody serves. |
| libpdx-event | scaffold | medium | 4 | 401 | 8 | 4/0 | 8/0 | no | 11 (0) | 2026-09-14 | v1.0.2-src | Subscribe and poll fail the IPC length check; peer is being archived. |
| pdxclock | scaffold | high | 7 | 500 | 2 | 7/0 | 2/0 | no | 13 (0) | 2026-09-14 | v1.3.0 | Window open always fails; output is a debug print. |
| pdxpaint | scaffold | medium | 6 | 830 | 3 | 6/0 | 3/0 | yes | 21 (1) | 2026-09-13 | v1.1.0 | Real drawing logic; no entry point, window or input. |
| pdxdig | scaffold | high | 7 | 767 | 5 | 7/0 | 5/0 | yes | 12 (2) | 2026-09-14 | v1.5.0 | Default path prints a stub message; the other sends plaintext to port 853. |
| pdxtrust | scaffold | high | 4 | 753 | 3 | 4/0 | 3/0 | with audit | 9 (0) | 2026-09-13 | v1.2.0 | Nothing is stored; list, show and remove report success. |
| pkg | scaffold | high | 17 | 3149 | 0 | 17/0 | 0/0 | no | 71 (2) | 2026-09-13 | v1.3.0 | Cannot install or list; transaction calls use the wrong register. |
| fetch | superseded | high | 1 | 469 | 0 | 1/0 | 0/0 | yes | 2 (1) | 2026-09-14 | v1.1.0 | pdxcurl does more; keep its streaming receive loop. |
| ping | superseded | high | 1 | 160 | 0 | 1/0 | 0/0 | yes | 1 (0) | 2026-09-14 | v1.0.0 | pdxping does more; keep its real echo syscall. |
| ls | superseded | high | 25 | 3454 | 16 | 25/0 | 16/0 | no | 52 (5) | 2026-09-14 | v1.3.1 | src/user/ls.pdx has -a -l -1 -F; keep -R and the unused renderers. |
| svc-compositor | superseded | high | 11 | 682 | 19 | 11/0 | 19/0 | lib, no entry | 16 (0) | 2026-09-14 | v1.5.0 | src/user/compositor and core/graphics do more; 8 in-tree references to clean up. |
| svc-wm | superseded | medium | 5 | 862 | 12 | 5/0 | 12/0 | no | 14 (0) | 2026-09-13 | v1.1.0-src | In-tree tiling, workspace and keynav do more; calls a syscall that does not exist. |
| remote | superseded | medium | 4 | 1404 | 0 | 4/0 | 0/0 | two binaries, yes | 28 (0) | 2026-09-14 | v0.6.0 | In-tree R137 protocol replaces its wire; no in-tree client exists. |
| libpdx-schema-registry | superseded | medium | 4 | 579 | 3 | 4/0 | 3/0 | no | 12 (0) | 2026-09-01 | none | Kernel svc.schema-registry does this with a different hash. |
| libpdx-semantic-pipe | superseded | low | 11 | 1631 | 5 | 11/0 | 5/0 | no | 37 (2) | 2026-09-13 | v1.1.1 | Pipeline edges and libpdx-pipeline-rt cover it; its ids never match the kernel. |
| libpdx-cap | superseded | low | 7 | 1692 | 4 | 7/0 | 4/0 | lib | 27 (1) | 2026-09-14 | v1.1.1 | Kernel numbers are right, but its only linked consumer is ls. |

How to read the columns: code lines exclude comments and blanks. "Constant-return" counts functions whose whole body
returns a constant or a pure field of an argument; in `postui` those are real accessors, elsewhere mostly stubs.
"Links" is a static `ld` against the repo's own objects, the named library and the runtime archive; nothing was executed.

## Cross-repo findings

**Compile.** 351 of 363 files pass: 233 of 243 sources and 118 of 120 others (119 tests and `postui/tools/scraper_example.pdx`). The plan's
"assume none compiles" is wrong. All failures are in two repos:

| Code | Files | Cause | Example |
|---|--:|---|---|
| M0305 | 11 | module name differs from file name | `libpdx-config/src/parser.pdx:86` is `module ConfigParser` |
| U1606 | 7 | symbolic constant as a memory displacement | `libpdx-gfx/src/surface.pdx:129` `mov [rbx + SURF_OFF_PIXELS_VA], rax` |
| P0100 | 1 | `extern` as an expression | `libpdx-gfx/src/gfx.pdx:29` |
| U1605 | 1 | `neg` is not a known mnemonic | `libpdx-gfx/src/draw_line.pdx:53` |
| B1708 | 1 | more than 6 parameters on an unsafe lambda | `libpdx-gfx/src/blit.pdx:31` |

Renamed copies: `config_parser.pdx` then compiles clean; in `libpdx-gfx` only `types.pdx` and the three tests do.

**Compiling is not linking.** Eight repos define the same strong symbol in two modules, which strict binding rejects:
libpdx-event, libpdx-net, libpdx-semantic-pipe, ls, pdxclock, pdxterm, svc-wm, and remote (two binaries in one `src/`).
`libpdx-net` and `pkg` also reach `hpet_now_ns`, a kernel symbol. `reset` is defined by both libpdx-audit and
libpdx-semantic-pipe / libpdx-schema-registry. WEAK stubs no longer exist as such: v0.43 emits them as strong symbols, so
a repo that relied on "the real one overrides at link" now collides instead.

**ABI gates.** `pdxterm/src/pty_wire.pdx:254` raises B1710, which `verify-user-satellites.sh` treats as a failure.
`verify-call-clobber.py` reports one hit each in `edit` and `pdxpaint`. A scan for rcx/r11 read after `syscall` found none
(checked with a positive control; straight-line code only).

**Interface constants.** Syscall numbers are almost all right. Every distinct number used is allocated except one.

| Wrong today | Where |
|---|---|
| sysno 5 (`cap_mint`) is not allocated | `svc-wm/src/focus.pdx` |
| `KIND_INPUT_FOCUS` 0x1BA is the kernel's `KIND_SUBSURFACE` | `svc-wm/src/focus.pdx` |
| `KIND_PACKAGE_REPO` 0x192, `KIND_PACKAGE_MANIFEST` 0x193 are unknown to the kernel | `pkg/src/kind_package_*.pdx` |
| sysno passed in `rdi`, not `rax` (4 calls) | `pkg/src/txn_client.pdx` |
| `pdxfs_txn_open` called with 4 arguments; it takes `vol_slot, mode` | `pkg/src/txn_client.pdx` |
| `icmp_echo` payload length in `rcx`; the kernel reads `r10` | `ping/src/main.pdx` |
| IPC header `payload_len` 0 with an 8-byte payload: `-EBADMSG` | `libpdx-event/src/input_event.pdx` |
| IPC header pointer 0 | `pdxclock/src/window.pdx` |
| reply read from the endpoint the request went to (design §4.4 rejected this) | svc-wm, pdxclock, libpdx-event |
| schema ids from FNV-1a or a rotate-add hash; the kernel uses BLAKE3 | libpdx-schema-registry, libpdx-semantic-pipe |
| `caps.decl` names kinds that do not exist | `KIND_INPUT_EVENT` 4 repos, `KIND_FB_SCANOUT` 2, `KIND_TCP_CONNECT` 2, `KIND_INPUT_FOCUS`, `KIND_CLOCK`, `KIND_VFS` 1 each |

Record layouts checked and right: getdents (ls), taskinfo 64 bytes (postui-top, pdxwatch), openpty's packed return
(pdxterm), TUI canvas ops (postui), TTY ops (remote), sidecar record (libpdx-cap), packed IPv4 in `connect` (fetch, remote).

**Interface work every admission shares.** 327 syscall sites load the number as a literal, and 73 `SYS*` constants exist, so
the P1.2 module touches every tool. No outside repo has an `_init_caps` sidecar. The loader can seed seven kinds
(`KIND_SEEDABLE_TABLE`), and neither `KIND_SURFACE` nor `KIND_TUI_CANVAS` is one; the canvas is minted only by a boot
witness. So P5.6 and P5.7 need a kernel path to those caps before any repo work can show on screen.

**Documentation bug in the tree.** `design/user/syscall-table.md` lists `bind` and `connect` with a `sockaddr_ptr`. The
kernel takes a port, and a packed IPv4 plus a port (`sys_bind.pdx`, `sys_connect.pdx`). The satellites follow the kernel.

**Tests.** 119 test files, but few have a shape `host-test.sh` runs: most are `run`, `*_smoke` or `_start` programs that
print a marker. Expect to rename or wrap them in each admitted repo.

## Admit

### edit
Modeless editor: 25 functions, all reachable from `_start`, no stubs. No editor exists in the tree.
**Data loss bug:** `editor.pdx:400` uses `rcx` as a loop index across `call buf_insert`, which leaves an address in it. By
reading, only the first byte of each 4 KiB read is loaded, and Ctrl+S then writes that back over the file.
It also never enters raw mode: it predates `tty_mode` (148), so the console stays line-buffered. Shows 24 lines, no scroll.
Change: `editor.pdx` (load loop, short writes, scrolling), `tty_raw.pdx` (148), `render.pdx`, interface module, new L1 tests
for `buffer.pdx`. About 6 files.

### line
`ed`-style REPL with a, i, c, d, p, w, e, q and address ranges. The README still describes an older version that rewrote the
file it read. `line_grammar.pdx` is unreachable: eight `lg_stub_*` functions and a B1711. Change: delete that file, stack
alignment in `main.pdx`, README, add L1 tests for `buffer.pdx` and the parser. About 5 files.

### libpdx-config
`key = value` parser plus get/set/list over files in `/system/config`. Change: rename `parser.pdx` (and
`tests/parse_config.pdx`) to match their modules, put L1 names on the 9 cases, create `/system/config` on the volume.
About 4 files. It has no consumer yet; the planned one is a `sysctl`-like tool and init reading `/etc/paideia.conf`.

### libpdx-url
RFC 3986 subset, http/https. `url_to_string` is the only stub (returns 9). 20 vectors and a fuzz target exist as standalone
programs. `fetch` and `pdxcurl` each carry their own inline parser that this replaces. About 3 files.

### libpdx-font
8 pure functions and two glyph tables. The README says the 8x16 table is bit-exact with the kernel's; 2,927 of 4,096 bytes
differ. The kernel's `assets/fonts/vga8x16.bin` has 162 blank glyphs and a checkerboard for "A"; this one has 1 blank and
draws letters. Fix the kernel font from it. Change: `font_metrics.pdx` interface constants, equivalence test, L1 names.
About 3 files, plus the kernel asset.

### libpdx-net
Real: TCP wrappers, server side, dotted-quad, DNS query build and response parse with name decompression, redirect policy,
HKDF, Ed25519 verify, ChaCha20-Poly1305 records. Stub: `net_resolve` (returns 0x1F), `net_api`'s `net_tls_wrap`, HTTP
encode, response parse and chunked decode. `net_tls_wrap.pdx` sends a fixed ClientHello with zero random and zero key share.
The resolver address is fixed at 127.0.0.1:53. Change to link and pass: drop the duplicate `net_tls_wrap`, point
`net_resolve` at `net_resolve_udp`, replace `hpet_now_ns` with sysno 66, fix three B1711, add tests (only one exists).
About 7 files. The TLS handshake and HTTP codec are new development on top (P6.2).

### pdxcurl
HTTP GET and POST, `-o`, audit records, IPv4 literals only. One receive of 4,096 bytes, so longer responses are cut.
`--trust=cap:N` with https sends a ClientHello-shaped record, accepts any reply shaped like a ServerHello, then sends the
request **unencrypted**. Remove that path first. Change: split the 1,020-instruction `_start`, use libpdx-url and libpdx-net,
take fetch's receive loop, interface module, tests. About 7 files.

### pdxping
Argument parsing, loop, loss and min/avg/max are real. `pdxping_elevate_check_and_require` returns 0 (deny), so every real
run exits 13. Behind it, a local function named `sys_icmp_echo` returns a fabricated 1.5 ms without a syscall, and the host
argument is never parsed (`xor rdi, rdi`). Change: `icmp_wire.pdx` (real call from `ping`, length in r10), `elevate_gate.pdx`,
`audit_wire.pdx`, `pipe_emit.pdx`, host parsing in `entry.pdx`. About 5 files.

### postui
33 files, 160 functions, all compile and link without conflicts. `src/user/postui-desktop` (1,215 lines) is a desktop client
with a launcher and status bar, not a widget library: it defines none of `list_draw`, `tabs_draw`, `table_draw`,
`gauge_draw`, `sparkline_draw`, `scrollbar_draw`, `text_input_draw`, and neither does `libpaideia_ui`, whose widgets are
pixel-based (label, button, slider, checkbox). The three apps fail to link without postui. Change: interface constants in
`frame`, `terminal`, `tui_canvas_client` and `semantic_registry`, flip `terminal_kind_tty_live`, L1 names, retag `vX.Y.Z`
(the tag gate rejects `postui-v1.0.0`). About 8 files, plus a kernel way to hand out a canvas.

### postui-top, postui-dmesg, postui-hex
Pollers, filters and views are real and link against postui. None has `_start` or a main loop, a tag or a CHANGELOG.
`postui-hex`'s `fileio_stat` stores size 0 without calling `stat`. Change per app: a main module, interface constants, L1
tests, CHANGELOG and tag. About 5 files each. postui-top overlaps `/bin/ps` only in data, not in display.

### pdxterm
Escape-sequence state machine, cell grid, scrollback, keyboard table, and a PTY spawn that matches the kernel's `openpty`.
Nothing in the tree replaces the ANSI part. `pdxterm_main` only resets state, `pdxterm_glyph_blit` returns 0, and scrollback
is not wired to newline. Change: `main.pdx`, `grid.pdx` (libpdx-font), `pty_wire.pdx` (B1710), duplicate `OP_PTY_SET_DIMS`,
`window.pdx`, tests. About 7 files. Needs a surface first.

### pdxwatch
Collectors over `taskinfo` and three widgets that draw into a private 1 KiB-pitch buffer nobody presents. Entry is called
`main`, not `_start`; it stops after 32 ticks; `input_poll_events` returns 0. `fill_rect` and `draw_glyph` are copied three
times. Change: `main.pdx`, the three widgets, `input.pdx`. About 6 files. Needs a surface first.

## Scaffold

### libpdx-gfx
833 code lines that have never been assembled by a current compiler. The algorithms (clip, Bresenham, glyph blit, damage ring) are
readable and nothing in `src/user` offers them; pdxwatch's copies of rect and line do compile. Commit speaks the
svc-compositor wire. Treat as a port into a new library written against `KIND_SURFACE`: all 9 files.
Worth moving to `design/`: the damage-ring layout. Admitting it instead is possible if someone wants to port in place.

### libpdx-event
`event_subscribe` and `event_poll` always fail today (length check), and their server is the archived compositor. Keep the
64-byte InputEventRecord layout and `focus_cache.pdx`; rewrite the transport against `src/user/input_server`.

### pdxclock
`window_open` passes a null header, so the program prints "window open failed" and exits. Without a window it would print
time-since-boot to the debug console. Only `format_hms` is reusable.

### pdxpaint
Stroke, palette and undo are real in-memory code, with a clobbered register in `stroke.pdx:190`. There is no entry point; the
window functions read a constant. Good later demo, not needed for the P5.6 smoke.

### pdxdig
The default command prints a UDP stub message and exits 3. `--dot=1` sends an unencrypted DNS query to port 853. libpdx-net
already has the resolver this needs, so a working pdxdig is a short new `main` on top of it. Keep the argument surface.

### pdxtrust
`import` validates a `.pubkey` file and emits an audit record, then stores nothing. `list`, `show` and `remove` do no file
access and still exit 0: a user would believe a key was removed. The audit calls are crossed too: `list` is logged as a
removal and `remove` as a query. No syscall mints `KIND_TLS_TRUST`. The file format is already
in `design/networking/r100-user-tools-plan.md` §8.1.

### pkg
Install parses a zero-filled staging buffer, so it stops at the header; no code reads a package file, and the extract step is
empty. `mc_verify_body_hash` and `mc_verify_signatures` return error constants. `list` always prints "(none)". The four
transaction calls cannot work (see the interface table). Its capability kinds live in its own tables, not the kernel.
**The design is the value:** 14 documents, 2,881 lines, and none is in the tree. Move `manifest-format.md`,
`install-flow.md`, `remove-flow.md`, `upgrade-flow.md`, `local-filesystem-repos.md` and `enh-001-reconciliation.md` into
`design/` before archiving.

## Superseded

### fetch → pdxcurl
Same HTTP over IPv4 literals, with fewer options. With an `https://` URL it calls a stub, ignores the result and sends the
request in plaintext to port 443. **Keep first:** the receive loop and four-state header matcher in `main.pdx`, which stream a
whole body; pdxcurl does not.

### ping → pdxping
Ignores its host argument and always echoes 8.8.8.8. **Keep first:** it is the only outside code that really calls sysno 103.

### ls → src/user/ls.pdx
The in-tree tool has `-a -l -1 -F` and ships. This repo's live body honours only `-R`, parses the other flags and ignores
them, has no `_start`, and does not link. **Keep first:** recursion in `runner.pdx`, `human_size`, `owner_col`,
`color_picker`, and 16 test files (3,194 lines). This settles P1.4's open question toward archiving.

### svc-compositor → src/user/compositor, src/kernel/core/graphics
16 functions: a render loop over a table nothing fills, a blit to a sentinel address, one real input send. The tree has
damage, layers, scanout, vblank, capture and three QEMU compositor smokes, though no ring-3 compositor process yet either.
**Clean up with it:** seven `r102_*` boot witnesses, five `boot_r102_*` smoke modes, and `svc_compositor_spawn_run` in init.

### svc-wm → src/user/compositor tiling, workspace and keynav modules
One column layout, focus cycle and a fixed palette, spoken only to svc-compositor. Focus minting uses a syscall that does not
exist. The tree has BSP, floating, gaps, workspaces and tab order, but **no window-manager process**, so P5.6 still has to
write one. **Keep first:** `design/wire-protocol.md` and the key bindings in `main_dispatch`.

### remote → src/kernel/core/svc/remote_*
The in-tree modules define the current protocol (ML-KEM-768, typed records with a `PDXR` magic, identity map). This repo is an
older client with another framing. Its KEM seeds come from `rdtsc`, so keys are guessable, and nothing authenticates the
server. **Not settled:** the in-tree code has no TCP I/O and no ring-3 client, so neither side works alone.
**Keep first:** the terminal relay in `remote_client.pdx` and all of `rcopy.pdx`; file copy has no in-tree counterpart.

### libpdx-schema-registry → src/kernel/core/ipc/schema_registry.pdx
A process-local table with FNV-1a ids; the kernel registry does register, lookup and list with BLAKE3. No tags, no
CHANGELOG, no consumer that links it. The kernel side has no request handler yet, so **keep first** the message layout in
`schema_wire.pdx`.

### libpdx-semantic-pipe → pipeline edges (131–147), libpdx-pipeline-rt (low confidence)
Sends records over IPC endpoints behind a 32-byte id that the README calls BLAKE3 and the code computes by rotate-add. Only
`ls` and `pkg` link it; cat, mkdir and the rest call 115 directly. **Keep first:** the version rules in `version.pdx` and
`design/enh-002-namespace-plan.md`. What would settle it: a decision on the one record transport satellites use, the 115
ring, pipeline edges, or this.

### libpdx-cap → kernel loader and the P1.2 module (low confidence)
Real, tested code whose kind numbers are right, for 15 kinds. P1.2 generates the kind table, the loader seeds handles instead
of passing a record array, and `cap_reconcile_at_exec` returns -38. Only `ls` links it. Its one live asset is the parser
for the `requires:` form of `caps.decl`, which 9 of the 17 in-tree tool directories use; the ratified design is another form. What would
settle it: choosing one `caps.decl` grammar. If `requires:` stays, admit the parser alone.

## Recommended order

1. **Before any repo:** P1.2 interface module; decide the record transport and the `caps.decl` grammar.
2. **P5.1** becomes `libpdx-config` and `libpdx-url`. The other three named repos are superseded or undecided.
3. **P5.2:** `edit` (fix the load bug first), then `line`. `ls` is closed by porting `-R` in-tree.
4. **P5.3:** `libpdx-net`; HTTP codec and TLS as new work with P6.2.
5. **P5.4:** `pdxping` (needs nothing from P5.3), then `pdxcurl`, then new `pdxdig` and `pdxtrust`.
6. **P5.7 before P5.6:** kernel path for a canvas, `postui`, then `postui-dmesg`, `postui-top`, `postui-hex`.
7. **P5.6:** kernel path for a surface, `libpdx-font`, new gfx and event libraries, `pdxterm`, an in-tree window manager,
   `pdxwatch`; clock and paint last.
8. **P5.5:** `pkg` as new development from its design documents, after P5.0 and P6.1.
9. **P5.8:** new client for the in-tree protocol, starting from `remote_client.pdx` and `rcopy.pdx`.

## Not checked

- Nothing was executed: no repo tests, no host-test runs, no boots. Runtime claims come from reading source and objects.
- Files were read selectively. Every function was classified by disassembly; main paths were read; most of `postui`'s
  widgets, `ls`'s renderers and the semantic-pipe version code were not read line by line.
- The TLS key schedule and DNS parser were not compared with test vectors.
- Effect rows (`verify-effect-rows.py`) and the prose budget were not run on these repos.
- File estimates exclude the P1.2 mechanical edit and any prose trimming the push gate may ask for.
