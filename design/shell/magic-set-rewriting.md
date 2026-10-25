# Datalog magic-set rewriting (R226.M4)

**Status:** v0.1 (R226.M4 — paideia-os#2695)
**Date:** 2026-10-15
**Author:** softarch (Wave UMB-R226)
**Scope:** The user-space parser-tier primitive that lowers a datalog
program + query into a GOAL-DIRECTED rewritten program so the
bottom-up semi-naive evaluator (R226.M3) only computes tuples
relevant to the query. Lands in `libpdx-pds-parser` at
`tools/user/libpdx-pds-parser/src/magic_set.pdx` (module `MagicSet`).

---

## 1. Position in the parser substrate

```
                raw datalog program bytes
                          |
                          v
      +------------------------------------------+
      | R221.M1  Utf8Nfc::_u8n_decode_and_       |
      |          normalize   (UTF-8 + NFC)       |
      +---------------------+--------------------+
                            |
                            v  NFC-form bytes
      +------------------------------------------+
      | R226.M1  Datalog::_dl_parse              |
      +---------------------+--------------------+
                            |
                            v  Clause[0..n]
      +------------------------------------------+
      | R226.M2  PredicateTypes::_pt_*           |
      +---------------------+--------------------+
                            |
                            v  typed predicate refs
      +------------------------------------------+
      | R226.M4  MagicSet::_ms_* (THIS)          |
      +---------------------+--------------------+
                            |
                            v  rewritten rules
      +------------------------------------------+
      | R226.M3  DatalogEval::_de_add_rule +     |
      |          _de_run_fixpoint                |
      +------------------------------------------+
```

The rewriter is caller-driven: the elaborator (owned by R226.M3+ or
an adjacent landing) walks R226.M1's `Clause` array, resolves each
predicate via R226.M2 `_pt_lookup`, calls this module's
`_ms_derive_adornment` and `_ms_rewrite_rule` surfaces to materialise
MagicRule records, and finally feeds the rewritten rules back to
R226.M3 `_de_add_rule` for bottom-up evaluation.

## 2. Magic-set rewriting (Beeri–Ramakrishnan 1991)

Classical magic-set rewriting (Beeri–Ramakrishnan, *On the power of
magic*, J. Logic Programming, 1991; Abiteboul–Hull–Vianu
*Foundations of Databases*, chap. 13) transforms a datalog program
`P` and a query `?- q(c, Y)` into a rewritten program `P^m` such that
the bottom-up fixpoint of `P^m` computes only the tuples that would
be visited by a top-down (SLD) evaluation of the query against `P`.

The transformation has three steps:

### Step 1 — Adornment

For each predicate occurrence in a rule's body, assign a **binding
pattern** (adornment) `p^a` where
`a = a_1 a_2 ... a_arity` with each `a_i` either `b` (bound) or `f`
(free) given the query's binding and the body-left-to-right
instantiation.

Example: for the ancestor program

```
anc(X, Y) :- par(X, Y).
anc(X, Y) :- par(X, Z), anc(Z, Y).
?- anc(1, Y).
```

the query seeds `anc^bf` (first argument bound). The second rule's
body `par(X, Z)` is seen with `X` bound and `Z` free, so
`par^bf(X, Z)`; the next atom `anc(Z, Y)` is seen with `Z` bound (via
the join) and `Y` free, so `anc^bf(Z, Y)`.

### Step 2 — Magic predicates

For each adorned predicate `p^a`, introduce a **magic predicate**
`magic_p^a` whose arity equals the number of bound positions in `a`.
Magic predicates carry the *bound arguments that will be queried*.
Seeding from the query gives:

```
magic_anc^bf(1).
```

and propagation through the recursive rule introduces:

```
magic_anc^bf(Z) :- magic_anc^bf(X), par(X, Z).
```

### Step 3 — Supplementary predicates

For each rule's body, introduce **supplementary predicates**
`sup_r_i` that materialise intermediate join results. The rewrite
replaces the body with a chain of supplementary-and-magic guards:
each body atom fires only when the magic predicate confirms the
preceding bindings are relevant.

The rewritten ancestor rule becomes:

```
sup_r2_0(X) :- magic_anc^bf(X).
sup_r2_1(X, Z) :- sup_r2_0(X), par(X, Z).
sup_r2_2(X, Y) :- sup_r2_1(X, Z), anc(Z, Y).
anc(X, Y) :- sup_r2_2(X, Y).
```

### Why magic-set beats naive fixpoint on goal-directed queries

The naive bottom-up fixpoint of the original program computes **every**
ancestor pair reachable in the EDB — `O(|par|^k)` for the `k`-th
transitive power. On a sparse 10 000-node family tree the full
ancestor relation is ~10^8 pairs.

The magic-set rewrite collapses this to `O(|reachable_from(1)|)` —
tuples reachable from the queried constant 1. On the same family
tree, if constant `1` has 50 ancestors across 10 generations, the
rewritten evaluation computes ~500 tuples instead of ~10^8 — a
**200 000× reduction** in work, or two orders of magnitude on the
standard benchmarks.

The acceptance anchor on paideia-os#2695 (10×–100× speedup over
naive fixpoint on goal-directed queries) is calibrated to the
mid-sized corpora — reachability over a 1 000-node graph with a
fixed source, same-generation over a 500-node binary tree, ancestor
from a given individual in a 10 000-node family tree. On smaller
corpora the overhead of the rewrite pass + supplementary bookkeeping
dominates; on larger corpora the asymptotic win exceeds 100×.

## 3. Raw-M4 landing — scaffolding, record format, three entries

This module lands at R226.M4:

- The **32-byte MagicRule record format** + its stride constant
  (`.bss`-free, stride a power of two so pool addressing uses
  `shl rN, 5`).
- Four public entry points:
  - `_ms_init` — bare `ret` kept for parallelism with the
    parser-family init-hook convention. Pure leaf.
  - `_ms_derive_adornment` — the LOAD-BEARING landing of M4.
    Materialises a MagicRule record whose `adorned_name_inline`
    carries the `name^bfb` adornment string over a resolved
    `R226.M2` PredicateRecord's name. Pure leaf.
  - `_ms_rewrite_rule` — scaffold at raw M4; emits a MagicRule
    anchoring the caller's rule to the given adornment with
    `n_supplementaries = 0` and `adorned_name_inline` zero-filled.
    The real magic-predicate + supplementary-predicate generation
    lands at R226.M4.1 behind the same symbol. Pure leaf at raw M4.
  - `_ms_rewrite_program` — scaffold at raw M4; iterates
    `rules_ref` as a packed `u64[]` of rule_body_refs, reads the
    query's adornment mask, and calls `_ms_rewrite_rule` once per
    input rule to emit one MagicRule record. The Beeri–Ramakrishnan
    Algorithm 3 adornment propagation lands at R226.M4.2 behind
    the same symbol. 6-push callee-save frame.
- The status taxonomy under `0x6900..0x69FF` with seven slots
  used + reserved slack for M4.1+ diagnostics.

### 3.1 Why the three-step split

Three forces push the full Beeri–Ramakrishnan transformation out of
the raw-M4 landing:

1. **R226.M3 is itself a stub at raw M3.** The join engine inside
   `_de_fire_rules_round` returns 0 unconditionally at raw M3 — the
   non-trivial rule-firing lands at R226.M3.1. Even a perfect M4
   rewrite would feed into a stubbed evaluator at raw M3, so the
   speedup acceptance anchor can only be measured once M3.1 lands.

2. **The magic + supplementary generation needs R226.M1 and R226.M2
   nested CALLs.** The scaffold at M4 avoids these by making the
   rewrite entries pure leaves; M4.1 introduces the direct intra-
   library linker dependencies (`_dl_scan_body`, `_pt_lookup`).

3. **The Algorithm 3 adornment propagation needs a propagation set
   store** (predicate_idx → adornment_mask) that would require its
   own `.bss` pool. The scaffold at M4 side-steps this by uniformly
   using the query's adornment through every input rule; M4.2
   introduces the propagation-set store (likely a small 64-slot pool
   over 8-byte entries).

The split preserves ABI stability: callers coded against the raw-M4
surface see the same record format, the same status taxonomy, and
the same entry-point signatures at M4.1 and M4.2. Only `n_
supplementaries` and `adorned_name_inline` acquire non-zero values
for `_ms_rewrite_rule`'s output after M4.1; only the propagation
transforms the adornment pattern used by `_ms_rewrite_program` after
M4.2.

## 4. MagicRule record (32 B)

| offset | size | field                | notes                              |
|-------:|-----:|----------------------|------------------------------------|
|   0x00 |    4 | magic                | `'MREW'` (0x5745524D LE)           |
|   0x04 |    2 | adornment_mask       | u16; bit `i` = arg `i` bound       |
|   0x06 |    2 | n_supplementaries    | u16; 0 at raw M4 (M4.1+ populates) |
|   0x08 |    8 | rule_body_ref        | u64; opaque anchor (e.g. DRUL body_ptr) |
|   0x10 |   16 | adorned_name_inline  | u8[16]; `name^bfb` (truncated name + '^' + up to 8 b/f bytes) |

Stride 32 = 2^5 is a power of two so a future pool over these
records addresses via `shl rN, 5` with no 2-op `imul r, imm`.

### Why `MS_MAX_ARITY = 8`

The 16-byte `adorned_name_inline` slot partitions as:

```
  up to 7 bytes    1 byte      up to 8 bytes
+------------- + ------- + ------------------- +
|   name...    |   '^'   |    b/f pattern      |
+------------- + ------- + ------------------- +
    truncated     fixed       arity bytes
```

Capping arity at 8 keeps the pattern inline so the record is
self-describing without an out-of-line name pool (the pool would
introduce a cross-record linker dependency and defeat the 32 B
stride). `MS_MAX_ARITY = 8` also matches R226.M3 DatalogEval's
`DE_MAX_ARITY = 8` so magic-set-rewritten rules are evaluator-
compatible without a per-record widener pass.

Predicates with longer names are truncated to 7 bytes in
`adorned_name_inline`; the full name remains available via the
caller's R226.M2 PredicateRecord. The raw-M4 landing does NOT emit
a diagnostic for name truncation (the truncated form is still a
valid identifier for debugger inspection); R226.M4.1 may surface a
`MS_WARN_NAME_TRUNCATED` under slot `0x6905` if downstream
consumers need to distinguish them.

## 5. Public API

### `_ms_init() -> ()`

Bare `ret`. The module owns no `.bss` state at raw M4. Pure leaf.
Kept for parallelism with the parser-family init-hook convention
(`_ha_init` R223.M6, `_ws_init` R223.M5, `_lf_init` R227.M8,
`_st_init` R223.M7).

### `_ms_derive_adornment(predicate_record, bound_arg_mask, out, out_cap) -> status`

Materialise a MagicRule record describing the adorned predicate.
Reads the R226.M2 PredicateRecord at `predicate_record` in-place for
magic + arity + name; emits a 32 B MagicRule at `out` whose
`adorned_name_inline` carries the surface name truncated to 7 bytes
+ `'^'` + a b/f pattern of length `arity`.

| validation                           | status             | code     |
|--------------------------------------|--------------------|----------|
| `out != 0`                           | `MS_ERR_BAD_PTR`   | `0x6900` |
| `out_cap >= 32`                      | `MS_ERR_OUT_TOO_SMALL` | `0x6901` |
| `predicate_record != 0`              | `MS_ERR_BAD_RECORD` | `0x6902` |
| magic at `[+0]` == `'PRTY'`          | `MS_ERR_BAD_RECORD` | `0x6902` |
| arity `<= MS_MAX_ARITY` (= 8)        | `MS_ERR_BAD_ARITY` | `0x6903` |
| bits of `bound_arg_mask` above `arity` all zero | `MS_ERR_BAD_ADORNMENT` | `0x6904` |

### `_ms_rewrite_rule(rule_body_ref, adornment, out, out_cap) -> status`

Scaffold at raw M4. Emits a MagicRule anchoring the caller's rule to
the given adornment mask with `n_supplementaries = 0` and
`adorned_name_inline` zero-filled. The magic + supplementary
generation lands at R226.M4.1 behind the same symbol.

### `_ms_rewrite_program(rules_ref, n_rules, query, out, out_cap) -> status`

Scaffold at raw M4. Iterates `rules_ref` as a packed `u64[n_rules]`
of rule_body_refs, reads the query's adornment mask from
`query[+4..+6]`, and emits one MagicRule per input rule at
`out + (i << 5)` via a nested CALL to `_ms_rewrite_rule`. The
Beeri–Ramakrishnan Algorithm 3 adornment propagation lands at
R226.M4.2 behind the same symbol.

## 6. Status taxonomy — band `0x6900..0x69FF`

| name                     | code     | fires on                                 |
|--------------------------|---------:|------------------------------------------|
| `MS_OK`                  | `0`      | operation succeeded                      |
| `MS_ERR_BAD_PTR`         | `0x6900` | `out == 0` on any entry                  |
| `MS_ERR_OUT_TOO_SMALL`   | `0x6901` | `out_cap` below required width           |
| `MS_ERR_BAD_RECORD`      | `0x6902` | PRTY record NULL or magic mismatch       |
| `MS_ERR_BAD_ARITY`       | `0x6903` | PredicateRecord arity > `MS_MAX_ARITY`   |
| `MS_ERR_BAD_ADORNMENT`   | `0x6904` | adornment names a non-existent arg       |
| `MS_ERR_BAD_RULES`       | `0x6906` | `rule_body_ref == 0` / `rules_ref == 0`  |
| `MS_ERR_BAD_QUERY`       | `0x6907` | `query == 0` on `_ms_rewrite_program`    |

Slot `0x6905` is RESERVED for an M4.1 `MS_WARN_NAME_TRUNCATED` /
`MS_ERR_SUPPLEMENTARY_OVERFLOW`. Slots `0x6908..0x69FF` reserved
for R226.M4.1+ evaluator-dispatch diagnostics (predicate-not-in-
rewrite-set, adornment-cycle on recursive-predicate propagation,
dead-rule elimination mismatch, Algorithm 3 fixpoint-limit guard).

## 7. Interactions with sibling modules

### R226.M1 Datalog parser

No direct call at raw M4. The caller feeds `_dl_parse` output's
per-rule body spans into this module's rewrite entries. The M4.1
magic + supplementary generation extension will CALL `_dl_scan_body`
from inside `_ms_rewrite_rule` to re-split each rule's body span
into per-atom term vectors; that extension introduces a direct
intra-library linker dependency.

### R226.M2 PredicateTypes

`_ms_derive_adornment` reads a caller-supplied R226.M2
PredicateRecord IN-PLACE (magic u32 at `[+0]`, u16 arity at `[+4]`,
u8 name_inline at `[+16..+32]`). No direct CALL at raw M4 — the
caller resolved the record via `_pt_lookup` BEFORE invoking this
module. Three R226.M2 constants are duplicated as `pub let` literals
in this module (`MS_PT_RECORD_MAGIC = 0x59545250`,
`MS_PT_OFF_ARITY = 4`, `MS_PT_OFF_NAME_INLINE = 16`) so the module
links standalone. Precedent: R225.M5 CtxFlow duplicates the same
constants (`CXF_PT_RECORD_MAGIC`, `CXF_PT_OFF_ARITY`,
`CXF_PT_OFF_ARG_TYPE_CODES`) under the same stand-alone-linking
convention.

The M4.1 extension will additionally CALL `_pt_lookup` from inside
`_ms_rewrite_rule` to resolve each body atom's predicate record;
that extension introduces a second direct intra-library linker
dependency.

### R226.M3 DatalogEval

The rewritten rules this module produces feed back into
`_de_add_rule` for evaluator ingestion. No direct call at raw M4 —
the caller stitches the two layers. The scaffold at M4 emits
MagicRule records whose `rule_body_ref` holds the DRUL `body_ptr`
unchanged so a downstream caller can forward each rewritten rule
directly to `_de_add_rule` without an unpacking step.

### R225.M5 CtxFlow

Independent at raw M4. Precedent for in-place PredicateRecord
reading — `_cxf_derive_datalog_to_pipeline` reads the same 64 B
record format without calling into R226.M2.

## 8. paideia-as encoder discipline

Standard — module honours every pitfall listed in
`feedback_pdx_encoder_pitfalls`:

- No `test rN, rN` — every zero-check is `cmp reg, 0; je/jne`.
- No `and rN, imm64` — the only masks needed are `and r, 1` for
  adornment bit extraction (imm8-safe); `shl` / `shr` pairs for
  u16 low-16 isolation.
- No 2-op `imul r, imm` — the 32 B record stride is `shl rN, 5`;
  the 8 B u64 stride for `rules_ref` iteration is `shl rN, 3`.
- No multiline `pub let = "..."` — single-line justifications only.
- Module basename `MagicSet` matches `magic_set.pdx`.
- Labels prefixed `ms_` with per-function suffix (`ms_ini_`,
  `ms_da_`, `ms_rr_`, `ms_rp_`). Grep-confirmed virgin inside
  `tools/user/libpdx-pds-parser/src/*.pdx` at R226.M4 landing time;
  disjoint from every landed parser-tier label prefix.
- All `cmp reg, imm` immediates (`0`, `1`, `7`, `8`, `16`, `32`,
  `0xFFFF`, `0x5745524D` 'MREW', `0x59545250` 'PRTY',
  `0x6900..0x6907`) fit imm32 with bit 31 clear — direct cmp-imm32
  is sign-safe. No MOVABS staging for any constant.
- Byte loads via `xor r, r; mov_b r, [addr + idx * 1]`;
  u32 loads via `xor r, r; mov_d r, [addr]`;
  u16 loads via two byte loads + `shl r, 8` + `or`.
- u8 stores via `mov_b [dst], rN`; u16 stores via two `mov_b` (low,
  high); u32 stores via `mov_d`; u64 stores via plain `mov`.
- Variable shift via `shr r, cl` / `shl r, cl` with CL holding the
  shift count (precedent `ds_mt_` in describe_sig.pdx, `mf_pm_` in
  module_functor.pdx, cap_row.pdx L1204).
- No three-term addressing in load / store sites — precompute the
  address in a scratch reg.

## 9. Register-liveness

### `_ms_init`

Zero pushes. Zero clobbers beyond the SysV scratch set. Bare `ret`.

### `_ms_derive_adornment`

Zero callee-save pushes (pure leaf, no CALL fires). Scratch usage:

| reg  | purpose                                     |
|------|---------------------------------------------|
| rdi  | predicate_record (held throughout)          |
| rsi  | bound_arg_mask (held throughout)            |
| rdx  | out (held throughout; dest of all writes)   |
| rcx  | out_cap at entry; CL shift-count after step 2 |
| rax  | i, byte load, status, char code             |
| r8   | byte load scratch                           |
| r9   | arity (held across the two sub-loops)       |
| r10  | address scratch                             |
| r11  | live_name_len (held across adornment loop)  |

Entry `rsp%16==8`. No pushes, no stack frame; `rsp%16==8` at `ret`.

### `_ms_rewrite_rule`

Zero callee-save pushes (pure leaf, no CALL fires). Scratch usage:

| reg  | purpose                                     |
|------|---------------------------------------------|
| rdi  | rule_body_ref (held through step 8)         |
| rsi  | adornment (held through step 6)             |
| rdx  | out (held throughout)                       |
| rcx  | out_cap (used only in step 2 validation)    |
| rax  | zero fill, status                           |

### `_ms_rewrite_program`

6 callee-save pushes + `sub rsp, 8` pad = 56 B frame.

| reg  | purpose                                   |
|------|-------------------------------------------|
| rbx  | rules_ref (preserved)                     |
| rbp  | n_rules (preserved)                       |
| r12  | query (preserved)                         |
| r13  | out (preserved)                           |
| r14  | adornment (preserved across inner CALL)   |
| r15  | i (preserved across inner CALL)           |

Entry `rsp%16==8`, after 6 pushes `rsp%16==8`, `+8` pad =
`rsp%16==0` at every nested CALL to `_ms_rewrite_rule`.

### Lazy-init

Not applicable at raw M4 (no `.bss` state). The M4.1 extension's
new storage (if any) will follow the sentinel-driven lazy-init
pattern in `_de_init` R226.M3.

### Chained displacement

Every slot address is computed into a scratch register BEFORE the
load / store site to avoid three-term addressing. Precedent:
`_pt_check_call` R226.M2, `_cxf_derive_datalog_to_pipeline` R225.M5.

## 10. Forward path

### R226.M4.1 — magic-predicate + supplementary generation

Replaces the raw-M4 scaffold body of `_ms_rewrite_rule` with the
full Beeri–Ramakrishnan step 2 + step 3 transformation. For a rule
`H :- B1, ..., Bk` with head adornment `a`:

```
magic_H^a(bound_cols_of_H) :- magic_H^a(X_bound), ...  (seed)
sup_r_0(bound_vars_of_H)   :- magic_H^a(bound_vars_of_H).
for i in 1..k:
  sup_r_i(args)            :- sup_r_{i-1}(prev_args), B_i.
H(args)                    :- sup_r_k(args).
```

Introduces two direct intra-library linker dependencies: nested
CALLs from inside `_ms_rewrite_rule` into `_dl_scan_body` (R226.M1)
and `_pt_lookup` (R226.M2). The public ABI is stable across the
extension.

### R226.M4.2 — Beeri–Ramakrishnan Algorithm 3 propagation

Replaces the raw-M4 uniform-adornment thread in
`_ms_rewrite_program` with the real adornment propagation: seed
the propagation set with the query's `(predicate, adornment)`
pair; visit every rule whose head matches an adorned predicate in
the set; derive body-atom adornments from the head's bound
variables; recurse until the propagation set reaches fixpoint; emit
one MagicRule record per `(predicate, adornment)` pair reached.
Introduces one direct intra-library linker dependency: a nested
CALL from inside the propagation loop into `_ms_derive_adornment`
to materialise each pair.

### R226.M4.3 — 20-test corpus

Lands at `tests/proptest_magic_set.pdx` under the fuzz-corpus
umbrella. Four fixtures per workload (standard positive +
single-rule-only + fully-bound-query + fully-free-query edge cases)
across five standard magic-set benchmarks:

1. Reachability over a 1 000-node directed graph with a fixed source.
2. Same-generation over a 500-node binary tree with a fixed starting
   node.
3. Ancestor from a given individual in a 10 000-node family tree.
4. Transitive-closure benchmark (randomly-generated DAG of 2 000
   nodes with 10 000 edges).
5. Context-free-language reachability over a 500-node graph with
   labelled edges (the standard CFL-reachability micro-benchmark).

Measured against the R226.M3.1 join engine (M3.1 + M4.1 + M4.2 land
before M4.3). The acceptance anchor on paideia-os#2695 (10×–100×
speedup over naive fixpoint on goal-directed queries) is validated
by this corpus.

## 11. Cross-references

- **paideia-os#2695** — this ticket (R226.M4 MagicSet).
- **paideia-os#2490** — R226 datalog umbrella.
- **paideia-os#2692** — R226.M1 Datalog parser (substrate dep).
- **paideia-os#2693** — R226.M2 PredicateTypes (substrate dep).
- **paideia-os#2694** — R226.M3 DatalogEval (substrate dep; the
  rewritten rules feed back into `_de_add_rule`).
- `design/shell/datalog-parser.md` — R226.M1 design doc.
- `design/shell/predicate-type-resolution.md` — R226.M2 design doc.
- `design/shell/datalog-semi-naive.md` — R226.M3 design doc.
- `design/terminal/semantic-shell-language-plan.md` — the plan
  anchoring R226.

## 12. Change log

- **v0.1** (2026-10-15) — initial landing: 32 B MagicRule record
  format, four public entries, scaffold rewrite with real adornment
  derivation + stub supplementary generation. Status taxonomy
  `0x6900..0x6907` under band `0x6900..0x69FF`. Forward path to
  M4.1 (real magic + supplementary generation), M4.2 (Algorithm 3
  propagation), M4.3 (20-test corpus with 10×–100× speedup
  acceptance anchor).
