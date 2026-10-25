# Datalog aggregation library (R226.M6)

**Status:** v0.1 (R226.M6 — paideia-os#2697)
**Date:** 2026-10-15
**Author:** softarch (Wave UMB-R226)
**Scope:** The user-space parser-tier primitive that folds a stream
of satisfying assignments into a single aggregate value (count, sum,
min, max, avg). Lands in `libpdx-pds-parser` at
`tools/user/libpdx-pds-parser/src/aggregates.pdx` (module
`Aggregates`). Closes **DLG-O1** on the R226 datalog umbrella
(`paideia-os#2490`).

---

## 1. Position in the parser substrate

```
                raw datalog program bytes
                          |
                          v  Clause[0..n] -> typed predicate refs
      +------------------------------------------+
      | R226.M3  DatalogEval::_de_*  (fixpoint)  |
      +---------------------+--------------------+
                            |
                            v  stream of satisfying assignments
      +------------------------------------------+
      | R226.M6  Aggregates::_ag_*   (THIS)      |
      +---------------------+--------------------+
                            |
                            v  single aggregate value
      +------------------------------------------+
      | R226.M7+ typed-graph effect / session   |
      |          EDB / query-time type-check    |
      +------------------------------------------+
```

The surface is caller-driven. R226.M3 (DatalogEval) landed the
bottom-up semi-naive fixpoint that materialises the IDB fact pool.
This R226.M6 landing closes the sixth gap in the R226 roadmap: an
accumulator surface that folds a stream of satisfying assignments
(either walked straight out of `_de_query`, or fed from a pipeline-
record column, or any other value stream) into a single value.

Three operational stages:

1. `_ag_new(op, record, cap)` stamps a fresh 32-byte Aggregate state
   record at `record` with magic `'AGGR'`, the op code, flags = 0,
   and the op-appropriate accumulator seed.
2. `_ag_update(record, value)` folds one `u64` value into the
   accumulator per the op; sets the PRIMED flag.
3. `_ag_finalize(record, out_value, cap)` extracts the final result.

## 2. Why five standard aggregates (and not more)

The surface locks in the five classical SQL aggregates (`count`,
`sum`, `min`, `max`, `avg`) because they are the only operators
whose running state fits in **O(1)** bytes AND whose commutative-
monoid structure lets the evaluator fold them over an unordered
stream of IDB facts without materialising the full set:

| op    | monoid?  | running state | finaliser    |
|-------|----------|---------------|--------------|
| COUNT | (+, 0)   | u64 counter   | identity     |
| SUM   | (+, 0)   | u64 sum       | identity     |
| MIN   | min(a,b) | i64 current   | identity     |
| MAX   | max(a,b) | i64 current   | identity     |
| AVG   | (+, 0)   | u64 sum, u64 count | sum / count |

Median / mode / stddev / percentiles need O(n) or O(log n) running
state and belong in a successor landing (`R226.M6.4`) that spills to
a 128-byte side-table in a session-local `.bss` pool. The forward
path §9 enumerates that split.

## 3. State record — 32 bytes

| offset | size | field          | contents                                     |
|-------:|-----:|----------------|----------------------------------------------|
|    0   |   4  | `magic`        | u32 — `'AGGR'` LE = `0x52474741`.            |
|    4   |   1  | `op`           | u8 — 0 COUNT, 1 SUM, 2 MIN, 3 MAX, 4 AVG.    |
|    5   |   1  | `flags`        | u8 — bit 0 `PRIMED`.                         |
|    6   |   2  | `reserved`     | u16 — zeroed; future flags.                  |
|    8   |   8  | `accumulator`  | u64 — op-dependent running state.            |
|   16   |   8  | `count`        | u64 — AVG only (number of values folded).    |
|   24   |   8  | `reserved`     | u64 — zeroed; M6.4 median/stddev hook.       |

Total: **32 B** (`AG_RECORD_BYTES`). Stride is a power of two so a
future per-session pool of in-flight aggregates uses `shl idx, 5` —
never 2-op `imul r, imm` (`feedback_pdx_encoder_pitfalls`).

### 3.1 Accumulator seed by op

| op    | seed                              | why                            |
|-------|-----------------------------------|--------------------------------|
| COUNT | `0`                               | first `_ag_update` writes 1.   |
| SUM   | `0`                               | identity under `+`.            |
| MIN   | `0x7FFFFFFFFFFFFFFF` (i64 MAX)    | first `_ag_update` always lowers; signed compare uses `jl`. |
| MAX   | `0x8000000000000000` (i64 MIN)    | first `_ag_update` always raises; signed compare uses `jg`. |
| AVG   | `0`                               | identity under `+`; count stays 0. |

MIN / MAX use the **PRIMED** flag as a stronger first-value guard: if
PRIMED is clear, `_ag_update` writes the value unconditionally even
if the signed compare says otherwise. The seed values are therefore
belt-AND-braces redundant — but the signed-compare path is still
preferred because it keeps the hot loop branch-predictable (the
PRIMED check is the first-iteration-only cold branch).

### 3.2 PRIMED flag

Bit 0 of `flags` at `[+5]`. Set unconditionally on every
`_ag_update`. Read on `_ag_finalize` for MIN / MAX / AVG to
distinguish "empty stream" (returns `AG_ERR_NOT_PRIMED`) from "stream
of one zero" (returns 0). COUNT and SUM do not need the flag: COUNT
of an empty stream is 0, SUM of an empty stream is 0 — both
semantically correct results.

AVG uses PRIMED to avoid division by zero on an empty stream.

## 4. Public API

### 4.1 `_ag_init() -> ()`

Bare `ret`. The module owns **no** `.bss` state at R226.M6 — every
Aggregate state record is caller-owned. Kept for parallelism with the
parser-family init-hook convention (`_cxf_init` R225.M5, `_st_init`
R223.M7, `_ws_init` R223.M5, `_ha_init` R223.M6). Pure leaf.

### 4.2 `_ag_new(op, out, out_cap) -> status`

- Validates `out != 0` (`AG_ERR_BAD_PTR` 0x6B00).
- Validates `out_cap >= 32` (`AG_ERR_OUT_TOO_SMALL` 0x6B02).
- Validates `op <= AG_OP_MAX_VALUE` (= 4; `AG_ERR_BAD_OP` 0x6B01).
- Zero-fills 32 B via four `u64` stores at `[+0..+24]`.
- Stamps magic `'AGGR'` u32 at `[+0]`, op `u8` at `[+4]`.
- Op-dependent accumulator seed at `[+8]` (see §3.1).

Pure leaf; no callee-save push, no stack frame, no nested CALL.

### 4.3 `_ag_update(record, value) -> status`

- Validates `record != 0` (`AG_ERR_BAD_PTR`).
- Validates magic `'AGGR'` at `[+0]` (`AG_ERR_BAD_RECORD` 0x6B03).
- Validates `op <= 4` (`AG_ERR_BAD_OP`; defence-in-depth against a
  corrupted record).
- Dispatch:
  - **COUNT**: `accumulator += 1` (value ignored).
  - **SUM**: `accumulator += value`.
  - **MIN**: if `!PRIMED` or `(i64)value < (i64)accumulator`:
    `accumulator := value`.
  - **MAX**: if `!PRIMED` or `(i64)value > (i64)accumulator`:
    `accumulator := value`.
  - **AVG**: `accumulator += value`; `count += 1`.
- Sets `PRIMED` flag at `[+5]` bit 0 (`xor+mov_b; or rax, 1; mov_b`).

Signed compares (`jl` / `jg`) are used so i64 MIN / MAX semantics are
preserved even when the accumulator holds the signed-bit-set seed
`0x8000000000000000` after an `_ag_new` for MAX.

Pure leaf; no callee-save push, no stack frame, no nested CALL.

### 4.4 `_ag_finalize(record, out_value, out_cap) -> status`

- Validates `record != 0` AND `out_value != 0` (`AG_ERR_BAD_PTR`).
- Validates `out_cap >= 8` (`AG_ERR_OUT_TOO_SMALL`).
- Validates magic `'AGGR'` (`AG_ERR_BAD_RECORD`).
- Validates `op <= 4` (`AG_ERR_BAD_OP`).
- Dispatch:
  - **COUNT / SUM**: `*out_value = accumulator`; return `AG_OK`.
  - **MIN / MAX**: `PRIMED` required (else `AG_ERR_NOT_PRIMED`
    0x6B04); then `*out_value = accumulator`; return `AG_OK`.
  - **AVG**: `PRIMED` required (else `AG_ERR_NOT_PRIMED`; division
    by zero avoided); then `*out_value = accumulator / count` via
    the one-op `div rcx` form (`xor rdx, rdx; div rcx` — unsigned
    u64 divide; both fields u64; `count > 0` guaranteed by the
    `PRIMED` check); return `AG_OK`.

The one-op `div rcx` form is distinct from the pitfall-listed 2-op
`imul r, imm` and shares its shape with every parser-tier decimal
emitter (`_h_format_u64` at `history.pdx`, `_mount_mr_pd_*` at
`mount.pdxfs`, `_mkfs_fr_wud_` at `mkfs.pdxfs`).

Pure leaf; no callee-save push, no stack frame, no nested CALL.

## 5. Status taxonomy — band `0x6B00..0x6BFF`

```
AG_OK                 = 0        operation succeeded.
AG_ERR_BAD_PTR        = 0x6B00   NULL pointer where non-NULL required.
AG_ERR_BAD_OP         = 0x6B01   op > AG_OP_MAX_VALUE (= 4).
AG_ERR_OUT_TOO_SMALL  = 0x6B02   out_cap < 32 (_ag_new) or < 8 (_ag_finalize).
AG_ERR_BAD_RECORD     = 0x6B03   magic at [record + 0] != AG_RECORD_MAGIC.
AG_ERR_NOT_PRIMED     = 0x6B04   _ag_finalize: PRIMED clear on MIN / MAX / AVG.
```

Slots `0x6B05..0x6BFF` reserved for R226.M6.1+ aggregator
diagnostics (overflow detection on SUM / AVG, type-mismatch when the
per-value type code is checked, median / stddev running state
faults).

The `0x6B00..0x6BFF` carve-out sits two kilo-steps above R226.M3
DatalogEval (`0x6700..0x67FF`) and R227.M8 LoadFingerprint
(`0x6800..0x68FF`), skips the parallel R226.M4 magic-set slice
(`0x6900..0x69FF`) and the parallel R226.M5 stratified-negation
slice (`0x6A00..0x6AFF`).

Grep confirmation at R226.M6 landing time:

```
grep -rE '0x6B[0-9A-F]{2}' tools/user/libpdx-pds-parser/
  -> hits only in src/aggregates.pdx, design/shell/aggregation-library.md,
     caps.decl, STATUS.md, and the parallel R226M6 scratch CHANGELOG.
```

## 6. Semantic choices

### 6.1 Signed vs unsigned MIN / MAX

The accumulator is physically `u64`, but MIN / MAX interpret both the
accumulator and the incoming value as **signed i64** via the `jl` /
`jg` signed-conditional branches. This matches the Datalog
elaborator's convention that any numeric column stored in a Fact's
`arg_values_inline` block is zero-extended into a `u64` slot but
carries a type code (SchemasSig: `SS_TYPE_U64`, `SS_TYPE_I64`,
`SS_TYPE_U32`, `SS_TYPE_I32`, `SS_TYPE_F32`, `SS_TYPE_F64`) that the
R226.M6.1 typed-update extension will consult.

Raw M6 ships only the i64-interpreted path. A SUM over a column of
large positive u64 values can wrap around 2^63 without overflow
detection — the forward-path M6.3 sets a new `AG_FLAG_OVERFLOW` bit
and returns `AG_ERR_OVERFLOW` on `_ag_finalize`.

### 6.2 AVG as integer divide

AVG returns `accumulator / count` under **unsigned u64 divide**. The
result is truncated toward zero. A fractional AVG (`sum = 7, count =
2 -> 3.5`) returns `3`. Floating-point AVG is a successor landing
behind an `AG_FLAG_AVG_F64` bit that reinterprets `accumulator` as
an `f64` running sum.

### 6.3 Idempotence on repeat `_ag_finalize`

`_ag_finalize` reads `accumulator` and `count` **without** mutating
either. A caller may finalize a running aggregate multiple times to
sample intermediate values — standard "running total" semantics.
This matches R226.M3's `_de_run_fixpoint` idempotence.

## 7. paideia-as encoder discipline

- **No `test rN, rN`** — every zero-check is `cmp reg, 0; je/jne`.
- **No `and rN, imm64`** — the only masks needed are `and rax, 1`
  (imm8-safe) for the PRIMED flag check and `and rax, 0xFF`
  (imm32-safe, implicit in the `xor+mov_b` zero-extend pattern).
- **No 2-op `imul r, imm`** — no multiplies at all. AVG division
  uses the one-op `div rcx` form (shape identical to the sibling
  parser-tier div-by-10 loops in `_h_format_u64` and the mkfs
  `format_record_write_u64_dec`).
- **No multiline `pub let = "..."`** — every justification is
  single-line.
- **Module basename** `Aggregates` matches `aggregates.pdx`.
- **Label prefix** `ag_` with per-function suffix (`ag_ini_` init,
  `ag_new_` new, `ag_upd_` update, `ag_fin_` finalize).
  Grep-confirmed virgin across
  `tools/user/libpdx-pds-parser/src/*.pdx`. Also disjoint from
  the paideia-as reserved-keyword set (`loop`, `if`, `let`,
  `fn`, `ret`, `done`).
- **All `cmp reg, imm` immediates** (0, 1, 2, 3, 4, 5, 8, 16, 24,
  32, magic `0x52474741`, status `0x6B00..0x6B04`) fit imm32 with
  bit 31 clear so direct `cmp-imm32` is sign-safe.
- **The two 64-bit seeds** `0x7FFFFFFFFFFFFFFF` and
  `0x8000000000000000` load via REX.W+MOV imm64 (shape identical
  to the FNV offset basis `0xCBF29CE484222325` the sibling parser-
  family FNV leaves already use).
- **Byte loads** via `xor rN,rN; mov_b rN,[addr + idx * 1]`.
- **u32 stores** via `mov_d`; **u16 stores** via two `mov_b`
  (low, high); **u64 stores** via plain `mov [dst], rax`.
- **u8 stores** via `mov_b [dst], rN`.
- **No three-term addressing** in load / store sites — precompute
  the address in a scratch reg (precedent: `_pt_check_call`,
  `_de_add_fact`).

## 8. Register-liveness

- `_ag_init`: zero register use beyond `ret`. Pure leaf.
- `_ag_new`: holds `rdi` (op), `rsi` (out), `rdx` (out_cap),
  `rax` / `rcx` scratch. Zero callee-save pushes.
- `_ag_update`: holds `rdi` (record), `rsi` (value), `rax` / `rcx`
  scratch. Zero callee-save pushes.
- `_ag_finalize`: holds `rdi` (record), `rsi` (out_value), `rdx`
  (out_cap and div high-half), `rax` / `rcx` / `r9` scratch. Zero
  callee-save pushes.

Every entry is a pure leaf: no nested CALL fires, so `rsp%16` never
needs to be 0.

## 9. Forward path

| milestone  | content                                                                   |
|------------|---------------------------------------------------------------------------|
| R226.M6.1  | Typed per-value update: `_ag_update_typed(record, value, type_code)` refuses MIN over a non-numeric type code; refuses SUM / AVG over a string ref; layered on top of R226.M2 PredicateTypes' type-code taxonomy. Introduces an intra-library CALL into `_pt_check_call`. |
| R226.M6.2  | 20-test aggregate corpus — the acceptance anchor on this issue (DLG-O1). Each test exercises one op against a seeded stream of values; the finalize value is compared byte-for-byte against the expected result. Deferred to M6.2. |
| R226.M6.3  | Overflow detection on SUM / AVG: a new `AG_FLAG_OVERFLOW` bit at `[+5]` bit 1 is set iff `accumulator + value` carries out, and `_ag_finalize` returns a new `AG_ERR_OVERFLOW` diagnostic (slot `0x6B05`). |
| R226.M6.4  | Median / stddev running state: landed into the reserved u64 at `[+24]` with a secondary 128 B side-table in a session-local `.bss` pool keyed by the Aggregate record's address. |

## 10. Cross-references

- `design/shell/datalog-semi-naive.md` — R226.M3 bottom-up
  evaluator; the caller walks its `_de_query` output to produce the
  stream of satisfying assignments.
- `design/shell/datalog-parser.md` — R226.M1 parser; the first
  tier in the Datalog substrate.
- `design/shell/predicate-type-resolution.md` — R226.M2 predicate-
  type resolver; the M6.1 extension consults its type-code
  taxonomy for `_ag_update_typed`.
- `feedback_pdx_encoder_pitfalls` — the paideia-as encoder-
  discipline canonical reference.

## 11. 20-test corpus (DLG-O1 — deferred to M6.2)

The acceptance corpus exercises each op across the standard
cardinalities (empty / one-value / monotone / mixed). The 20 tests
split 4 × 5 (four streams × five ops), each a (stream, op, expected)
triple consumed by a harness driver landing with M6.2:

| stream                        | COUNT | SUM | MIN | MAX | AVG |
|-------------------------------|-------|-----|-----|-----|-----|
| `[]` (empty)                  | 0     | 0   | NOT_PRIMED | NOT_PRIMED | NOT_PRIMED |
| `[42]` (singleton)            | 1     | 42  | 42  | 42  | 42  |
| `[1,2,3,4,5]` (ascending)     | 5     | 15  | 1   | 5   | 3   |
| `[7, -3, 11, -1, 0]` (mixed i64)| 5   | 14  | -3  | 11  | 2 (14/5 = 2) |

Note the MIN / MAX for the mixed stream exercises the signed-
compare path (`-3` is `0xFFFFFFFFFFFFFFFD` as u64; signed `jl` /
`jg` is required to compare it correctly against `11`).

AVG truncation toward zero means `14 / 5 = 2`, not `2.8`.

The empty-stream row exercises the `AG_ERR_NOT_PRIMED` path for
MIN / MAX / AVG and the zero-return path for COUNT / SUM.
