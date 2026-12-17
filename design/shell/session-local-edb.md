# Session-local EDB — `assert` / `retract` scoped to a REPL session

**Milestone:** R226.M8 (paideia-os#2699)
**Umbrella:** R226 datalog (paideia-os#2490)
**Module:** `tools/user/libpdx-pds-parser/src/session_edb.pdx` — `SessionEdb`
**Error band:** `0x6D00..0x6DFF`
**Status:** landed

---

## 1. The problem

R226.M3 (`datalog_eval.pdx`) landed a bottom-up semi-naive evaluator over
a 1024-slot IDB. Every fact in that pool comes from program text the
shell loaded: it is global, it is derived or declared, and it outlives
every session equally. That is the right lifetime for a loaded program
and the wrong lifetime for the thing a user types at a prompt.

A semantically-queryable terminal needs the other half. When someone
types

```
assert owner("build.log", alice).
```

that fact must be visible to the next query they run, and to the one
after that, and it must vanish when they close the session — without
polluting the global IDB that a second concurrent session is querying,
and without surviving into whoever next gets that session id.

R226.M8 is that half: a per-session extensional database with
session-scoped lifetime, written by `assert`, unwritten by `retract`,
read by the same query path that reads the global IDB.

## 2. The decision that shapes everything else

**The session Fact record is byte-identical to the global one.**

Not "similar", not "a superset" — the same 64 bytes, the same `'DFCT'`
magic, the same field offsets as R226.M3's `DE_OFF_FACT_*`:

| offset | size | field |
|-------:|-----:|-------|
| 0  | 4  | `magic` — `'DFCT'` (0x54434644 LE) live, `'DTMB'` (0x424D5444 LE) tombstoned |
| 4  | 2  | `predicate_idx` — 0..0xFFFE live, 0xFFFF tombstoned |
| 6  | 2  | `arity` — 0..8 |
| 8  | 8  | `arg_hash` — FNV-1a 64 over `arg_values_inline[0..len)` |
| 16 | 48 | `arg_values_inline` — caller bytes, zero-padded |

The alternative was a leaner session record (drop `arity`, inline fewer
argument bytes, use a 32-byte stride) and a translation step at query
time. That alternative is worse in a way that compounds: every
downstream consumer of a result set — the renderer, an R226.M6
aggregator fold, an R226.M4 magic-set adornment walk, the R229.M9
tabular formatter — would need to know which pool each row came from,
and would need a branch for it. Identity removes the question. A REPL
dispatch answers a user query by issuing

```
_de_query (predicate_idx, out_facts,                  out_cap)
_sedb_query(sid, predicate_idx, out_facts + n_global * 64, out_cap - n_global * 64)
```

and hands the concatenation downstream as one array. Nothing below that
point can tell, or needs to.

Two consequences follow, and both are load-bearing rather than
decorative:

1. **`_sedb_fnv1a64` is a byte-for-byte replica of `_de_fnv1a64`.** An
   `arg_hash` stamped by `_sedb_assert` must equal the one
   `_de_add_fact` stamps for the same argument bytes, or a consumer
   that dedups across the union would see two records for one fact. The
   leaf is replicated rather than called so the module links standalone
   — the same choice the five other parser-tier FNV leaves made — but
   here the *identity* of the replica, not merely its presence, is a
   correctness property.

2. **Tombstones must be invisible to `_de_query`.** See §4.

## 3. Geometry — mirroring R229.M2's session discipline

R229.M2 (`session_env.pdx`) set the house pattern for per-session
parser-tier state: 8 sessions, a power-of-two row stride, a `u64` head
table, a `jae` bound check against the cap, a singleton `.bss` with no
cross-module call. R226.M8 mirrors it at a larger stride.

```
_sedb_fact_pool    32768 B  = 8 sessions x 64 facts x 64 B
_sedb_head_table      64 B  = 8 x u64
_sedb_init_state       8 B  = 0 uninitialised / 1 initialised
                   -------
                   32840 B  singleton .bss
```

| derived address | expression | shift |
|---|---|---|
| session row base | `_sedb_fact_pool + sid * 4096` | `shl r, 12` |
| slot address | `row_base + slot_idx * 64` | `shl r, 6` |
| head counter | `_sedb_head_table + sid * 8` | `shl r, 3` |

All three strides are powers of two, so none of them needs a two-operand
`imul r, imm` — the encoder gap this library trips over most often.

### Head is a high-water mark, not a live count

`head[sid]` records how far into the row anything has ever been written.
Slots below it are each either LIVE or a TOMBSTONE; slots at or above it
are untouched zeros. Three operations read it and one writes it:

- `_sedb_assert` scans `[0, head)`, and appends at `head` only when the
  scan found neither a live match nor a reclaimable tombstone.
- `_sedb_retract` and `_sedb_query` scan `[0, head)` and never write it.
- `_sedb_init_session` / `_sedb_drop_session` reset it to zero.

Retract does **not** decrement it. Decrementing would be wrong — the
retracted slot is usually not the last one — and compacting (sliding the
tail down) is real work that M8 defers. What M8 does instead is cheaper
and bounded: `_sedb_assert` remembers the **first** tombstone it passes
during its scan and writes there if no live match turns up. An
assert / retract / assert cycle on one predicate therefore occupies one
slot forever rather than ratcheting the high-water mark toward the
64-slot cap. Full compaction lands at M8.1 behind the same ABI.

## 4. Tombstone discipline — why `retract` stamps two fields

This is the subtle part, and it is a direct consequence of §2.

`_de_query` discriminates facts by `predicate_idx` at `[+4..+6]`
**alone**. It does not read the magic — it has never needed to, because
every record in `_de_idb_facts` below `_de_idb_count` is live by
construction. A session pool with tombstones breaks that assumption.

So a tombstone that merely cleared the magic would still carry
`predicate_idx == 0` in its now-zeroed header, and would answer a
`_de_query` for predicate 0 with a fact the user had explicitly
retracted. The byte-identity that makes the union free in §2 is exactly
what makes this failure mode reachable.

`_sedb_retract` therefore stamps **both** halves:

```
magic         := 'DTMB'  (0x424D5444 LE)   -- so _sedb_query skips it
predicate_idx := 0xFFFF                     -- so _de_query skips it
```

`0xFFFF` is not an arbitrary choice. It is already the family-wide
never-a-real-predicate sentinel: R226.M5 Strata's `STR_SENTINEL_MISS`,
returned by `_s_dense_lookup` on a miss, by `_s_dense_insert` on pool
exhaustion, and by `_s_predicate_stratum` on a miss. Reusing it means
the standing constraint this design places on the rest of the R226
family — *no predicate may ever be interned at index 0xFFFF* — is one
the family already honours.

`arity`, `arg_hash` and `arg_values_inline` are left intact on a
tombstone. Nothing reads them while the magic reads `'DTMB'`, leaving
them costs nothing, and a post-mortem pool dump can then show what was
retracted. This is the zero-cost-tombstone shape R229.M2's
`_se_unset_binding` established.

## 5. Public API

```
_sedb_init()                                          -> ()
_sedb_init_session(session_id)                        -> errno
_sedb_assert(session_id, predicate_idx, arity,
             arg_values_ptr, arg_values_len)          -> errno
_sedb_retract(session_id, predicate_idx, arg_hash)    -> errno
_sedb_query(session_id, predicate_idx,
            out_facts, out_cap)        -> (n_facts << 32) | status
_sedb_drop_session(session_id)                        -> errno
_sedb_fnv1a64(ptr, len)                -> u64            (internal)
```

### `_sedb_init`

Boot hook, idempotent via `_sedb_init_state`. Scrubs the 64-byte head
table; does **not** scrub the 32 KiB fact pool. `.bss` is already zero
at real boot, and no slot above a session's head is reachable, so
zeroing the heads reclaims the pool logically. The scrub exists for
chaos-restart re-entry. Called lazily by `assert` / `retract` / `query`,
so no caller is obliged to sequence it.

### `_sedb_init_session` / `_sedb_drop_session`

Both zero the 4096-byte row and the head counter. `init_session` is the
real body; `drop_session` forwards to it with one nested `CALL` rather
than duplicating a 512-store loop.

They are two symbols rather than one because they are two different
events with two different audit trails — R229.M3's session-attach path
and R127.M6's teardown cascade — and because M8.1 gives drop a distinct
body: it must additionally release the out-of-line argument-value arena
extents that M8.1's long-argument path allocates. Collapsing them now
would have to be undone then.

`init_session` also sets `_sedb_init_state := 1` inline. Without it, a
session attached by `init_session` and then written by `assert` would
see assert's lazy `_sedb_init` fire and scrub every head in the table.
That scrub is harmless *today* — the only writer that makes a head
non-zero is `assert`, which calls `_sedb_init` before it writes — but it
is harmless by accident. The inline sentinel makes it harmless by
construction.

### `_sedb_assert` — last-wins on `(predicate_idx, arg_hash)`

1. Validate `session_id < 8`, `arity <= 8`, `arg_values_len <= 48`, and
   `arg_values_ptr != 0` whenever the length is non-zero.
2. Stage the 64-byte Fact on the stack — zero-fill, magic, the two
   `u16`s, the argument byte-copy. This happens **before** any `CALL`,
   so `predicate_idx` (rsi) and `arity` (rdx) are consumed while still
   live in their caller-saved registers.
3. `CALL _sedb_init`, then `CALL _sedb_fnv1a64` over the staged argument
   bytes; stamp the result as `arg_hash`.
4. Scan `[0, head)`. A LIVE slot with matching `predicate_idx` **and**
   matching `arg_hash` is a hit: overwrite it in place. Otherwise
   remember the first tombstone passed.
5. No hit → write the remembered tombstone; else append at `head` if
   `head < 64` and bump it; else `SEDB_ERR_POOL_FULL`.

`(predicate_idx, arg_hash)` is the fact's **identity** in this module by
API design, not an approximation of one — `_sedb_retract` takes exactly
that pair as its key. So last-wins on `arg_hash` is the defined
semantics, not a hash-collision shortcut. M8.1 adds an
`_sedb_assert_exact` that additionally runs R226.M3's `_de_fact_eq`
eight-word compare for callers who want byte identity, which is also the
first real link edge from this module into `datalog_eval.pdx`.

### `_sedb_query`

Shape-identical to `_de_query` plus the `'DFCT'` magic check that
excludes tombstones, scoped to one session row. Copies up to
`out_cap / 64` matching records at a 64-byte stride and returns
`(n_written << 32) | status`.

## 6. Status taxonomy — band `0x6D00..0x6DFF`

```
SEDB_OK                  = 0
SEDB_ERR_BAD_SESSION     = 0x6D00   session_id >= 8
SEDB_ERR_BAD_PTR         = 0x6D01   NULL where non-NULL required
SEDB_ERR_BAD_ARITY       = 0x6D02   arity > 8
SEDB_ERR_ARGS_TOO_BIG    = 0x6D03   arg_values_len > 48
SEDB_ERR_POOL_FULL       = 0x6D04   head == 64, no reclaimable tombstone
SEDB_ERR_NOT_FOUND       = 0x6D05   retract miss
SEDB_ERR_OUT_TOO_SMALL   = 0x6D06   out_cap < 64
```

`0x6D07..0x6DFF` is reserved for M8.1+ (`SEDB_ERR_ARENA_FULL`,
`SEDB_ERR_SESSION_NOT_ATTACHED`, `SEDB_WARN_COMPACTED`).

Adjacent R226 bands: `0x6700..0x67FF` DatalogEval (M3), `0x6900..0x69FF`
MagicSet (M4), `0x6A00..0x6AFF` Strata (M5), `0x6B00..0x6BFF`
Aggregates (M6), `0x6C00..0x6CFF` TypedGraph (M7, the parallel arm of
this wave). `0x6E00..0x6EFF` stays reserved.

## 7. Acceptance — the ten-turn trace

The acceptance criterion for #2699 is a ten-turn session that asserts
and queries user facts and shows that retract removes them. The trace
below is normative: each row gives the call, the expected return, and
the resulting pool state for session 3. `H` is `head[3]`; the slot
column shows `L` for a live slot and `T` for a tombstone.

Fixture: predicate `owner` interned at index 7, predicate `tag` at
index 9. `h("build.log",alice)` abbreviates the FNV-1a 64 of that
argument byte-string; the three hashes used are written `hA`, `hB`,
`hC`.

| # | call | returns | H | slots 0..2 |
|--:|------|---------|--:|------------|
| 1 | `_sedb_init_session(3)` | `SEDB_OK` | 0 | — |
| 2 | `_sedb_assert(3, 7, 2, "build.log\0alice", 15)` | `SEDB_OK` | 1 | `0:L(7,hA)` |
| 3 | `_sedb_query(3, 7, out, 640)` | `(1 << 32) \| 0` | 1 | unchanged |
| 4 | `_sedb_assert(3, 7, 2, "notes.md\0bob", 12)` | `SEDB_OK` | 2 | `0:L(7,hA) 1:L(7,hB)` |
| 5 | `_sedb_query(3, 7, out, 640)` | `(2 << 32) \| 0` | 2 | unchanged |
| 6 | `_sedb_assert(3, 9, 1, "urgent", 6)` | `SEDB_OK` | 3 | `+ 2:L(9,hC)` |
| 7 | `_sedb_query(3, 7, out, 640)` | `(2 << 32) \| 0` — the `tag` fact is not returned | 3 | unchanged |
| 8 | `_sedb_retract(3, 7, hA)` | `SEDB_OK` | 3 | `0:T 1:L(7,hB) 2:L(9,hC)` |
| 9 | `_sedb_query(3, 7, out, 640)` | `(1 << 32) \| 0` — only `hB` | 3 | unchanged |
| 10 | `_sedb_retract(3, 7, hA)` | `SEDB_ERR_NOT_FOUND` (0x6D05) | 3 | unchanged |

Four further properties the same fixture pins, each one a line of the
M8.1 corpus:

- **Cross-turn persistence.** No state is carried in any caller frame:
  turns 3, 5, 7 and 9 each re-enter cold and read the same `.bss`. This
  is what "survives across REPL turns" reduces to mechanically.
- **Tombstone reclamation.** A turn 11 of
  `_sedb_assert(3, 7, 2, "other.txt\0carol", 15)` returns `SEDB_OK`
  with `H` still 3 — the fact lands in the reclaimed slot 0, not at
  slot 3.
- **Last-wins.** Re-asserting `(7, hB)` with a different `arity`
  overwrites slot 1 in place; `H` stays 3 and a query for 7 still
  returns one record.
- **Session isolation and drop.** `_sedb_query(5, 7, out, 640)` returns
  `(0 << 32) | 0` throughout. `_sedb_drop_session(3)` then makes
  `_sedb_query(3, 7, out, 640)` return `(0 << 32) | 0`.

The executable corpus lands at M8.1 against the R221.M9 property-test
harness slot, alongside the other R226 arms' deferred fixtures
(R226.M4.3's 20-test corpus, R226.M5.2's 15-test corpus, R226.M6.2's
20-test aggregate corpus). This satellite carries no `tests/` directory
at the time of writing; M8.1 is the first landing that will create one
for the R226 family.

## 8. Interactions

| module | relationship |
|---|---|
| R226.M3 DatalogEval | Fact record byte-identical; FNV leaf replicated byte-for-byte. No link edge at M8 — the REPL dispatch unions the two query results. M8.1 adds the first real edge (`_de_fact_eq`). |
| R226.M2 PredicateTypes | `predicate_idx` is opaque here; the caller resolved the surface name through `_pt_lookup` first. Argument typechecking is R226.M9. |
| R226.M5 Strata | Supplies the `0xFFFF` never-a-real-predicate sentinel this module stamps into tombstones. |
| R226.M6 Aggregates | Folds `_sedb_query` output exactly as it folds `_de_query` output — the byte identity is what makes that true without a branch. |
| R229.M2 SessionEnv | The 8-session scoping precedent this module mirrors: same cap, same head-table shape, same `jae` bound check, same sibling-`.bss`-no-cross-call posture. |
| R127.M1 shell_session | Validates `session_id` against `ss_row_in_use` before the call; this module only range-checks against 8. |
| R127.M6 teardown | Gains a cascade step calling `_sedb_drop_session`. Until it lands, sid reuse is covered by the next `_sedb_init_session`. |

## 9. Encoder discipline and frame audit

Every function's frame was audited against the two failure modes this
family keeps re-shipping: a comment that describes a spill the code
never performs, and a `sub rsp` pad that is off by eight.

Entry `rsp % 16 == 8` throughout.

| function | pushes | pad | at each nested CALL | nested CALLs |
|---|--:|--:|---|--:|
| `_sedb_init` | 0 | — | leaf | 0 |
| `_sedb_init_session` | 0 | — | leaf | 0 |
| `_sedb_fnv1a64` | 0 | — | leaf | 0 |
| `_sedb_drop_session` | 0 | 8 | `8 + 8 = 16`, `% 16 == 0` | 1 |
| `_sedb_assert` | 6 | 72 | `8 + 48 + 72 = 128`, `% 16 == 0` | 2 |
| `_sedb_retract` | 4 | 8 | `8 + 32 + 8 = 48`, `% 16 == 0` | 1 |
| `_sedb_query` | 6 | 8 | `8 + 48 + 8 = 64`, `% 16 == 0` | 1 |

An **even** push count does not realign: six pushes leave
`(8 + 48) % 16 == 8`, so the pad must be `8 mod 16`. `_sedb_assert`
needs 64 bytes of staged Fact, so the pad is 72 — not 64 and not 80,
either of which would be the exact off-by-eight shipped three times
recently.

On liveness, the one place a caller-saved register has to cross a `CALL`
is `_sedb_query`: `session_id` arrives in `rdi`, which dies at
`call _sedb_init`. It is spilled to `[rsp+0]` before the call and
reloaded after — **the spill instruction is emitted, not merely
described in the frame comment.** Everywhere else, values that must
survive a call are placed in callee-saves (`rbx`, `rbp`, `r12`–`r15`,
each pushed and popped on a single funnelled epilogue path) or computed
after the last call. In `_sedb_assert`, `predicate_idx` and `arity` are
consumed into the staged record *before* the first call and re-read from
`[rsp+4]` and `[rsp+6]` afterwards, so nothing caller-saved is live
across a boundary at all. No scan loop in this module contains a `CALL`,
which is what makes `rax`/`rcx`/`rdx`/`r8`–`r11` free scratch inside
them.

Encoder rules observed: no `test rN, rN` (every zero check is
`cmp reg, 0`); no `and rN, imm64` (the only mask is the shift pair
`shl r, 48; shr r, 48`); no two-operand `imul r, imm` (strides are
`shl 12` / `shl 6` / `shl 3`, the packed return is `shl rax, 32`); no
multiline `pub let`; module basename `SessionEdb` matches
`session_edb.pdx`; no three-term `[reg + a + b]` displacement — every
slot address is precomputed into a scratch register; all labels prefixed
`sedb_`, none of them a reserved keyword.

The "no reclaim slot yet" sentinel in `_sedb_assert`'s
tombstone-reclamation scan is `0` in r15 (a slot address is never 0),
tested with `cmp r15, 0`. An earlier draft used a `-1` sentinel, but
paideia-as 0.37.0 rejects `mov reg, -1` with U1606 (negative
immediates do not parse), so no negative immediate appears in this
module.

`sedb_` does not collide with R229.M2's `se_`: the prefixes are
underscore-anchored, and `se_` cannot prefix-match `sedb_` because the
character after `se` is `d`, not `_`. Same anchoring that keeps
`cc_`/`cf_` and `mf_`/`ml_` disjoint elsewhere in the library.

## 10. Forward path

| milestone | content |
|---|---|
| R226.M8.1 | Retract-time compaction (head becomes the live count); `_sedb_assert_exact` with the full `_de_fact_eq` compare; out-of-line arg-value arena for `arg_values_len > 48`; the executable ten-turn corpus. |
| R226.M8.2 | Per-session secondary index (`predicate_idx` → slot bitmap) so query is O(live facts for p) rather than O(head). |
| R226.M9 | Query-time type-check — `_pt_check_call` against the asserted argument vector, at assert time rather than at query time. |
| R226.M10 | Progress emission over long session-EDB scans. |

---

**Upstream:** paideia-os#2490 (R226 datalog umbrella), paideia-os#2699
(this milestone), paideia-os#2694 (R226.M3 DatalogEval),
paideia-os#2693 (R226.M2 PredicateTypes), paideia-os#2696 (R226.M5
Strata), paideia-os#2720 (R229.M2 SessionEnv).
