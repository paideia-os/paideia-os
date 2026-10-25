# Stratified negation (R226.M5)

**Status:** v0.1 (R226.M5 — paideia-os#2696)
**Date:** 2026-10-15
**Author:** softarch (Wave UMB-R226)
**Scope:** The user-space parser-tier primitive that computes a
stratum assignment over a predicate dependency graph and refuses
programs whose stratification would require negation inside a
recursive cycle. Lands in `libpdx-pds-parser` at
`tools/user/libpdx-pds-parser/src/strata.pdx` (module `Strata`).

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
      | R226.M3  DatalogEval::_de_*              |
      +---------------------+--------------------+
                            |
                            v  rules + predicate dependency edges
      +------------------------------------------+
      | R226.M5  Strata::_s_* (THIS)             |
      |                                          |
      |   _s_init                                |
      |   _s_compute_strata                      |
      |   _s_check_stratifiable                  |
      |   _s_predicate_stratum                   |
      +---------------------+--------------------+
                            |
                            v  StratumInfo record + per-pred stratum
      +------------------------------------------+
      | R226.M3.1+  rule-firing join engine with |
      |             stratum-ordered scheduling   |
      +------------------------------------------+
```

The elaborator walks R226.M1 Clause records, resolves each predicate
via R226.M2 `_pt_lookup`, and for each **Rule** emits one
`PredicateDep` edge per body atom
(`head_pred`, `body_pred`, `negated`). It then calls
`_s_compute_strata(deps_ref, n_deps, out, out_cap)` which either
returns `S_OK` with a filled 32 B `StratumInfo` record (and a flat
array of per-predicate stratum assignments immediately after it) or
`S_ERR_NON_STRATIFIABLE` if any negative edge participates in a
cycle in the dependency graph. The downstream R226.M3.1 rule-firing
join engine fires rules in stratum order: all rules with
`head_stratum = 0` to fixpoint; then all rules with
`head_stratum = 1` to fixpoint; …; then stratum `n_strata − 1`. The
split guarantees that at the point a negative body atom is
evaluated, its referenced predicate's IDB is already stable (its
stratum has already converged), so `not q(X)` is a well-defined
closed-world test rather than a race against future derivations.

## 2. Classical stratification theory

Datalog with negation is well-known to lack a unique minimal model
when negation participates in recursion. The classical fix (Chandra
& Harel 1985; Apt–Blair–Walker 1988; Ullman, *Principles of Database
and Knowledge-Base Systems* vol. I §3.6) is **stratification**: refuse
to admit programs where some predicate's definition depends,
transitively, on the negation of itself.

A **stratification** is a function `σ: predicates → ℕ` such that for
every rule `H :- B1, ..., Bk`:

- for every **positive** body atom `Bi = qi(...)`:
  `σ(qi) ≤ σ(H)`
- for every **negated** body atom `Bi = not qi(...)`:
  `σ(qi) < σ(H)`

Programs that admit such a σ are **stratifiable**; the smallest σ
(assigning `0` to all predicates with no body dependencies and
growing from there) is the **canonical stratification**. The
canonical σ is unique up to isomorphism (if σ and σ' both witness
stratifiability, their composition with the identity on
`{0, …, n_strata − 1}` is forced).

Equivalently: build the **predicate dependency graph** `G = (V, E)`
with one node per predicate and an edge `H → qi` labelled positive
or negative per rule-body atom. A program is stratifiable iff **no
cycle in G contains a negative edge** — i.e., no SCC of G contains a
negative edge in its own interior. If a cycle has a negative edge,
σ(H) would have to be strictly greater than σ(H), which is
impossible.

### 2.1 Example — stratifiable

```
reachable(X, Y) :- edge(X, Y).
reachable(X, Y) :- edge(X, Z), reachable(Z, Y).

unreachable(X, Y) :- node(X), node(Y), not reachable(X, Y).
```

Dependency graph (positive edges solid, negative dashed):

```
reachable    -----> edge                            (positive, no cycle via edge)
reachable    -----> reachable                       (positive self-loop; OK)
unreachable  -----> node                            (positive)
unreachable  - - -> reachable                       (negative; crosses stratum)
```

Canonical stratification:

- `σ(edge) = σ(node) = 0`
- `σ(reachable) = 0` (depends only on edge, reachable; no negation)
- `σ(unreachable) = 1` (negative edge to reachable forces +1)

n_strata = 2.

### 2.2 Example — non-stratifiable

```
p(X) :- q(X), not r(X).
r(X) :- s(X), not p(X).
```

Dependency graph:

```
p  - - -> r      (negative)
r  - - -> p      (negative)
```

The two-node SCC `{p, r}` contains two negative edges in its
interior. The algorithm refuses with `S_ERR_NON_STRATIFIABLE`
(`0x6A00`): any σ would have to satisfy σ(r) < σ(p) AND σ(p) < σ(r),
which is impossible over ℕ.

## 3. Algorithm — iterative longest-weighted-path

A textbook implementation uses Tarjan's SCC + topological-sort over
the condensation DAG, then propagates strata along the condensation.
This repository's parser tier runs in hand-rolled pdx-asm where
recursion is expensive to encode (explicit on-stack frames, non-trivial
rsp%16 bookkeeping) and Tarjan's recursive DFS is awkward. A simpler
iterative formulation is equivalent for our purpose:

> Treat each dependency as a weighted edge from the body predicate to
> the head predicate, with weight `0` for a positive edge and `1` for
> a negative edge. The stratum of a predicate is the length of the
> **longest** such weighted path ending at that predicate. The
> program is stratifiable iff this longest path exists (equivalently,
> the graph has no cycle with any negative edge).

Pseudocode:

```
σ[p] := 0 for every predicate p
for iter in 0 .. n_predicates:
    changed := false
    for each dep (head, body, negated) in deps[0..n_deps):
        req := σ[body] + (1 if negated else 0)
        if req > σ[head]:
            σ[head] := req
            changed := true
    if not changed:
        break
if changed after the n_predicates-th iteration:
    return S_ERR_NON_STRATIFIABLE
n_strata := 1 + max(σ[p]) over p
```

### 3.1 Why the loop terminates

Each pass is a Bellman–Ford-style relaxation over an edge list.

- **Positive cycle (no negative edge).** A positive cycle `p → q → p`
  contributes zero weight; σ(p) and σ(q) are equal and the relaxation
  reaches a fixpoint in at most `n_predicates` passes.
- **Negative cycle.** A cycle containing a negative edge contributes
  at least `+1` weight per traversal. Each pass strictly increments
  σ of at least one node in the cycle, so after `n_predicates`
  passes we have detected unbounded growth — the fixpoint doesn't
  exist and we return `S_ERR_NON_STRATIFIABLE`.
- **Acyclic graph.** Converges in at most `diameter(G) + 1` passes
  (standard Bellman–Ford bound), bounded above by `n_predicates`.

### 3.2 Complexity

`O(n_predicates × n_deps)` time, `O(n_predicates)` auxiliary space
(the σ array). For the raw-M5 caps (`n_predicates ≤ 128`,
`n_deps ≤ 2048`), worst case is ~260 k iterations — negligible at
parser-tier scale and dominated by the pass-1 interning scan.

### 3.3 Why not Tarjan

A Tarjan SCC + condensation + topological propagation is theoretically
cleaner (`O(V + E)` vs `O(V × E)`) but requires an explicit
recursion-stack / low-link bookkeeping that would blow up this
module's `.bss` footprint and complicate the register plan. The
longest-path formulation is a direct Bellman–Ford relaxation (one
inner loop over the edge list, one outer loop over passes) and
reads straight through in pdx-asm with no auxiliary data structures
beyond the σ array itself. Given the raw-M5 caps the asymptotic
difference is irrelevant; the simplicity win is substantial.

### 3.4 Why the max-pass cap is n_predicates (not n_predicates - 1)

A longest acyclic weighted path through `n_predicates` nodes has at
most `n_predicates − 1` edges, so Bellman–Ford converges in
`n_predicates − 1` passes on acyclic input. We cap at `n_predicates`
passes and detect `changed = true` after the `n_predicates`-th pass
as the negative-cycle signal: one pass past the acyclic bound. This
mirrors standard Bellman–Ford's "if any edge still relaxes on pass V,
there's a negative cycle" idiom.

## 4. Record layout

### 4.1 `PredicateDep` — 16 bytes (input edge-list entry)

| offset | size | field          | contents                                                 |
|-------:|-----:|----------------|----------------------------------------------------------|
|    0   |   2  | `head_pred`    | u16 — predicate index of the rule head.                  |
|    2   |   2  | `body_pred`    | u16 — predicate index of the body atom this edge covers. |
|    4   |   1  | `negated`      | u8  — 0 (positive edge) or 1 (negated body atom).        |
|    5   |  11  | `_reserved`    | u8[11] — zeroed; M5.1+ reserved for site-span offsets.   |

Total: **16 B** (`STR_DEP_BYTES`). Stride is a power of two so edge
addressing uses `shl idx, 4` — no 2-op `imul r, imm`
(`feedback_pdx_encoder_pitfalls`).

The caller emits one `PredicateDep` per body atom of each rule. A
rule `p(X) :- q(X, Y), r(Y), not s(X).` emits three entries:
`(p, q, 0)`, `(p, r, 0)`, `(p, s, 1)`. Rules whose body is empty (a
fact) emit no entries.

### 4.2 `StratumInfo` — 32 bytes (output header)

| offset | size | field                     | contents                                                                 |
|-------:|-----:|---------------------------|--------------------------------------------------------------------------|
|    0   |   4  | `magic`                   | u32 — `'STRM'` LE = `0x4D525453`.                                        |
|    4   |   2  | `n_strata`                | u16 — total stratum count (= `max(σ) + 1` on success; always `≥ 1` when `n_predicates > 0`). |
|    6   |   2  | `flags`                   | u16 — reserved; always `0` at raw M5.                                    |
|    8   |   8  | `stratum_assignment_ref`  | u64 — pointer to the `(u16 predicate_idx, u16 stratum)` array; equal to `out + 32`. |
|   16   |   2  | `n_predicates`            | u16 — number of distinct predicates witnessed in `deps[]`; the length of the assignments array. (Within the brief's `reserved[16]` slot; `_s_predicate_stratum` reads this to scan the array.) |
|   18   |  14  | `_reserved`               | u8[14] — zeroed; M5.1+ reserved.                                         |

Total: **32 B** (`STR_HEADER_BYTES`). The magic
`0x4D525453` has bit 30 set, bit 31 clear, so direct `mov r, imm32`
+ `cmp r, imm32` are sign-safe.

The caller passes a single `out` buffer of capacity
`STR_HEADER_BYTES + n_predicates * STR_ASSIGN_BYTES` =
`32 + n_predicates × 4` bytes; the module writes the 32 B header at
`out[0..32]` and the assignments array at `out[32..32 + 4·N]`.
`stratum_assignment_ref` is `out + 32`. The caller **owns** the
`out` buffer and must not move it while the record is in use —
sibling precedent: R226.M3 Rule records hold `body_ptr` into the
caller's input buffer (`feedback_pdx_encoder_pitfalls` ratifies this
caller-owned-opaque-pointer discipline).

### 4.3 Assignment entry — 4 bytes

| offset | size | field           | contents                              |
|-------:|-----:|-----------------|---------------------------------------|
|    0   |   2  | `predicate_idx` | u16.                                  |
|    2   |   2  | `stratum`       | u16 — `0..n_strata − 1`.              |

Total: **4 B** (`STR_ASSIGN_BYTES`). Stride is a power of two so
addressing uses `shl idx, 2`.

The array is written in the order predicates are first witnessed in
the input `deps[]` edge list (both head and body indices are
interned on first sight). The order is deterministic for a given
input edge list but is NOT sorted by `predicate_idx`; downstream
consumers that need O(1) lookup by `predicate_idx` build their own
side table or call `_s_predicate_stratum` (linear scan).

## 5. Status band — `0x6A00..0x6AFF`

Grep confirmation at R226.M5 landing time:

```
grep -rE '0x6A[0-9A-F]{2}' tools/user/libpdx-pds-parser/
```

returns hits only in `src/strata.pdx`, `caps.decl`, `STATUS.md`,
`CHANGELOG.md` (via `.plans/scratch/CHANGELOG-R226M5.md`), and
`design/shell/stratified-negation.md`.

Seven slots used at R226.M5:

| code | mnemonic                        | meaning                                                                                                           |
|-----:|---------------------------------|-------------------------------------------------------------------------------------------------------------------|
|   0  | `S_OK`                          | operation succeeded.                                                                                              |
| 0x6A00 | `S_ERR_NON_STRATIFIABLE`     | the longest-path relaxation did not converge within `n_predicates` passes — a cycle through a negative edge exists. |
| 0x6A01 | `S_ERR_BAD_PTR`              | `out == 0` (`_s_compute_strata`), `deps_ref == 0` with `n_deps > 0` (`_s_compute_strata`), or `record_ref == 0` (`_s_check_stratifiable`). |
| 0x6A02 | `S_ERR_OUT_TOO_SMALL`        | `out_cap < STR_HEADER_BYTES` or `out_cap < STR_HEADER_BYTES + n_predicates × STR_ASSIGN_BYTES`.                   |
| 0x6A03 | `S_ERR_BAD_RECORD`           | `_s_check_stratifiable`: `*(u32)[record+0] != 0x4D525453` (magic mismatch).                                       |
| 0x6A04 | `S_ERR_TOO_MANY_PREDICATES`  | distinct-predicate count would exceed `STR_MAX_PREDICATES` (= 128).                                               |
| 0x6A05 | `S_ERR_BAD_DEP`              | a `PredicateDep.negated` byte is `> 1`.                                                                           |
| 0x6A06 | `S_ERR_NO_PREDICATES`        | reserved for callers that want a `n_deps == 0` fault; raw-M5 treats zero deps as a well-defined empty graph.      |

Slots `0x6A07..0x6AFF` reserved for M5.1+ diagnostics
(stratum-overflow when callers crank `STR_MAX_PREDICATES`, per-dep
source-span back-reference, open-tail row-polymorphic negation).

A downstream compound-error dispatcher discriminates "stratification
substrate faulted" from every sibling satellite via
`shr r, 8; cmp r, 0x6A`.

The parallel R226.M4 magic-set rewriter arm owns the disjoint
`0x6900..0x69FF` slice; the two arms land in the same wave against
disjoint `.bss`, disjoint label prefixes, disjoint status bands, and
disjoint design docs.

## 6. Public API

```
_s_init() -> ()
```

Zero-fill the module's workspace `.bss` and mark the init sentinel.
Idempotent. Pure leaf (zero callee-save push; no stack frame; no
nested CALL). Every public entry below CALLs `_s_init` at prologue
(lazy boot); callers may also call it explicitly to reset the
workspace between unrelated analyses.

```
_s_compute_strata(deps_ref, n_deps, out, out_cap)
    -> (n_strata << 32) | status
```

Compute the predicate dependency graph from the `n_deps × 16 B`
flat edge list at `deps_ref`, derive the canonical stratification
via longest-weighted-path relaxation, and write a 32 B `StratumInfo`
header + flat `(u16 pred, u16 stratum)` array at `out[0..out_cap)`.
On success returns `(n_strata << 32) | S_OK`. On failure the high
32 bits of `rax` are zero and the low 32 bits carry a `0x6A0X`
code.

- `rdi = deps_ref`    — may be 0 iff `n_deps == 0`.
- `rsi = n_deps`      — number of `PredicateDep` entries at `deps_ref`.
- `rdx = out`         — must be non-NULL.
- `rcx = out_cap`     — output buffer capacity in bytes.
- `rax = (n_strata << 32) | status`.

Validation order:

1. `out == 0` → `S_ERR_BAD_PTR`.
2. `out_cap < STR_HEADER_BYTES (32)` → `S_ERR_OUT_TOO_SMALL`.
3. `n_deps > 0 && deps_ref == 0` → `S_ERR_BAD_PTR`.
4. CALL `_s_init` (lazy).
5. Reset `_s_pred_count := 0`.
6. Pass 1: intern each `(head_pred, body_pred)` into the
   `_s_dense_pred` map; reject `negated > 1` with `S_ERR_BAD_DEP`;
   reject the (`_s_pred_count + 1 > STR_MAX_PREDICATES`) overflow with
   `S_ERR_TOO_MANY_PREDICATES`.
7. Compute `required_cap := STR_HEADER_BYTES + 4 × _s_pred_count`;
   if `required_cap > out_cap` → `S_ERR_OUT_TOO_SMALL`.
8. Zero-fill `_s_dense_stratum[0.._s_pred_count × 2)`.
9. Fixpoint relaxation: for `iter` in `0..=_s_pred_count`, walk
   `deps[]` once; for each `(head, body, negated)` compute
   `req = σ[body_dense] + negated` and relax `σ[head_dense]`. Early
   exit on no-change pass. If the loop runs `_s_pred_count + 1`
   times with `changed = true` on the last pass →
   `S_ERR_NON_STRATIFIABLE`.
10. Compute `n_strata = max(σ) + 1`.
11. Zero-fill the 32 B header at `out`; stamp magic, `n_strata`,
    `flags = 0`, `stratum_assignment_ref = out + 32`,
    `n_predicates = _s_pred_count`.
12. Write the assignments array at `out + 32`.
13. Return `(n_strata << 32) | S_OK`.

```
_s_check_stratifiable(record_ref) -> status
```

Validate that a filled `StratumInfo` record is well-formed. Checks
`record_ref != 0` and the magic u32 at `[+0]`. Pure leaf (zero
pushes; no stack frame; no CALL).

- `rdi = record_ref`.
- `rax = S_OK | 0x6A0X`.

```
_s_predicate_stratum(record_ref, predicate_idx) -> stratum (u16)
```

Linear-scan the assignments array for a matching `predicate_idx`;
return its stratum in the low 16 bits of `rax` or `0xFFFF` on not
found (sentinel; distinct from any valid stratum because
`STR_MAX_PREDICATES ≤ 128 < 0xFFFF`). Also returns `0xFFFF` on
`record_ref == 0` or magic mismatch (the caller is expected to
have called `_s_check_stratifiable` first; the sentinel is a defensive
fallback). Pure leaf.

- `rdi = record_ref`.
- `rsi = predicate_idx` (low 16 bits honoured).
- `rax = stratum (u16) | 0xFFFF`.

## 7. Register plan + frame layout

### 7.1 `_s_init` — pure leaf

Zero callee-save push; no stack frame; no nested CALL. Flow: load
`_s_init_state`; if non-zero return; else zero-fill
`_s_dense_pred` (256 B / 32 u64 iters), `_s_dense_stratum` (256 B /
32 u64 iters); clear `_s_pred_count`; set `_s_init_state := 1`.

### 7.2 `_s_dense_insert` — pure-leaf helper

Internal. Looks up `predicate_idx` in `_s_dense_pred[0.._s_pred_count)`
and returns its dense index; on miss, appends at
`_s_dense_pred[_s_pred_count]`, bumps `_s_pred_count`, returns the
new index; returns `0xFFFF` on `_s_pred_count >= STR_MAX_PREDICATES`.

- `rdi = predicate_idx`
- `rax = dense_idx | 0xFFFF`

Pure leaf (zero push; no stack frame; no CALL). CALLed from
`_s_compute_strata` only.

### 7.3 `_s_dense_lookup` — pure-leaf helper

Linear scan for an already-interned predicate; returns dense slot or
`0xFFFF`. Pure leaf. Used by `_s_compute_strata`'s relaxation inner
loop (fast path: the predicate has already been interned in pass 1,
so lookup always succeeds).

### 7.4 `_s_compute_strata`

Prologue: 6 callee-save pushes (`rbx`, `rbp`, `r12`, `r13`, `r14`,
`r15` = 48 B) + `sub rsp, 24` (3-slot local frame) = 72 B total.
Entry `rsp%16==8`, after 6 pushes `%16==8`, +24 scratch =
`rsp%16==0` at every nested CALL (`_s_init`, `_s_dense_insert`,
`_s_dense_lookup`).

Register plan:

- `rbx` = `deps_ptr` (saved; immutable base)
- `rbp` = `n_deps` (saved)
- `r12` = `out_ptr` (saved)
- `r13` = `out_cap` (saved; also doubles as scratch after capacity
  check satisfied)
- `r14` = `_s_dense_pred` base (`lea rip + _s_dense_pred`; saved)
- `r15` = `_s_dense_stratum` base (`lea rip + _s_dense_stratum`;
  saved)

Local slots:

- `[rsp + 0]` : `i` — generic iterator (reused across the three
  passes).
- `[rsp + 8]` : `fixpoint_iter` — Bellman–Ford pass counter.
- `[rsp + 16]`: `changed` — relaxation flag.

### 7.5 `_s_check_stratifiable` — pure leaf

Zero push; no frame; no CALL.

### 7.6 `_s_predicate_stratum` — pure leaf

Zero push; no frame; no CALL. Reads
`u16 at [record_ref + 16]` for `n_predicates` and
`u64 at [record_ref + 8]` for `stratum_assignment_ref`, then walks
the 4-byte assignments.

## 8. Encoder discipline (absolute)

- No `test rN, rN` — every zero-check is `cmp reg, 0; je/jne`.
- No `and rN, imm64` — the only mask is `and r, 0xFFFF` (imm32-safe)
  for u16 field reads; otherwise shift pairs.
- No 2-op `imul r, imm` — strides are powers of two
  (`shl rN, 4` for 16 B `PredicateDep` records; `shl rN, 2` for 4 B
  assignments; `shl rN, 1` for 2 B u16s; `shl rN, 5` for the 32 B
  header).
- No multiline `pub let = "..."` — single-line justifications.
- Module basename `Strata` matches `strata.pdx`.
- Labels prefixed `strata_` with per-function suffix (`strata_ini_`
  init, `strata_dl_` dense-lookup helper, `strata_di_` dense-insert
  helper, `strata_cs_` compute, `strata_ck_` check-stratifiable,
  `strata_ps_` predicate-stratum). Grep-confirmed virgin inside
  `tools/user/libpdx-pds-parser/src/*.pdx` (no prior `strata_` label).
  Also disjoint from the paideia-as reserved-keyword set (`loop`,
  `if`, `let`, `fn`, `ret`, `done`).
- All `cmp reg, imm` immediates (`0`, `1`, `2`, `4`, `16`, `18`,
  `32`, `128`, `0xFFFF`, magic `0x4D525453`, status codes
  `0x6A00..0x6A06`) fit imm32 with bit 31 clear so direct
  `cmp reg, imm32` is sign-safe. No MOVABS staging.
- Byte loads via `xor rN, rN; mov_b rN, [addr + idx * 1]` (zero-
  extends into the full qword; paideia-as #1248 + U1606 mitigation;
  explicit `*1` scale per libpdx-pds-parser Pipeline + libpdx-audit
  precedent).
- `u32` stores via `mov_d`; `u16` stores via two `mov_b` byte stores
  (low, high); `u64` stores via plain `mov [dst], rax`.
- Cross-module `.bss` writes via `lea r11, [rip + sym]; mov [r11],
  rax` (precedent: `hm_core.pdx`, `cmd_registry.pdx`,
  `predicate_types.pdx`, `datalog_eval.pdx`).
- No three-term addressing in load / store sites — precompute the
  address in a scratch reg.
- The `0xFFFF` sentinel for `_s_dense_lookup` / `_s_predicate_stratum`
  misses is loaded via `mov rax, 0xFFFF` (imm32; bit 31 clear) and
  compared with `cmp rN, 0xFFFF` (also imm32-safe).

## 9. Interactions

### 9.1 R226.M1 Datalog (parser)

The caller walks R226.M1's `Clause[]` output and, for each Rule,
emits one `PredicateDep` per body atom. R226.M1 exposes
`_dl_scan_body` which returns `body_offset`, `body_len`, and
`n_body_atoms` — the caller uses these to drive the per-atom
re-split and then invokes R226.M2 `_pt_lookup` to resolve each atom's
head and body predicates to u16 indices. This module does **not**
re-parse body spans directly at raw M5; the edge list is caller-
built.

### 9.2 R226.M2 PredicateTypes (resolver)

The `head_pred` and `body_pred` values in each `PredicateDep` are
R226.M2 predicate indices (not raw name byte spans). This module
treats predicate indices as opaque u16 values; the mapping from
rule-body text to u16 is R226.M2's responsibility.

### 9.3 R226.M3 DatalogEval (fixpoint)

The R226.M3.1 extension of `_de_fire_rules_round` consumes a
`StratumInfo` record to schedule rules by `head_pred`'s stratum:
all rules in stratum 0 run to their own fixpoint (naive semi-naive
over positive bodies); then all rules in stratum 1 run; etc. At the
point a stratum-`k` rule has a negated body atom referring to a
predicate in stratum `< k`, that predicate's IDB is already stable
by construction (its stratum has already converged), so the negation
is a well-defined closed-world test.

### 9.4 R226.M4 magic-set rewriter (parallel arm)

The magic-set rewriter rewrites rules against a goal-directed query
plan **before** stratification. The rewritten rule set still has the
same stratification property: the magic transform preserves
positive-vs-negative edge labels, so a stratifiable program remains
stratifiable (and non-stratifiable programs stay non-stratifiable)
after the transform.

## 10. Acceptance — 15-test corpus

The acceptance anchor on paideia-os#2696 is a 15-test corpus of
stratifiable + non-stratifiable programs. The corpus lands with the
R226.M5.2 test-harness landing; raw M5 ships the primitive and the
design doc. The test shapes:

Stratifiable (9 cases, must return `S_OK` with the stated
`n_strata`):

1. Empty graph (`n_deps = 0`) — `n_strata = 1`, `n_predicates = 0`.
   Edge case: on a zero-predicate output, `n_strata` is still `1`
   so the downstream M3.1 scheduler has a well-defined "stratum 0
   empty, done" branch.
2. Single positive edge `p → q`, no negation — `n_strata = 1`
   (both `σ(p) = σ(q) = 0`).
3. Linear chain `p1 → p2 → p3 → p4`, all positive —
   `n_strata = 1`.
4. Positive cycle `p ⇄ q` — `n_strata = 1`.
5. Single negative edge `p → q` (not recursive) — `n_strata = 2`
   (σ(q) = 0, σ(p) = 1).
6. Reachable / unreachable (§2.1) — `n_strata = 2`.
7. Three-stratum chain `a → b → c` with two negative edges —
   `n_strata = 3`.
8. Multiple predicates per stratum: `{p, q}` at σ = 0;
   `{r, s}` at σ = 1 with negative edges from `r → p`, `s → q`;
   `t` at σ = 2 with a negative edge to `r` — `n_strata = 3`.
9. Diamond: `p → q`, `p → r`, both negative; `q → s`, `r → s`
   both positive — `σ(s) = 0`, `σ(q) = σ(r) = 0`, `σ(p) = 1`;
   `n_strata = 2`.

Non-stratifiable (6 cases, must return `S_ERR_NON_STRATIFIABLE`):

10. Two-cycle through negation: `p` negates `r`, `r` negates `p`.
    (§2.2)
11. Three-cycle through negation: `p → q`, `q → r`, `r → p`, all
    negative.
12. Positive cycle plus one negative shortcut: `p ⇄ q` (positive)
    plus `p → q` (negative) — the negative edge joins the two
    SCC nodes.
13. Self-negation: `p` has a self-loop `p → p` marked negative.
14. Mixed positive + negative in one SCC: positive cycle `p → q →
    r → p`, plus negative shortcut `r → p` — the negative edge is
    inside the SCC.
15. Long cycle with one negative edge: five-node cycle `p1 → p2 →
    p3 → p4 → p5 → p1`, four positive edges and one negative at
    `p5 → p1` — fails detection even though only one of five edges
    is negated.

Additional edge-cases exercised by the harness (not part of the 15):

- `n_deps > 0 && deps_ref == 0` → `S_ERR_BAD_PTR` (0x6A01).
- `out == 0` → `S_ERR_BAD_PTR`.
- `out_cap = 0` → `S_ERR_OUT_TOO_SMALL` (0x6A02).
- `out_cap = 32 - 1` → `S_ERR_OUT_TOO_SMALL`.
- `out_cap = 32`, `n_predicates = 1` after pass 1 → required = 36;
  `S_ERR_OUT_TOO_SMALL`.
- `negated = 2` byte → `S_ERR_BAD_DEP` (0x6A05).
- Interning the 129th distinct predicate → `S_ERR_TOO_MANY_PREDICATES`
  (0x6A04).
- `_s_check_stratifiable` on a buffer with wrong magic →
  `S_ERR_BAD_RECORD` (0x6A03).
- `_s_predicate_stratum` on a `predicate_idx` not in the array →
  returns `0xFFFF` (sentinel).

## 11. Forward path

- **R226.M5.1** — Open-tail row-polymorphic negation: once the HM
  bridge R225.M5.2 lands, lift the "predicate" level to "predicate
  × row-signature", so `not p[field=X](...)` with a projected row
  variable gets its own stratum requirement. This generalises the
  input `PredicateDep` to a 32 B `TypedPredicateDep` without
  invalidating the raw-M5 16 B form (the module exposes both input
  shapes behind a `flags` bit).
- **R226.M5.2** — The 15-test corpus itself + its driver harness,
  wired into the parser-tier fuzz corpus (R221.M7 FuzzHarness).
- **R226.M5.3** — Site-span back-reference: populate the reserved
  `[+5..+16]` bytes of `PredicateDep` with the body-atom's byte-span
  into the caller's source buffer so the E07NN-family diagnostic
  reporter (R225.M7 DiagReport) can underline the offending `not …`
  atom rather than just the rule-head name.
- **R226.M5.4** — Weighted negation (future R226.M8+ typed-graph
  extension): if the graph edge semantics generalise (e.g., edge
  weights beyond 0/1), the Bellman–Ford relaxation generalises
  without touching the module's ABI; only the inner-loop `req`
  computation changes.

## 12. File footprint

- `tools/user/libpdx-pds-parser/src/strata.pdx` — the module.
- `tools/user/libpdx-pds-parser/caps.decl` — error-band carve-out
  `0x6A00..0x6AFF` + catalogue paragraph.
- `tools/user/libpdx-pds-parser/src/lib.pdx` — flip
  `LPX_PDS_PARSER_R226_M5_READY` from `0` to `1`; bump
  `LPX_PDS_PARSER_VERSION_MINOR` from `48` to `50` (parallel-aware;
  R226.M4 arm consumes `49`).
- `tools/user/libpdx-pds-parser/STATUS.md` — add the Wave R226.M5
  landing paragraph + checklist row.
- `.plans/scratch/CHANGELOG-R226M5.md` — per-arm scratch, main
  consolidates into `tools/user/libpdx-pds-parser/CHANGELOG.md` at
  wave close (per `feedback_paideia_as_parallel_changelog`).
- `design/shell/stratified-negation.md` — THIS doc.

---

**Upstream:**
- paideia-os#2490 (R226 umbrella)
- paideia-os#2696 (R226.M5 this ticket)

**Substrate:**
- paideia-os#2692 (R226.M1 Datalog parser — Clause records the
  caller walks before emitting `PredicateDep` entries)
- paideia-os#2693 (R226.M2 PredicateTypes — resolver whose u16
  indices populate `head_pred` / `body_pred`)
- paideia-os#2694 (R226.M3 DatalogEval — the M3.1 rule-firing join
  engine consumes the `StratumInfo` record this module produces)
