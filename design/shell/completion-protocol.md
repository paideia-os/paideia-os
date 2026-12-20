# Completion protocol

**Status:** Landed — 2c5f6f09, smoke `boot_r228_shell_tab`

R228.M1 (#2711) defined the protocol records. R228.M2–M8 (#2712–#2718) added the shell's completion engine,
its four sources, fuzzy ranking, the cache and the latency bench.

Code:

| Module | Role |
|---|---|
| `tools/user/libpdx-pds-parser/src/completion_engine.pdx` (`CompletionEngine`, `_cpl_`) | request entry, context classifier, candidate pool |
| `tools/user/libpdx-pds-parser/src/completion_sources.pdx` (`CompletionSources`, `_cps_`) | one source per kind, signature companion index |
| `tools/user/libpdx-pds-parser/src/completion_match.pdx` (`CompletionMatch`, `_cfz_`) | scoring and rank order |
| `tools/user/libpdx-pds-parser/src/completion_cache.pdx` (`CompletionCache`, `_cch_`) | LRU + TTL answer cache |
| `tools/user/libpdx-pds-parser/src/line_editor.pdx` (`_le_complete`) | TAB binding |
| `src/user/shell.pdx` (`shell_complete`), `src/user/dispatch.pdx` (`dispatch_cpl_init`) | the boot shell's TAB binding and sources |
| `src/kernel/core/shell/completion_proto.pdx` (`CompletionProto`, `cp_`) | kernel responder for kernel-owned command modules |

## 1. Architecture: one wire format, two responders

M1 put the responder in the kernel because it assumed the completion sources were kernel-owned. Since then, the
semantic-shell sources have all been built in the `libpdx-pds-parser` satellite, next to the line editor:

- CmdRegistry (R222.M5);
- FlagSpec (R222.M4) and SchemasSig (R222.M1);
- PredicateTypes (R226.M2);
- the TypedGraph walker seam (R226.M7).

The kernel cannot link a satellite, and the language plan's R228.M1 row already calls the exchange an
"in-process RPC between line editor and completion engine". So:

- **CompletionEngine** answers in-process from the satellite sources. One TAB costs no syscall beyond what a source's
  own walker needs (PATH goes through the TypedGraph walker into the FS).
- **CompletionProto** stays the kernel responder for the one kernel-owned source, `KIND_CMD_MODULE` names.
  It returns `CP_UNIMPLEMENTED` for the other kinds.

Both speak the §3 records, so a later cross-address-space transport can carry the same bytes unchanged.

```
TAB -> _le_dispatch_key -> _le_complete -> _cpl_complete_line
         -> _cpl_classify (line, cursor -> request + replace span)
         -> _cpl_request -> cache hit? -> items
                         -> source (_cps_*) -> _cpl_offer (score, dedupe) -> _cpl_rank -> cache insert -> items
```

## 2. Comparison with LSP

| LSP `textDocument/completion` | paideia-os |
|---|---|
| JSON-RPC, client/server processes | fixed binary records, in-process call |
| `CompletionItem` with 15+ optional fields | item of 64 B slots: kind, value type, attributes, score, aux, text |
| `isIncomplete` | response `truncated` |
| `textEdit.range` | response replace span |
| server- or client-side filtering | engine filters and ranks; the client inserts |

## 3. Wire format

Offsets and values are `pub let` constants in `completion_proto.pdx` (`CP_REQ_OFF_*`, `CP_RESP_OFF_*`,
`CP_ITEM_OFF_*`); the engine mirrors them as literals.

### 3.1 Request (64 B header + tail)

| Off | Type | Field |
|---|---|---|
| 0 | u32 | session_id (< 8) |
| 4 | u32 | request_id (echoed) |
| 8 | u16 | kind: COMMAND 1, PATH 2, SCHEMA_FIELD 3, DATALOG_PREDICATE 4 |
| 10 | u16 | prefix_offset (from the request start) |
| 12 | u16 | prefix_len |
| 14 | u16 | cursor_pos |
| 16 | u32 | context_offset |
| 20 | u32 | context_len |
| 24 | u16 | flags: bit0 NO_CACHE, bit1 PREFIX_ONLY |

Prefix and context bytes follow the header in the same buffer, so one buffer carries the whole request.
The context depends on the kind (§5).

### 3.2 Response (128 B)

| Off | Type | Field |
|---|---|---|
| 0 | u32 | request_id |
| 4 | u16 | n_items |
| 6 | u16 | truncated (candidates were dropped or ranked below the cut) |
| 8 | u32 | items_offset (0) |
| 12 | u32 | items_blob_len |
| 16 | u32 | status (§4) |
| 20 | u16 | replace_start: byte offset in the line the items replace (`_cpl_complete_line` only) |
| 22 | u16 | replace_len |

The response is written on every path where `resp` holds 128 bytes. `_cpl_request` returns `(n_items << 32) | status`.

### 3.3 Item (64 B slots)

| Off | Type | Field |
|---|---|---|
| 0 | u8 | kind: COMMAND 1, FILE 2, FIELD 3, PREDICATE 4, FLAG 5, DIR 6 |
| 1 | u8 | text length, 1..255 (`CPL_ITEM_TEXT_MAX`) |
| 2 | u8 | value type (`SS_TYPE_*`; 0 = none or a bool flag) |
| 3 | u8 | attr: bit0 PREFIX (the text extends the typed prefix byte for byte), bit1 USER (user-defined) |
| 4 | u16 | score (§7) |
| 6 | u16 | aux: FLAG short char, PREDICATE arity |
| 8 | u8[] | text, no NUL; zero to the end of the item's last slot |

Text past `CPL_ITEM_INLINE` runs on into the following slots, so an item takes `(len + 71) / 64` slots and the next
item starts after them. `n_items` counts items and `items_blob_len` the slots they take, in bytes. Items stay
self-contained, so the cache and a later transport copy blobs unchanged. The kernel responder's items never pass
one slot (`CP_ITEM_TEXT_MAX`).

## 4. Status codes

| Code | Name | Meaning |
|---|---|---|
| 0 | OK | see n_items |
| 0x2F00 | BAD_REQUEST | null pointer, short response buffer, session_id ≥ 8, kind 0 |
| 0x2F01 | UNKNOWN_KIND | kind > 4 |
| 0x2F02 | OUT_TOO_SMALL | items buffer holds no item |
| 0x2F03 | UNIMPLEMENTED | the kernel responder for kinds 2..4 |
| 0x2F04 | SOURCE_UNAVAILABLE | e.g. no TypedGraph walker installed, CmdRegistry dump failed |
| 0x2F05 | NO_CONTEXT | `_cpl_classify`: cursor in a string literal or on a Datalog `?variable` |
| 0x2F10 / 0x2F11 | BAD_NAME / FULL | `_cps_bind` |

## 5. Sources

**COMMAND, empty context: command names.** These come from CmdRegistry via `_cmdreg_dump`. User-scope rows carry
`attr.USER`. The kernel responder lists `KIND_CMD_MODULE` rows instead.

**COMMAND with context = a command name: its flags.** Neither a CmdRegistry row nor a CommandSig links to the
FlagSpec or output-schema bodies the command was elaborated with. The **signature companion index**
(`_cps_bind(name, len, flag_specs, n_flags, out_schema)`, keyed by the CmdRegistry name hash) records that link.
Whoever registers a command binds its bodies.

Each FlagSpec is offered as `--long`, with:
- value type = the FlagSpec type code (0 for a bool flag);
- aux = the short char.

Binding flushes the cache.

**PATH: children of the context directory.** The context is the word up to and including its last `/`; the prefix is
the rest. The anchor is normalised as follows:
- an empty context means `.`;
- a trailing `/` is dropped, except on `/`.

The source then runs `child_of(?c, "<anchor>")` through `_tg_parse_goal` and `_tg_walk`. Facts are read by the
`TG_FACT_OFF_*` layout in `typed_graph.pdx`, the same layout the kernel FS walker (`src/kernel/core/fs/graph_walk.pdx`)
emits:
- node type `VNODE_TYPE_DIR` gives a DIR item; any other node type gives a FILE item;
- the name is read in full at `TG_FACT_OFF_NAME_OFF`, up to `TG_FACT_NAME_MAX` bytes; a fact whose name lies outside
  the walk buffer is skipped;
- with no walker installed, the source returns SOURCE_UNAVAILABLE.

**SCHEMA_FIELD: fields of the incoming record stream.** The context is the upstream stages' command names joined by
`|`. The source walks that chain right to left and uses the nearest stage with a bound output schema, so filters
like `where` and `sort` pass their input schema through. Each field is offered with its `SS_TYPE_*`.

**DATALOG_PREDICATE: every PredicateTypes record**, through `_pt_count` and `_pt_at`. aux = arity, and
`PT_FLAG_USER_DEFINED` sets `attr.USER`.

**The boot shell** (`/bin/sh`) links the engine as object set `pds-complete` (`tools/build/user-sat-sets.tsv`).
`dispatch_cpl_init` registers the builtins and `/bin`'s names in CmdRegistry and installs `sys_fs_graph_walk` as the
walker. The shell binds no flag specs or schemas, so its answers are commands and paths.

## 6. Context classification

`_cpl_classify(line, len, cursor, req, cap)` builds the request for the word that ends at the cursor. Word delimiters:
SP, TAB, `| { } ( ) , ; "`. The rules apply in order:

1. Inside a `"…"` string: NO_CONTEXT.
2. Inside an open `datalog {` block (brace depth > 0): DATALOG_PREDICATE, except that a word starting with `?` gives
   NO_CONTEXT. `datalog` counts only as a whole identifier.
3. Otherwise, the stage is the text after the last top-level `|`. A word in command position gives COMMAND.
4. A word starting with `-` gives COMMAND with context = the stage's command (flags).
5. A word starting with `.` or `~`, a word containing `/`, or any argument of the first stage gives PATH.
6. Any other argument of a later stage gives SCHEMA_FIELD.

The replace span is the prefix bytes. `_cpl_complete_line` writes it into the response.

## 7. Ranking

The scorer follows fzf's (`algo.go`) FuzzyMatchV1, simplified: one boundary class and bonus (fzf has several; its camel
bonus is 7), and the consecutive bonus is a flat constant. Constants are the `CFZ_*` values in `completion_match.pdx`.
The window is FuzzyMatchV1's:
- a forward scan over a case-insensitive subsequence finds the earliest end;
- a backward scan from that end finds the latest start, giving the tightest window.

Within the window:
- each matched byte scores 16;
- it gets a boundary bonus of 8 at position 0, after one of `_ - . /` or space, or on a lower-to-upper camel step;
  the bonus is doubled on the first pattern byte;
- it gets +4 when the previous byte also matched;
- an unmatched byte costs 3 at the start of a gap and 1 after that.

A byte-exact prefix adds 32 and sets `attr.PREFIX`. Scores floor at 1. An empty pattern scores 1 with PREFIX.

V2's Smith-Waterman pass costs O(n·m) per candidate. On command and file names it would rarely change the order
users see; V1's two scans stay O(n).

Rank order is score descending, then shorter text, then source order. That makes rankings stable: `_cfz_rank_key`
packs all three into one u64, and `_cfz_sort_desc` is an insertion sort.

**TAB** inserts `_cpl_extension`: the longest common extension of the PREFIX items. `_le_complete` and the boot
shell's `shell_complete` both call it:
- if exactly one item extends the prefix, its terminator follows: `/` for DIR, `(` for PREDICATE, a space otherwise.
  The result is `LE_OK`.
- if several do, it returns `LE_COMPLETIONS`, and the candidates stay in `_le_cpl_resp` / `_le_cpl_items` for the
  renderer.
- an answer with only fuzzy matches inserts nothing, because guessing a rewrite of typed text surprises users.

The boot shell's tty is cooked: the kernel echoes TAB and delivers the line only after Enter, so TAB there completes
the line just before it runs. When TAB adds nothing and several items match, `shell_complete` lists them.

## 8. Cache

The cache is an LRU of `CCH_SLOTS` ranked answers (`CCH_ITEMS_MAX` item slots each). Each answer is keyed by FNV-1a 64 over:
- a salt of (session, request flags, kind);
- the context bytes;
- the prefix bytes.

A hit copies items without running any source or scorer. The TTL is `CCH_TTL_MS`, measured on the clock seam
`_cpl_set_clock(fn)`, which returns monotonic ms. The library makes no syscalls, so with no clock installed,
entries never expire.

- `NO_CACHE` skips both the lookup and the insert.
- `_cps_bind` and `_cpl_init` flush the cache.
- Registry and walker changes do not flush it; the TTL bounds how stale an answer can be (§11).

## 9. Capacity ceilings

| Limit | Value | Behaviour at the limit |
|---|---|---|
| items per response | `CPL_MAX_ITEMS` 32 | `truncated` = 1 |
| candidates per request | `CPL_CAND_MAX` 128 | further offers are dropped; `truncated` = 1 |
| items per response | `CPL_MAX_ITEMS` slots | long items take several (§3.3) |
| item text | `CPL_ITEM_TEXT_MAX` 255 | the engine drops longer offers; the kernel responder truncates at `CP_ITEM_TEXT_MAX` |
| prefix | 255 bytes | no item can match, so the answer is empty |
| path facts per walk | `CPS_FACTS_BYTES` / 64 | facts and their names share the buffer, so long names mean fewer facts |

## 10. Verification

| Level | Where | What |
|---|---|---|
| L2 (push gate) | `tools/l2/tests/shell_completion.rs` | M2–M5 fixtures through the real `_le_dispatch_key(TAB)`; M6 20-input golden plus scorer and rank differentials against a Rust reference; M7 hit with zero source work, hit/miss cost ratio, TTL edge, LRU eviction, bind flush; M8 P99 over 1000 cold queries |
| L1 kernel | `tests/kernel/shell/completion_proto_items.pdx` | kernel item layout, truncation, unimplemented-kind response |
| L1 kernel | `tests/kernel/fs/graph_walk_synth.pdx` | out-of-line fact names, their hash, the full-buffer boundary |
| L2 | `shell_completion.rs` | 255-byte names through TAB, spilled items in the pool, the response and the cache |
| QEMU | `boot_r228_shell_tab` | `hel` + TAB in the boot shell runs `help` |

The issues' acceptance criteria were adapted to this repo as follows:

- **"CI":** the repo has no CI; the push gate runs L2.
- **`bench/shell/completion/`:** there is no `bench/` tree; the bench is the L2 test `m8_p99_within_50ms`.
- **The 50 ms budget:** it is measured host-native with an in-memory walker, so it covers engine cost only, without
  FS I/O or emulation.
- **"≥100x":** it is asserted structurally (a hit runs no source). Wall-clock is asserted only at ≥10x, which keeps
  noise out of the gate, and the measured ratio is printed.

## 11. Deferred

- **TAB elsewhere.** TAB still does nothing in vi insert mode (`_vi_dispatch_key`), and no syscall exposes
  `_cp_request`. The kernel semterm line editor was removed (#2828; git history).
- **TAB before Enter.** The boot shell needs a tty mode that delivers TAB at once (a raw read, or TAB as an extra
  line terminator) to complete while the user types.
- **Binding signatures at registration.** The command elaborator should call `_cps_bind` when it registers a command;
  today only tests bind.
- **Cache invalidation.** CmdRegistry, PredicateTypes and the walker have no change notification, so registration
  changes surface after the TTL.
- **Session awareness.** Relative paths walk `.` as the walker resolves it, not the session cwd. Cross-session
  completion is also deferred.
- **Continuation.** There is no continuation cursor past 32 items.

## 12. References

- `design/terminal/semantic-shell.md` §8.3 (completion sources), §14 (≤ 50 ms TAB budget).
- `design/terminal/semantic-shell-language-plan.md`, R228 rows.
- `design/shell/typed-graph-traversal.md`: the walker ABI and the child fact.
- fzf, `src/algo/algo.go` (FuzzyMatchV1, scoring constants): https://github.com/junegunn/fzf
- LSP 3.17 `textDocument/completion`.
