# Graph traversal via the TypedGraph effect (R226.M7)

**Status:** v0.1 (R226.M7 — paideia-os#2698)
**Date:** 2026-10-24
**Author:** softarch (Wave UMB-R226)
**Scope:** The user-space parser-tier adapter that lifts a datalog
goal over four built-in graph predicates into a walk of the FS
`TypedGraph` effect (FS §7.2), using the FS typed index rather than
a materialised EDB. Lands in `libpdx-pds-parser` at
`tools/user/libpdx-pds-parser/src/typed_graph.pdx` (module
`TypedGraph`). R226.M7 of the datalog umbrella (`paideia-os#2490`).

---

## 1. The problem

R226.M1–M6 built a complete datalog front end: a clause grammar
(M1), predicate-type resolution (M2), a bottom-up semi-naive
fixpoint (M3), magic-set rewriting (M4), stratified negation (M5),
and an aggregation library (M6).

Every one of those layers consumes an EDB that *someone has to
supply*. For the EDB that matters most on PaideiaOS — the
filesystem — the naive answer is catastrophic. A query as small as

```
datalog { child_of(?a, "/etc") }
```

would, under a materialise-first discipline, require the caller to
walk the entire filesystem and emit one `child_of/2` fact per edge
before the fixpoint could begin. On a tree with a million nodes
that is a million 64-byte fact records (64 MB) to answer a question
whose true answer set is perhaps forty entries.

The filesystem already knows the answer. It maintains parent/child
edges and a per-node type tag, and it exposes them through the
`TypedGraph` effect (FS §7.2) — a *typed, indexed* node graph.
R226.M7 exists to let a query reach that index directly.

## 2. The decision: an adapter plus a weak-import seam

The FS `TypedGraph` is a **kernel-side** surface. This library is a
user-space parser-tier satellite that must link and unit-test
standalone, with no kernel present — the entire R221..R229 test
corpus runs that way.

A direct syscall from this tier would:

- make the module unlinkable in the test harness, and
- hard-couple the parser tier to a kernel ABI that is still moving.

So M7 lands the **adapter** plus a **weak-import seam**, mirroring
the R133.M5/M6 pattern that R222.M6 (`dispatch_mode.pdx`) already
uses for `_dm_light_fn` / `_dm_spawn_fn`: a `.bss` function-pointer
slot that is **nil at boot**.

```
            raw datalog goal bytes   e.g.  child_of(?a, "/etc")
                          |
                          v  _tg_parse_goal
      +------------------------------------------+
      | R226.M7  TypedGraph::_tg_*               |
      |                                          |
      |   _tg_init              : scrub .bss     |
      |   _tg_register_walker   : install seam   |
      |   _tg_walker_installed  : feature probe  |
      |   _tg_parse_goal        : goal -> query  |
      |   _tg_walk              : query -> facts |
      +---------------------+--------------------+
                            |
                            v  weak-import fn-ptr seam (.bss)
      +------------------------------------------+
      | kernel-side FS TypedGraph effect walker  |
      |   (NOT in this tier; nil at boot)        |
      +---------------------+--------------------+
                            |
                            v  DE_FACT_BYTES (64 B) fact records
      +------------------------------------------+
      | R226.M3  DatalogEval EDB seed pool       |
      +------------------------------------------+
```

Three properties fall out of this shape:

1. **No kernel, no fault.** Every `_tg_walk` against a nil slot
   returns `TG_ERR_NO_WALKER` (0x6C06) — a well-defined, testable
   status, not a trap. The library boots and runs with the seam
   empty.
2. **No recompile on either side.** When the FS layer comes up it
   calls `_tg_register_walker(fn_ptr)` once; the same adapter starts
   producing real facts.
3. **A test double for free.** The unit corpus registers a synthetic
   walker that answers from a fixture tree. `_tg_register_walker` is
   deliberately idempotent and re-entrant so fixtures swap in and
   out between cases.

### 2.1 Why not a capability record instead of a raw pointer?

R229.M9 (`renderer.pdx`) installs a 32-byte *capability record* with
a magic and a kind byte rather than a bare pointer. That is the right
shape there, because the renderer must *discriminate* among several
capability kinds at every call.

Here there is exactly one seam with one signature, and the
discrimination that matters (which of the four relations) already
lives in the query record. A capability wrapper would add a magic
check and a kind dispatch to every walk and discriminate nothing.
The raw pointer plus a `_tg_walker_ready` flag is the honest
encoding. If M7.2 ever needs several walkers (say, one per mounted
filesystem), the slot becomes a table and `_tg_register_walker`
grows a mount-id argument — a change that does not touch the query
record or any of the four relations.

## 3. Built-in graph predicates

| Goal | Relation | Meaning |
|---|---|---|
| `child_of(?child, parent_path)` | 0 | `?child` ranges over the **direct** children of `parent_path`. |
| `descendant_of(?desc, ancestor_path)` | 1 | `?desc` ranges over the **transitive closure** of `child_of` under `ancestor_path`. |
| `parent_of(?parent, child_path)` | 2 | The **inverse** edge. |
| `has_type(?node, type_tag)` | 3 | **Typed-index lookup**: `?node` ranges over every node whose type tag equals `type_tag`. |

Two of these deserve comment.

**`descendant_of` is lifted, not derived.** A pure-datalog reading
would define it recursively from `child_of` and let the M3 fixpoint
compute the closure. Lifting it to the walker instead is the whole
point of M7: the FS owns an index that answers the closure without
materialising the intermediate levels, and the fixpoint cannot know
that. Deriving it would reintroduce exactly the blow-up M7 exists to
avoid.

**`has_type` is what makes the graph *typed*.** It is answered from
the FS type index, never by a scan. It is the predicate that
justifies the name of the effect, and the reason `TypedGraph` is not
simply a `Graph`.

`parent_of` yields at most one solution on a tree-shaped FS, but the
surface stays set-valued so a DAG-shaped or hardlink-shaped FS needs
no ABI change.

## 4. The GraphQuery record (32 B)

| offset | size | field | contents |
|---|---|---|---|
| 0x00 | 4 | `magic` | u32 — `'TGRQ'` (0x51524754 LE) |
| 0x04 | 1 | `relation` | u8 — 0 CHILD_OF, 1 DESCENDANT_OF, 2 PARENT_OF, 3 HAS_TYPE |
| 0x05 | 1 | `flags` | u8 — bit 0 BOUND_ARG0, bit 1 BOUND_ARG1, bit 2 ANCHOR_TRUNCATED |
| 0x06 | 2 | `reserved` | u16 — zeroed; M7.1+ flags |
| 0x08 | 8 | `anchor_path_hash` | u64 — FNV-1a 64 over the **full** bound argument |
| 0x10 | 16 | `anchor_inline` | u8[16] — first `min(len, 16)` bytes, NUL-padded |

Total 32 B (`TG_QUERY_BYTES`). The stride is a power of two so a
future per-session pool of in-flight queries indexes with
`shl idx, 5` and never a 2-op `imul r, imm`
(`feedback_pdx_encoder_pitfalls`).

### 4.1 Why both a hash and an inline prefix

They answer different questions, and neither alone is sufficient.

The **hash covers the full literal always**, even when the literal
is longer than 16 bytes. It is the authoritative identity: a walker
with its own path index resolves the query by hash in one probe, no
matter how long the path.

The **inline prefix** exists so the common case needs no second
lookup. Most FS anchors in practice (`/etc`, `/usr/bin`, `/tmp`) fit
in 16 bytes, and a walker can compare them directly without a
round-trip to a string table.

`anchor_inline` is a **NUL-padded prefix, not a C string**. A path
cannot contain NUL, so a walker reads bytes until the first NUL or
16 bytes, whichever comes first. A full 16 bytes means either
"exactly 16" *or* "truncated" — `flags` bit 2 (`ANCHOR_TRUNCATED`)
disambiguates, which is why that bit exists rather than being
inferred. A walker that needs the untruncated bytes resolves them
from its own index by hash.

The `reserved` u16 at 0x06 is deliberately left alone rather than
repurposed as an anchor-length field: M7.4 wants it as an
anchor-*count* for multi-anchor queries, and the NUL-padding plus
the truncation bit already make the length recoverable.

## 5. Binding modes

`flags` carries a general two-bit binding pattern, but **raw M7
accepts exactly one mode**: arg0 free, arg1 bound
(`flags & 3 == TG_FLAG_BOUND_ARG1 == 2`). That is the only mode the
four built-ins are declared in, and the only mode a typed index can
answer in sublinear time.

The other three patterns get a distinct, non-fatal status rather
than being silently mis-parsed:

| Pattern | Meaning | Raw M7 |
|---|---|---|
| arg0 free, arg1 bound | indexed lookup | **accepted** |
| both bound | ground check | `TG_ERR_UNSUPPORTED_MODE` |
| arg0 bound, arg1 free | inverse mode | `TG_ERR_UNSUPPORTED_MODE` |
| both free | full enumeration | `TG_ERR_UNSUPPORTED_MODE` |

M7.1 lifts the ground check (cheap: one index probe) and the inverse
mode (cheap: `parent_of` *is* the inverse of `child_of`, so the
rewrite is a relation swap). **Full enumeration stays refused** — an
unbounded FS walk is not a query. The two-bit flags field plus the
reserved u16 already carry the room to express the lifted modes
without an ABI break.

## 6. Public API

```
_tg_init() -> ()
```
Boot hook; defensive scrub of all five `.bss` slots. Cold-boot
`.bss` zero-init already satisfies the nil-walker semantic, so this
exists for test-time reset and chaos-restart (precedent: `_rd_init`
R229.M9, `_dm_init` R222.M6).

```
_tg_register_walker(fn_ptr) -> status
```
Install the seam. Validates `fn_ptr != 0` (`TG_ERR_BAD_PTR`) and
sets `_tg_walker_ready := 1`. Registering NULL is **rejected**
rather than treated as de-registration: it would be
indistinguishable from the cold-boot nil state and would silently
disarm the seam. An explicit `_tg_unregister_walker` is the M7.1
shape for that.

The walker's contract, which the adapter relies on:

```
walker(query_record, out_facts, out_cap) -> u64
    returns (n_facts << 32) | walker_status, SysV,
    preserving rbx / rbp / r12..r15 like any SysV callee.
```

```
_tg_walker_installed() -> u64
```
Feature probe; 1 iff a walker is installed. A caller gates
graph-lifted evaluation on this and falls back to the R226.M3
materialised-EDB path on 0, rather than discovering the gap through
a `TG_ERR_NO_WALKER` on the hot path.

```
_tg_parse_goal(bytes, len, out, out_cap) -> status
```
Recognize a built-in graph predicate goal into a 32-byte GraphQuery.
Accepted grammar:

```
WS*  name  WS* '(' WS* '?' ident  WS* ',' WS* '"' literal '"'  WS* ')' WS* <EOF>

WS      := ' ' (0x20) | '\t' (0x09)
name    := [a-z_]+        matched against the four built-ins
ident   := [A-Za-z_][A-Za-z0-9_]*
literal := any byte except '"' ; 1..256 bytes
```

Trailing garbage after the closing `)` is `MALFORMED`, not ignored:
a goal that only *prefix*-matches must not be silently accepted, or
`child_of(?a, "/etc") AND junk` would lift as if the conjunct did
not exist.

```
_tg_walk(query_record, out_facts, out_cap) -> (n_facts << 32) | status
```
Dispatch through the registered walker. On success the return value
is **the walker's own packed value passed through verbatim**, so the
walker and the adapter share one ABI. On walker failure the walker's
status is lifted into bits 63..32 and `TG_ERR_WALK_FAILED` occupies
the low half, so the caller keeps the underlying errno without
having to know the walker's band. This mirrors the R222.M6
`_dm_dispatch` LIGHT_FAILED / SPAWN_FAILED packing.

### 6.1 Why NOT_GRAPH_PRED is separate from MALFORMED_GOAL

This is the one status distinction a caller must not collapse.

- `TG_ERR_NOT_GRAPH_PRED` (0x6C03) means *the goal is well-formed but
  names a predicate this module does not own*. It is a **routing
  decision**: the caller hands the goal to the ordinary R226.M3
  evaluator and proceeds normally. It is not an error anyone should
  see.
- `TG_ERR_MALFORMED_GOAL` (0x6C04) means *the goal is not
  well-formed*. It is a **user error** and belongs in a diagnostic.

Collapsing them would either spam users with diagnostics for every
ordinary non-graph predicate, or silently swallow genuine syntax
errors. They are separate codes for that reason.

## 7. Status codes — band 0x6C00..0x6CFF

| Code | Name | Meaning |
|---|---|---|
| 0 | `TG_OK` | success |
| 0x6C00 | `TG_ERR_BAD_PTR` | NULL where non-NULL required |
| 0x6C01 | `TG_ERR_OUT_TOO_SMALL` | `out_cap` < 32 (parse) or < 64 (walk) |
| 0x6C02 | `TG_ERR_BAD_RECORD` | bad `'TGRQ'` magic, or relation > 3 |
| 0x6C03 | `TG_ERR_NOT_GRAPH_PRED` | routing: not a built-in (see §6.1) |
| 0x6C04 | `TG_ERR_MALFORMED_GOAL` | grammar violation |
| 0x6C05 | `TG_ERR_UNSUPPORTED_MODE` | binding pattern not arg0-free/arg1-bound |
| 0x6C06 | `TG_ERR_NO_WALKER` | seam still nil |
| 0x6C07 | `TG_ERR_WALK_FAILED` | walker returned non-zero |
| 0x6C08 | `TG_ERR_ANCHOR_TOO_LONG` | literal > 256 bytes |
| 0x6C09 | `TG_ERR_GOAL_TOO_LONG` | `len` > 512 bytes |

0x6C10..0x6C1F are walker statuses (`FSGW_ERR_*` in
`src/kernel/core/fs/graph_walk.pdx`), which `_tg_walk` lifts into bits
63..32 under `TG_ERR_WALK_FAILED`. The rest is reserved. The band is
disjoint from every sibling R226 arm (0x6700 M3, 0x6900 M4, 0x6A00
M5, 0x6B00 M6, 0x6400 M2, 0x6D00 M8); the next free kilo-step is
0x6E00..0x6EFF. A downstream compound-error dispatcher
discriminates this module via `shr r, 8; cmp r, 0x6C`.

## 8. Acceptance fixture

```
datalog { child_of(?a, "/etc") }
```

With a walker registered over a fixture tree, the goal walks the FS
graph and returns the children of `/etc`:

1. `_tg_parse_goal` over `child_of(?a, "/etc")` yields a 32-byte
   record: magic `'TGRQ'`, relation 0, flags 2 (`BOUND_ARG1`; bit 2
   clear since `/etc` is 4 bytes), `anchor_path_hash` = FNV-1a 64 of
   `"/etc"`, `anchor_inline` = `2F 65 74 63` + twelve NUL bytes.
2. `_tg_walk` validates the record, finds the seam non-nil, bumps
   `_tg_walk_count`, and indirect-calls the walker.
3. The walker emits one 64-byte `DE_FACT_BYTES` record per child and
   returns `(n << 32) | 0`.
4. `_tg_walk` accumulates `n` into `_tg_fact_total`, records
   `_tg_last_status = 0`, and returns the walker's packed value
   verbatim.

The real walker is `fs_graph_walk` (§12 M7.2) over a tmpfs tree with
`/etc/{passwd,hosts,ssl/}`; `tests/fs/test_tg_fs_walk.pdx` links the
library with the kernel VFS at L1 and checks all three children. A
walked fact's payload layout is `TG_FACT_*` in `typed_graph.pdx`: the
fact keeps a name prefix inline and the full name sits in the output
buffer's tail, so names reach `TG_FACT_NAME_MAX` and the buffer, not a
fixed count, bounds the facts per walk.

With **no** walker registered, step 2 instead returns
`TG_ERR_NO_WALKER` (0x6C06) and the caller falls back to the M3
materialised-EDB path. Both halves of that behaviour are the test.

## 9. Encoder discipline

Per `feedback_pdx_encoder_pitfalls`, verified by grep over the
landed file:

- No `test rN, rN` — every zero test is `cmp rN, 0`.
- No `and rN, imm64`. The low-32 extraction in `_tg_walk` uses
  `shl r, 32; shr r, 32` (house idiom; precedent `_wp_cols`,
  `_rd_render_table`) precisely **because** `and rax, 0xFFFFFFFF`
  would sign-extend the imm32 to `0xFFFFFFFFFFFFFFFF` and silently
  become a no-op.
- No 2-op `imul r, imm`. There is no multiply in the module at all;
  `_tg_fnv1a64` uses the one-op `mul rcx` form, a different
  instruction.
- No multiline `pub let`.
- Module basename matches filename: `typed_graph.pdx` ↔ `TypedGraph`.
- Every label is prefixed `tg_` — never a bare `loop` / `if` /
  `let` / `fn` / `ret` / `done`. `tg_` is disjoint from every landed
  prefix, including the near-misses `te_` (R229.M3 TypeEnv) and
  `tf_` (R229.M10 TurnFingerprint).
- No chained-displacement `[reg + a + b]`. Every composite address
  is precomputed into a scratch register with successive `add`s. The
  only indexed forms are two-term `[base + index * 1]`.
- The four predicate-name comparisons load 8 name bytes as one u64
  and compare against a **register-staged** imm64, never a
  `cmp r, imm64`. The constants were machine-verified against the
  byte strings, not hand-derived:

  | name | first 8 bytes, LE u64 | tail |
  |---|---|---|
  | `child_of` | `0x666F5F646C696863` | — |
  | `has_type` | `0x657079745F736168` | — |
  | `parent_of` | `0x6F5F746E65726170` | `'f'` 0x66 |
  | `descendant_of` | `0x61646E6563736564` | `"nt_of"` |

  Each 8-byte load is only reached once the scanned name length is
  known to be ≥ 8, so it never reads past `len`.

## 10. Register liveness and stack alignment

Per the Wave 116/129/134/135 lessons.

**Liveness.** `_tg_parse_goal` is the only entry point with a nested
CALL during a live parse. Everything that must survive it lives in a
callee-save register (`rbx` = bytes, `r12` = len, `r13` = out,
`r14` = anchor_ptr, `r15` = anchor_len) or in the 16-byte frame
(`[rsp+0]` = relation code). `r8`–`r11` and `rax`/`rcx`/`rdx` are
treated as **dead** across the CALL and every one of them is
recomputed afterwards.

`_tg_fnv1a64` is a pure leaf with an explicit clobber contract:
destroys `rax, rcx, rdx, r8, r9, r10, r11`; preserves
`rbx, rbp, r12..r15`. Its caller depends on exactly that.

**The Wave 135 `_s_dense_lookup` failure mode.** Several helpers here
**open with `lea r11, [rip + sym]`** and therefore destroy `r11` on
entry: `_tg_init`, `_tg_register_walker`, `_tg_walker_installed`, and
the post-CALL telemetry block of `_tg_walk`. Each one says so in its
header comment. No call site in this module holds a live value in
`r11` across any of them, and `_tg_walk` re-issues the `lea` after
*every* nested CALL rather than reusing a stale `r11`.

`_tg_walk`'s indirect call marshals `rdi`/`rsi`/`rdx`. Neither `rsi`
nor `rdx` is written between entry and the call site, so the
originals are live; `mov rdi, rbx` is re-issued immediately
beforehand as belt-and-braces, so a future edit to the guard block
cannot silently break the marshalling.

**Alignment.** Entry `rsp%16 == 8`. Each push subtracts 8, so after
*k* pushes `rsp%16 == 8*(1-k) mod 16` — an **odd** *k* lands on 0.

| function | pushes | pad | `rsp%16` at CALL |
|---|---|---|---|
| `_tg_init` | 0 | 0 | no CALL |
| `_tg_register_walker` | 0 | 0 | no CALL |
| `_tg_walker_installed` | 0 | 0 | no CALL |
| `_tg_fnv1a64` | 0 | 0 | no CALL |
| `_tg_walk` | 1 (`rbx`) | 0 | **0** |
| `_tg_parse_goal` | 5 | `sub rsp, 16` | **0** |

The `sub rsp, 16` in `_tg_parse_goal` buys one slot that is actually
used (`[rsp+0]` = relation) plus 8 bytes of pad; 16 rather than 8 is
deliberate so the frame stays 16-byte-granular and an M7.1 slot can
be added at `[rsp+8]` without re-deriving the alignment.

## 11. Linker dependencies

R226.M7 raw has **zero intra-library CALL edges**. `_tg_parse_goal`
calls only `_tg_fnv1a64`, which is replicated inside the module
(byte-for-byte identical to `_de_fnv1a64` / `_pt_fnv1a64` /
`_cmd_sig_fnv1a64` / `_cmdreg_fnv1a64` / `_fi_fnv1a64` /
`_ha_fnv1a64`) so the module links standalone — the parser-tier
satellite convention. One R226.M3 constant is duplicated as a
`pub let` literal (`TG_DE_FACT_BYTES = 64`, mirroring
`DE_FACT_BYTES`) for the same reason; it must track that symbol if
the fact stride ever changes.

`_tg_walk`'s indirect call through `_tg_walker_fn` is a **weak-import
seam, not a link-time dependency**. The linker resolves nothing on
behalf of the kernel-side FS layer, and the module links and
unit-tests with no kernel present.

## 12. Forward path

| milestone | work |
|---|---|
| **M7.1** | Lift the ground-check and inverse binding modes (§5); both fit the existing flags byte with no record change. Add `_tg_unregister_walker`. |
| **M7.2** | Landed: `fs_graph_walk` (`src/kernel/core/fs/graph_walk.pdx`) answers `child_of` from the VFS. This library is not linked into the kernel, so FS bring-up cannot register it; whichever process links both registers it (the L1 test today). |
| **M7.2b** | Kernel half landed: syscall 140 `sys_fs_graph_walk` (`R_SYS_FS_READ`) runs the walk on a per-call frame, resolves a relative anchor against the caller's cwd, refuses an anchor whose mode withholds other read+search (`FSGW_ERR_DENIED`), and pages by the readdir resume cursor. Open: the shell registers the `sys_fs_graph_walk` shim as its walker at start, and `FSGW_ERR_DENIED` joins the walker band. |
| **M7.3** | Teach `_de_fire_rules_round` (R226.M3, still stubbed) to recognise a built-in graph predicate in a rule body and seed the delta pool via `_tg_walk` instead of scanning the materialised EDB. That edge is a CALL from `datalog_eval.pdx` **into** this module, never the reverse, so no cycle is created. |
| **M7.4** | Multi-anchor queries (an anchor *set* rather than a single path) via the reserved u16 at `[query+6]` as an anchor-count field plus an out-of-line anchor vector. |

---

**Upstream:** paideia-os#2698 (R226.M7 TypedGraph), umbrella
paideia-os#2490 (R226 datalog).
**Implementation:** `tools/user/libpdx-pds-parser/src/typed_graph.pdx`.
**Band reservation + linker notes:**
`tools/user/libpdx-pds-parser/caps.decl`.
