# Predicate types from the schema registry (R225.M3)

**Status:** Landed — 2c5f6f09
**Issue:** paideia-os#2684 (umbrella #2489).
**Code:** `tools/user/libpdx-pds-parser/src/pred_schema.pdx` (module `PredSchema`).
**Test:** `tools/user/libpdx-pds-parser/tests/test_pred_schema.pdx`, a 30-query corpus.

## 1. Decision

A predicate is typed by binding it to a schema-registry descriptor (`design/terminal/schema-registry.md` §2.2):
one argument per field, in field order. `_psch_bind` maps the field type codes through `_psch_type_map`, registers
the PredicateRecord with R226.M2 (`_pt_register`), and remembers which schema typed the predicate.

The registry stays the source of truth for record shapes, and PredicateTypes stays the one lookup every checker and
the evaluator use. Re-binding the same schema is a no-op. A different schema, or an existing record with other
types, is a conflict: a predicate has one signature per session.

Integer fields of every width become `u64`, the shell's one numeric surface type. `BYTES` and `CAP_REF` are opaque
and render as hex.

## 2. Unification across goals

`_psch_check_query` walks the goals left to right with one environment per query. A variable's type is fixed by
its first occurrence at a typed position. A later occurrence at a position of another type is a type mismatch
whose secondary span points at that first occurrence. Polymorphic parameters (`PT_TYPE_VAR`, `PT_TYPE_WILD`, as
user-defined rules register) and `_` constrain nothing.

This is HM unification over a flat lattice of ground types. With no type constructors, each occurrence costs one
equality test against the first-occurrence map, and no substitution is needed. Rank-restricted polymorphism
(plan P10) adds constructors later. The environment's shape does not change.

## 3. Diagnostics

Clashes are reported as E0900-family DIAG records (`PT_ERR_ARITY_MISMATCH`, `PT_ERR_TYPE_MISMATCH`,
`PT_ERR_UNKNOWN_PREDICATE`), one per ill-typed goal, with spans relative to the query. The suggestion names the
schema (`schema <name>`), or says `user-defined` for a predicate no schema typed, or `no registry schema` for an
unknown one.

A variable clash reuses the type-mismatch code rather than taking a new one. It is the same error, reached through a
variable rather than a literal, and the secondary span tells the two apart.

QueryCheck (R226.M9) checks goals one at a time and checks polarity (E1023), but carries no types across goals.
PredSchema reuses its goal parser and DIAG emission, and adds the environment.

## 4. Forward path

- Descriptors come from `libpdx-schema-registry::bind_by_name` once the shell links it. Today the caller passes the bytes.
- Infer a rule head's argument types from its body once rule firing lands (R226.M3).
- Cross-context flow (R225): a `?var` that escapes into a pipeline takes its type from this environment.
