# Query-time type-check and rejection (R226.M9)

**Status:** landed (raw M9)
**Upstream:** paideia-os#2700 (R226.M9), umbrella paideia-os#2490 (R226 datalog)
**Module:** `tools/user/libpdx-pds-parser/src/query_check.pdx`, module `QueryCheck`
**Status band:** `0x6E00..0x6EFF`
**Substrate:** paideia-os#2693 (R226.M2 PredicateTypes), paideia-os#2688
(R225.M7 DiagReport), paideia-os#2692 (R226.M1 Datalog parser)

---

## 1. The gap this closes

Three pieces of the datalog surface were already in the tree and none of
them typed a query.

`_dl_parse` (R226.M1) turns program text into 48-byte `Clause` records.
For a Query (`?- Body .`) it reports a *body span* -- `body_offset`,
`body_len` -- plus a shallow `n_body_atoms` count obtained by counting
depth-0 commas. It does not split the body into goals and it knows
nothing about types; that is deliberate, and the module says so.

`_pt_lookup` / `_pt_check_call` (R226.M2) own the predicate catalogue
and the per-position compatibility rule, but their surface is
caller-driven: the lookup wants a name span, the check wants an already
resolved 64-byte `PredicateRecord` plus a pre-computed vector of actual
type codes.

`_dr_build` (R225.M7) emits a 128-byte `'DIAG'` record from a code, a
span and three inline strings.

Nothing turned query *text* into the inputs the middle layer wants, and
nothing turned the middle layer's verdicts into the bottom layer's
records. R226.M9 is that glue, and it is also the **rejection gate**:
the planner is expected to run `_qc_check_query` before `_de_query`
(R226.M3) and refuse a query outright on a non-zero status rather than
evaluating ill-typed goals.

```
            query body text  (Clause.body_offset / body_len)
                            |
                            v
          _qc_goal_end  -- depth-0 comma split, one goal per step
                            |
                            v
          _qc_parse_goal -- negation prefix, predicate name,
                            term list, per-term classifier
                            |
             +--------------+--------------+
             v                             v
        _pt_lookup                   _pt_check_call
         miss -> E1020               verdict -> E1021 / E1022
             |                             |
             +--------------+--------------+
                            v
                        _dr_build
            one 128 B 'DIAG' per fault, chained at [+120]
```

The E1023 safety check sits outside that diagram because it is a
whole-query property; see section 5.

---

## 2. What is checked, and in what order

Per goal, first fault wins and short-circuits *that goal*; sibling goals
are still checked.

| # | Check | Mechanism | Code |
|---|---|---|---|
| 1 | Predicate is registered | `_pt_lookup` returns `PT_ERR_UNKNOWN_PREDICATE` | `E1020` = `0x6E10` |
| 2 | Arity agrees | u16 at `record+4` vs parsed term count | `E1021` = `0x6E11` |
| 3 | Each argument's type is compatible | `_pt_check_call` returns `PT_ERR_TYPE_MISMATCH` | `E1022` = `0x6E12` |
| 4 | No variable occurs only under negation | polarity scan over the whole query | `E1023` = `0x6E13` |

The ordering is not arbitrary. An unknown predicate has no signature, so
arity and types are unanswerable. A wrong arity makes per-position
comparison meaningless (position 3 of a 2-ary call has no counterpart).
Reporting the most specific *answerable* fault is what lets the REPL's
error reporter pick one E-number without a secondary classifier --
exactly the discipline R223.M7 `_st_check_duality` established.

The band-plus-`0x10` placement of the E102N family mirrors R226.M2
(`E0900..E0902` at `0x6410..0x6412`) and R227.M3 (`E1100..E1103` at
`0x5910..0x5913`). The code written into the `'DIAG'` record's u16 field
is the `QC_E102N` value itself, so `_dr_render_lsp` emits
`"code":"E6E10"` and a compound-error dispatcher discriminates this
substrate with `shr r, 8; cmp r, 0x6E`.

---

## 3. The term classifier, and why E1022 needs ground constants

`_qc_parse_goal` assigns a type code to each term from its surface
shape:

| Surface | Code | Name |
|---|---|---|
| `?X`, `X` (uppercase-initial) | 10 | `PT_TYPE_VAR` |
| `_` (bare) | 11 | `PT_TYPE_WILD` |
| `42` | 1 | `SS_TYPE_U64` |
| `-42` | 2 | `SS_TYPE_I64` |
| `"abc"` | 3 | `SS_TYPE_STR` |
| `abc`, `_abc` | 3 | `SS_TYPE_STR` |

Both `?X` and `X` are accepted as variables. R226.M1's parser uses the
uppercase-initial Prolog convention; the PDS shell surface writes `?X`.
Supporting both costs one `cmp` and avoids pinning the module to
whichever convention the shell settles on.

`_pt_check_call` treats `PT_TYPE_VAR` and `PT_TYPE_WILD` as compatible
with any ground type **on either side**. The consequence is deliberate
and should not be "fixed" without a decision:

> A query goal whose arguments are all variables can never raise E1022.
> Only E1020 or E1021 are reachable for it.

That is the correct Datalog reading -- a variable is a binder, not a
value, and `qcedge(?X, ?Y)` is a legitimate request to enumerate the
relation regardless of its column types. Type faults are reachable only
where the query *pins a ground constant* into a typed position. It is
why every E1022 case in the acceptance corpus (section 7) pins one.

`_` is classified `PT_TYPE_WILD` only when bare: `_abc` is an ordinary
identifier constant. And `_` is never harvested into the variable table,
because an anonymous placeholder has no identity -- `not p(_)` is not an
unsafe negation, and two `_` in different goals are not the same
variable.

---

## 4. Position location: a duplicated rule, held loudly

`_pt_check_call` returns a verdict and no position. A diagnostic that
says *"argument 2 of `qcage/2` expected u64, got str"* needs the index.

R226.M9 therefore carries `_qc_first_mismatch`, a pure-leaf **position
locator** that re-walks the same two byte vectors applying the same
compatibility rule and returns the first offending index. It runs only
after `_pt_check_call` has already returned `PT_ERR_TYPE_MISMATCH`. The
verdict is never this module's; the locator answers only "where".

This is a duplicated rule and therefore a drift hazard. R226.M2 has a
planned M2.2 refinement ("`PT_TYPE_HASH32` should implicitly subsume
`PT_TYPE_U64` at call sites"). If that lands in `_pt_check_call` without
being mirrored here, the two will disagree: the verdict says "mismatch",
the locator finds nothing.

That disagreement is **not** swallowed and **not** guessed around.
`_qc_check_goal` returns `QC_ERR_RULE_DRIFT` (`0x6E06`) so the
regression is loud at the first ill-typed query that exercises the
refined rule. The structural fix is forward path M9.1: widen
`_pt_check_call` to return `(index << 32) | status` and delete the
locator and the error code together. This landing takes the debt on
knowingly rather than letting a silently-wrong argument index ship.

---

## 5. E1023: safety is a whole-query property

The classic Datalog safety condition (Ullman vol. I §3.6;
Abiteboul-Hull-Vianu §15.2): a variable occurring **only** under
negation has no finite range, so it cannot be evaluated over the active
domain. `not p(?X)` with `?X` unbound elsewhere is not a query, it is an
infinite set.

This cannot live in `_qc_check_goal`, which sees one goal. It is
implemented in `_qc_check_query` as a polarity scan:

* each distinct variable (interned by FNV-1a 64 over its surface bytes)
  gets a 2-bit flag set: bit 0 `QC_POL_POSITIVE`, bit 1
  `QC_POL_NEGATED`;
* each goal's polarity is OR-ed into every variable it mentions;
* after the whole query is walked, `flags == 2` -- negated set, positive
  clear -- fires E1023.

Corpus case 12, `qcparent(?A, b), not qcedge(?A, ?B)`, exists to prove
the OR is per-variable and not per-query: `?A` is bound positively and
is safe, `?B` is not and fires.

The recorded span names the variable's **first** occurrence and is not
updated on later hits, because that is the anchor a reader wants.

### Relation to R226.M5 stratification

E1023 is the per-variable safety condition; `S_ERR_NON_STRATIFIABLE` is
the per-program stratification condition. Both concern negation and
**neither subsumes the other**: a query can be perfectly stratifiable
and still unsafe (`not p(?X)` alone), and a program of safe rules can
still be non-stratifiable (negation inside a recursive cycle). The
planner runs both.

---

## 6. Two passes, and the invariant that forces them

`_qc_parse_goal` does not allocate. It writes its result into the
module's singleton `.bss` slots -- `_qc_g_neg`, `_qc_g_name_off`,
`_qc_g_name_len`, `_qc_g_n_args`, `_qc_actual_types[]`,
`_qc_arg_off[]`, `_qc_arg_len[]`. Those slots are valid **only until the
next call**, from any caller.

`_qc_check_goal` parses and consumes within one call, so the invariant
is invisible to its callers. `_qc_check_query` cannot interleave: a walk
that both consumes a parse and produces the next one cannot hold an
older parse open. Hence:

* **Pass A** -- `_qc_check_goal` per goal (E1020 / E1021 / E1022).
* **Pass B** -- `_qc_parse_goal` + `_qc_harvest_vars` per goal, then one
  E1023 per negative-only variable.

The alternative -- a per-goal parse arena -- was rejected at raw M9
because it buys one pass over text that is at most a few hundred bytes,
at the cost of an allocator the parser tier does not otherwise have.

A `QC_ERR_*` from `_qc_check_goal` **aborts** pass A. A goal that does
not parse means the text is not a goal list, and sibling diagnostics
would be reported against a reading of the query the user did not write.
The chain is then left *unlinked*, which is the signal that the result
is partial.

---

## 7. Diagnostic chaining and span rebasing

### Chaining

`_qc_check_query` writes a **dense array** of 128-byte `'DIAG'` records,
slot *k* at `out_diag_chain + (k << 7)`, then links them: record *k*'s
`next_diag_ref` u64 at `[+120]` holds the **absolute address** of record
*k+1*; the last keeps the zero `_dr_build` already wrote.

Absolute address, not slot index: R225.M7 explicitly leaves the encoding
open ("the queue implementation picks between pool-idx and byte-offset
encodings"), and a consumer walking the chain holds the head pointer but
not necessarily the array base. A u64 address is self-sufficient; a
consumer wanting indices recovers them by subtracting the head and
shifting right by 7.

The dense layout implies one aliasing rule: **the chain buffer must not
overlap the query text buffer.**

### Rebasing (Q-A5)

`_qc_check_goal` is handed a goal buffer and reports
`primary_src_offset` relative to *that* buffer, because its fixed
four-argument signature carries no base. `_qc_check_query` calls it with
`goal_ptr = query_bytes + goal_start` and therefore **patches** the u32
at `[slot + 8]` by adding `goal_start` immediately after each emitting
call. Every record it returns carries a query-relative offset. The
caller of `_qc_check_query` adds its own `Clause.body_offset` to reach a
source-relative offset -- Q-A5: the *source* buffer, not the
NFC-normalised one.

A caller that invokes `_qc_check_goal` directly gets goal-relative
offsets and owns the rebase. This is the one place the two entry points
differ observably, and it is stated on the entry point.

The alternative -- a fifth `src_base` argument on `_qc_check_goal` --
was rejected because the brief fixes the signature and because the patch
is three instructions at the one call site that needs it.

### The `_qc_strings` ordering contract

`_dr_build` takes six arguments and paideia-as refuses an unsafe-bodied
lambda with more than six register-passed arguments (B1708, per
`design/compiler/lambda-arity-stack-spill.md` §4.4/§11). There is no
room to pass the strings bundle through `_qc_emit_diag`'s own argument
list, so the caller fills the singleton `_qc_strings` immediately before
calling. The contract is documented at both ends. The suggestion slot
`[64..96)` is left empty at raw M9 (forward path M9.3).

---

## 8. The acceptance corpus

Fifteen ill-typed queries, each of which must be caught with an
E1020-family code. The table lives in `.rodata` as `_qc_corpus`,
15 × 64 bytes:

```
[+0]  u8      text_len (1..60)
[+1]  u8      reserved
[+2]  u16 LE  expected first-diagnostic code
[+4]  u8[60]  query body text, NUL-padded
```

Declared fixture schema (registered by `_qc_run_corpus`):

```
qcparent(str, str)    qcage(str, u64)    qcedge(u64, u64)
qcflag(str)           qcnil()
```

| # | Query body | Expected | Why |
|---|---|---|---|
| 1 | `qcunknown(a, b)` | E1020 | not in the catalogue |
| 2 | `qcparent(a)` | E1021 | arity 2 vs 1 |
| 3 | `qcparent(a, b, c)` | E1021 | arity 2 vs 3 |
| 4 | `qcage(a, b)` | E1022 | arg 1: str vs u64 |
| 5 | `qcedge(a, 2)` | E1022 | arg 0: str vs u64 |
| 6 | `qcedge(1, b)` | E1022 | arg 1: str vs u64 |
| 7 | `qcage(1, 2)` | E1022 | arg 0: u64 vs str |
| 8 | `qcflag(7)` | E1022 | arg 0: u64 vs str |
| 9 | `qcnil(x)` | E1021 | arity 0 vs 1 |
| 10 | `qcparent(a, b), not qcedge(?X, ?Y)` | E1023 | `?X`, `?Y` negative-only |
| 11 | `not qcflag(?Z)` | E1023 | `?Z` negative-only |
| 12 | `qcparent(?A, b), not qcedge(?A, ?B)` | E1023 | `?A` safe, `?B` not |
| 13 | `qcnosuch(?X)` | E1020 | unknown wins over a safe var |
| 14 | `qcedge("s", 1)` | E1022 | string literal route to `SS_TYPE_STR` |
| 15 | `qcage(a, "x")` | E1022 | arg 1: str vs u64 |

Coverage: E1020 ×2, E1021 ×3, E1022 ×7, E1023 ×3.

Case 13 is deliberately a positive-polarity variable so that E1020 is
unambiguously first; case 14 reaches `SS_TYPE_STR` via the string
literal rather than the bare identifier, proving both classifier routes.

`_qc_run_corpus(out_results, out_cap)` writes one status byte per case
(1 = observed code equalled expected) and returns
`(n_pass << 32) | status`, so a failure names the case rather than just
the count. The shape follows R225.M9 `_pth_run_corpus`.

### Known side effect

`_qc_run_corpus` calls `_pt_register` and therefore **mutates the
process-wide R226.M2 predicate catalogue**; there is no scoped pool at
raw M9. Mitigations, none of which make it free:

1. every fixture name carries the `qc` prefix, reserved by convention
   for this harness;
2. `_pt_register` is idempotent on a matching name hash, so re-running
   consumes no further slots;
3. the cost is 5 of 128 pool slots, once.

It is a build-time acceptance harness, not something a live REPL should
call. The fix is forward path M9.2.

---

## 9. Goal grammar

```
Goal        := WS* Negation? WS* Name WS* ( '(' WS* TermList? ')' )? WS*
Negation    := '!' | 'n' 'o' 't' WS
Name        := [a-z_] [A-Za-z0-9_]*
TermList    := Term (WS* ',' WS* Term)*
Term        := Var | Wild | Number | SignedNumber | String | Ident
Var         := '?' [A-Za-z0-9_]*  |  [A-Z] [A-Za-z0-9_]*
Wild        := '_'                        (bare only)
Number      := [0-9]+
SignedNumber:= '-' [0-9]+
String      := '"' ( '\' . | [^"] )* '"'  (quotes INCLUDED in the span)
Ident       := [a-z_] [A-Za-z0-9_]*
WS          := ' ' | '\t'
```

The whitespace after `not` is **required**. Without it a predicate named
`note` would parse as negated `e`. A bare `Name` with no parenthesised
term list is a legal 0-arity goal, which is how `qcnil` is written.

String spans include their quotes, matching R226.M1's term-span
convention so a downstream consumer can distinguish the identifier
`foo` from the literal `"foo"` without re-reading a type byte.

The depth-0 comma split in `_qc_goal_end` re-implements R226.M1's
`_dl_scan_body` state machine (NORMAL / STRING / STRING_ESC plus a
paren-depth counter) rather than calling it, because `_dl_scan_body`
stops at the terminating `.` and a query body span has already had that
stripped. **The two state machines are intentionally identical in shape;
if one changes the other must.**

An unterminated string is not an error in `_qc_goal_end` -- the scan
runs to end of input and `_qc_parse_goal` rejects the resulting goal.
Splitting and parsing are kept separate so a malformed goal cannot
swallow its siblings' diagnostics.

---

## 10. Status band `0x6E00..0x6EFF`

Grep confirmation at landing time:

```
grep -rn '0x6C00\|0x6D00\|0x6E00\|0x6F00' tools/ design/
  -> exactly one pre-existing hit: caps.decl's R226.M5 prose line
     "The next kilo-step band 0x6C00..0x6CFF stays reserved",
     a reservation sentence, not a packed status value.
     No 0x6E__ hit anywhere in the tree before this landing.
```

`0x6C00..0x6CFF` and `0x6D00..0x6DFF` are skipped and held for the
parallel R226.M7 (typed-graph effect) and R226.M8 (session-local EDB)
arms landing in the same wave. The band sits above the landed R226
family: `0x6400` PredicateTypes, `0x6700` DatalogEval, `0x6900`
MagicSet, `0x6A00` Strata, `0x6B00` Aggregates.

| Code | Name | Meaning |
|---|---|---|
| `0` | `QC_OK` | succeeded |
| `0x6E00` | `QC_ERR_BAD_PTR` | NULL where non-NULL required |
| `0x6E01` | `QC_ERR_OUT_TOO_SMALL` | `out_cap < 128`, or the chain would overrun |
| `0x6E02` | `QC_ERR_SYNTAX` | goal did not parse |
| `0x6E03` | `QC_ERR_NAME_TOO_LONG` | name > `PT_NAME_MAX` (16) |
| `0x6E04` | `QC_ERR_TOO_MANY_ARGS` | > `QC_MAX_ARGS` (32) |
| `0x6E05` | `QC_ERR_TOO_MANY_DIAGS` | > 32 diagnostics or > 64 variables |
| `0x6E06` | `QC_ERR_RULE_DRIFT` | verdict/locator disagreement (§4) |
| `0x6E07` | `QC_ERR_SUBSTRATE` | unmodelled R226.M2 / R225.M7 status |
| `0x6E10` | `QC_E1020_UNKNOWN_PREDICATE` | E1020 |
| `0x6E11` | `QC_E1021_ARITY_MISMATCH` | E1021 |
| `0x6E12` | `QC_E1022_ARG_TYPE_MISMATCH` | E1022 |
| `0x6E13` | `QC_E1023_UNSAFE_NEGATION` | E1023 |

`0x6E08..0x6E0F` reserved for M9.1+ operational diagnostics;
`0x6E14..0x6EFF` for M9.2+ E102N family growth.

---

## 11. Public API

```
_qc_init() -> ()
_qc_check_goal(goal_bytes, goal_len, out_diag, out_cap) -> status
_qc_check_query(query_bytes, query_len, out_diag_chain, out_cap)
                                        -> (n_diags << 32) | status
_qc_run_corpus(out_results, out_cap)    -> (n_pass << 32) | status
```

`_qc_check_goal` returns `QC_OK` with `out_diag` **untouched** when the
goal is well-typed. On an E102N return a record was written. On a
`QC_ERR_*` return nothing was written -- so a caller can always
distinguish "found a type error" from "could not report it".

`_qc_check_query`'s status is `QC_OK` iff `n_diags == 0`, otherwise the
code of the **first** diagnostic, so a caller that only wants a yes/no
gate branches on the low half and ignores the count.

Module-private helpers: `_qc_zero_fill`, `_qc_reset_vars`,
`_qc_fnv1a64`, `_qc_goal_end`, `_qc_parse_goal`, `_qc_first_mismatch`,
`_qc_set_strings_raw`, `_qc_set_strings_type`, `_qc_u64_to_dec`,
`_qc_emit_diag`, `_qc_intern_var`, `_qc_harvest_vars`.

---

## 12. Workspace

Singleton `.bss`, 5464 bytes. Every array length is a multiple of 8 so
`_qc_zero_fill` runs a pure u64-stride loop with no tail.

| Symbol | Bytes | Role |
|---|---|---|
| `_qc_record` | 64 | `_pt_lookup` output scratch |
| `_qc_actual_types` | 32 | per-arg classifier codes |
| `_qc_arg_off` | 128 | 32 × u32, goal-relative |
| `_qc_arg_len` | 64 | 32 × u16 |
| `_qc_strings` | 96 | `_dr_build` strings bundle |
| `_qc_dec_a` / `_qc_dec_b` | 16 each | rendered arity decimals |
| `_qc_var_hash` | 512 | 64 × u64 FNV prefilter; identity = hash + length + byte-compare against the stored span (`_qc_intern_var` takes the query base as a 5th argument) |
| `_qc_var_off` | 256 | 64 × u32, query-relative |
| `_qc_var_len` | 128 | 64 × u16 |
| `_qc_var_flags` | 64 | 64 × u8 polarity |
| `_qc_corpus_diags` | 4096 | `_qc_run_corpus` scratch chain |
| 6 × u64 scalars | 48 | counters and parse output |

`_qc_corpus_diags` is deliberately **not** zero-filled by `_qc_init`:
`_dr_build` zero-fills each record it writes, and paying 512 u64 stores
per REPL turn to clear a build-time harness buffer is not warranted.

`_qc_reset_vars` clears `_qc_var_flags` and `_qc_var_count` but
deliberately leaves `_qc_var_hash` / `_qc_var_off` / `_qc_var_len`
alone: the count gates every read, so an entry past it is unreachable.
The flags bytes *must* be cleared, because `_qc_intern_var` ORs into
slot *k* and a residue there would turn a safe variable unsafe.

---

## 13. Encoder and frame discipline

### Frames

Entry `rsp%16 == 8`. Six callee-save pushes = 48 B leaves `rsp%16 == 8`,
so a six-push frame making a nested CALL needs `sub rsp, 8 / 24 / 40` --
**not 16 or 32**, which is the off-by-8 three recent waves shipped.

| Function | Pushes | Pad | CALLs | `rsp%16` at CALL |
|---|---|---|---|---|
| `_qc_zero_fill` | 0 | 0 | 0 | n/a |
| `_qc_fnv1a64` | 0 | 0 | 0 | n/a |
| `_qc_goal_end` | 0 | 0 | 0 | n/a |
| `_qc_parse_goal` | 0 | 0 | 0 | n/a |
| `_qc_first_mismatch` | 0 | 0 | 0 | n/a |
| `_qc_set_strings_raw` | 0 | 0 | 0 | n/a |
| `_qc_u64_to_dec` | 0 | 0 | 0 | n/a |
| `_qc_intern_var` | 4 (rbx, rbp, r12, r13) | 0 | 0 | n/a |
| `_qc_init` | 0 | 8 | 11 | 0 |
| `_qc_reset_vars` | 0 | 8 | 1 | 0 |
| `_qc_set_strings_type` | 0 | 8 | 1 | 0 |
| `_qc_emit_diag` | 0 | 8 | 1 | 0 |
| `_qc_harvest_vars` | 6 | 8 | 2 | 0 |
| `_qc_check_goal` | 6 | 24 | 13 | 0 |
| `_qc_check_query` | 6 | 24 | 9 | 0 |
| `_qc_run_corpus` | 6 | 24 | 3 | 0 |

In the four pad-only functions the `sub rsp, 8` is the alignment pad and
**nothing else** -- no register is pushed and none is claimed to be
saved. That phrasing is deliberate: R226.M5 shipped a frame comment
claiming a spill the code never performed.

### Register liveness

Everywhere a CALL fires, **nothing caller-saved is assumed live across
it.**

* In `_qc_check_goal` the predicate name offset and length needed after
  `_pt_lookup` are **re-loaded** from `_qc_g_name_off` /
  `_qc_g_name_len` rather than carried in `r9`/`r10`/`r11`. `.bss` is
  the only storage a nested call cannot touch, and this module's parser
  already puts its output there.
* Where a value must survive and has no `.bss` home -- the two rendered
  decimal lengths in the E1021 path -- it is spilled to `[rsp+0]` and
  `[rsp+8]`, **and the spill instructions are written**, not merely
  described.
* In `_qc_harvest_vars` the query-relative offset lives in the
  callee-saved `r15` and the length in `[rsp+0]` across the
  `_qc_fnv1a64` call.

`_qc_parse_goal` is a pure leaf *by construction*: the character-class
tests are inlined as `cmp` ranges rather than factored into helper
calls, precisely so that no CALL fires inside a scan loop. With no CALL,
no caller-saved register can be destroyed under it and the whole
"r11 died at the nested call" failure class is structurally unreachable
in the largest function in the module.

### Encoder pitfalls

* No `test rN, rN` -- every zero-check is `cmp reg, 0`.
* No `and rN, imm64`. The one mask needed is the low 32 bits of a packed
  return, and `and rax, 0xFFFFFFFF` has bit 31 **set**, so it is done as
  `shl rax, 32; shr rax, 32`.
* No 2-op `imul r, imm`. Every stride is a shift: 128 B `'DIAG'`
  `shl 7`; 64 B record `shl 6`; 16 B name slot `shl 4`; 8 B descriptor
  `shl 3`; u32 `shl 2`; u16 `shl 1`.
* No multiline `pub let = "..."`.
* Module basename `QueryCheck` matches `query_check.pdx`.
* No chained-displacement `[reg + a + b]`; every computed address is
  materialised into a scratch register first.
* No `add reg, [mem]` (the R226.M1 `_dl_parse` prohibition).
* Labels prefixed `qc_` with a per-function suffix, grep-confirmed
  disjoint from every landed parser-tier prefix, and never bare
  `loop` / `if` / `let` / `fn` / `ret` / `done`.
* Every `cmp reg, imm` immediate fits imm32 with bit 31 clear. The only
  MOVABS values are the two FNV constants.

---

## 14. Linker dependencies

This module does **not** link standalone. Unlike R226.M4 MagicSet, which
reads a `PredicateRecord` in place without calling into R226.M2, this
one makes real calls:

| Symbol | Owner | Used by |
|---|---|---|
| `_pt_lookup` | R226.M2 `predicate_types.pdx` | step 1 |
| `_pt_check_call` | R226.M2 `predicate_types.pdx` | step 3 |
| `_pt_register` | R226.M2 `predicate_types.pdx` | `_qc_run_corpus` only |
| `_dr_build` | R225.M7 `diag_report.pdx` | every emit path |

The `PredicateRecord` and `Diag` field offsets this module reads
directly are duplicated as `QC_PT_OFF_*` / `QC_DR_OFF_*` `pub let`
constants so the file reads standalone. They are **mirrors**: if R226.M2
moves `PT_OFF_ARITY` or R225.M7 moves `DR_OFF_NEXT`, these must move
with them.

No linker edge to R226.M1 (the caller stitches `_dl_parse` output to
this entry point) or R226.M3 (the planner stitches this to `_de_query`).

---

## 15. Forward path

| ID | Work |
|---|---|
| M9.1 | Widen `_pt_check_call` to `(index << 32) \| status`; delete `_qc_first_mismatch` and `QC_ERR_RULE_DRIFT`. The one structural debt this landing takes on. |
| M9.2 | Scoped predicate pool, so `_qc_run_corpus` stops mutating the live catalogue. |
| M9.3 | Suggestion strings in the third `_dr_build` slot: `parse(b)` for a str/u64 coercion, the declared form `qcage/2` for an arity fault. |
| M9.4 | Secondary spans via `_dr_set_secondary` (R225.M7 M7.1): point E1020 at the nearest-name pool entry, E1023 at the negated goal that binds nothing. |
| M9.5 | Head-atom checking for Rules, not just Query goals. The goal walker is kind-agnostic; the entry point is not yet wired to `Clause.predicate_name_*`. |
