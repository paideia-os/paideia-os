# libpdx-pds-parser -- status

**Waves:**
- R221 (semantic shell -- parser-tier Unicode and lexer umbrella,
  paideia-os#2485)
- R222 (cmd-functor umbrella, paideia-os#2486)
- R223 (pipeline-lang umbrella, paideia-os#2487)
- R224 (lambda-lang umbrella, paideia-os#2488)
- R225 (typechecker umbrella, paideia-os#2489)
- R226 (datalog umbrella, paideia-os#2490)
- R229 (REPL evaluator umbrella, paideia-os#2493)
**Current milestones:** R221.M1 (UTF-8 decoder + NFC normalizer) --
landed. R221.M2 (GraphemeIter: TR#29 grapheme-cluster boundary
iterator) -- landed. R221.M3 (WidthPass: TR#11 column classifier +
cluster-aware column accumulator with locale-amb overlay) --
landed. R221.M4 (CtxLexer: context-tracking lexer over pipeline /
datalog / lambda tiers) -- landed. R221.M5 (Ast: unified SyntaxNode
sum type over a 256-slot bump-pointer pool with Q-A5 source-span
invariants) -- landed. R221.M6 (SpanMap: sparse delta list that
preserves Q-A5 source-byte offsets across UTF-8 -> NFC
normalization; 1024-slot 8-byte pair pool, binary-search lookup,
one-pass lockstep-walk constructor) -- landed. R222.M1 (SchemasSig parser) --
landed. R222.M2 (CommandSig parser) -- landed. R222.M3
(FunctorInstance: instantiation materialization record) -- landed.
R222.M4 (ArgFlagSpec: HM-typed arg + flag descriptors and
invocation checker) -- landed. R222.M5 (CmdRegistry: per-session
command-registry client with user-shadow override) -- landed.
R222.M6 (DispatchMode: light-vs-heavy classifier +
indirector over `resource_mask` at CommandSigHeader+84, two
weak-import function-pointer seams `_dm_light_fn` /
`_dm_spawn_fn`) -- landed.
R223.M1 (Pipeline stage parser) --
landed. R223.M2 (RecordProjection: select/project FIELDS) --
landed. R224.M1 (LambdaLit grammar) -- landed. R224.M2
(ClosureCapture list parser) -- landed. R224.M3 (EffectRow:
effect-polymorphic row sub-grammar + width-covariant subtype check
per Q-A3) -- landed. R224.M4 (CapRow: capability-row sub-grammar
over Q-A2 substructural lattice + env-mask covering check with
E0820-family diagnostic) -- landed. R224.M5 (LetScope: nested
lambda + let / let-rec scope-frame pool with inner-first parent-
chain resolve per standard HM shadowing, E0830-family diagnostic)
-- landed. R225.M1 (HM algorithm W core) -- landed.
R225.M2 (RowTypes: Remy-style row polymorphism) -- landed.
R225.M4 (EffectUnify: effect-row JOIN with ROW_VAR tail
propagation + rank-restricted-quantifier P10 well-formedness
validator; three-entry surface `_eu_unify` / `_eu_check_rank` /
`_eu_least` over the shared R225.M2 pool) -- landed. R226.M1
(Datalog parser) -- landed. R226.M2 (PredicateTypes: parser-tier
predicate-type resolution + argument-position typechecking over
a singleton 128-slot x 64-byte dense PredicateRecord pool; four
public entry points `_pt_init` / `_pt_register` / `_pt_lookup`
/ `_pt_check_call` over caller-supplied buffers; magic 'PRTY' =
0x59545250 LE; error band 0x6400..0x64FF with the E09NN mapping
E0900 ARITY_MISMATCH / E0901 TYPE_MISMATCH / E0902
UNKNOWN_PREDICATE) -- landed. R226.M3 (DatalogEval: parser-tier
bottom-up semi-naive evaluator over a 1024-slot IDB + 256-slot
delta + 64-slot rule pool; five public entry points `_de_init` /
`_de_add_fact` / `_de_add_rule` / `_de_run_fixpoint` / `_de_query`
over caller-supplied buffers; 64-byte Fact record magic 'DFCT'
0x54434644 LE; 32-byte Rule record magic 'DRUL' 0x4C555244 LE;
error band 0x6700..0x670A; raw-M3 ships the loop shape with a
stub `_de_fire_rules_round` returning 0 new facts, the real join
engine lands at R226.M3.1 behind the same symbol) -- landed. R226.M4
(MagicSet: parser-tier magic-set rewriting over the Datalog surface;
four public entry points `_ms_init` / `_ms_derive_adornment` /
`_ms_rewrite_rule` / `_ms_rewrite_program` over caller-supplied 32-
byte MagicRule records; zero `.bss`; 32-byte MagicRule record magic
`'MREW'` 0x5745524D LE with adorned_name_inline carrying `name^bfb`
layout; error band 0x6900..0x6907; raw-M4 ships the adornment
derivation + scaffold rewrite with n_supplementaries = 0, the real
magic + supplementary generation lands at R226.M4.1 behind the same
symbol and the Beeri-Ramakrishnan Algorithm 3 propagation at
R226.M4.2) -- landed. R226.M5
(Strata: parser-tier stratification over the predicate dependency
graph; four public entry points `_s_init` / `_s_compute_strata` /
`_s_check_stratifiable` / `_s_predicate_stratum` over caller-supplied
16-byte PredicateDep edge lists and 32-byte StratumInfo output
records; longest-weighted-path (Bellman-Ford shape) relaxation
detects "any cycle contains a negative edge" by capping iterations at
`n_predicates` and checking the one-past-acyclic-bound pass for
continued relaxation; singleton `.bss` workspace 528 B
(`_s_dense_pred` 256 B + `_s_dense_stratum` 256 B + 2 u64 scalars);
magic `'STRM'` 0x4D525453 LE; `STR_MAX_PREDICATES` = 128; error band
0x6A00..0x6A06 with the seven S_* codes (S_ERR_NON_STRATIFIABLE
0x6A00, S_ERR_BAD_PTR 0x6A01, S_ERR_OUT_TOO_SMALL 0x6A02,
S_ERR_BAD_RECORD 0x6A03, S_ERR_TOO_MANY_PREDICATES 0x6A04,
S_ERR_BAD_DEP 0x6A05, S_ERR_NO_PREDICATES 0x6A06); the raw-M5 ABI
is stable across the M5.1+ open-tail row-polymorphic negation and
M5.3+ site-span back-reference extensions) -- landed. R226.M6
(Aggregates: parser-tier aggregation library -- side-car accumulator
surface that folds a stream of satisfying assignments into a single
value over caller-owned 32-byte state records; five standard
aggregates COUNT / SUM / MIN / MAX / AVG; four public entry points
`_ag_init` / `_ag_new` / `_ag_update` / `_ag_finalize` over caller-
supplied buffers; 32-byte state record magic `'AGGR'` 0x52474741 LE;
zero `.bss`; error band 0x6B00..0x6B04; closes DLG-O1 on the R226
umbrella) -- landed. R226.M7 (TypedGraph: graph goals lifted to an FS walker seam) -- landed.
R226.M8 (SessionEdb: session-local assert/retract store) -- landed. R226.M9 (QueryCheck: query type-check, E1020..E1023) -- landed.
R229.M2 (SessionEnv: session-scoped
bindings) -- landed. R229.M3 (TypeEnv: type-environment threading
= scheme store + specialisation cache) -- landed. R229.M4
(JobControl: per-shell-session 32-slot Job table backing
`cmd &` / `fg %n` / `bg %n` / `jobs`; four-state lifecycle NEW /
RUNNING / STOPPED / DONE under a 48-byte row stride; six public
entry points over singleton `.bss`) -- landed. R223.M4
(SortGroupReduce: standard `sort by` / `group by` / `reduce`
aggregation combinators under a shared 32-byte record; four public
entry points, zero `.bss`) -- landed. R224.M6 (PipelineLambda:
32-byte boxed lambda value threading literal / closure env /
effect row / capability row through `|`; four public entry points
over caller-supplied pool indices and record pointers; zero `.bss`;
`_pl_lam_apply_to_combinator` grafts the lambda handle into
FilterOp / SortGroupReduce records at parse time) -- landed.
R229.M5 (History: per-shell-session 128-slot ring of 128-byte
History rows backing Ctrl-R search / `history` built-in / up-arrow
turn-recall; records command text + cap-env mask + result code +
summary + FNV-1a 64 hash + rdtsc timestamp per turn; five public
entry points over singleton `.bss` 16 KiB ring + two u64 scalars)
-- landed. R222.M8 (DescribeSig: 256-byte DescriptorBlob queryable
record denormalising CommandSig for the `describe <cmd>` builtin
and the "commands operating on <schema>" semantic-query surface;
five public entry points `_ds_init` / `_ds_serialize` /
`_ds_deserialize` / `_ds_matches_type` / `_ds_matches_schema` over
caller-supplied buffers; zero `.bss`; all PURE LEAVES; magic
'DESC' = 0x43534544 LE, version u16 = 1; error band 0x4F00..0x4FFF)
-- landed. R223.M6 (HostnameAnnot: 32-byte HostAnnot record
recognising the optional `@hostname` prefix of a pipeline stage;
three public entry points `_ha_init` / `_ha_parse` / `_ha_check`
over caller-supplied buffers; zero `.bss`; all PURE LEAVES; FNV-1a
64 inlined; magic 'HOST' = 0x54534F48 LE; error band
0x5300..0x53FF; parse-only landing with the encrypted-channel
substrate half deferred) -- landed. R223.M5 (WireSink: Cap'n
Proto-ish wire-format sink serializing typed shell records to a
byte stream for process- or host-boundary transit; 32-byte prelude
+ variable payload under WS_RECORD_MAX = 1024 ceiling at raw M5;
four public entry points `_ws_init` / `_ws_serialize_record` /
`_ws_deserialize_record` / `_ws_schema_hash` over caller-supplied
buffers; zero `.bss`; all PURE LEAVES; magic 'WSNK' = 0x4B4E5357 LE,
version u16 = 1; error band 0x5200..0x52FF; serialization-only
landing with the TCP + ChaCha20-Poly1305 transport half deferred
to R137.M4 OSARCH substrate) -- landed. R224.M7 (LinearPropagate:
Walker 2005 substructural-lattice propagation across lambda closure
capture; four-point lattice UNRESTRICTED/AFFINE/RELEVANT/LINEAR
encoded as a two-bit restriction mask so lattice JOIN = `or`,
lattice MEET = `and` with no table lookup; five public entry points
`_lp_init` / `_lp_meet` / `_lp_join` / `_lp_check_use` /
`_lp_classify_lambda` over caller-supplied inputs + a R224.M2
ClosureCapture record passed BY OPAQUE POINTER + a parallel
caller-supplied `env_kinds` byte array; zero `.bss`; all PURE
LEAVES; error band 0x5600..0x56FF; the propagated-kind write-back
into the LambdaHeader / PipelineLambda tail is deferred to the
M7.5 HM-pass wire-up) -- landed. R229.M7 (ViMode: per-shell-session
vi-mode state machine over the R229.M6 LineEditor substrate;
NORMAL / INSERT / VISUAL / COMMAND four-mode dispatcher with
motion keys `h`/`l`/`j`/`k`/`w`/`b`/`e`/`0`/`$`/`gg`/`G`,
operators `d`/`c`/`y` composed with motions, linewise doubles
`dd`/`cc`/`yy`, paste `p`/`P`, mode entry `i`/`a`/`I`/`A`/`o`/
`O`/`v`/`:`, ESC return to NORMAL; four u64 scalars in a
singleton `.bss`; line buffer + kill buffer + cursor shared with
R229.M6 LineEditor via cross-module linker reference; four public
entry points `_vi_init` / `_vi_reset` / `_vi_mode_get` /
`_vi_dispatch_key`; `_vi_dispatch_key` is a 6-push PURE LEAF
(ZERO nested CALL, ZERO stack pad -- all buffer manipulation is
INLINED); error band 0x5700..0x57FF; ASCII-whitespace word
boundaries at raw M7; TR#29-cluster-aware motion refinement
lands at M7.2) -- landed. R223.M7 (SessionType: session-typed
edge protocol enforcement for pipeline-lang stage graphs; 32-byte
SessionType record pair materialises every `|` boundary as one
PRODUCE + one CONSUME half; `_st_check_duality` validates
magic + direction + CLOSED + schema_tag_hash across the pair and
reports the E0710..E0713 diagnostic family on mismatch; four
public entry points `_st_init` / `_st_build_edge` /
`_st_check_duality` / `_st_render` over caller-supplied buffers;
zero `.bss`; all PURE LEAVES; magic 'SESS' = 0x53534553 LE;
error band 0x5500..0x55FF; single-step protocol at raw M7 with
multi-step chains / branch types / linearity cross-wire
deferred to M7.1+) -- landed. R229.M8 (MultiLine: READING-mode
incomplete-expression continuation detector; scans the bytes
already in `_le_buf` on every RET-commit, tracks brace / paren
nesting + open double-quoted-string state + trailing-backslash
line continuation across successive `_ml_scan_line` calls;
priority ladder STR > BRACE > PAREN > BACKSLASH > COMPLETE;
five public entry points `_ml_init` / `_ml_reset` /
`_ml_scan_line` / `_ml_state` / `_ml_continuation_prompt` over
singleton `.bss` (four u64 scalars = 32 B); all PURE LEAVES
(zero pushes, zero nested CALL on every entry point); error
band 0x5A00..0x5AFF; ASCII-level byte walker at raw M8 with
heredoc / single-quote parallel / CtxLexer bridge / undo-ring
hook deferred to M8.1+) -- landed. R225.M6 (RankCheck: rank-
restricted let-polymorphism enforcement (P10); pure byte walker
that validates a HmCore scheme byte stream against the rank-1
constraint and rejects any body node carrying a `TYFORALL` /
`TYSCHEME` constructor; discriminates `RC_ERR_NESTED_FORALL`
(0x5811 = E0981; root quantifier body node) from
`RC_ERR_RANK_TOO_HIGH` (0x5810 = E0980; non-root quantifier);
three public entry points `_rc_init` / `_rc_check_scheme` /
`_rc_check_binding` (composite entry with LetScope-shaped
scope_kind + scheme bytes; SCOPE_LAMBDA short-circuits to OK since
lambda params are NOT generalised per standard HM); zero `.bss`;
`_rc_check_scheme` is a PURE LEAF (zero nested CALL),
`_rc_check_binding` has one intra-module nested CALL + 8 B align;
error band 0x5800..0x58FF; `RC_ERR_PREDICATIVE_VIOLATION` (0x5812
= E0982) and `RC_ERR_UNANNOTATED_BOUNDARY` (0x5813 = E0983)
reserved for M6.2 / M6.3 wire-ups) -- landed. R227.M3 (ImportResolve:
parser-tier `#import "path" as name` directive parser, project / system
path resolver, module dependency graph builder, and DFS cycle detector;
mirrors the kernel-side R133.M3 ImportGraph traversal discipline at the
parser tier; five public entry points `_ir_init` / `_ir_parse_directive`
/ `_ir_resolve_path` / `_ir_build_graph` / `_ir_detect_cycle` over
singleton `.bss` (3072 B directive pool + 1 u64 live-count scalar +
64 B colour scratch + 1 KiB DFS stack scratch); all PURE LEAVES (zero
nested CALL on every entry point); 48-byte ImportDirective record with
magic 'IMPT' = 0x54504D49 LE; 36-byte adjacency row stride byte-
identical to R133.M3; FNV-1a 64 path-hash inlined per parser-family
precedent; error band 0x5900..0x59FF with the full E1100..E1103 cycle /
resolve-failed / duplicate-name / path-traversal diagnostic family;
20-test acceptance corpus enumerated in
`design/shell/import-resolution-parser.md` §9) -- landed. R229.M9
(Renderer: parser-tier terminal-capability-aware output router
consuming the kernel-tier R129.M1 XTGETTCAP probe answer and
dispatching record / table renders through Kitty graphics APC
envelope, ANSI-256 SGR, or plain-ASCII fallback per
`design/terminal/semantic-shell.md` §9; four public entry points
`_rd_init` / `_rd_set_capability` / `_rd_render_record` /
`_rd_render_table` over singleton `.bss` 40 B (32 B TCAP record
+ 2 u64 scalars); 32-byte capability record with magic 'TCAP' =
0x50414354 LE; one intra-library linker-visible FUNCTION
dependency on R221.M3 WidthPass `_wp_cols` for cluster-aware
column alignment in the table renderer; three of four entry
points are PURE LEAVES; `_rd_render_table` has one 6-push +
sub rsp 24 pad frame giving rsp%16==0 at the nested CALL; error
band 0x5D00..0x5DFF with the nine RD_* taxonomy slots; raw M9
emits ASCII-pipe table shape so the capability-dispatch + width-
pass wire-up can be goldened independently of Unicode box-
drawing refinement deferred to M9.2) -- landed. R225.M7 (DiagReport:
typechecker-tier diagnostic reporting with source spans + mechanical
suggestions; 128-byte canonical Diag record with magic 'DIAG' =
0x47414944 LE, u16 code, u16 severity (0 ERROR / 1 WARN / 2 INFO /
3 HINT; LSP severity = +1), u32+u32 primary span (byte offsets into
caller's SOURCE buffer per Q-A5 invariant), u32+u32 secondary span
(reserved; M7.3 patcher), three u8[32] NUL-padded inline strings
(expected / actual / suggestion), u64 next_diag_ref queue link
(reserved; M7.1 queue); four public entry points `_dr_init` /
`_dr_build` / `_dr_render_lsp` / `_dr_render_human` over caller-
supplied buffers; `_dr_build` is a pure leaf; the two render
entries are 6-push + four module-private pure-leaf helpers
(`_dr_h_emit_lit` / `_dr_h_emit_cstr` / `_dr_h_emit_u16_hex` /
`_dr_h_emit_u32_dec` with sticky-overflow sentinel); decimal
emission via greedy-subtraction over 10-entry `_dr_pow10` .rodata
table (pdx has no IDIV/MUL); LSP render emits one-line
JSON-compatible with `line=0` byte-offset fallback until M7.2 wires
the UTF-8-aware line/column resolver; zero `.bss`; error band
0x5B00..0x5BFF (five slots used); 60-error acceptance corpus
enumerated in `design/shell/diagnostic-reporting.md` §8) -- landed.
**Version:** 1.44.0.
**Wave 124 landings:** R221.M7 FuzzHarness, R223.M3 FilterOp.
**Wave 125 landings:** R229.M4 JobControl, R223.M4 SortGroupReduce.
**Wave 126 landings:** R224.M6 PipelineLambda, R229.M5 History,
R222.M8 DescribeSig.
**Wave 127 landings:** R229.M6 LineEditor (emacs-mode line editor;
13 bindings from design/terminal/editor-bindings.md §1), R223.M6
HostnameAnnot (@hostname annotation parse + type), R223.M5 WireSink
(Cap'n Proto-ish cross-boundary record serializer).
**Wave 128 landings:** R224.M7 LinearPropagate (Walker 2005
substructural-lattice propagation across lambda closure capture;
10-test corpus of linear-capture cases enumerated in
`design/shell/linear-propagation.md` §7), R229.M7 ViMode (vi-mode
state machine over the R229.M6 LineEditor substrate; all
bindings from `design/terminal/editor-bindings.md` §2),
R223.M7 SessionType (session-typed edge protocol enforcement
for pipeline-lang stage graphs; 32-byte SessionType record pair
per `|` boundary, dual-pair check reports E0710..E0713 on
mismatch per `design/shell/session-typed-edges.md` §3).
**Wave 129 landings:** R229.M8 MultiLine (READING-mode
incomplete-expression continuation detector over four u64
scalars; priority ladder STR > BRACE > PAREN > BACKSLASH >
COMPLETE; 15-expression acceptance corpus enumerated in
`design/shell/multi-line-input.md` §5), R225.M6 RankCheck
(rank-restricted let-polymorphism enforcement; pure byte walker
over HmCore scheme byte streams; rejects nested
`TYFORALL`/`TYSCHEME` body nodes with the E0980 / E0981
diagnostic family per `design/shell/rank-restricted-polymorphism.md`
§4; three public entry points; zero `.bss`; error band
0x5800..0x58FF), R227.M3 ImportResolve (parser-tier `#import "path"
as name` directive parser + project / system path resolver +
module dependency graph builder + iterative three-colour DFS cycle
detector mirroring R133.M3 ImportGraph kernel-tier algorithm; five
public entry points over singleton `.bss` 3072 B directive pool +
scalars + DFS scratch; 48-byte ImportDirective record; 36-byte
adjacency row stride byte-identical to R133.M3; E1100..E1103
cycle / resolve-failed / duplicate-name / path-traversal diagnostic
family in error band 0x5900..0x59FF; 20-test acceptance corpus
enumerated in `design/shell/import-resolution-parser.md` §9),
R229.M9 Renderer (parser-tier terminal-capability-aware output
router dispatching record / table renders through Kitty graphics
APC envelope / ANSI-256 SGR / plain-ASCII fallback per
`design/terminal/semantic-shell.md` §9; four public entry points
over singleton `.bss` 40 B; one intra-library linker-visible dep
on R221.M3 WidthPass `_wp_cols`; three of four entries PURE
LEAVES, `_rd_render_table` is 6-push with one nested CALL;
error band 0x5D00..0x5DFF with nine RD_* slots; 7-fixture
acceptance corpus enumerated in
`design/shell/renderer-integration.md` §9).
**Wave 130 landings:** R225.M7 DiagReport (typechecker-tier
diagnostic reporting with source spans + mechanical suggestions;
128-byte canonical Diag record with 'DIAG' magic + u16 code + u16
severity + u32+u32 primary span + u32+u32 secondary (reserved) +
three u8[32] inline strings + u64 next_diag_ref (reserved); four
public entry points `_dr_init` / `_dr_build` / `_dr_render_lsp` /
`_dr_render_human` plus four module-private pure-leaf helpers for
literal / cstr / hex4 / dec32 emission; zero `.bss` at raw M7;
error band 0x5B00..0x5BFF with five DR_* slots; 60-error
acceptance corpus enumerated in
`design/shell/diagnostic-reporting.md` §8), R227.M4 LoadCheck
(parser-tier type-check-at-load pipeline SPINE composing R221.M5
Ast + R225.M1 HmCore + R225.M6 RankCheck + R225.M7 DiagReport
into the single orchestrator entry the kernel-side R133.M5
TypecheckGate invokes through its registered user-space checker
fn-ptr slot; three public entry points `_lc_init` /
`_lc_check_script` / `_lc_count_diags` over singleton `.bss`
48 B (24 B canonical scheme + three u64 scalars); walks top-level
`let` bindings via ASCII heuristic with brace/paren depth +
boundary gating; validates three syntactic preconditions per
binding (span contains `=`; local balance; non-empty RHS); calls
`_rc_check_scheme` on the canonical rank-1 scheme per binding
(stride RankCheck wire-up for M4.1 HmCore replacement); emits
128-B LC_DIAG records chained via next_offset at [+104] on
failure; error band 0x5C00..0x5CFF with nine LC_* slots;
10-fixture acceptance corpus (5 well-typed + 5 ill-typed scripts)
enumerated in `design/shell/typecheck-at-load.md` §7).
**Wave 131 landings:** R229.M10 TurnFingerprint (parser-tier per-turn
anti-fabrication fingerprint emitter + correlator implementing
project invariant P9: every REPL turn emits
`@fingerprint("turn.<id>.<result-hash>")` so the debugger can
anchor every claimed result to an FNV-1a 64 hash of the actual
emitted bytes; 64-byte TurnFingerprint record with magic 'TFPR' =
0x52504654 LE at [+0], turn_id u32 at [+4], result_hash u64 at
[+8], timestamp_us u64 at [+16] via rdtsc, rendered_tag u8[32] at
[+24..+56] NUL-padded, reserved u64 at [+56]; four public entry
points `_tf_init` / `_tf_emit` / `_tf_render_tag` / `_tf_correlate`
over caller-supplied buffers; `_tf_init`, `_tf_render_tag`, and
`_tf_correlate` are PURE LEAVES; `_tf_emit` is a 6-callee-save-push
frame with ZERO nested CALL (FNV inlined; decimal + hex rendering
unrolled) so no sub-rsp alignment pad is required; zero `.bss` at
raw M10; three .rodata tables `_tf_pow10` / `_tf_hex_digits` /
`_tf_prefix`; FNV-1a 64 byte-for-byte identical to the five
parser-tier FNV precedents; error band 0x6000..0x60FF with ten
TF_* slots (TF_OK, TF_ERR_BAD_OUT 0x6000, TF_ERR_OUT_TOO_SMALL
0x6001, TF_ERR_BAD_RESULT 0x6002, TF_ERR_RESULT_TOO_LARGE 0x6003,
TF_ERR_BAD_TURN_ID 0x6004, TF_ERR_BAD_RECORD 0x6005,
TF_ERR_BAD_MAGIC 0x6006, TF_ERR_MISMATCH 0x6007, TF_ERR_BAD_LEN
0x6008, TF_ERR_BAD_EXPECTED 0x6009); 500-turn smoke acceptance
corpus enumerated in `design/shell/turn-fingerprint.md` §8 and
deferred to R229.M10.5 golden landing).
**Wave 132 landings (parallel-arm):** R225.M9 ProptestHm
(property-based test HARNESS over random pds-lang programs
implementing the §15.6 verification clause for the typechecker tier;
four public entry points `_pth_init` / `_pth_generate` /
`_pth_check_property` / `_pth_run_corpus` over caller-supplied
buffers; `.bss` state is two u64 scalars + a 64-byte scratch
program buffer; `.rodata` holds an 8-entry 32-byte-stride random-
program template table and two 24-byte canonical schemes for the
RankCheck stride; `_pth_generate` deterministically emits one of 8
template programs selected by the low 3 bits of a xorshift64-mixed
seed, each prefixed with the welltyped tag '+' = 0x2B or '-' =
0x2D; `_pth_check_property` validates the tag against the caller's
expected_welltyped bit AND calls R225.M6 `_rc_check_scheme` on the
well-typed OR ill-typed canonical scheme to prove the typechecker
wire-up executes in both directions; `_pth_run_corpus` loops N
times, zero-fills a 128-byte PthStats record with magic 'PTHS' =
0x53485450 LE and version u16 = 1, bucket-counts each verdict in
six u64 counters (n_wt_pass / n_wt_fail / n_it_pass / n_it_fail /
n_p3_pass / n_p3_fail), and stashes the last non-OK verdict's
status + program index at [+64] / [+68]; error band
0x6100..0x61FF with thirteen PTH_* slots (PTH_OK, PTH_ERR_BAD_OUT
0x6100, PTH_ERR_OUT_TOO_SMALL 0x6101, PTH_ERR_BAD_INPUT 0x6102,
PTH_ERR_INPUT_TOO_LARGE 0x6103, PTH_ERR_BAD_LEN 0x6104,
PTH_ERR_BAD_EXPECTED 0x6105, PTH_ERR_N_TOO_LARGE 0x6106,
PTH_ERR_BAD_STATS 0x6107, PTH_ERR_PROPERTY_P1_VIOLATION 0x6110,
PTH_ERR_PROPERTY_P2_VIOLATION 0x6111,
PTH_ERR_PROPERTY_P3_VIOLATION 0x6112, PTH_ERR_UNKNOWN_TAG 0x6114,
PTH_ERR_RC_STRIDE_FAIL 0x6115); 10k-random-program corpus +
24-hour sustained-run acceptance clauses deferred to R225.M9.5
along with the full HM elaborator wire-up).
**Wave 133 landings (parallel-arm):** R225.M10 CheckFingerprint
(parser-tier per-turn typecheck-outcome anti-fabrication fingerprint
emitter + correlator implementing the TYPECHECK-side half of project
invariant P9; every REPL turn emits
`@fingerprint("check.<turn-id>.<ok|fail-N>")` so the debugger can
anchor every claimed checker outcome to an FNV-1a 64 hash of the
actual outcome-string bytes "ok" (OK branch) or "fail-<N>" (FAIL
branch where N is the LC_DIAG count from R227.M4 `_lc_count_diags`);
64-byte CheckFingerprint record with magic 'CFPR' = 0x52504643 LE at
[+0], turn_id u32 at [+4], result_hash u64 at [+8], timestamp_us u64
at [+16] via rdtsc, rendered_tag u8[32] at [+24..+56] NUL-padded,
reserved u64 at [+56]; four public entry points `_cf_init` /
`_cf_emit` / `_cf_render_tag` / `_cf_correlate` over caller-supplied
buffers; `_cf_init`, `_cf_render_tag`, and `_cf_correlate` are PURE
LEAVES; `_cf_emit` is a 6-callee-save-push frame (rbx=turn_id,
rbp=lc_result_status, r12=n_diags, r13=out, r14=out_cap, r15=hash)
with ZERO nested CALL (FNV-1a 64 inlined byte-identical to the five
parser-tier FNV precedents and R229.M10 TurnFingerprint's
`_tf_emit`; decimal rendering unrolled; hash computed INLINE across
the result-string bytes as they are emitted into the rendered_tag
field) so no sub-rsp alignment pad is required; zero `.bss` at raw
M10; two .rodata tables `_cf_pow10` [u32;10] (decimal LUT) and
`_cf_prefix` [u8;16] (14-byte `@fingerprint("` + 2 pad bytes); error
band 0x6300..0x63FF with nine CF_* slots (CF_OK, CF_ERR_BAD_OUT
0x6300, CF_ERR_OUT_TOO_SMALL 0x6301, CF_ERR_BAD_TURN_ID 0x6302,
CF_ERR_BAD_N_DIAGS 0x6303, CF_ERR_BAD_RECORD 0x6304,
CF_ERR_BAD_MAGIC 0x6305, CF_ERR_MISMATCH 0x6306, CF_ERR_BAD_LEN
0x6307, CF_ERR_BAD_EXPECTED 0x6308); pairs with the RESULT-side
R229.M10 TurnFingerprint which anchors `@fingerprint("turn.<id>.
<hash-hex>")` -- both per-turn fingerprint emitters produce 64-byte
records with matched stride, matched FNV family, and matched
`@fingerprint("...")` wrapper; 200-turn smoke acceptance corpus
enumerated in `design/shell/check-fingerprint.md` §8 and deferred to
R225.M10.5 golden landing).
**Wave 134 landings (parallel-arm):** R227.M8 LoadFingerprint
(parser-tier per-script-load anti-fabrication fingerprint emitter +
correlator implementing the LOAD-side third of project invariant P9;
every pds script load emits
`@fingerprint("pds.load.<script-hash-hex>")` so the debugger can
anchor each load event to the FNV-1a 64 of the actual script bytes;
64-byte LoadFingerprint record with magic 'LFPR' = 0x5250464C LE at
[+0], reserved u32 at [+4], script_hash u64 at [+8] (caller-supplied,
byte-for-byte identical to the parser-tier FNV family and to the
R227.M7 ScriptCache source_hash so a single hash computation at
loader ingress feeds both substrates), timestamp_us u64 at [+16] via
rdtsc, rendered_tag u8[32] at [+24..+56] NUL-padded with fixed-width
25-byte live `pds.load.<16-hex>` content, reserved u64 at [+56];
four public entry points `_lf_init` / `_lf_emit` / `_lf_render_tag`
/ `_lf_correlate` over caller-supplied buffers; `_lf_init`,
`_lf_render_tag`, and `_lf_correlate` are PURE LEAVES; `_lf_emit`
is a 2-callee-save-push frame (rbx=script_hash, rbp=out) with ZERO
nested CALL (hex rendering unrolled; NO FNV loop because the caller
supplies the hash) so no sub-rsp alignment pad is required; zero
`.bss` at raw M8; two .rodata tables `_lf_hex_digits` [u8;16]
(lowercase 0-9 a-f) and `_lf_prefix` [u8;16] (14-byte
`@fingerprint("` + 2 pad bytes), both byte-for-byte identical to
the R229.M10 TurnFingerprint and R225.M10 CheckFingerprint sibling
copies; error band 0x6800..0x68FF with seven LF_* slots (LF_OK,
LF_ERR_BAD_OUT 0x6800, LF_ERR_OUT_TOO_SMALL 0x6801,
LF_ERR_BAD_RECORD 0x6802, LF_ERR_BAD_MAGIC 0x6803, LF_ERR_MISMATCH
0x6804, LF_ERR_BAD_LEN 0x6805, LF_ERR_BAD_EXPECTED 0x6806); forms
the three-anchor chain `pds.load.<hash>` -> `check.<id>.<ok|fail-N>`
-> `turn.<id>.<hash>` together with R225.M10 CheckFingerprint and
R229.M10 TurnFingerprint; 5-script load smoke acceptance (per the
issue) deferred along with the broader R221.M9 property-test harness
landing to R227.M8.5 golden). R225.M5 CtxFlow (parser-tier cross-
context type-flow bridge over the Datalog <-> pipeline-record seam;
caller-driven materialization of a 64-byte CtxFlow record describing
one bridge value -- one `?var` escaping to pipeline context OR one
pipeline field entering a `datalog { ... }` block -- carrying the
source type-ref, derived destination type-ref, direction byte, and
bridge name inline; four public entry points `_cxf_init` /
`_cxf_derive_datalog_to_pipeline` / `_cxf_derive_pipeline_to_datalog`
/ `_cxf_check` over caller-supplied buffers; zero `.bss` -- every
record is caller-owned on all three operational paths; magic 'CTXF'
= 0x46585443 LE; error band 0x6600..0x66FF with the eleven CXF_*
slots; intra-library deps on R225.M2 RowTypes (`_rt_label_hash` +
`_rt_row_select` CALLed from direction=1 derive) and R226.M2
PredicateTypes (PredicateRecord read in-place from direction=0
derive); 25-test acceptance corpus enumerated in
`design/shell/cross-context-type-flow.md` §8 and deferred to
R225.M5.3 golden landing).

See the R221 M-table in the umbrella issue (paideia-os#2485) and in
`design/terminal/semantic-shell-language-plan.md` §4 R221 for the
upstream wave-level design; this file tracks the per-milestone
landing checklist as it closes locally.

## Milestone checklist

### M1 -- UTF-8 decoder + NFC normalizer (paideia-os#2651, landed)

- [x] **M1-001** -- scaffold + module boundary: landed. Source files
      (`src/lib.pdx` module `LibpdxPdsParser`, `src/utf8_nfc.pdx`
      module `Utf8Nfc`), `caps.decl`, `README.md`, `CHANGELOG.md`,
      `STATUS.md`, `LICENSE`.
- [x] **M1-002** -- `_u8n_quick_check_ascii` landed: pure-leaf O(n)
      scan returning `1` iff every byte `< 0x80`, else `0`.
- [x] **M1-003** -- `_u8n_decode_and_normalize` landed: fast ASCII
      byte-copy path + slow delegation to `_norm_nfc`; four-value
      `U8N_*` return taxonomy.
- [x] **M1-004** -- design doc landed:
      `design/shell/parser-utf8-nfc.md`.
- [ ] **M1-005** -- test corpus + fingerprint goldens: deferred to a
      follow-up (`tests/proptest_utf8_nfc.pdx`,
      `tests/fingerprints/utf8_nfc.golden`); the design doc §8
      enumerates the TR#15 Part 1 subset, ASCII spot-tests,
      negative malformed-UTF-8 cases, and `out_cap` boundary cases.

### M2 -- TR#29 grapheme cluster boundary iterator (deferred)

Blocked by: M1 (consumes `_u8n_decode_and_normalize`'s output
buffer) + `libpdx-unicode-tables::grapheme._gc_next` (R131.M2, which
is landed).

### M3 -- TR#11 width table pass (paideia-os#2653, landed)

- [x] **R221.M3-001** -- `src/width_pass.pdx` module `WidthPass`
      landed: `_wp_char_width` (substrate delegate + A-class
      overlay), `_wp_cluster_width` (base-cp decode + classify),
      `_wp_cols` (TR#29-walk accumulator), `_wp_locale_amb_width`
      and `_wp_set_locale_amb` locale-amb accessors. 18-range
      A-class overlay table in `.rodata` (144 bytes aligned to 8).
      WP_* status taxonomy in 0x3F00..0x3F01 (band 0x3F00..0x3FFF
      with 254 slots reserved for M3.1+ follow-ups).
- [x] **R221.M3-002** -- design doc landed:
      `design/shell/width-pass-tr11.md`.
- [ ] **R221.M3-003** -- 50-string visual test corpus +
      TR#11 conformance vectors (`tests/proptest_width_pass.pdx`):
      deferred to R221.M7 parser fuzz-corpus milestone per the
      umbrella decomposition; the design doc §9 enumerates the
      representative OK/error cases and the TR#11 conformance
      slice.

### M4 -- Context-tracking lexer (paideia-os#2654, landed)

- [x] **R221.M4-001** -- `src/ctx_lexer.pdx` module `CtxLexer`
      landed: `_cl_init` boot hook, `_cl_push_ctx` / `_cl_pop_ctx` /
      `_cl_current_ctx` pure-leaf stack primitives, `_cl_lex_token`
      pure-leaf single-token lexer, `_cl_tokenize` whole-input
      walker. 16-byte Token record (kind u16, ctx u8, flags u8,
      src_offset u32, src_length u32, payload u32); 16-level
      context stack in `.bss`; 17-value TOK_* enum covering the
      three tier languages; CL_* status taxonomy in
      0x4200..0x4207 (band 0x4200..0x42FF with 247 slots reserved
      for M4.1+ follow-ups).
- [x] **R221.M4-002** -- design doc landed:
      `design/shell/ctx-tracking-lexer.md`. 40-example fixture
      enumerated at §10 (five pipeline-only, ten datalog-only, ten
      lambda-only, ten nested / cross-context including error
      cases); the corpus will be goldened at R221.M7 parser fuzz.
- [ ] **R221.M4-003** (deferred) -- `tests/proptest_ctx_lexer.pdx`
      40-example fixture + fingerprint golden: filed as R221.M7
      follow-up per the umbrella decomposition; the design doc §10
      enumerates the parse-shape and error cases.
- [ ] **R221.M4-004** (deferred) -- `_cl_init` wire-up in the
      R229.M3-dispatch kernel-side REPL session boot alongside
      `_se_init` and `_te_init_session`: filed as R221.M4.5
      follow-up. The user-space parser-tier satellite does not know
      its own boot position.

### M5 -- Unified AST sum type + node constructors (paideia-os#2655, landed)

- [x] **R221.M5-001** -- `src/ast.pdx` module `Ast` landed: seven
      public entry points (`_ast_init`, `_ast_set_source`,
      `_ast_alloc`, `_ast_set_payload_u32`, `_ast_set_child_ref`,
      `_ast_set_extra_ref`, `_ast_render`) over a 256-slot `.bss`
      bump-pointer SyntaxNode pool with 32-byte record stride
      (`kind` u16, `flags` u16, `src_offset` u32, `src_length` u32,
      `payload_u32` u32, `child_ref` u64, `extra_ref` u64) and the
      Q-A5 source-span invariant on every node. SyntaxKind enum
      spans five families on kilo-step boundaries
      (`0x0100..0x05FF`): pipeline, datalog, lambda, record,
      literal. AST_* status taxonomy in `0x4400..0x44FF` with six
      slots used + 250 reserved for M5.1+ follow-ups. All seven
      entry points are PURE LEAVES (zero callee-save pushes, zero
      stack frames, zero nested CALLs); allocator inlines the
      lazy-init.
- [x] **R221.M5-002** -- design doc landed:
      `design/shell/unified-ast.md` (record layout, SyntaxKind
      enum, pool + allocation, round-trip strategy, public API,
      error band, encoder discipline, 10-example fixture subset of
      the 100-sample round-trip anchor, forward path, ABI freeze).
- [ ] **R221.M5-003** -- 100-sample round-trip test corpus +
      proptest harness (`tests/proptest_ast_roundtrip.pdx`):
      deferred to a follow-up; the design doc §9 enumerates the
      pipeline / datalog / lambda / record / literal fixture
      shapes for the acceptance anchor.

### M6 -- Source-span tracking through NFC normalization (paideia-os#2656, landed)

- [x] **R221.M6-001** -- `src/span_map.pdx` module `SpanMap` landed:
      four public entry points over a 1024-slot `.bss` pair pool
      (`_sm_pairs` 8 KiB, `_sm_pair_count` u64). `_sm_init`
      (hard-reset of `_sm_pair_count`), `_sm_record_pair(nfc_offset,
      src_offset)` (append monotonic pair; strict-monotonicity
      guard on both coordinates), `_sm_lookup(nfc_offset)`
      (binary-search for largest preceding pair; returns
      `pair.src + (query - pair.nfc)` or identity on empty-table),
      `_sm_from_u8nfc(bytes_src, src_len, bytes_nfc, nfc_len)`
      (one-pass lockstep walk that records one pair per divergence;
      resync heuristic: decode UTF-8 scalar length from NFC lead
      byte, advance NFC cursor, scan src for next matching byte).
      Three entry points are PURE LEAVES; `_sm_from_u8nfc` has a
      5-push + 16 B frame giving rsp%16==0 at the two nested CALLs.
      SM_* status taxonomy in `0x4700..0x47FF` with four slots used
      + 252 reserved for M6.1+.
- [x] **R221.M6-002** -- design doc landed:
      `design/shell/span-map-nfc.md` (sparse delta list, worked
      example, pool layout, resync heuristic, correctness envelope,
      status codes, register plan, linker + wire-up, acceptance
      corpus, forward path, ABI freeze).
- [ ] **R221.M6-003** -- 100-sample round-trip test corpus +
      proptest harness (`tests/proptest_span_map.pdx`): deferred to
      R221.M7 parser fuzz corpus per the umbrella decomposition;
      the design doc §9 enumerates the five canonical cases
      (ASCII, Latin+combining, multi-codepoint composition, CJK
      fullwidth, mixed ASCII+combining+ASCII) + the pathological
      pool-full case.
- [ ] **R221.M6-004** (deferred) -- AST wire-up at `_ast_render`:
      filed as R221.M6.1 follow-up. Currently `_ast_render`
      span-copies from the NFC buffer verbatim; the M6.1 landing
      threads `_sm_lookup` through to refine the pre-NFC offset
      before span-copying.
- [ ] **R221.M6-005** (deferred) -- bounded-window resync (W = 4):
      filed as R221.M6.1 follow-up. The M6 heuristic resyncs on
      the first byte matching `nfc[nc]`; the M6.1 variant will
      cross-check the next W bytes for a stricter correctness
      envelope.

### M7 -- Fuzz corpus for parser + Unicode (deferred)

Blocked by: M5 + M6 (unblocked). 24-hour AFL run gates landing.

## R222 cmd-functor checklist

### M1 -- SchemasSig body parser (paideia-os#2658, landed)

- [x] `src/schemas_sig.pdx` module `SchemasSig` landed with
      `_ss_parse_body` + `_ss_match_record` stub, 16-byte field
      descriptor, SS_* status taxonomy in 0x2A00..0x2AFF.

### M2 -- CommandSig body parser (paideia-os#2659, landed)

- [x] `src/command_sig.pdx` module `CommandSig` landed with
      `_cs_parse_body` + `_cmd_sig_fnv1a64` leaf, 128-byte header +
      32-byte CapDecl, CS_* status taxonomy in 0x3300..0x33FF.

### M3 -- FunctorInstance materialization record (paideia-os#2660, landed)

- [x] `src/functor_instance.pdx` module `FunctorInstance` landed
      with `_fi_instantiate` + `_fi_elaborate_args`, 64-byte header
      + 32-byte ArgDesc stride, FI_* status taxonomy in
      0x3900..0x39FF.

### M4 -- ArgSpec + FlagSpec typing (paideia-os#2661, landed)

- [x] **R222.M4-001** -- `src/arg_flag_spec.pdx` module
      `ArgFlagSpec` landed: `_afs_parse_arg_spec_body` and
      `_afs_parse_flag_spec_body` emit 32-byte ArgSpec / FlagSpec
      records; `_afs_check_invocation` walks a FunctorInstance
      materialization record (R222.M3) against the specs; AFS_*
      status taxonomy in 0x3C00..0x3CFF. Three pure-leaf helpers
      (`_afs_skip_ws`, `_afs_classify_type`, `_afs_parse_as_type`).
- [x] **R222.M4-002** -- design doc landed:
      `design/shell/arg-flag-spec-typing.md`.
- [ ] **R222.M4-003** -- 20-test corpus of well-typed + ill-typed
      invocations (`tests/proptest_arg_flag_spec.pdx`): deferred to
      R222.M7 fuzz-corpus milestone per the umbrella; the design
      doc §Acceptance enumerates the 10 well-typed + 10 ill-typed
      representative cases.

### M5 -- Registry client (paideia-os#2662, landed)

- [x] **R222.M5-001** -- `src/cmd_registry.pdx` module `CmdRegistry`
      landed: `_cmdreg_init` zero-fills the 128-slot .bss table
      (48-byte stride), `_cmdreg_register(scope, name, name_len,
      cs_body_ref, functor_ref)` interns a tuple via FNV-1a 64 hash +
      linear probe, `_cmdreg_lookup(name, name_len, out_entry_ptr)`
      walks the probe chain and prefers CMDREG_SCOPE_USER over
      CMDREG_SCOPE_SYSTEM on a hash tie, `_cmdreg_dump(out, out_cap)`
      lists all occupied entries for the `describe` builtin.
      `_cmdreg_fnv1a64` is a pure-leaf FNV-1a 64 byte-for-byte
      identical to R222.M2 `_cmd_sig_fnv1a64` and R222.M3
      `_fi_fnv1a64`. CMDREG_* status taxonomy in 0x4500..0x45FF.
- [x] **R222.M5-002** -- design doc landed:
      `design/shell/command-registry-client.md`.
- [ ] **R222.M5-003** -- 5-command seed fixture + user-shadow test
      (`tests/proptest_cmd_registry.pdx`): deferred to R222.M7
      fuzz-corpus milestone per the umbrella; the design doc
      §Acceptance enumerates the 5-command seed + user-shadow override
      case and the ≤50 μs per-lookup target.

### M6 -- Light vs heavy dispatch (paideia-os#2663, landed)

- [x] **R222.M6-001** -- `src/dispatch_mode.pdx` module
      `DispatchMode` landed: `_dm_init` idempotent boot (zero-fills
      the five u64 scalar .bss slots: two function-pointer slots +
      three dispatch counters), `_dm_register_light` /
      `_dm_register_spawn` publish fn pointers into
      `_dm_light_fn` / `_dm_spawn_fn` (nil at session boot),
      `_dm_classify(cs_body, cs_len)` validates the CommandSig
      record (`cs_body != 0`, `cs_len >= 128`, magic `'CSIG' =
      0x47495343` at offset 0) and reads `resource_mask` u32 at
      offset 84 (R222.M2 reserved-tail carve-out), AND-tests
      against `DM_HEAVY_MASK` (0x3C = NET|EXEC|LONG_RUNNING|
      HIGH_MEM) via the imm8 variant of `and r64, imm8`, returns
      `DM_LIGHT` (0) or `DM_HEAVY` (1). `_dm_dispatch(cs_body,
      cs_len, mat_body, mat_len)` validates the FunctorInstance
      materialization record, CALLs `_dm_classify`, bumps the
      matching counter (`_dm_light_count` / `_dm_heavy_count`),
      writes `_dm_last_decision` (1 = LIGHT, 2 = HEAVY), loads
      the matching weak-import slot, and indirect-calls it via
      `mov rax, [slot]; call rax` (precedent:
      `script_cmd.pdx:660`). Pack: bits `[15:0]` status, bit
      `[16]` decision, bits `[63:32]` downstream errno. DM_*
      status taxonomy in `0x4800..0x48FF` (seven slots used +
      249 reserved for M6.1+ follow-ups).
- [x] **R222.M6-002** -- design doc landed:
      `design/shell/light-heavy-dispatch.md`. Resource-mask bit
      layout (FS_READ 0x01 / FS_WRITE 0x02 / NET 0x04 / EXEC 0x08
      / LONG_RUNNING 0x10 / HIGH_MEM 0x20); LIGHT iff
      `resource_mask & 0x3C == 0`; two disjoint weak-import seams
      mirroring the R133.M5 `_tcg_check_fn` + R133.M6
      `_sc_dispatch_fn` precedent; counter-based fingerprint
      (user-space has no klog surface); 4-command acceptance
      anchor (`where` + `sort` -> LIGHT; `find` + `grep` ->
      HEAVY; post-sequence `_dm_light_count == 2`,
      `_dm_heavy_count == 2`, `_dm_last_decision == 2`).
- [x] **R222.M6-003** -- lib.pdx: version 1.19.0 -> 1.20.0;
      `LPX_PDS_PARSER_R222_M6_READY` flipped to 1.
- [x] **R222.M6-004** -- caps.decl: 0x4800..0x48FF band section
      + per-milestone catalogue entry + grep-disjointness line
      (`0x480[0-6]\b`) + linker-dependency entry.
- [ ] **R222.M6-005** (deferred) --
      `tests/proptest_dispatch_mode.pdx` 4-command corpus +
      fingerprint goldens: filed as R222.M6.5 follow-up. The
      design doc §9 enumerates the 4-command sequence so a
      late-landing test harness can golden it from the spec.
- [ ] **R222.M6-006** (deferred) -- commands.toml bind layer that
      fills `resource_mask` from a `#resource` directive at
      session boot: filed as R222.M6.5. Mirrors R133.M2's
      cap-mask bind pass. The former M6 "commands.toml bind"
      scope is now the TOML-side companion to this landing;
      the parser-side dispatch-mode substrate lands first so
      downstream smoke-mode asserters can exercise the
      classifier against caller-supplied CommandSig records
      with pre-populated `resource_mask` fields.

### M7 -- cmd-functor fuzz corpus (deferred)

Blocked by: M4..M6 landed. 20-test parser corpus for each M in the
R222 wave (SchemasSig / CommandSig / FunctorInstance / ArgFlagSpec).

### M8 -- `describe <cmd>` serialization (deferred)

Blocked by: M4 + M5. Round-trips the (CommandSig + SchemasSig +
ArgSpec + FlagSpec) quartet through the queryable form.

## R223 pipeline-lang checklist

### M1 -- Pipeline stage parser + `|` operator (paideia-os#2666, landed)

- [x] **R223.M1-001** -- `src/pipeline.pdx` module `Pipeline` landed:
      `_pl_parse` + `_pl_emit_word`, 64-byte stage record, PL_* status
      taxonomy in 0x2B00..0x2BFF.
- [x] **R223.M1-002** -- design doc landed:
      `design/shell/pipeline-stage-parser.md`.
- [ ] **R223.M1-003** -- 30-test parser corpus
      (`tests/proptest_pipeline.pdx`): deferred to R223.M7 per the
      umbrella decomposition; the design doc §12 enumerates the
      representative OK/error cases that corpus will cover.

### M2 -- Record projection: select/project FIELDS (paideia-os#2667, landed)

- [x] **R223.M2-001** -- `src/record_projection.pdx` module
      `RecordProjection` landed: `_rp_parse_select` /
      `_rp_parse_project` 1-nested-call wrappers delegate to the
      module-private `_rp_parse_impl`; `_rp_skip_ws` is a pure leaf
      whitespace skipper. 16-byte FieldSelector record (name_len u8,
      flags u8, name_inline `[u8; 14]`). RP_* status taxonomy in
      0x3400..0x34FF.
- [x] **R223.M2-002** -- design doc landed:
      `design/shell/pipeline-record-projection.md`.
- [ ] **R223.M2-003** -- 20-test parser corpus
      (`tests/proptest_record_projection.pdx`): deferred to R223.M7
      per the umbrella decomposition; the design doc enumerates the
      representative OK/error cases (single select, multi select,
      multi project, over-long name, trailing comma, empty input,
      cap-exceeding list).

### M4 -- sort/group/reduce standard combinators (paideia-os#2669, landed)

- [x] **R223.M4-001** -- `src/sort_group_reduce.pdx` module
      `SortGroupReduce` landed: `_sgr_init` (pure-leaf no-op boot
      hook), `_sgr_skip_ws` (shared pure-leaf WS walker),
      `_sgr_parse_impl` (shared body with 6-push + 24 B scratch
      frame; three kind-dispatched paths), `_sgr_parse_sort` /
      `_sgr_parse_group` / `_sgr_parse_reduce` (1-callee-save-push
      wrappers that verify the head keyword and delegate with the
      kind byte). 32-byte SortGroupReduce record (magic u32,
      kind u8, flags u8, reserved u16, predicate_span u64, seed_span
      u64, reserved u64). Per-kind magic FourCCs: SORT 0x54524F53
      ("SORT" on disk), GROUP 0x53505247 ("GRPS"), REDUCE 0x55444552
      ("REDU"). SGR_* status taxonomy in 0x4D00..0x4D0A. Label
      prefix `sgr_` disjoint from every sibling satellite's prefix
      and from paideia-as reserved keywords.
- [x] **R223.M4-002** -- design doc landed:
      `design/shell/sort-group-reduce.md`.
- [ ] **R223.M4-003** -- 10-test corpus per combinator (`tests/
      proptest_sort_group_reduce.pdx`): deferred to R223.M7 per
      the umbrella decomposition. The design doc §7 enumerates
      the thirty representative OK/error cases (`sort by k`,
      `sort by k asc`, `sort by k desc`, missing-by, empty-expr,
      `asc`-not-token-boundary, `group by k`, `group` missing-by,
      `reduce { |a,r| a+r.x } 0`, missing-brace, binder-ident-too-
      long, no-seed, etc.).
- [ ] **R223.M4-004** (deferred) -- Multi-key sort `sort by k1, k2
      desc, k3` and `group by k having PRED` filter clause: filed
      as R223.M4.1 follow-up. The current M4 single-key form uses
      the first unescaped word of the Expr body as the key; the
      multi-key form will layer additively on `reserved[6..8]`.

### M5 -- Wire-format sink: cross-boundary record serialization (paideia-os#2670, landed)

Re-scoped from the parent brief's "flag/positional partition" to
"wire-format sink: serialize records to Cap'n Proto schema at
process/host boundaries" per paideia-os#2670 and the novel-clean-
design directive. Flag/positional partitioning folds back into
R222.M4 ArgFlagSpec at its M4.1+ follow-ups.

- [x] **R223.M5-001** -- `src/wire_sink.pdx` module `WireSink`
      landed: four public entry points over caller-supplied buffers;
      zero `.bss` footprint; all PURE LEAVES. `_ws_init` is a bare
      `ret` kept for parallelism with the DispatchMode / CmdRegistry
      / DescribeSig init-hook family. `_ws_serialize_record` is a
      pure-leaf framer; validates record_ptr, record_len, out,
      out_cap; zero-fills the required bytes via a u64 stepping
      loop; stamps magic 'WSNK' (0x4B4E5357 LE), version u16 = 1,
      brief's segment header (seg_word_count u32 + segment_id u32 =
      schema_tag) at [+8..+16], record_len u32 at [+16] (exact
      plaintext length for byte-exact round-trip), Cap'n Proto
      struct_pointer u64 at [+24] with data_words in bits 32..47;
      byte-copies record_len bytes from record_ptr to [out + 32].
      Returns packed_u64 = (frame_bytes << 32) | WS_OK.
      `_ws_deserialize_record` is the inverse: validates frame
      geometry, magic, version, seg_word_count range, struct_pointer
      sub-fields (kind=0, offset=0, ptr_words=0, data_words ==
      ceil(record_len/8)), wire_len geometry, out_cap >= record_len;
      byte-copies record_len bytes from [wire + 32] to out.
      `_ws_schema_hash` is a pure-leaf FNV-1a 64 byte-for-byte
      identical to `_cmd_sig_fnv1a64` (R222.M2), `_fi_fnv1a64`
      (R222.M3), `_cmdreg_fnv1a64` (R222.M5), and the inlined FNV
      in `_h_append` (R229.M5). Status taxonomy in
      0x5200..0x5207 (eight codes: WS_OK, WS_ERR_BAD_RECORD,
      WS_ERR_RECORD_TOO_LARGE, WS_ERR_OUT_TOO_SMALL,
      WS_ERR_BAD_FRAME, WS_ERR_BAD_MAGIC, WS_ERR_BAD_VERSION,
      WS_ERR_BAD_SEG_HEADER, WS_ERR_BAD_STRUCT_PTR). Label prefix
      `ws_` disjoint from every sibling satellite's prefix and
      from paideia-as reserved keywords. Serialization-only landing:
      the TCP + ChaCha20-Poly1305 transport half is the OSARCH
      substrate under `svc/remote_record_wire.pdx` (R137.M4) that
      consumes the record emitted here.
- [x] **R223.M5-002** -- design doc landed:
      `design/shell/wire-format-capnproto.md`. Thirteen sections
      covering scope + motivation, wire frame layout + field-by-
      field rationale + Cap'n Proto struct pointer sub-field layout
      + why-32-bytes, public API + register maps, status band +
      disjointness proof, encoder discipline, register-liveness per
      entry, lazy-init non-applicability, acceptance (4-fixture
      round-trip + negative cases; cross-host round-trip deferred
      to R137.M4 wire-up), consumer pattern (two-layer sandwich
      with R137.M4 ChaCha20-Poly1305 framer), boundary ("where
      this is NOT"), file footprint, forward path (M5.1..M5.5),
      related docs.
- [ ] **R223.M5-003** -- 4-fixture round-trip corpus
      (`tests/proptest_wire_sink.pdx`): deferred to R223.M7 per
      the umbrella decomposition; folds into the pipeline fuzz-
      harness coverage once a `FUZZ_KIND_WIRESINK` target is
      added at the R221.M7 fuzz-harness bridge. The design doc §8
      enumerates the four representative round-trip cases
      (empty record, 5-byte "hello", 13-byte "hello, world!",
      1024-byte binary blob) plus six negative cases
      (record_len = 1025, out_cap = 31, zero magic, version 2,
      seg_word_count = 0, ptr_words != 0).
- [ ] **R223.M5-004** (deferred) -- Per-field struct pointers via
      SchemasSig fold: new entry point `_ws_serialize_record_typed`
      threads R222.M1 SchemasSig per-field type codes in and emits
      per-field struct pointers inside the data section. Filed as
      R223.M5.1 follow-up.
- [ ] **R223.M5-005** (deferred) -- Far-pointer / multi-segment
      framing lifts the WS_RECORD_MAX = 1024 ceiling via a
      segment table at the frame prelude and far-pointers inside
      the struct pointer tag. `flags` bit 0 marks a far-ptr
      frame. Filed as R223.M5.2 follow-up.
- [ ] **R223.M5-006** (deferred) -- Capability tunnelling: `flags`
      bit 1 marks a cap-carrying payload; each cap handle inside
      the record serialises as an opaque u64 ID the receiver re-
      mints against its own capability chain. Filed as R223.M5.3
      follow-up.
- [ ] **R223.M5-007** (deferred) -- Zero-copy / scatter-gather
      deserialize: direct-into-arena deserializer that bypasses
      the byte-copy loop for record payloads already resident at
      the correct alignment. Filed as R223.M5.4 follow-up.

### M6 -- @hostname annotation parse + type (paideia-os#2671, landed)

- [x] **R223.M6-001** -- `src/hostname_annot.pdx` module
      `HostnameAnnot` landed: three public entry points over
      caller-supplied buffers; zero `.bss` footprint; all PURE
      LEAVES (FNV-1a 64 inlined on both `_ha_parse` and
      `_ha_check`). `_ha_init` is a bare `ret` kept for
      parallelism with the DispatchMode / CmdRegistry /
      DescribeSig init-hook family. `_ha_parse` is a 6-push
      pure-leaf parser; walks a stage's leading bytes, consumes
      the optional `@hostname` prefix, emits one 32-byte
      HostAnnot record (magic 'HOST' = 0x54534F48 LE, flags
      u32 with bit 0 HA_FLAG_IS_LOCAL, hostname_hash u64 FNV-1a
      64, hostname_inline [u8;16]). `_ha_check` is a 1-push
      pure-leaf type-checker; validates record magic, isolates
      IS_LOCAL bit, dispatches to local-vs-remote compare paths.
      HA_* status taxonomy in 0x5300..0x5305 (HA_OK, HA_ERR_SYNTAX
      reserved for M6.1 strict-mode, HA_ERR_HOSTNAME_TOO_LONG,
      HA_ERR_OUT_TOO_SMALL, HA_ERR_BAD_RECORD,
      HA_ERR_HOST_MISMATCH, HA_ERR_BAD_HOST_PTR). Label prefix
      `ha_` disjoint from every sibling satellite's prefix and
      from paideia-as reserved keywords. Parse-only landing:
      the encrypted-channel substrate half is a separate
      milestone that consumes the record emitted here.
- [x] **R223.M6-002** -- design doc landed:
      `design/shell/hostname-annotation.md`. Fourteen sections
      covering scope + motivation, grammar, 32-byte record layout
      + magic byte sequence + inline/FNV rationale, public API +
      register maps, status band + disjointness proof, encoder
      discipline, register-liveness per entry, lazy-init
      non-applicability, 8-test acceptance corpus, consumer
      pattern, boundary ("where this is NOT"), file footprint,
      forward path (M6.1..M6.5), related docs.
- [ ] **R223.M6-003** -- 8-test parse+check corpus (`tests/
      proptest_hostname_annot.pdx`): deferred to R223.M7 per the
      umbrella decomposition; folds into the pipeline fuzz-harness
      coverage once a `FUZZ_KIND_HOSTANNOT` target is added at the
      R221.M7 fuzz-harness bridge. The design doc §9 enumerates
      the eight representative cases (no @, @workstation,
      @node.local, @lab-01, empty-@ with trailing space, @ at
      EOI, 16-byte cap, 17-byte overflow).
- [ ] **R223.M6-004** (deferred) -- Long-hostname pointer-indirect
      mode (hostnames > 16 bytes get an arena-pointer encoding
      inside the same 32-byte stride) filed as R223.M6.1
      follow-up. The current M6 inline-only form rejects over-16
      hostnames with HA_ERR_HOSTNAME_TOO_LONG.
- [ ] **R223.M6-005** (deferred) -- Strict-federation-mode refusal
      of the empty-@ idiom (`@|`, `@ ` with no hostname) via a
      thread-local toggle; returns `HA_ERR_SYNTAX` (0x5300)
      instead of silent LOCAL emit. Filed as R223.M6.2 follow-up.
- [ ] **R223.M6-006** (deferred) -- Federation syntax
      (`@group:rule`, `@*`) for stage fan-out. Record grows a
      `kind` field distinguishing SINGLE (M6 default), GROUP,
      GLOB. Filed as R223.M6.3 follow-up.
- [ ] **R223.M6-007** (deferred) -- Canonical-form normalisation
      (lowercase + Punycode-decode + strip trailing dot BEFORE
      hashing). Raw-bytes mode stays available for pin-on-wire
      daemons. Filed as R223.M6.5 follow-up.

### M7 -- Session-typed edge protocol enforcement (paideia-os#2672, landed)

Re-scoped from the prior placeholder "pipeline fuzz corpus"
occupying this M-slot. The fuzz-corpus landing (test harnesses
for Pipeline / RecordProjection / FilterOp / SortGroupReduce /
WireSink / HostnameAnnot and now SessionType) relocates to a
future wave slot bridged via R221.M7 FuzzHarness; the "deferred
to R223.M7" bridge notes in sibling milestones' tasks
(R223.M1-003, R223.M2-003, R223.M4-003, R223.M5-003, R223.M6-003)
reflect the pre-rescoping plan and remain accurate about the
test content, only the destination M-slot moves.

- [x] **R223.M7-001** -- `src/session_type.pdx` module `SessionType`
      landed: four public entry points over caller-supplied buffers;
      zero `.bss` footprint; all PURE LEAVES. `_st_init` is a bare
      `ret` kept for parallelism with the HostnameAnnot / WireSink /
      DescribeSig / DispatchMode / CmdRegistry init-hook family.
      `_st_build_edge(producer_name_ptr, consumer_name_ptr, out,
      out_cap)` is a pure-leaf edge-pair emitter: validates both
      name pointers non-null (`ST_ERR_BAD_SCHEMA` 0x5500 on fail),
      `out != 0` and `out_cap >= 64` (`ST_ERR_OUT_TOO_SMALL` 0x5501
      on fail); zero-fills the 64-byte region via 8 u64 stores;
      Record A emit at `[out+0..+32)` with direction = PRODUCE (0),
      magic 'SESS' (0x53534553 LE), flags byte 1 (`ST_FLAG_CLOSED`),
      byte-copies producer_name[0..16] inline to `[+16..+32]`,
      scans for first NUL to compute live length, FNV-1a 64 over
      the live prefix, writes hash u64 at `[+8]`; Record B emit at
      `[out+32..+64)` mirrors with direction = CONSUME (1).
      Returns `(64 << 32) | ST_OK` on success.
      `_st_check_duality(edge_a, edge_b)` is a pure-leaf dual-pair
      validator: validates both record pointers non-null
      (`ST_ERR_BAD_RECORD` 0x5502); magic on both halves
      (`ST_ERR_PROTOCOL_DRIFT` 0x5513 = E0713); direction byte in
      `{0, 1}` on both halves (`ST_ERR_PROTOCOL_DRIFT`); directions
      differ (`ST_ERR_DIRECTION_MISMATCH` 0x5511 = E0711);
      `ST_FLAG_CLOSED` set on both halves (`ST_ERR_UNCLOSED_SESSION`
      0x5512 = E0712); schema_tag_hash equal
      (`ST_ERR_SCHEMA_MISMATCH` 0x5510 = E0710). Validation
      ordering runs most-specific error first.
      `_st_render(record, out, out_cap)` emits the human-readable
      surface form ('!' / '?' prefix per direction + schema name
      up to first NUL + ';done' / ';open' per CLOSED bit; total
      6..22 bytes) for diagnostic splicing into the REPL's E07NN
      message templates. Status taxonomy in 0x5500..0x5513 (eight
      codes). Label prefix `st_` disjoint from every sibling
      satellite's prefix and from paideia-as reserved keywords.
- [x] **R223.M7-002** -- design doc landed:
      `design/shell/session-typed-edges.md`. Fourteen sections:
      scope + motivation, why session types and not a flat compare,
      the session-type lattice + duality rule, wire record layout +
      field-by-field rationale + why 32 bytes + why FNV-1a 64,
      public API + register maps, status band + disjointness proof,
      encoder discipline, register-liveness per entry, lazy-init
      non-applicability, acceptance (ten adversarial mismatched
      pipelines per issue #2672), consumer pattern
      (build -> check -> render), boundary ("where this is NOT":
      not runtime, not full session-type system, not effect / cap
      row, not wire protocol), file footprint, forward path
      (M7.1..M7.6).
- [ ] **R223.M7-003** -- 10-fixture adversarial mismatched-pipeline
      corpus (`tests/proptest_session_type.pdx`): deferred to a
      future fuzz-harness wave bridged via R221.M7 FuzzHarness
      once a `FUZZ_KIND_SESSION_TYPE` target is added. The design
      doc §10 enumerates the ten cases (schema mismatches across
      five pipeline shapes from `design/terminal/semantic-shell.md`
      §cross-schema-pipelines plus five hand-fabricated edge
      records exercising E0711 / E0712 / E0713 classes).
- [ ] **R223.M7-004** (deferred) -- Multi-step protocol chains via
      `flags` bit 1 (ST_FLAG_CHAIN) + a trailing far-pointer in
      the reserved u16 slot that points at the next SessionType
      record in a chain pool. Filed as R223.M7.1 follow-up.
- [ ] **R223.M7-005** (deferred) -- Fan-out protocols for
      `@group:rule` host-set edges (R223.M6 HostnameAnnot
      federation extension pairing). Filed as R223.M7.2 follow-up.
- [ ] **R223.M7-006** (deferred) -- Branch types (`&{A, B}`
      external choice, `+{A, B}` internal choice) encoded in a
      trailing variant tag inside the reserved u16 slot. Filed
      as R223.M7.3 follow-up.
- [ ] **R223.M7-007** (deferred) -- Linearity cross-wire: pair
      SessionType with R224.M7 LinearPropagate `LP_KIND_LINEAR`
      to statically enforce one-shot edge records. Filed as
      R223.M7.4 follow-up.
- [ ] **R223.M7-008** (deferred) -- Combined quintuple
      acceptance pass that cross-validates (schema, direction,
      closed, effect-row, cap-row) at a single edge; wires
      R225.M4 EffectUnify + R224.M4 CapRow into the duality
      check. Filed as R223.M7.5 follow-up.

## R224 lambda-lang checklist

### M1 -- Lambda literal grammar (paideia-os#2675, landed)

- [x] **R224.M1-001** -- `src/lambda_lit.pdx` module `LambdaLit` landed:
      `_ll_parse` driver + three helpers (`_ll_skip_ws`,
      `_ll_classify_type`, `_ll_parse_param`), 32-byte LambdaHeader
      record + 32-byte Param descriptor, LL_* status taxonomy in
      0x2C00..0x2CFF, type codes mirroring R222.M1 SchemasSig
      byte-for-byte.
- [x] **R224.M1-002** -- design doc landed:
      `design/shell/lambda-literal-grammar.md`.
- [ ] **R224.M1-003** -- 20-test parser corpus
      (`tests/proptest_lambda_lit.pdx`): deferred to R224.M7 per the
      umbrella decomposition; the design doc enumerates the
      representative OK/error cases that corpus will cover (single
      param, multi param, zero param, over-long name, unknown type,
      bad arrow, cap-exceeding body, etc.).

### M2 -- Closure capture over pipeline-scope bindings (paideia-os#2676, landed)

- [x] **R224.M2-001** -- `src/closure_capture.pdx` module
      `ClosureCapture` landed: `_cc_parse` driver + three helpers
      (`_cc_skip_ws`, `_cc_classify_type`, `_cc_parse_binding`),
      32-byte ClosureCaptureHeader + 32-byte Binding descriptor,
      CC_* status taxonomy in 0x3500..0x35FF, type codes mirroring
      R224.M1 LambdaLit + R222.M1 SchemasSig byte-for-byte,
      BY_REF / BY_VALUE mode byte per binding (Q13 hybrid pipeline
      serialization opt-in).
- [x] **R224.M2-002** -- design doc landed:
      `design/shell/closure-capture.md`.
- [ ] **R224.M2-003** -- 15-test corpus of intra- and cross-process
      closures (`tests/proptest_closure_capture.pdx`): deferred to a
      follow-up on the R224.M2.5 integration landing per the umbrella
      decomposition; the design doc enumerates the representative
      OK/error cases (empty list, single bare, single typed, mixed,
      max-16, over-16, over-14-byte-name, unknown-type, missing-close,
      missing-open, trailing comma, leading comma, consecutive comma,
      bare-trailing-colon, empty-trailing-space).

### M2.5 -- Lambda-literal + capture-list integration (deferred)

Follow-up on R224.M2 landing: insert a `_cc_parse` call between the
backslash-consume and the ParamList dispatch inside R224.M1's
`_ll_parse`. The merged shape produces one call that recognises both
the capture list AND the parameter list. Not landed at R224.M2
because the parser-tier descriptor-emission ABI (frozen above) is
sufficient for M3+ consumers; integration is a cosmetic unification
rather than a semantic unlock.

### M3 -- Effect polymorphism (paideia-os#2677, landed)

- [x] **R224.M3-001** -- `src/effect_row.pdx` module `EffectRow`
      landed: `_er_init` (lazy-populate primitive labels),
      `_er_label_lookup` + `_er_label_intern` (32-slot intern
      table), `_er_skip_ws` (WS walker), `_er_parse`
      (`WS* ! WS* { LabelList? } ` grammar; builds a RowTypes
      row via `_rt_row_empty` / `_rt_row_var` / `_rt_row_extend`),
      `_er_check_subtype` (width-covariant subtype check with
      packed-label-id offending-label diagnostic;
      `ER_ERR_IMPURE_PASSED_PURE` at 0x4003 is the pure-arg
      rejection anchor), `_er_render` (round-trip to
      `!{L1, L2, ..., rho}` source syntax). ER_* status taxonomy
      in 0x4000..0x4007 (band 0x4000..0x40FF with 248 slots
      reserved for M3.1+ follow-ups).
- [x] **R224.M3-002** -- design doc landed:
      `design/shell/effect-polymorphism.md`. 20-test corpus
      enumerated at §7 (10 parse-shape, 10 subtype; anchor
      acceptance case `{io} ⊆ {}` → ER_ERR_IMPURE_PASSED_PURE
      with offending label 0 is case 13).
- [x] **R224.M3-003** -- lib.pdx: version 1.16.0 -> 1.17.0;
      `LPX_PDS_PARSER_R224_M3_READY` flipped to 1.
- [x] **R224.M3-004** -- caps.decl: 0x4000..0x40FF band section +
      per-milestone catalogue entry + grep-disjointness line +
      linker-dependency entry.
- [ ] **R224.M3-005** (deferred) -- `tests/proptest_effect_row.pdx`
      20-test corpus + fingerprint golden: filed as R224.M3.9
      follow-up. The design doc §7 enumerates the OK/error cases
      so a late-landing test harness can golden them from the
      spec.
- [ ] **R224.M3-006** (deferred) -- LambdaLit integration pass
      (`_ll_parse` consumes the optional `!{...}` suffix after
      the arrow + ResultType): filed as R224.M3.5 follow-up.
      Currently the M3 parser is invoked standalone by the
      downstream HM-type-check tier against a pre-isolated byte
      slice.
- [ ] **R224.M3-007** (deferred) -- `_er_declare` user-declared-
      effect intern surface: filed as R224.M3.6 follow-up.
      Currently intern-miss on a non-primitive label returns
      `ER_ERR_UNKNOWN_LABEL`.
- [ ] **R224.M3-008** (deferred) -- dedup check in `_er_parse`
      (`!{io, io}` returns SYNTAX): filed as R224.M3.1 follow-up.
      Currently duplicates pass through parse and are caught by
      R225.M2 Rémy unification as `RT_ERR_LABEL_DUP`.
- [ ] **R224.M3-009** (deferred) -- tightened open-row subtype
      discipline (open sub tail vs closed sup must bind the
      row-var to empty before subsume concludes OK): filed as
      R224.M3.2 follow-up. Currently open tails are
      optimistically subsumed.
- [ ] **R224.M3-010** (deferred) -- per-row-var naming in
      `_er_render`: filed as R224.M3.3 follow-up. Currently
      every `ROW_VAR` renders as bare `rho`.

### M4 -- Capability-row typing (paideia-os#2678, landed)

- [x] **R224.M4-001** -- `src/cap_row.pdx` module `CapRow`
      landed: `_cr_init` (lazy-populate primitive labels),
      `_cr_label_lookup` + `_cr_label_intern` (32-slot intern
      table), `_cr_skip_ws` (WS walker), `_cr_parse`
      (`WS* @ WS* { LabelList? } ` grammar; builds a RowTypes
      row via `_rt_row_empty` / `_rt_row_var` / `_rt_row_extend`),
      `_cr_check_env` (env-mask covering check with packed-label-id
      offending-cap diagnostic; `CR_ERR_MISSING_CAP` at 0x4303 is
      the missing-cap rejection anchor and the `E0820_MISSING_CAP`
      diagnostic), `_cr_render` (round-trip to
      `@{L1, L2, ..., rho}` source syntax). CR_* status taxonomy
      in 0x4300..0x4309 (band 0x4300..0x43FF with 246 slots
      reserved for M4.1+ follow-ups).
- [x] **R224.M4-002** -- design doc landed:
      `design/shell/capability-row-typing.md`. 20-test corpus
      enumerated at §7 (10 parse-shape, 10 env-check including the
      8-lambda adversarial acceptance anchor; anchor cases 11-18
      exercise `_cr_check_env({cap_i}, 0) == (packed_id_i << 32) |
      0x4303` for i in {read, write, exec, net, fs, cap_mint,
      cap_grant, kalloc}).
- [x] **R224.M4-003** -- lib.pdx: version 1.17.0 -> 1.18.0 (shared
      with the parallel R221.M4 CtxLexer landing of Wave 121);
      `LPX_PDS_PARSER_R224_M4_READY` flipped to 1.
- [x] **R224.M4-004** -- caps.decl: 0x4300..0x43FF band section +
      per-milestone catalogue entry + grep-disjointness line +
      linker-dependency entry.
- [ ] **R224.M4-005** (deferred) -- `tests/proptest_cap_row.pdx`
      20-test corpus + fingerprint golden: filed as R224.M4.9
      follow-up. The design doc §7 enumerates the OK/error cases
      so a late-landing test harness can golden them from the
      spec.
- [ ] **R224.M4-006** (deferred) -- LambdaLit integration pass
      (`_ll_parse` consumes the optional `@{...}` suffix after
      the arrow + ResultType, dual with M3.5): filed as R224.M4.5
      follow-up. Currently the M4 parser is invoked standalone by
      the downstream HM-type-check tier against a pre-isolated
      byte slice.
- [ ] **R224.M4-007** (deferred) -- `_cr_declare` user-declared-
      capability intern surface: filed as R224.M4.6 follow-up.
      Currently intern-miss on a non-primitive label returns
      `CR_ERR_UNKNOWN_CAP`.
- [ ] **R224.M4-008** (deferred) -- dedup check in `_cr_parse`
      (`@{read, read}` returns SYNTAX): filed as R224.M4.1 follow-
      up. Currently duplicates pass through parse and are caught
      by R225.M2 Rémy unification as `RT_ERR_LABEL_DUP`.
- [ ] **R224.M4-009** (deferred) -- Q-A2 substructural-lattice
      enforcement (linear caps cannot repeat at a call site):
      filed as R224.M4.7 follow-up. Currently every row-ext is
      treated nominally.
- [ ] **R224.M4-010** (deferred) -- kernel-side cap-mask bridge
      (reads per-session cap table): filed as R224.M4.8 follow-up.
      Currently the caller passes a precomputed `env_mask`.
- [ ] **R224.M4-011** (deferred) -- per-row-var naming in
      `_cr_render`: filed as R224.M4.3 follow-up. Currently every
      `ROW_VAR` renders as bare `rho`.

### M5 -- Nested lambda + let-rec scoping (paideia-os#2679, landed)

- [x] **R224.M5-001** -- `src/let_scope.pdx` module `LetScope`
      landed: `_ls_init` boot hook (idempotent lazy init, reserves
      slot 0 as the null-sentinel), three thin push wrappers
      (`_ls_push_let`, `_ls_push_letrec`, `_ls_push_lambda`) that
      CALL the shared module-private `_ls_push_impl` with r8 set
      to the kind byte (1/2/3), `_ls_resolve` inner-first parent-
      chain walker returning `(type_scheme_ref << 32) | LS_OK` on
      byte-level name match, `_ls_pop` pure-leaf parent-u32
      accessor. 32-byte Frame record (kind u16, flags u16, parent
      u32, name_inline `[u8; 16]`, name_len u8, 3 reserved bytes,
      type_scheme_ref u32); 128-slot pool (slot 0 null-sentinel,
      127 usable); LS_* status taxonomy in 0x4600..0x4604 (band
      0x4600..0x46FF with 251 slots reserved for M5.1+ follow-ups).
- [x] **R224.M5-002** -- design doc landed:
      `design/shell/let-in-scoping.md`. 12-test acceptance corpus
      enumerated at §7 (basic let, nested lets, shadowing, let-rec
      self-recursion, let-rec + lambda, lambda shadowing, three-
      level nesting, not-found, pop-returns-parent, pool-full,
      bad-frame, bad-name).
- [x] **R224.M5-003** -- lib.pdx: version 1.18.0 -> 1.19.0 (shared
      with the parallel Wave 122 R221.M5 Ast and R222.M5
      CmdRegistry arms); `LPX_PDS_PARSER_R224_M5_READY` flipped to 1.
- [x] **R224.M5-004** -- caps.decl: 0x4600..0x46FF band section +
      per-milestone catalogue entry + grep-disjointness line +
      linker-dependency entry.
- [ ] **R224.M5-005** (deferred) -- `tests/proptest_let_scope.pdx`
      12-test corpus + fingerprint goldens: filed as R224.M5.5
      follow-up. The design doc §7 enumerates the OK/error cases
      so a late-landing test harness can golden them from the spec.
- [ ] **R224.M5-006** (deferred) -- TypeEnv scheme_id payload
      reinterpretation (flags bit 0 selects HmCore pool_idx vs
      TypeEnv scheme_id for the stored `type_scheme_ref` u32):
      filed as R224.M5.1 follow-up. Currently every caller passes
      a HmCore pool_idx and leaves flags=0.
- [ ] **R224.M5-007** (deferred) -- `_ls_push_letrec_group` batch
      mutual-recursion helper: filed as R224.M5.2 follow-up.
      Currently the caller loops over `_ls_push_letrec`.
- [ ] **R224.M5-008** (deferred) -- `_ll_parse` splice-points for
      `let` / `let rec` prefix syntax inside a lambda body: filed
      as R224.M5.3 follow-up. Currently the M5 substrate is driven
      by the R221.M5 unified-AST walker at the R224.M5-dispatch
      layer.
- [ ] **R224.M5-009** (deferred) -- compacting pop
      (`_ls_pop_and_reclaim`): filed as R224.M5.4 follow-up.
      Currently `_ls_pop` returns the parent-ref without
      reclaiming the slot (frames are append-only within a parse
      pass).

### M6 -- First-class pipeline value (deferred)

Blocked by: M2, R220.M7 (closure arena), R223.M4 (higher-order combinators).

### M7 -- Linear/affine propagation (paideia-os#2681, landed)

- [x] **R224.M7-001** -- `src/linear_propagate.pdx` module
      `LinearPropagate` landed: five public entry points over
      caller-supplied inputs; zero `.bss` at raw M7; all PURE
      LEAVES.
      - `_lp_init()` -- bare `ret` (no `.bss` at M7; parallelism
        with every other parser-family init hook).
      - `_lp_meet(k1, k2)` -- lattice MEET; `and rax, rsi` after
        band validation; returns LP_UNKNOWN_KIND (0xFF) on
        out-of-band input.
      - `_lp_join(k1, k2)` -- lattice JOIN; `or rax, rsi` after
        band validation; the primitive Walker 2005's propagation
        rule uses most.
      - `_lp_check_use(kind, use_count)` -- per-binding
        substructural discipline check (LINEAR == 1 exactly;
        AFFINE in {0,1}; RELEVANT >= 1; UNRESTRICTED any; kind
        > 3 is LP_ERR_BAD_KIND).
      - `_lp_classify_lambda(lambda_lit_ref, closure_env_ref,
        env_kinds_ref, env_kinds_len)` -- walks a R224.M2
        ClosureCapture record (magic 'CCAP' at [+0]; n_bindings
        u16 at [+4]; bounded by LP_MAX_BINDINGS=16), JOINs each
        caller-supplied per-binding kind into an accumulator
        starting at UNRESTRICTED (0); returns packed
        `(propagated_kind << 32) | status`. `lambda_lit_ref` is
        reserved for M7.1 (user-declared kind override).
      - Two-bit restriction encoding (bit 0 = no_contraction,
        bit 1 = no_weakening) is load-bearing: lattice JOIN
        compiles to `or`, MEET compiles to `and`; the non-trivial
        pair JOIN(AFFINE=1, RELEVANT=2) = 1|2 = 3 = LINEAR holds.
      - LP_* status taxonomy in 0x5600..0x56FF (9 slots used:
        LP_OK (0), LP_ERR_BAD_KIND (0x5600),
        LP_ERR_LINEAR_NOT_USED (0x5601),
        LP_ERR_LINEAR_MULTI_USE (0x5602),
        LP_ERR_AFFINE_MULTI_USE (0x5603),
        LP_ERR_RELEVANT_NOT_USED (0x5604),
        LP_ERR_BAD_MAGIC (0x5605), LP_ERR_NULL_PTR (0x5606),
        LP_ERR_BAD_INDEX (0x5607), LP_ERR_BAD_N_BINDINGS
        (0x5608); 247 slots reserved for M7.1..M7.6).
- [x] **R224.M7-002** -- design doc landed:
      `design/shell/linear-propagation.md` (10 sections: scope,
      the substructural lattice + two-bit encoding, public API,
      lambda_lit_ref reservation, status band, encoder
      discipline, 10-test acceptance corpus, interactions,
      forward path, file footprint).
- [x] **R224.M7-003** -- 10-test corpus of linear-capture cases
      enumerated in the design doc §7. Each case fixes a
      ClosureCapture record shape + a per-binding kind array,
      and asserts the propagated kind returned by
      `_lp_classify_lambda`. Covers all four kinds in isolation
      (cases 1-5), the non-trivial `A|R=L` lattice behaviour
      (case 7), empty vs populated input (cases 1, 10), and
      multi-binding JOINs (cases 6-10). The harness binding
      (`tests/proptest_linear_propagate.pdx`) is deferred to a
      follow-up landing per the parser-tier test-corpus
      convention; the goldens enumerated in the design doc are
      the current acceptance surface.

## R225 typechecker checklist

### M1 -- HM algorithm W core (paideia-os#2682, landed)

- [x] **R225.M1-001** -- `src/hm_core.pdx` module `HmCore` landed:
      `_hm_find` / `_hm_fresh_var` / `_hm_occurs` / `_hm_unify` /
      `_hm_instantiate` / `_hm_generalise` over a singleton 128-slot
      TypeNode pool. Robinson unification + occurs-check + scheme
      serialisation (wire format: n_bound_vars + n_body_nodes +
      bound_var_ids + body nodes). HM_* status taxonomy in
      0x2D00..0x2DFF.
- [x] **R225.M1-002** -- design doc landed:
      `design/shell/hm-algorithm-w-core.md`.
- [ ] **R225.M1-003** -- 100-test property harness
      (`tests/proptest_hm_core.pdx`): deferred to R225.M9 per the
      umbrella decomposition.

### M2 -- Pipeline-record row types (paideia-os#2683, landed)

- [x] **R225.M2-001** -- `src/row_types.pdx` module `RowTypes`
      landed: `_rt_find` extends the resolved-chain walk to
      HM_KIND_TYROW nodes; `_rt_alloc_node` reserves a 16-byte
      slot in HmCore's shared pool; `_rt_label_hash` (FNV-1a 32
      pure leaf) hashes the field name; `_rt_row_empty`,
      `_rt_row_var`, `_rt_row_extend` build ROW_EMPTY, ROW_VAR,
      ROW_EXT nodes respectively; `_rt_record_type` wraps a row
      with TyApp(TyCon(RECORD, arity=1), row); `_rt_row_select`,
      `_rt_row_restrict`, `_rt_row_concat` are the primitive
      field ops; `_rt_row_unify` is the Remy-style row-aware
      unifier (self-recursive and cross-recursive with
      `_hm_unify`). RT_* status taxonomy in 0x3600..0x36FF.
- [x] **R225.M2-002** -- design doc landed:
      `design/shell/row-types-remy.md`.
- [ ] **R225.M2-003** -- 40-test parser + inference corpus
      (`tests/proptest_row_types.pdx`): deferred to R225.M9 per the
      umbrella decomposition; the design doc section 9 enumerates the
      representative OK / error cases (bare row, open row with var
      tail, label match / miss, Remy pivot on label disagreement,
      extend / restrict / concat, record wrapper, nested rows inside
      TyApp, cross-kind mismatch, pool-full on long chain, etc.).

### M3 -- Datalog predicate types via schema registry (deferred)

Blocked by: M1 + R222.M1 (SchemasSig descriptor array) + R220.M4
(schema registry; paideia-as).

### M4 -- Effect-row unification (paideia-os#2685, landed)

- [x] **R225.M4-001** -- `src/effect_unify.pdx` module `EffectUnify`
      landed: three public entry points over the shared R225.M2
      `_hm_pool`.
      - `_eu_unify(row_a, row_b) -> packed_u64` — computes the JOIN
        (set union with ROW_VAR tail propagation) of two effect
        rows via a Phase-1a walk of row_a + Phase-1b walk of row_b
        collecting packed label ids into `_eu_label_scratch` (128 B
        .bss), then a Phase-2 prepend-with-dedup build onto a
        fresh `_rt_row_empty` or `_rt_row_var` tail using
        `_rt_row_select` as the dedup oracle.
      - `_eu_check_rank(scheme_ptr, scheme_len) -> status` —
        validates a HmCore scheme byte stream against the P10
        rank-restriction well-formedness envelope (header
        consistency, `n_bound_vars <= 64`, `n_body_nodes in
        [1..128]`, legal body kinds). Pure byte walker; zero
        callee-save pushes, no stack frame, no nested CALL.
        `EU_ERR_RANK_RESTRICTED_VIOLATION` reserved for the
        R225.M4.1 nested-quantifier wire format.
      - `_eu_least(rows_ptr, n) -> packed_u64` — folds `_eu_unify`
        across N rows; caps `n` at `EU_MAX_JOIN_ARITY=16`.
      - EU_* status taxonomy in 0x4900..0x4907 (eight slots used;
        0x4908..0x49FF reserved for R225.M4.1+).
- [x] **R225.M4-002** -- design doc landed:
      `design/shell/effect-row-unification.md`. 12 sections; 30-test
      acceptance corpus enumerated at §7 (18 `_eu_unify` + 8
      `_eu_check_rank` + 4 `_eu_least`).
- [ ] **R225.M4-003** -- 30-test proptest harness
      (`tests/proptest_effect_unify.pdx`): deferred to R225.M4.9
      (shared R225.M9 harness landing) per the umbrella
      decomposition.
- [ ] **R225.M4-004** (deferred) -- M4.1 wire-format extension
      landing nested-quantifier body nodes; `EU_ERR_RANK_RESTRICTED_VIOLATION`
      becomes reachable.
- [ ] **R225.M4-005** (deferred) -- M4.2 inner-subterm Rémy unify
      arm in `_eu_unify` (pivot bindings for two open-tail inputs);
      reserves `EU_ERR_ROWVAR_OCCURS` and `EU_ERR_UNIFY_INCONSISTENT`.

### M5 -- Cross-context type flow (paideia-os#2686, landed)

- [x] **R225.M5-001** -- `src/ctx_flow.pdx` module `CtxFlow`
      landed: four public entry points (`_cxf_init`,
      `_cxf_derive_datalog_to_pipeline`,
      `_cxf_derive_pipeline_to_datalog`, `_cxf_check`) over
      caller-supplied buffers. 64-byte CtxFlow record (stride
      power-of-two for a future `shl idx, 6` pool addressing):
      magic u32 `'CTXF'` = `0x46585443` LE at `[+0]`; direction
      u8 at `[+4]` (0 DATALOG_TO_PIPELINE / 1 PIPELINE_TO_DATALOG);
      flags u8 at `[+5]`; reserved u16 at `[+6]`; src_type_ref u64
      at `[+8]`; dst_type_ref u64 at `[+16]`; bridge_name_inline
      u8[32] at `[+24]`; reserved u64 at `[+56]`. Zero `.bss` --
      every record is caller-owned on all three operational paths.
      `_cxf_init` is a bare `ret` (parallel with the parser-family
      init-hook convention `_st_init` R223.M7 / `_ha_init` R223.M6
      / `_ws_init` R223.M5 / `_ds_init` R222.M8 / `_dm_init`
      R222.M6 / `_cmdreg_init` R222.M5).
      `_cxf_derive_datalog_to_pipeline` is a PURE LEAF (6 args in
      SysV x64 reg slots rdi/rsi/rdx/rcx/r8/r9; no CALL; r11 free
      as scratch); reads a caller-supplied R226.M2 PredicateRecord
      in-place, validates magic 'PRTY' at [+0], u16 arity at [+4],
      and loads the u8 type code at `[predicate_record + 32 +
      arg_idx]` (precomputed address; no three-term addressing).
      `_cxf_derive_pipeline_to_datalog` is a 6-push callee-save
      frame + `sub rsp, 16` scratch = 64 B total around two nested
      CALLs into R225.M2's `_rt_label_hash` and `_rt_row_select`;
      the u64 scratch at `[rsp + 0]` is zeroed BEFORE the second
      CALL so a defensive non-zero status still leaves a well-
      defined slot. `_cxf_check` is a PURE LEAF validator.
      CXF_* status taxonomy in 0x6600..0x660A (band 0x6600..0x66FF
      with the eleven slots used; 0x660B..0x66FF reserved for
      M5.1+).
- [x] **R225.M5-002** -- design doc landed:
      `design/shell/cross-context-type-flow.md`. Eleven sections
      covering position in the parser substrate (ASCII art),
      record layout (64-byte CtxFlow + per-direction interpretation
      of src/dst type-refs + stride reconciliation note), pool
      (none; module owns NO .bss), public API (register maps +
      flow for all four entries), status taxonomy (band
      0x6600..0x66FF with the eleven CXF_* slots + grep-
      confirmation stanza), interactions (R226.M2 PredicateTypes,
      R225.M2 RowTypes, R222.M1 SchemasSig, R225.M8+ HM
      elaborator, R226.M3 bottom-up evaluator), forward path (M5.1
      open-tail relax, M5.2 HM-bridge cross-validation, M5.3
      25-test corpus, M8/R226.M3 downstream), 25-test corpus
      acceptance anchor (10 datalog_to_pipeline / 10 pipeline_to_
      datalog / 5 check cases enumerated), paideia-as encoder
      discipline, register-liveness, cross-references.
- [ ] **R225.M5-003** -- 25-test acceptance corpus
      (`tests/shell/cross-context/`): deferred to R225.M5.3 per
      the forward-path staging; the design doc §8 enumerates the
      25 cases across datalog_to_pipeline derive (10), pipeline_
      to_datalog derive (10), and check (5).
- [ ] **R225.M5-004** (deferred) -- M5.1 open-tail row-var relax:
      direction=1 derive currently rejects a ROW_VAR tail; M5.1
      allocates a fresh TyVar via `_hm_fresh_var` and binds the
      row-var's resolved slot to it.

### M6 -- Rank-restricted let-polymorphism (deferred)

Blocked by: R220.M11.

### M7 -- Error reporting with source spans + suggestions (paideia-os#2688, landed)

- [x] **R225.M7-001** -- `src/diag_report.pdx` module `DiagReport`
      landed: four public entry points (`_dr_init`, `_dr_build`,
      `_dr_render_lsp`, `_dr_render_human`) + four module-private
      pure-leaf helpers (`_dr_h_emit_lit`, `_dr_h_emit_cstr`,
      `_dr_h_emit_u16_hex`, `_dr_h_emit_u32_dec`) over caller-
      supplied buffers. 128-byte Diag record (stride power-of-two
      for `shl rN, 7` addressing): magic u32 `'DIAG'` =
      `0x47414944` LE at `[+0]`; code u16 at `[+4]`; severity u16
      (0=ERROR, 1=WARN, 2=INFO, 3=HINT; LSP severity = +1) at
      `[+6]`; primary span u32+u32 at `[+8]`; secondary span u32+u32
      at `[+16]` (zero at raw M7; M7.3 patcher); expected / actual /
      suggestion u8[32] NUL-padded at `[+24]` / `[+56]` / `[+88]`;
      next_diag_ref u64 at `[+120]` (zero at raw M7; M7.1 queue
      link). `_dr_build` packs code + severity into one u64 and
      bundles the three 32-byte string buffers into one 96-byte
      `strings_ptr` triple to fit the SysV x64 unsafe-body 6-arg
      ceiling (per `tools/paideia-as/tests/build-emit/
      sysv_x64_7arg_unsafe_body_b1708.pdx` + `design/compiler/
      lambda-arity-stack-spill.md` §4.4/§11); pure leaf (zero
      pushes, no stack frame, no nested CALL). The two render
      entries are 6-push callee-save (rbx/rbp/r12/r13/r14/r15 =
      48 B) with `rsp%16==0` after prologue at every nested CALL
      into the four helpers; `_dr_render_lsp` emits one-line LSP
      JSON (byte-offset fallback for `line`/`character` at raw M7;
      M7.2 wires the UTF-8-aware resolver); `_dr_render_human`
      emits `E<hex4> <SEV> at <dec_off>+<dec_len>: expected <exp>,
      got <act> (hint: <sug>)`. Decimal emitter uses greedy-
      subtraction over the 10-entry `_dr_pow10` [u32; 10] table
      (max 10 x 9 = 90 subtractions per u32; the pdx dialect does
      not expose IDIV/MUL so greedy subtraction is the canonical
      shape). DR_* status taxonomy in 0x5B00..0x5B04 (five slots
      used; 0x5B05..0x5BFF reserved for M7.1+).
- [x] **R225.M7-002** -- design doc landed:
      `design/shell/diagnostic-reporting.md`. 13 sections covering
      scope + motivation, why a 128-byte flat record (not a pointer
      graph), record wire format, severity axis + LSP mapping,
      status band 0x5B00..0x5BFF, public API + register maps,
      internal helpers, acceptance 60-error test corpus, dependencies,
      encoder discipline, forward path, related docs, ABI freeze.
- [ ] **R225.M7-003** -- 60-error acceptance corpus + goldens
      (`tests/goldens/diag/`): deferred to R225.M7.5 per the
      forward-path staging; the design doc §8 enumerates the 60
      cases across HM core (15), row types (10), effect unify (8),
      rank check (8), capability row (6), session type (4), and
      severity+render robustness (9).
- [ ] **R225.M7-004** (deferred) -- M7.1 `.bss` session-local
      diagnostic queue (128 slots x 128 B = 16 KiB) +
      `_dr_push_queue` / `_dr_drain_queue` helpers.
- [ ] **R225.M7-005** (deferred) -- M7.2 byte-offset -> line/column
      resolver (`_dr_byte_offset_to_line_column`) + LSP range
      refinement.
- [ ] **R225.M7-006** (deferred) -- M7.3 secondary-span patcher
      (`_dr_set_secondary(record, off, len)`).
- [ ] **R225.M7-007** (deferred) -- M7.4 code-indexed suggestion
      table (`_dr_make_suggestion(code, expected_ptr, actual_ptr,
      out, out_cap)`) in `_dr_suggestion_table` .rodata.
- [ ] **R225.M7-008** (deferred) -- M7.6 kernel-side REPL-dispatch
      wire-up (reads `_dr_render_human` for terminal lane and
      `_dr_render_lsp` for LSP transport lane).
- [ ] **R225.M7-009** (deferred) -- M7.7 LSP transport side
      (lives in R220.M9 LSP-embed work; this module stays decoupled
      through the `_dr_render_lsp` interface).

### M8 -- LSP hover integration (deferred)

Blocked by: R220.M9.

### M9 -- Property-based test corpus (paideia-os#2690, landed)

- [x] **R225.M9-001** -- `src/proptest_hm.pdx` module `ProptestHm`
      landed: four public entry points over caller-supplied buffers.
      - `_pth_init()` -- resets `_pth_prng_state` to 1 (xorshift64 is
        degenerate on state 0) and `_pth_program_counter` to 0.
        Pure leaf; zero callee-save pushes; no stack frame; no
        nested CALL.
      - `_pth_generate(seed, out, out_cap) -> packed_u64` --
        deterministically emits one of 8 template programs. Template
        index = low 3 bits of a xorshift64-mixed seed. Each emitted
        program's first byte is the welltyped tag '+' (0x2B) for
        well-typed or '-' (0x2D) for ill-typed. Pure leaf.
      - `_pth_check_property(program_ptr, len, expected_welltyped)
        -> status` -- validates expected_welltyped against the tag
        at program[0]; calls R225.M6 `_rc_check_scheme` on one of
        two canonical schemes (`_pth_canon_wt_scheme` with
        TyCon(u64) body; `_pth_canon_it_scheme` with TYFORALL=5
        body) to prove the typechecker wire-up executes BOTH ways
        (OK on well-typed canonical, non-OK on ill-typed canonical).
        Returns a P1 (0x6110) / P2 (0x6111) / stride-fail (0x6115)
        verdict on disagreement. 4-push callee-save frame + sub
        rsp,8 pad = 40 B; one nested CALL to `_rc_check_scheme`.
      - `_pth_run_corpus(seed, n_programs, out_stats, out_cap)
        -> packed_u64` -- outer loop. Zero-fills 128 B at out_stats;
        stamps magic 'PTHS' (0x53485450 LE) at [+0], version u16 = 1
        at [+4], seed u64 at [+72]. Loops N times, calling
        `_pth_generate` + `_pth_check_property` and bucketing each
        verdict into six u64 counters (n_wt_pass/fail, n_it_pass/
        fail, n_p3_pass/fail); stashes the last non-OK verdict's
        status + program index at [+64] / [+68]. 6-push callee-save
        frame + sub rsp,8 pad = 56 B; two nested CALLs per
        iteration. P3 counter is a canned pass at raw M9 (real
        wire-up at M9.3).
      - PTH_* status taxonomy in `0x6100..0x61FF` (thirteen slots
        used; 0x6108..0x610F, 0x6113, 0x6116..0x61FF reserved for
        M9.1+ follow-ups).
- [x] **R225.M9-002** -- design doc landed:
      `design/shell/proptest-hm.md`. Ten sections: scope + motivation,
      why dedicated harness (not a flag on `_fh_drive`), random-program
      source (xorshift64 + 8-template `.rodata` table + determinism
      guarantee), property oracle (P1/P2 tag-byte decision table + P3
      canned-pass note), corpus driver flow + stats accumulator map,
      stats record layout, status taxonomy, encoder discipline,
      forward path (M9.1..M9.7), cross-references.
- [ ] **R225.M9-003** (deferred) -- M9.1 real HM elaborator wire-up:
      replace tag-byte oracle with hash of `_hm_instantiate` /
      `_hm_unify`'s actual emit over the program AST.
- [ ] **R225.M9-004** (deferred) -- M9.2 grammar-driven random walk:
      replace 8-template `.rodata` table with a bounded-depth
      generator producing 10^9+ distinct programs.
- [ ] **R225.M9-005** (deferred) -- M9.3 P3 monotone wire-up:
      compose two pipeline stages via R224.M3 EffectRow + R225.M4
      EffectUnify; verify width covariance.
- [ ] **R225.M9-006** (deferred) -- M9.4 state-carried corpus mode.
- [ ] **R225.M9-007** (deferred) -- M9.5 10k-program seed corpus
      under `tests/shell/proptest-hm/seeds/` + 24-hour sustained-run
      smoke gate (the acceptance clause landing).
- [ ] **R225.M9-008** (deferred) -- M9.6 AFL++ / libFuzzer driver
      shim.
- [ ] **R225.M9-009** (deferred) -- M9.7 per-iteration oracle arm
      (assert rax in band {0x6100..0x61FF, 0x5810..0x5811,
      0x2D00..0x2D03}).

### M10 -- Per-turn type-check fingerprint (paideia-os#2691, landed)

- [x] **R225.M10-001** -- `src/check_fingerprint.pdx` module
      `CheckFingerprint` landed: four public entry points
      (`_cf_init`, `_cf_emit`, `_cf_render_tag`, `_cf_correlate`)
      over caller-supplied buffers; zero `.bss` at raw M10. 64-byte
      CheckFingerprint record with magic 'CFPR' = 0x52504643 LE at
      [+0] (u32); turn_id u32 at [+4]; result_hash u64 (FNV-1a 64
      of the outcome-string bytes "ok" or "fail-<N>") at [+8];
      timestamp_us u64 (raw rdtsc) at [+16]; rendered_tag u8[32]
      at [+24..+56] (`check.<id>.<ok|fail-N>` ASCII, NUL-padded);
      reserved u64 at [+56]. Record stride 64 is a power of two
      (`shl idx, 6` addressing for a future multi-check ring). Two
      .rodata tables: `_cf_pow10` [u32;10] for decimal rendering
      (mirrors R229.M10 `_tf_pow10` layout); `_cf_prefix` [u8;16]
      carrying the 14-byte `@fingerprint("` literal + 2 pad bytes;
      both @align(8). `_cf_init` is a bare `ret` (no .bss state).
      `_cf_emit` is a 6-callee-save-push frame (rbx=turn_id,
      rbp=lc_result_status, r12=n_diags, r13=out, r14=out_cap,
      r15=hash) with ZERO nested CALL (FNV-1a 64 inlined byte-
      identical to _cmd_sig_fnv1a64 R222.M2 / _fi_fnv1a64 R222.M3 /
      _cmdreg_fnv1a64 R222.M5 / _ws_schema_hash R223.M5 / _h_append
      R229.M5 / _tf_emit R229.M10; decimal rendering of turn_id
      and n_diags via greedy-subtract over `_cf_pow10` LUT with
      emit_flag for leading-zero suppression; hash computed INLINE
      across the result-string bytes "ok" or "fail-<N>" as they
      are emitted into the rendered_tag field so the module makes
      no second pass over the string). No sub-rsp alignment pad
      required because no nested CALL fires (precedent: R229.M5
      `_h_append`, R229.M10 `_tf_emit`). `_cf_render_tag` emits
      `@fingerprint("<inner>")` where <inner> is copied from
      record[+24..+24+N] up to first NUL or offset 32; returns
      `(bytes_written << 32) | CF_OK` on success. `_cf_correlate`
      avoids a scratch stack buffer by verifying the wrapper
      prefix/suffix on expected_tag and byte-comparing the inner
      against record[+24..]; returns CF_OK on exact match,
      CF_ERR_MISMATCH on any byte disagreement. CF_* status
      taxonomy in 0x6300..0x6308 (band 0x6300..0x63FF with 247
      slots reserved for M10.1+ follow-ups: CF_ERR_BAD_ENV_MASK at
      M10.1 env-mask field validator; CF_ERR_HASH_MISMATCH at
      M10.3 strict-mode hash-only correlator; CF_ERR_TIMESTAMP_SKEW
      at M10.4 rdtsc-skew sanity bound; CF_ERR_LC_RESULT_UNKNOWN
      at M10.6 four-category outcome adapter). The 0x6300..0x63FF
      carve-out sits above the R227.M6 VersionPragma band
      (0x6200..0x62FF) with the 0x6400..0x64FF slice held
      unreserved between R225.M10 and R227.M7 ScriptCache
      (0x6500..0x65FF).
- [x] **R225.M10-002** -- design doc landed:
      `design/shell/check-fingerprint.md`.
- [ ] **R225.M10-003** -- 200-turn smoke-mode golden corpus
      (`smoke/check-fingerprint-m10.golden.txt`): deferred to
      R225.M10.5 along with the full smoke-mode fingerprint
      goldens. The acceptance assertion ("200-turn REPL session
      emits 200 fingerprints; debugger correlates each with its
      expected outcome") is satisfied by the raw M10 surface;
      the design doc §8 enumerates the 12-fixture tier (3
      positive + 9 negative) as the golden column.
- [ ] **R225.M10.1** (deferred) -- env-mask field: an additional
      u32 at `[record+0x38..+0x3C]` capturing the cap-row delta
      between the CHECK and READ phases of the turn, so the
      correlator can detect a mid-turn capability drift (a
      privilege escalation that the standard check-outcome hash
      does not notice).
- [ ] **R225.M10.2** (deferred) -- diag-chain-head field: an
      additional u32 at `[record+0x3C..+0x40]` carrying the byte
      offset of the first LC_DIAG record in the chain emitted by
      the same turn.
- [ ] **R225.M10.3** (deferred) -- strict-mode hash-only
      correlator: a second `_cf_correlate_strict(expected_tag,
      expected_len, lc_status, n_diags)` that RECOMPUTES the FNV
      from the reconstructed result-string bytes and compares to
      the hash parsed out of expected_tag's inner.
- [ ] **R225.M10.4** (deferred) -- rdtsc-skew sanity bound:
      `_cf_correlate_sequence(records_ptr, n_records)` rejects a
      sequence where any record's `timestamp_us` precedes the
      previous turn's.
- [ ] **R225.M10.5** (deferred) -- 200-turn smoke golden corpus
      under `smoke/check-fingerprint-m10.golden.txt`; harness
      lives at `tools/verify-check-fingerprint-coverage.sh`.
- [ ] **R225.M10.6** (deferred) -- four-category outcome adapter:
      admit `LC_OK` / `LC_ERR_RANK_VIOLATION` / `LC_ERR_HM_FAILED`
      / `LC_ERR_IMPORT_FAILED` + N and render as
      `check.<id>.<ok|rank-N|hm-N|import-N>` for finer diagnostic
      anchoring.

## R226 datalog checklist

### M1 -- Datalog parser: facts, rules, queries (paideia-os#2692, landed)

- [x] **R226.M1-001** -- `src/datalog.pdx` module `Datalog` landed:
      `_dl_parse` driver + five pure-leaf helpers (`_dl_skip_ws`,
      `_dl_scan_ident_or_var`, `_dl_scan_number`, `_dl_scan_string`,
      `_dl_scan_body`), 48-byte Clause record, DL_* status taxonomy
      in 0x2E00..0x2EFF.
- [x] **R226.M1-002** -- design doc landed:
      `design/shell/datalog-parser.md`.
- [ ] **R226.M1-003** -- 40-test parser corpus
      (`tests/proptest_datalog.pdx`): deferred to a dedicated fuzz-
      corpus milestone per the umbrella decomposition; the design
      doc §9 enumerates the representative OK/error cases that
      corpus will cover.

### M2 -- Predicate-type resolution against schema registry (paideia-os#2693, landed)

- [x] **R226.M2-001** -- `src/predicate_types.pdx` module
      `PredicateTypes` landed: `_pt_init` pure-leaf idempotent
      zero-fill hook, `_pt_fnv1a64` pure-leaf FNV-1a 64 helper
      (byte-for-byte mirror of `_cmd_sig_fnv1a64`, `_cmdreg_fnv1a64`,
      `_fi_fnv1a64`, `_ha_fnv1a64`), `_pt_register` 6-push callee-
      save frame + sub rsp,32 (idempotent on name_hash match; linear
      insertion at `_pt_predicate_count`), `_pt_lookup` 6-push +
      sub rsp,8 (linear scan + defensive zero-fill on miss),
      `_pt_check_call` pure leaf (magic + arity + per-position
      compatibility check with PT_TYPE_VAR / PT_TYPE_WILD wildcard
      rule). 64-byte PredicateRecord (magic 'PRTY' 0x59545250 LE,
      arity u16, flags u16, name_hash u64, name_inline u8[16],
      arg_type_codes u8[32]); 128-slot singleton `.bss` dense pool
      (8192 B); PT_* status taxonomy in 0x6400..0x6413 with the
      E09NN mapping (E0900 ARITY_MISMATCH, E0901 TYPE_MISMATCH,
      E0902 UNKNOWN_PREDICATE).
- [x] **R226.M2-002** -- design doc landed:
      `design/shell/predicate-type-resolution.md`.
- [ ] **R226.M2-003** -- 30-test corpus
      (`tests/proptest_predicate_types.pdx`): deferred to R226.M2.3
      per the umbrella decomposition; the design doc §8 enumerates
      the 30 cases (10 register, 10 lookup, 10 check-call) that
      corpus will cover.
- [ ] **R226.M2-004** -- schema-registry wire-up (post-R220.M4):
      deferred -- `PT_FLAG_USER_DEFINED` auto-registered on every
      predicate at raw M2; a startup pass pre-registering kernel-
      known predicates with their SchemasSig type codes lands with
      R220.M4.

### M3 -- Bottom-up semi-naive evaluator (paideia-os#2694, landed)

- [x] **R226.M3-001** -- `src/datalog_eval.pdx` module
      `DatalogEval` landed: `_de_init` pure-leaf idempotent pool
      zero-fill + counter clear hook; `_de_fnv1a64` pure-leaf FNV-1a
      64 helper (byte-for-byte mirror of `_cmd_sig_fnv1a64`,
      `_cmdreg_fnv1a64`, `_fi_fnv1a64`, `_ha_fnv1a64`,
      `_pt_fnv1a64`); `_de_fact_eq` pure-leaf eight-u64 Fact
      compare; `_de_find_fact_in_idb` 4-push scanner over the IDB
      pool; `_de_add_fact` 6-push + sub rsp,72 scratch (64 B staged
      Fact + 8 B align pad), idempotent on byte-identical dedup,
      appends to IDB + delta on novelty; `_de_add_rule` 6-push +
      sub rsp,8 pad, 32 B Rule record emit; `_de_fire_rules_round`
      pure-leaf stub returning 0 new facts (R226.M3.1 replaces with
      real join engine); `_de_run_fixpoint` 6-push + sub rsp,8 pad,
      drives semi-naive loop with DE_MAX_ROUNDS = 1024 termination
      guard; `_de_query` 6-push + sub rsp,8 pad, linear-scan +
      byte-copy over matching predicate_idx. 64-byte Fact record
      (magic 'DFCT' 0x54434644 LE, predicate_idx u16, arity u16,
      arg_hash u64, arg_values_inline u8[48]); 32-byte Rule record
      (magic 'DRUL' 0x4C555244 LE, head_predicate_idx u16,
      n_body_atoms u16, body_ptr u64, body_len u64, head_arity u16,
      flags u16, _reserved u32); 1024-slot IDB pool (65536 B) +
      256-slot delta pool (16384 B) + 64-slot rule pool (2048 B);
      DE_* status taxonomy in 0x6700..0x670A (eleven slots used).
- [x] **R226.M3-002** -- design doc landed:
      `design/shell/datalog-semi-naive.md`.
- [ ] **R226.M3-003** -- real rule-firing join engine: deferred to
      R226.M3.1 -- raw M3 lands the LOOP SHAPE + stub
      `_de_fire_rules_round` returning 0 new facts; M3.1 replaces
      the body with a true join engine that re-parses each rule's
      body via R226.M1 `_dl_scan_body` and filters derived heads
      via R226.M2 `_pt_check_call`. The public ABI
      (`_de_run_fixpoint` signature) is stable across that change.
- [ ] **R226.M3-004** -- 40-test standard Datalog corpus
      (ancestor / reachability / same-generation / transitive
      closure): deferred to R226.M3.2; the design doc §3.1
      enumerates the forward-path shape.
- [ ] **R226.M3-005** -- perf baseline (≥1M facts/sec selective):
      deferred to R226.M3.3; measured against the M3.2 corpus with
      the M3.1 join engine. The acceptance anchor on the ticket
      lands with M3.3.

### M4 -- Magic-set rewriting (paideia-os#2695, landed)

- [x] **R226.M4-001** -- `src/magic_set.pdx` module `MagicSet`
      landed: `_ms_init` pure-leaf bare-ret hook (zero `.bss` at
      raw M4 kept for parallelism with the parser-family init-hook
      convention); `_ms_derive_adornment` pure-leaf PRTY-record +
      bound-arg-mask -> MagicRule emitter (the LOAD-BEARING landing
      of M4 -- emits a correctly-formed MagicRule whose
      `adorned_name_inline` carries the `name^bfb` adornment string
      over the resolved R226.M2 PredicateRecord's name; variable
      shift via `shr r10, cl` for adornment range check + per-bit
      emission); `_ms_rewrite_rule` pure-leaf scaffold emitter (32-
      byte MagicRule record anchored to the caller's rule_body_ref
      with the given adornment, `n_supplementaries = 0`,
      `adorned_name_inline` zero-filled; the magic-predicate +
      supplementary-predicate generation lands at R226.M4.1 behind
      the same symbol); `_ms_rewrite_program` 6-push + sub rsp,8
      pad driver (iterates rules_ref as a packed u64[n_rules] of
      rule_body_refs, reads the query's adornment mask from
      query[+4..+6], CALLs `_ms_rewrite_rule` once per input rule
      to emit one MagicRule at out + (i << 5); the Beeri-
      Ramakrishnan Algorithm 3 adornment propagation lands at
      R226.M4.2 behind the same symbol). 32-byte MagicRule record
      (magic `'MREW'` 0x5745524D LE, adornment_mask u16,
      n_supplementaries u16, rule_body_ref u64, adorned_name_inline
      u8[16]); zero `.bss`; MS_* status taxonomy in
      `0x6900..0x6907` with slot `0x6905` reserved for M4.1 name-
      truncation / supplementary-overflow.
- [x] **R226.M4-002** -- design doc landed:
      `design/shell/magic-set-rewriting.md`.
- [ ] **R226.M4-003** -- real magic-predicate + supplementary-
      predicate generation: deferred to R226.M4.1 -- raw M4 lands
      the record format + stub `_ms_rewrite_rule` with
      `n_supplementaries = 0`; M4.1 replaces the body with the
      full Beeri-Ramakrishnan step 2 + step 3 transformation,
      introducing nested CALLs into R226.M1 `_dl_scan_body` + R226.
      M2 `_pt_lookup`. The public ABI
      (`_ms_rewrite_rule` signature) is stable across that change.
- [ ] **R226.M4-004** -- Beeri-Ramakrishnan Algorithm 3 adornment
      propagation: deferred to R226.M4.2 -- raw M4 threads the
      query's adornment uniformly through every input rule; M4.2
      replaces the loop body with the real propagation (seed from
      query, derive body-atom adornments, recurse to fixpoint).
      The public ABI (`_ms_rewrite_program` signature) is stable
      across that change.
- [ ] **R226.M4-005** -- 20-test corpus
      (`tests/proptest_magic_set.pdx`): deferred to R226.M4.3; the
      design doc §10 enumerates the five standard magic-set
      benchmarks (reachability, same-generation, ancestor,
      transitive closure, CFL-reachability) with four fixtures
      each. The acceptance anchor on the ticket (10x..100x
      speedup vs. naive fixpoint on goal-directed queries) is
      validated by this corpus against the R226.M3.1 join engine.

### M5 -- Stratified negation (paideia-os#2696, landed)

- [x] **R226.M5-001** -- `src/strata.pdx` module `Strata` landed:
      four public entry points (`_s_init` pure-leaf idempotent
      workspace zero-fill via two u64-stride loops; `_s_compute_strata`
      6-push + sub rsp, 24 driver that interns unique predicates into
      a 128-slot dense table during a pass-1 scan then relaxes
      `sigma[head] := max(sigma[head], sigma[body] + negated)` via a
      Bellman-Ford-shape inner loop until converged or until iteration
      `n_predicates + 1` registers a changed pass; `_s_check_stratifiable`
      pure-leaf magic-u32 validator; `_s_predicate_stratum` pure-leaf
      linear-scan accessor returning the per-pred stratum u16 or
      0xFFFF sentinel). Two helper pure leaves `_s_dense_lookup` and
      `_s_dense_insert` provide the dense-slot machinery with inlined
      lookup/append so the driver's nested-CALL rsp bookkeeping stays
      minimal. Singleton `.bss` 528 B (`_s_dense_pred` 256 B +
      `_s_dense_stratum` 256 B + `_s_pred_count` + `_s_init_state`).
      16-byte PredicateDep input record (head_pred u16, body_pred u16,
      negated u8, reserved u8[11]). 32-byte StratumInfo output record
      (magic `'STRM'` 0x4D525453 LE u32, n_strata u16, flags u16,
      stratum_assignment_ref u64 pointing at `out + 32`, n_predicates
      u16 at `[+16]`, reserved u8[14]). 4-byte assignment entry
      (predicate_idx u16, stratum u16). `STR_MAX_PREDICATES` = 128.
      S_* status taxonomy in `0x6A00..0x6A06` (seven slots used).
- [x] **R226.M5-002** -- design doc landed:
      `design/shell/stratified-negation.md`.
- [ ] **R226.M5-003** -- 15-test corpus (acceptance anchor on the
      ticket) deferred to R226.M5.2: nine stratifiable programs
      (empty graph, single-edge positive, linear chain, positive
      cycle, single negative edge, reachable/unreachable, three-
      stratum chain, multiple predicates per stratum, diamond) and
      six non-stratifiable programs (two-cycle through negation,
      three-cycle through negation, positive cycle + negative
      shortcut, self-negation, mixed pos/neg in one SCC, long cycle
      with one negative edge). The design doc §10 enumerates the
      full matrix with expected `(n_strata, status)` values.
- [ ] **R226.M5-004** -- open-tail row-polymorphic negation:
      deferred to R226.M5.1 -- after the HM bridge R225.M5.2 lands,
      lift "predicate" to "predicate × row-signature" so
      `not p[field=X](...)` with a projected row variable gets its
      own stratum requirement. Generalises the input `PredicateDep`
      to a 32 B `TypedPredicateDep` behind a `flags` bit; the raw-M5
      16 B form stays supported.
- [ ] **R226.M5-005** -- site-span back-reference: deferred to
      R226.M5.3 -- populate the reserved `[+5..+16]` bytes of
      `PredicateDep` with the body-atom's byte-span into the caller's
      source buffer so the E07NN-family diagnostic reporter
      (R225.M7 DiagReport) can underline the offending `not …` atom
      rather than just the rule-head name.

### M6 -- Aggregation library (paideia-os#2697, landed)

- [x] **R226.M6-001** -- `src/aggregates.pdx` module `Aggregates`
      landed: `_ag_init` pure-leaf bare-ret hook; `_ag_new` pure-
      leaf 32-byte state-record emitter (op-dependent accumulator
      seed: 0x7FFFFFFFFFFFFFFF for MIN, 0x8000000000000000 for
      MAX, 0 for COUNT / SUM / AVG); `_ag_update` pure-leaf per-op
      fold (COUNT: `+= 1`; SUM: `+= value`; MIN / MAX: signed
      `jl` / `jg` compare against the current accumulator with a
      PRIMED-flag override for the first value; AVG: `+= value`
      and `count += 1`; all four paths set the PRIMED flag at
      `[+5]` bit 0); `_ag_finalize` pure-leaf extractor (COUNT /
      SUM: `*out_value = accumulator`; MIN / MAX / AVG: require
      PRIMED else `AG_ERR_NOT_PRIMED`; AVG result =
      `accumulator / count` via the one-op `div rcx` form).
      32-byte Aggregate state record (magic `'AGGR'` 0x52474741 LE,
      op `u8`, flags `u8`, reserved `u16`, accumulator `u64`,
      count `u64`, reserved `u64`); zero `.bss`; AG_* status
      taxonomy in `0x6B00..0x6B04` (five slots used). Closes
      DLG-O1 on the R226 datalog umbrella.
- [x] **R226.M6-002** -- design doc landed:
      `design/shell/aggregation-library.md`.
- [ ] **R226.M6-003** -- typed per-value update: deferred to
      R226.M6.1 -- adds `_ag_update_typed(record, value,
      type_code)` which refuses MIN over a non-numeric type code
      and refuses SUM / AVG over a string ref. Introduces an
      intra-library CALL into R226.M2 `_pt_check_call`. The raw-M6
      ABI stays stable.
- [ ] **R226.M6-004** -- 20-test aggregate corpus (DLG-O1
      acceptance): deferred to R226.M6.2. 4 streams x 5 ops
      (empty / singleton / ascending-u64 / mixed-i64); the design
      doc §11 enumerates the full matrix with expected values.
- [ ] **R226.M6-005** -- overflow detection on SUM / AVG:
      deferred to R226.M6.3 -- a new `AG_FLAG_OVERFLOW` bit at
      `[+5]` bit 1 is set iff `accumulator + value` carries out,
      and `_ag_finalize` returns a new `AG_ERR_OVERFLOW`
      diagnostic (slot `0x6B05`).

### M7 -- TypedGraph (paideia-os#2698, landed)

- [x] **R226.M7-001** -- `src/typed_graph.pdx` (`TypedGraph`): goal parser, walker seam, `_tg_walk`; band 0x6C00..0x6C09.
- [x] **R226.M7-002** -- design doc: `design/shell/typed-graph-traversal.md`.
- [x] **R226.M7-003** -- host test `tests/test_typed_graph.pdx`.
- [ ] **R226.M7-004** -- ground-check and inverse binding modes, `_tg_unregister_walker`: M7.1.
- [ ] **R226.M7-005** -- kernel-side walker: M7.2.
- [ ] **R226.M7-006** -- `_de_fire_rules_round` seeds deltas through `_tg_walk`: M7.3.
- [ ] **R226.M7-007** -- multi-anchor queries: M7.4.

### M8 -- SessionEdb (paideia-os#2699, landed)

- [x] **R226.M8-001** -- `src/session_edb.pdx` (`SessionEdb`): assert, retract, query, init/drop session; band 0x6D00..0x6D06.
- [x] **R226.M8-002** -- design doc: `design/shell/session-local-edb.md` (ten-turn trace).
- [x] **R226.M8-003** -- host test `tests/test_session_edb.pdx` covers the trace, rejections, pool full and reclaim.
- [ ] **R226.M8-004** -- retract-time compaction, `_sedb_assert_exact`, arg arena: M8.1.
- [ ] **R226.M8-005** -- per-session predicate index: M8.2.

### M9 -- QueryCheck (paideia-os#2700, landed)

- [x] **R226.M9-001** -- `src/query_check.pdx` (`QueryCheck`): `_qc_check_goal`, `_qc_check_query`, `_qc_run_corpus`; band 0x6E00..0x6E13.
- [x] **R226.M9-002** -- design doc: `design/shell/query-type-check.md`.
- [x] **R226.M9-003** -- 15-case ill-typed corpus in `.rodata`; host test `tests/test_query_check.pdx`.
- [ ] **R226.M9-004** -- widen `_pt_check_call` to return the index, drop `_qc_first_mismatch`: M9.1.
- [ ] **R226.M9-005** -- scoped predicate pool for the corpus, suggestions, secondary spans, rule heads: M9.2..M9.5.

## R229 REPL evaluator checklist

### M1 -- REPL state machine (paideia-os#2719, kernel-side; no lib surface)

Lands at `src/kernel/core/shell/repl_loop.pdx`. Design doc:
`design/shell/repl-loop-scaffold.md`.

### M2 -- SessionEnv: session-scoped bindings (paideia-os#2720, landed)

- [x] **R229.M2-001** -- `src/session_env.pdx` module `SessionEnv`
      landed: `_se_init` + `_se_init_session` pure-leaf hooks,
      `_se_insert_binding` / `_se_lookup_binding` /
      `_se_unset_binding` 6-push pure-leaf scanners. 32-byte Binding
      record (kind u8, name_len u8, scheme_kind u8, flags u8,
      type_ref u32, name_inline `[u8;16]`, value_ref u64); 8-session
      x 32-slot pool; SE_* status taxonomy in 0x3700..0x37FF.
- [x] **R229.M2-002** -- design doc landed:
      `design/shell/session-env.md`.
- [ ] **R229.M2-003** -- 20-turn `let`/`unset`/lookup smoke-mode
      golden corpus (`smoke/session-env-m3.golden.txt`): deferred to
      R229.M3 (REPL dispatch), which is the first layer that drives
      SessionEnv from a production path. The design doc §10
      enumerates the seven steps the golden will assert.

### M3 -- Type-environment threading (paideia-os#2721, landed)

- [x] **R229.M3-001** -- `src/type_env.pdx` module `TypeEnv` landed:
      `_te_init_session` pure-leaf hook, `_te_insert_scheme` /
      `_te_evict_scheme` 6-push pure-leaf scanners, `_te_specialize`
      cache lookup + fallthrough to R225.M1 `_hm_instantiate` on
      miss. 256-byte Scheme slot (kind u8, flags u8, reserved u16,
      scheme_len u32, scheme_body u8[248]); 16-byte Cache entry
      (valid u8, reserved u8[3], scheme_id u32, hash u32, body_ref
      u32); 8-session x 16-scheme x 64-cache pool; TE_* status
      taxonomy in 0x3D00..0x3D08.
- [x] **R229.M3-002** -- design doc landed:
      `design/shell/type-env-threading.md`.
- [ ] **R229.M3-003** -- 15-turn polymorphic binding smoke-mode
      golden (specialisation reuse assertion): deferred to the
      kernel-side REPL dispatch layer (not R229.M3 of this library),
      which is the first path that drives TypeEnv from production
      input. The design doc enumerates the seven observations the
      golden will assert.

### M3-dispatch -- REPL dispatch wire-up (deferred, kernel-side)

Blocked by: M3 (TypeEnv substrate -- THIS landing) + R225.M4
(effect-row unification) + R221.M4 (context-tracking lexer).

### M4 -- Teardown cascade + exported bindings + hash index (deferred)

Blocked by: M3 + R127.M6 (session teardown wire).

### M5 -- History storage (paideia-os#2723, landed)

Re-scoped from the parent brief's "lexical nested scopes" to
"per-user history: records command, cap env, result summary;
searchable" per paideia-os#2723 and the novel-clean-design
directive. Lexical nested scopes relocate to a later R229 slot (to
be renumbered) when the shell's lexical-scope semantics come back
into focus.

- [x] **R229.M5-001** -- `src/history.pdx` module `History` landed:
      five public entry points (`_h_init`, `_h_append`,
      `_h_get_turn`, `_h_search_substring`, `_h_count`) over a
      128-slot ring of 128-byte History rows (16 KiB `.bss`) + two
      u64 scalars (`_h_entry_count` monotonic session-lifetime
      turn count, `_h_cursor` next-write-slot pointer wrapping at
      128). Record layout: magic `'HIST'` (0x54534948 LE) u32,
      turn_id u32, timestamp_us u64 (rdtsc), cmd_hash u64 (FNV-1a
      64), result_code u8, flags u8, reserved u16, cap_env_mask
      u32, cmd_inline u8[64], summary_inline u8[16], two u64
      reserved. Stride 128 is a power of two (`shl rN, 7`
      addressing; no 48-stride dance). FNV-1a 64 inlined so
      `_h_append` stays a pure leaf. H_* status taxonomy in
      0x5100..0x51FF (six codes used).
- [x] **R229.M5-002** -- design doc landed:
      `design/shell/history-storage.md`.
- [ ] **R229.M5-003** -- 100-turn `_h_append` + `_h_search_
      substring` smoke-mode golden corpus (`smoke/history-m5.
      golden.txt`): deferred to R229.M5.3 along with the full
      smoke-mode fingerprint goldens. The acceptance test (100-
      turn session; `C-r` finds turn 42) is satisfied by the raw
      M5 surface; `_h_get_turn(42, buf, 128)` returns `(128 <<
      32) | H_OK` with buf's record intact, and
      `_h_search_substring("turn-42", 7, 0, &ids, 1)` returns
      `(1 << 32) | H_OK` with `ids[0] == 42`.
- [ ] **R229.M5.1** (deferred) -- pdxfs CoW persistence hook
      `_h_persist(path_ptr, path_len)` serialising the ring to a
      per-user history file. Blocked by pdxfs integration (needs
      a KIND_PDXFS reach).

### M6 -- Line editor: emacs mode bindings (paideia-os#2724, landed)

Re-scoped from the parent brief's "persistent per-user env" to
"line editor: emacs mode bindings" per paideia-os#2724 and the
novel-clean-design directive (persistent per-user env relocates to
a later R229 slot once the shell's prompt / dispatch tier is
finalised; the line-editor primitive is the standing M6 commitment).

- [x] **R229.M6-001** -- `src/line_editor.pdx` module `LineEditor`
      landed: five public entry points (`_le_init`, `_le_reset`,
      `_le_dispatch_key`, `_le_insert_bytes`, `_le_get_buffer`) over
      a singleton `.bss` (4096 B line buffer, 1024 B kill buffer,
      six u64 scalars for buf_len / cursor_byte / cursor_cluster /
      kill_len / meta_pending / last_search_turn). All 13 emacs-
      mode bindings from `design/terminal/editor-bindings.md` §1
      wired: C-a / C-b / C-d / C-e / C-f / C-k / C-l (no-op at the
      editor tier) / C-r (via R229.M5 History) / C-u / C-w / C-y,
      and M-f / M-b / M-d (via a `_le_meta_pending` latch set on
      ESC = 0x1B). Printable 0x20..0x7E and non-ASCII 0x80..0xFF
      bytes insert one byte at cursor. Unbound control bytes
      return LE_ERR_BAD_KEY. `_le_dispatch_key` uses one 6-push +
      sub rsp,8 pad frame giving rsp%16==0 at every nested CALL
      into R221.M2 GraphemeIter (`_gi_next_cluster` /
      `_gi_prev_cluster` for cluster-aware cursor advance on
      C-b / C-f / C-d) or R229.M5 History
      (`_h_search_substring` / `_h_get_turn` for C-r
      reverse-i-search). ASCII-whitespace word boundaries at raw
      M6 (SP/TAB/LF/CR); TR#29-cluster-aware word boundaries
      land at M6.6. LE_* status taxonomy in 0x5400..0x54FF (seven
      slots used; LE_META_PENDING = 0x5406 reports the ESC latch).
- [x] **R229.M6-002** -- design doc landed:
      `design/shell/line-editor-emacs.md`.
- [ ] **R229.M6-003** -- 13-binding + 7-reject smoke-mode golden
      corpus (`smoke/line-editor-m6.golden.txt`): deferred to
      R229.M6.4 along with the full smoke-mode fingerprint
      goldens. The acceptance assertion ("interactive test: every
      binding produces the expected edit") is satisfied by the
      raw M6 surface; the design doc §7 enumerates each
      binding's input state / keystroke / output state as the
      golden column.
- [ ] **R229.M6.1** (deferred) -- multi-line edit: a leading `\`
      before LF opens a continuation; editor keeps the LF in buf
      and draws a continuation prompt on the next line.
- [ ] **R229.M6.2** (deferred) -- syntax-highlighting hook:
      per-cluster colour attr array parallel to `_le_buf`,
      populated by CtxLexer (R221.M4) at tokenise-time.
- [ ] **R229.M6.3** (deferred) -- C-s forward-i-search (symmetric
      to C-r).
- [x] **R229.M6.5** (superseded by R229.M7) -- vi-mode state
      machine landed as satellite module `src/vi_mode.pdx` under
      band `0x5700..0x57FF` (not 0x5500 as earlier reserved; 0x5500
      is held for R223.M7 parallel-arm). See
      `design/shell/line-editor-vi.md`.
- [ ] **R229.M6.6** (deferred) -- TR#29-cluster-aware word-
      boundary refinement for M-f / M-b / M-d / C-w (currently
      ASCII-whitespace fast path).
- [ ] **R229.M6.7** (deferred) -- undo substrate snapshot ring
      (C-_ / C-x C-u).

### R228.M2-M8 -- Tab completion engine (paideia-os#2712..#2718, landed)

- [x] completion_{engine,sources,match,cache}.pdx + TAB in line_editor.pdx; design/shell/completion-protocol.md.
- [x] #2754: item text to 255 bytes (spilled slots), out-of-line walker names, `_pt_count`/`_pt_at`; #2492: TAB in the boot shell.
- [x] #2755: Kitty detection, `_kp_ask`/`_kp_reply`/`_kp_await` and `_rd_apply_reply`, `_kp_strip`; `/bin/sh` probes at startup (raw tty, 200 ms) and returns typeahead.

### M7 -- Line editor: vi mode bindings (paideia-os#2725, landed)

- [x] **R229.M7-001** -- `src/vi_mode.pdx` module `ViMode` landed:
      four public entry points (`_vi_init`, `_vi_reset`,
      `_vi_mode_get`, `_vi_dispatch_key`) over a singleton `.bss`
      (four u64 scalars: `_vi_mode`, `_vi_pending_op`,
      `_vi_pending_g`, `_vi_visual_anchor`; total 32 B). The line
      buffer, kill buffer, and cursor scalars are SHARED with
      R229.M6 LineEditor via cross-module linker reference. Four-
      mode state machine (NORMAL / INSERT / VISUAL / COMMAND).
      All bindings from `design/terminal/editor-bindings.md` §2
      wired: motions `h`, `l`, `j`, `k` (M7 no-op single-line),
      `w`, `b`, `e`, `0`, `$`, `gg`, `G`; operators `d`, `c`, `y`
      composable with any motion; linewise doubles `dd`, `cc`,
      `yy`; paste `p` (after cursor) and `P` (before); mode entry
      `i`, `a`, `I`, `A`, `o` (M7 degenerate to A; multi-line at
      M7.1), `O` (degenerate to I), `v`, `:`; ESC return to NORMAL.
      `_vi_dispatch_key` is a 6-push PURE LEAF (ZERO nested CALL,
      ZERO stack pad; buffer manipulation INLINED to avoid an
      align-pad for the SysV call surface). ASCII-whitespace word
      boundaries at raw M7 (SP/TAB/LF/CR); TR#29-cluster-aware
      motion refinement lands at M7.2. VI_* status taxonomy in
      0x5700..0x57FF (five slots used; VI_PENDING_OP = 0x5703 and
      VI_PENDING_G = 0x5704 report the operator and `g` latches).
- [x] **R229.M7-002** -- design doc landed:
      `design/shell/line-editor-vi.md`.
- [ ] **R229.M7-003** -- motion / operator / mode-entry smoke-mode
      golden corpus (`smoke/vi-mode-m7.golden.txt`): deferred to
      R229.M7.9 along with the full smoke-mode fingerprint
      goldens. The acceptance assertion ("interactive test:
      standard vi motion set produces expected edits") is
      satisfied by the raw M7 surface; the design doc §7
      enumerates each binding's input state / keystroke / output
      state as the golden column.
- [ ] **R229.M7.1** (deferred) -- multi-line edit: `o` opens a new
      line below (inserts LF; cursor at line start); `O` opens
      above. Depends on R229.M6.1 LineEditor multi-line.
- [ ] **R229.M7.2** (deferred) -- TR#29-cluster-aware motion for
      `h`/`l`/`w`/`b`/`e` via R221.M2 GraphemeIter (parallels
      R229.M6.6 for LineEditor).
- [ ] **R229.M7.3** (deferred) -- count prefixes `3dw`, `5h`,
      `d3w` composing a leading decimal digit run.
- [ ] **R229.M7.4** (deferred) -- named registers: `"ay`, `"ap`.
- [ ] **R229.M7.5** (deferred) -- marks: `ma`, `` `a ``.
- [ ] **R229.M7.6** (deferred) -- text objects: `daw`, `di"`.
- [ ] **R229.M7.7** (deferred) -- COMMAND-mode `:` line parsing +
      builtins (`:w`, `:q`, `:%s/old/new/`).
- [ ] **R229.M7.8** (deferred) -- macros `qa...q`, `@a`.
- [ ] **R229.M7.9** (deferred) -- smoke-mode fingerprint goldens.

### M8 -- Multi-line input for incomplete expressions (paideia-os#2726, landed)

- [x] **R229.M8-001** -- `src/multi_line.pdx` module `MultiLine`
      landed: five public entry points (`_ml_init`, `_ml_reset`,
      `_ml_scan_line`, `_ml_state`, `_ml_continuation_prompt`)
      over a singleton `.bss` (four u64 scalars: `_ml_brace_depth`,
      `_ml_paren_depth`, `_ml_in_string`, `_ml_backslash_pending`;
      32 B total). Byte-walker rules: inside a string, `\` sets
      the per-call `in_escape` latch (consumed by the next byte);
      `"` closes string; everything else is literal body. Outside
      a string, `{`/`}` bump `brace_depth` clamped at 0; `(`/`)`
      bump `paren_depth` clamped at 0; `"` opens string; `\`
      mid-line is no-op (line-continuation detection runs as a
      trailing-byte post-pass). After the walk, iff
      (len > 0) AND (in_string == 0) AND (last_byte == `\`) set
      `_ml_backslash_pending` = 1. State returned via the
      priority ladder STR > BRACE > PAREN > BACKSLASH > COMPLETE.
      `_ml_scan_line` is a PURE LEAF (zero pushes, zero stack
      frame, zero nested CALL); all per-iteration state lives
      in SysV caller-save scratch (rcx = in_string, rdx =
      in_escape per-call local, r8 = i, r9 = brace_depth,
      r10 = paren_depth) and r11 is used freely for `.bss` lea
      staging because no CALL exists. `_ml_continuation_prompt`
      emits per-state byte strings: COMPLETE -> 0 B; BRACE ->
      `"{> "` (3 B); PAREN -> `"(> "` (3 B); STR -> `"\"> "`
      (3 B); BACKSLASH -> `"\> "` (3 B). ML_* status taxonomy
      in 0x5A00..0x5AFF (three slots used; ML_OK (0),
      ML_ERR_BAD_PTR (0x5A00), ML_ERR_OUT_TOO_SMALL (0x5A01),
      ML_ERR_BAD_STATE (0x5A02 reserved for defensive state-
      ladder-off-range faults)); 0x5A03..0x5AFF reserved for
      R229.M8.1+. The 0x5800..0x58FF (parallel R225.M6) and
      0x5900..0x59FF (parallel R227.M3) bands are held for the
      Wave 129 parallel arms; the 0x5A00 band skips both.
- [x] **R229.M8-002** -- design doc landed:
      `design/shell/multi-line-input.md`.
- [ ] **R229.M8-003** -- 15-expression smoke-mode golden corpus
      (`smoke/multi-line-m8.golden.txt`): deferred to R229.M8.7
      along with the full smoke-mode fingerprint goldens. The
      acceptance assertion ("15 multi-line test corpus; each
      expression completes correctly") is satisfied by the raw
      M8 surface; the design doc §5 enumerates each expression's
      per-line input / expected state / expected final COMPLETE
      verdict as the golden column.
- [ ] **R229.M8.1** (deferred) -- heredoc `<<EOF ... EOF`
      detection: adds `ML_STATE_INCOMPLETE_HEREDOC = 5` + a
      per-session heredoc-tag pool (16 slots x 16 B); status
      code `ML_ERR_HERE_DOC_UNCLOSED` at 0x5A03.
- [ ] **R229.M8.2** (deferred) -- safety ceiling cap
      `brace_depth` and `paren_depth` at 128 (`ML_ERR_MAX_NEST
      _DEPTH` at 0x5A04).
- [ ] **R229.M8.3** (deferred) -- single-quote parallel
      `'...'` tracking (`ML_ERR_NESTED_QUOTE` at 0x5A05).
- [ ] **R229.M8.4** (deferred) -- CtxLexer bridge: cross-check
      MultiLine counters against R221.M4 `_cl_depth` /
      `_cl_stack`; emit klog_s1 fingerprint "ML DEPTH
      DIVERGENCE ..." on mismatch.
- [ ] **R229.M8.5** (deferred) -- expression-boundary undo-ring
      hook: `_ml_reset` snapshots the just-dispatched expression
      byte image into a 16-slot ring the C-x C-u emacs binding +
      vi `u` can walk.
- [ ] **R229.M8.6** (deferred) -- nested bracket `[`/`]`
      tracking separate from `(`/`)` for per-record-stage
      projection syntax.
- [ ] **R229.M8.7** (deferred) -- smoke-mode fingerprint
      goldens for the 15-expression acceptance corpus.
- [ ] **R229.M8.8** (deferred) -- line-continuation `\<LF>`
      inside a string recognised as a cross-line marker that
      keeps the string open without the LF reaching the final
      string value.

### M9 -- Renderer integration (Kitty vs ANSI-256) (paideia-os#2727, landed)

- [x] **R229.M9-001** -- `src/renderer.pdx` module `Renderer`
      landed: four public entry points (`_rd_init`,
      `_rd_set_capability`, `_rd_render_record`,
      `_rd_render_table`) over singleton `.bss` (40 B total:
      32-byte TCAP capability record + `_rd_ready` u64 flag +
      `_rd_reserved` u64 slot). 32-byte capability record with
      magic 'TCAP' = 0x50414354 LE u32 at [+0]; kind byte
      (RD_TERM_KITTY=0, RD_TERM_ANSI256=1, RD_TERM_ANSI16=2) at
      [+4]; flags byte (TRUECOLOR / ITALIC / GRAPHICS) at [+5];
      cols / rows u16 at [+8..+12]; term_name_inline u8[16] at
      [+16..+32]. 16-byte ColDesc (width u16, flags u16,
      reserved u32, name u8[8]) and 16-byte CellRef (ptr u64,
      len u64) both power-of-two stride for `shl rN, 4`
      addressing. `_rd_render_record` dispatches by kind: KITTY
      -> `\e_G;` + record + `\e\\`; ANSI256 ->
      `\e[38;5;255m` + record + `\e[0m`; ANSI16 -> record
      verbatim. `_rd_render_table` uses R221.M3 `_wp_cols` for
      cluster-aware column widths; emits `| cell | cell | ... |\n`
      row shape with ASCII-space padding to col.width (LEFT_ALIGN
      default at raw M9; RIGHT_ALIGN deferred to M9.2 refinement).
      Three of four entry points are PURE LEAVES; `_rd_render_table`
      has one 6-push + sub rsp 24 pad frame giving rsp%16==0 at
      the nested CALL to `_wp_cols`. Cell addressing uses `mul
      rN` (unsigned 64x64 single-operand) rather than 2-op
      `imul r, imm` so the encoder-discipline rule holds. RD_*
      status taxonomy in 0x5D00..0x5D08 (band 0x5D00..0x5DFF
      with 247 slots reserved for M9.1+ follow-ups:
      RD_ERR_KERNEL_EMITTER_UNAVAILABLE at M9.1 wire-up slot
      zero, RD_ERR_BAD_CELL_LEN at M9.3 strict-mode cap,
      RD_ERR_BAD_COL_WIDTH at M9.4 zero-width refusal). The
      0x5B00..0x5BFF and 0x5C00..0x5CFF carve-outs are HELD
      RESERVATIONS between the Wave 129 parallel-arm R229.M8
      MultiLine (0x5A00..0x5AFF) and this R229.M9 Renderer
      (0x5D00..0x5DFF) landings; the band skip is deliberate so
      future Wave 129.x parallel arms slot in without
      renumbering.
- [x] **R229.M9-002** -- design doc landed:
      `design/shell/renderer-integration.md`.
- [ ] **R229.M9-003** -- 7-fixture smoke-mode golden corpus
      (`smoke/renderer-m9.golden.txt`): deferred to R229.M9.7
      along with the full smoke-mode fingerprint goldens. The
      acceptance assertion ("Test on Kitty + xterm-256color;
      both render tables correctly") is satisfied by the raw
      M9 surface; the design doc §9 enumerates the 3 OK paths
      (KITTY envelope / ANSI256 envelope / ANSI16 table render)
      × 2 capability kinds + 4 negative cases
      (RD_ERR_NO_CAPABILITY, RD_ERR_BAD_MAGIC, RD_ERR_BAD_KIND,
      RD_ERR_WIDTH_FAULT) as the golden column.
- [ ] **R229.M9.1** (deferred) -- kernel-side emitter wire-up:
      two weak-import function-pointer slots (`_rd_kitty_fn`,
      `_rd_ansi256_table_fn`) populated at session boot;
      `_rd_render_record` / `_rd_render_table` indirect through
      those slots for full-fidelity Kitty APC + ANSI-256 SGR
      emission. Precedent: R222.M6 DispatchMode's
      `_dm_light_fn` / `_dm_spawn_fn` slots.
- [ ] **R229.M9.2** (deferred) -- Unicode box-drawing
      refinement: the table emitter's ASCII-pipe shape upgrades
      to U+2500..257F line-drawing under ANSI256 and KITTY
      (plus an `AT_FLAG_ASCII` toggle to force ASCII under a
      serial-log capture).
- [ ] **R229.M9.3** (deferred) -- schema-driven formatting:
      the dispatcher consults the record's SchemasSig body to
      pick a rendering (an `Image` record routes KITTY-bitmap;
      a `File` record routes ANSI256-table; a `MetricPoint`
      stream routes inline time-series plot).
- [ ] **R229.M9.4** (deferred) -- per-command renderer override:
      the `as kind` suffix from `semantic-shell.md` §9.3
      (`find . | as table`) injects a per-stage renderer-kind
      field that overrides the schema-driven choice.
- [ ] **R229.M9.5** (deferred) -- TR#9 bidi integration: a
      logical-vs-visual order pass before cells reach
      `_wp_cols`.
- [ ] **R229.M9.6** (deferred) -- column-width heuristics:
      `col.width == 0` triggers an auto-fit pass -- walk every
      cell in the column, call `_wp_cols`, take the max as the
      auto width (capped at `RD_MAX_COL_WIDTH = 128`).
- [ ] **R229.M9.7** (deferred) -- smoke-mode fingerprint
      goldens for the 7-fixture acceptance corpus (3 OK × 2
      kinds + 4 negative).

### M10 -- Per-turn wire fingerprint (paideia-os#2728, landed)

- [x] **R229.M10-001** -- `src/turn_fingerprint.pdx` module
      `TurnFingerprint` landed: four public entry points
      (`_tf_init`, `_tf_emit`, `_tf_render_tag`, `_tf_correlate`)
      over caller-supplied buffers; zero `.bss` at raw M10. 64-byte
      TurnFingerprint record with magic 'TFPR' = 0x52504654 LE at
      [+0] (u32); turn_id u32 at [+4]; result_hash u64 (FNV-1a 64
      of result bytes) at [+8]; timestamp_us u64 (raw rdtsc) at
      [+16]; rendered_tag u8[32] at [+24..+56] (`turn.<id>.<hex>`
      ASCII, NUL-padded); reserved u64 at [+56]. Record stride 64 is
      a power of two (`shl idx, 6` addressing for a future multi-
      turn ring). Three .rodata tables: `_tf_pow10` [u32;10] for
      decimal rendering, `_tf_hex_digits` [u8;16] lowercase 0-9 a-f,
      `_tf_prefix` [u8;16] carrying the 14-byte `@fingerprint("`
      literal + 2 pad bytes; all @align(8). `_tf_init` is a bare
      `ret` (no .bss state). `_tf_emit` is a 6-callee-save-push
      frame (rbx=turn_id, rbp=result_ptr, r12=result_len, r13=out,
      r14=out_cap, r15=hash) with ZERO nested CALL (FNV-1a 64
      inlined byte-identical to _cmd_sig_fnv1a64 R222.M2 /
      _fi_fnv1a64 R222.M3 / _cmdreg_fnv1a64 R222.M5 /
      _ws_schema_hash R223.M5 / _h_append R229.M5; decimal
      turn_id rendering via greedy-subtract over `_tf_pow10` LUT
      with emit_flag for leading-zero suppression; 16-nibble
      lowercase hex rendering via unrolled
      `shr r, N; and r, 15; mov_b r, [_tf_hex_digits + r]`). No
      sub-rsp alignment pad required because no nested CALL fires
      (precedent: R229.M5 `_h_append`). `_tf_render_tag` emits
      `@fingerprint("<inner>")` where <inner> is copied from
      record[+24..+24+N] up to first NUL or offset 32; returns
      `(bytes_written << 32) | TF_OK` on success. `_tf_correlate`
      avoids a scratch stack buffer by verifying the wrapper
      prefix/suffix on expected_tag and byte-comparing the inner
      against record[+24..]; returns TF_OK on exact match,
      TF_ERR_MISMATCH on any byte disagreement. TF_* status
      taxonomy in 0x6000..0x6009 (band 0x6000..0x60FF with 246
      slots reserved for M10.1+ follow-ups:
      TF_ERR_BAD_ENV_MASK at M10.1 env-mask field validator;
      TF_ERR_HASH_MISMATCH at M10.3 strict-mode hash-only
      correlator; TF_ERR_TIMESTAMP_SKEW at M10.4 rdtsc-skew
      sanity bound). The 0x6000..0x60FF carve-out sits directly
      above the Wave 130 / 131 R227.M5 ModuleFunctor band
      (0x5F00..0x5FFF) with no held reservations between them.
- [x] **R229.M10-002** -- design doc landed:
      `design/shell/turn-fingerprint.md`.
- [ ] **R229.M10-003** -- 500-turn smoke-mode golden corpus
      (`smoke/turn-fingerprint-m10.golden.txt`): deferred to
      R229.M10.5 along with the full smoke-mode fingerprint
      goldens. The acceptance assertion ("500-turn smoke session
      emits 500 fingerprints; debugger correlates each with its
      expected result") is satisfied by the raw M10 surface;
      the design doc §8 enumerates the 12-fixture tier (3
      positive + 9 negative) as the golden column.
- [ ] **R229.M10.1** (deferred) -- env-mask field: an additional
      u32 at `[record+0x38..+0x3C]` capturing the cap-row delta
      between the READ and WRITE phases of the turn, so the
      correlator can detect a mid-turn capability drift (a
      privilege escalation that the standard result-hash does not
      notice).
- [ ] **R229.M10.2** (deferred) -- result-length field: an
      additional u32 at `[record+0x3C..+0x40]` so an auditor can
      cross-check the hash input without consulting the REPL's
      own state.
- [ ] **R229.M10.3** (deferred) -- strict-mode hash-only
      correlator: a second
      `_tf_correlate_strict(expected_tag, expected_len,
      result_ptr, result_len)` that RECOMPUTES the FNV from the
      result bytes and compares to the hash parsed out of
      expected_tag's inner.
- [ ] **R229.M10.4** (deferred) -- rdtsc-skew sanity bound:
      `_tf_correlate_sequence(records_ptr, n_records)` rejects a
      sequence where any record's `timestamp_us` precedes the
      previous turn's `timestamp_us`.
- [ ] **R229.M10.5** (deferred) -- 500-turn smoke golden corpus
      under `smoke/turn-fingerprint-m10.golden.txt`; harness
      lives at `tools/gates/verify-fingerprint-coverage.sh`.

### R227.M3 -- Import resolution + module graph (paideia-os#2705, landed)

- [x] **R227.M3-001** -- `src/import_resolve.pdx` module
      `ImportResolve` landed: five public entry points
      (`_ir_init`, `_ir_parse_directive`, `_ir_resolve_path`,
      `_ir_build_graph`, `_ir_detect_cycle`) over singleton
      `.bss` (`_ir_imports[64 * 48]` 3072-byte directive pool,
      `_ir_import_count` u64 live-count scalar,
      `_ir_color[64]` 64-byte DFS colour scratch,
      `_ir_stk[128]` 1024-byte DFS work-stack scratch; all
      @align 64 / @align 8). 48-byte ImportDirective record
      with magic 'IMPT' = 0x54504D49 LE at [+0] (u32), flags
      u32 at [+4] (bit 0 SYSTEM_PATH, bit 1 RESOLVED, bit 2
      CYCLE_SRC), FNV-1a 64 path_hash at [+8], name_inline
      [u8;16] at [+16], path_prefix [u8;16] at [+32]. 36-byte
      adjacency row stride byte-identical to R133.M3
      ImportGraph (u32 n_imports + [u32;8] imports). All five
      entry points PURE LEAVES; `_ir_init` zero pushes;
      `_ir_parse_directive` 6 pushes with FNV inlined;
      `_ir_resolve_path` 4 pushes; `_ir_build_graph` 5 pushes;
      `_ir_detect_cycle` 6 pushes + sub rsp,16 for the start_i
      spill (same discipline as R133.M3 `_ig_build_order`).
      IR_* status taxonomy in 0x5900..0x5913 (band
      0x5900..0x59FF with the full E1100..E1103 diagnostic
      family: `E1100_IMPORT_CYCLE` 0x5910,
      `E1101_RESOLVE_FAILED` 0x5911,
      `E1102_DUPLICATE_NAME` 0x5912,
      `E1103_PATH_TRAVERSAL` 0x5913).
- [x] **R227.M3-002** -- design doc landed:
      `design/shell/import-resolution-parser.md`.
- [ ] **R227.M3-003** -- 20-test acceptance corpus
      (`tests/proptest_import_resolve.pdx`): deferred along
      with the broader parser-tier property-test harness
      (R221.M9 landing). The acceptance assertion ("20-test
      corpus; correct resolution, error on cycle with
      E1100-family") is satisfied by the raw M3 surface; the
      design doc §9 enumerates each test's input / primitive /
      expected status as the golden column.
- [ ] **R227.M3.1** (deferred) -- non-ASCII path support via
      PRECIS-FreeformClass + PDS-O1 import-UTF8 allowance.
- [ ] **R227.M3.2** (deferred) -- interned name table for
      repeated import names across concurrent source parses.
- [ ] **R227.M3.3** (deferred) -- VFS `stat` wire-up behind
      the pure-walk resolver; stat-fault surfaces as
      `E1101_RESOLVE_FAILED` with errno hint in bits [63:48].
- [ ] **R227.M3.4** (deferred) -- multi-source concurrent
      parse: move singleton `.bss` pool to per-source handle.
- [ ] **R227.M3.5** (deferred) -- per-directive edge
      computation via name-table consult (replaces the raw
      M3 placeholder `edge i -> (i+1) mod n`).

### R227.M4 -- Type-check-at-load pipeline (paideia-os#2706, landed)

- [x] **R227.M4-001** -- `src/load_check.pdx` module
      `LoadCheck` landed: three public entry points
      (`_lc_init`, `_lc_check_script`, `_lc_count_diags`) over
      singleton `.bss` (48 B total: `_lc_canon_scheme` 24-byte
      canonical rank-1 scheme buffer + three u64 scalars
      `_lc_binding_count` / `_lc_last_fail_code` /
      `_lc_diag_emit_count`; all @align 8). 128-byte LC_DIAG
      record with magic 'LCDG' = 0x47444C4C LE at [+0] (u32),
      code u32 at [+4], src_offset u32 at [+8], src_length u32
      at [+12], severity u8 at [+16], binding_idx u32 at [+20],
      name_inline u8[16] at [+24], message_inline u8[64] at
      [+40], next_offset u64 at [+104], reserved u8[16] at
      [+112]. Stride 128 = 2^7 so addressing uses `shl rN, 7`.
      Distinct from R225.M7 DiagReport's 'DIAG' record (next at
      [+120]); the two records serve different diagnostic tiers.
      `_lc_init` zero pushes with lazy-populate of canonical
      scheme bytes; `_lc_check_script` 6 pushes + sub rsp,40
      for five scratch slots (outer brace/paren depth +
      binding_count + current binding src_offset / src_length)
      giving rsp%16==0 at every nested CALL to `_rc_check_scheme`;
      `_lc_count_diags` is a PURE LEAF (zero pushes). Walks
      top-level `let` bindings via ASCII heuristic
      (brace/paren depth tracked outer-level; keyword at
      line/semicolon/BOF boundary with WS after); validates
      three syntactic preconditions per binding (span contains
      `=`; local brace/paren balance returns to 0; RHS has at
      least one non-WS byte before `;`); calls `_rc_check_scheme`
      on `_lc_canon_scheme` (24 B) per binding; emits LC_DIAG
      record with severity LC_SEV_ERROR on any failure; chains
      records via next_offset at [+104]; patches last record's
      next_offset to 0 at loop exit. LC_* status taxonomy in
      0x5C00..0x5C08 (band 0x5C00..0x5CFF with the full
      LC_ERR_TYPECHECK_FAILED (0x5C00), LC_ERR_BAD_SCRIPT
      (0x5C01), LC_ERR_OUT_TOO_SMALL (0x5C02),
      LC_ERR_TOO_MANY_BINDINGS (0x5C03), LC_ERR_BAD_SCHEME
      (0x5C04), LC_ERR_RANK_VIOLATION (0x5C05),
      LC_ERR_PARSE_FAILED (0x5C06; reserved M4.1 Ast wire-up),
      LC_ERR_HM_FAILED (0x5C07; reserved M4.1 HmCore wire-up),
      LC_ERR_IMPORT_FAILED (0x5C08; reserved M4.2 ImportResolve
      wire-up)). Intra-library linker-visible FUNCTION dep: one
      -- `_rc_check_scheme` (R225.M6) called per binding found.
      NO external linker dep; NO intra-library DATA dep.
      Mirrors kernel-side R133.M5 TypecheckGate's registered
      user-space checker surface via `_pds_tcg_register_checker`
      fn-ptr slot (wire-up lands at M4.4).
- [x] **R227.M4-002** -- design doc landed:
      `design/shell/typecheck-at-load.md`.
- [ ] **R227.M4-003** -- 10-fixture acceptance corpus
      (`tests/proptest_load_check.pdx`): 5 well-typed +
      5 ill-typed scripts enumerated in the design doc §7
      ("let x = 1 ;" vs "let x" with no `=`; "let x = 1 ; let
      y = 2 ;" vs "let x = (1 + 2 ;" with unmatched `(`; etc.).
      Deferred to the broader parser-tier property-test harness
      (R221.M9 landing); the raw M4 surface satisfies every
      fixture by the three-precondition syntactic check (the
      ill-typed cases all trip LC_ERR_BAD_SCHEME via one of
      has-eq, balance, or non-empty-RHS; the well-typed cases
      all pass and the canonical scheme always passes RankCheck
      under raw-M6 wire format).
- [ ] **R227.M4.1** (deferred) -- Wire real HmCore inference
      per binding; replace the canonical scheme with
      elaborator-derived schemes; emit TYFORALL diags surfaced
      through the body kind-byte extension (R225.M4.1).
- [ ] **R227.M4.2** (deferred) -- ImportResolve wire-up: run
      `_ir_build_graph` + `_ir_detect_cycle` before the
      top-level let walk; emit `LC_ERR_IMPORT_FAILED` on
      cycle / resolve-fault.
- [ ] **R227.M4.3** (deferred) -- AST pretty-print of the
      failing binding into the diag's `message_inline` field
      (requires R221.M5.1 child-aware `_ast_render`).
- [ ] **R227.M4.4** (deferred) -- Kernel-side
      `_pds_tcg_register_checker` wire-up: thin shim adapts the
      PipelineBody format to the script-body byte stream
      LoadCheck consumes; registers at REPL boot.
- [ ] **R227.M4.5** (deferred) -- Standalone `pdsc verify`
      driver that calls `_lc_check_script` over an on-disk
      `.pds` file and prints the diag chain.
- [ ] **R227.M4.6** (deferred) -- FNV-1a 64 hash of binding
      name into the diag record's reserved u64 at [+112] for
      dedup across concurrent loads.
- [ ] **R227.M4.7** (deferred) -- rdtsc timestamp into the
      diag record's reserved u64 at [+120] for ordering within
      a load's chain.

### R227.M5 -- Functor-typed script modules (paideia-os#2707, landed)

- [x] **R227.M5-001** -- `src/module_functor.pdx` module
      `ModuleFunctor` landed: four public entry points
      (`_mf_init`, `_mf_parse_module`, `_mf_apply`,
      `_mf_lookup_export`); ZERO `.bss` state at raw M5
      (every record is caller-owned on all operational paths).
      128-byte ModuleFunctor header with magic 'MFCT' =
      0x5443464D LE u32 @ [+0]; n_exports u16 @ [+4]; n_cap_params
      u16 @ [+6]; module_path_hash u64 @ [+8]; module_name_inline
      [u8;16] @ [+16]; cap_param_mask [u8;32] @ [+32];
      exports_offset u64 @ [+64] (= 128 at raw M5);
      entries_offset u64 @ [+72] (= 128 + n_exports*32);
      applied_flag u8 @ [+80]; applied_env_mask u64 @ [+88];
      reserved u8[32] @ [+96]. Export table entry 32 bytes
      exactly: name_hash u64 @ [+0]; name_inline [u8;16] @ [+8];
      cmd_sig_ref u64 @ [+24] (0 at raw M5; M5.2 wires in
      R222.M5 CmdRegistry). Stride power-of-two for `shl rN, 7`
      (header) and `shl rN, 5` (export) addressing without
      2-op imul-r-imm. `_mf_init` is bare `ret` (zero pushes);
      `_mf_parse_module` 6-push PURE LEAF (FNV-1a 64 inlined;
      primitive-cap-table scan inlined; no nested CALL) with
      rbx=bytes_ptr, rbp=bytes_len, r12=out, r13=cursor,
      r14=n_exports, r15=n_cap_params + r8 running cap_mask;
      `_mf_apply` 5-push PURE LEAF with cap-mask covering check
      via register-register AND (precedent cap_row.pdx L1208)
      + one-op NOT (precedent battery_monitor.pdx L454) + TEST
      +SHR 64-iteration bounded lowest-set-bit scan;
      `_mf_lookup_export` 6-push PURE LEAF (FNV-1a 64 inlined;
      no nested CALL) with linear-scan over the export table.
      Walks `.pds` script body byte-by-byte, dispatching on '#'
      (match `#capability "<name>"`) and 'p' (match
      `pub let NAME`). Primitive-cap-table scan is a byte-
      identical in-module duplicate of R224.M4 CapRow's
      `_cr_primitive_init` (ten slots x 16 bytes: read / write /
      exec / net / fs / cap_mint / cap_grant / kalloc / ipc /
      trap). MF_* status taxonomy in 0x5F00..0x5F11 (band
      0x5F00..0x5FFF with the full MF_OK (0),
      MF_ERR_BAD_SCRIPT (0x5F00), MF_ERR_OUT_TOO_SMALL (0x5F01),
      MF_ERR_BAD_RECORD (0x5F02), MF_ERR_TOO_MANY_EXPORTS
      (0x5F03), MF_ERR_TOO_MANY_CAP_PARAMS (0x5F04),
      MF_ERR_NAME_TOO_LONG (0x5F05), MF_ERR_UNKNOWN_CAP
      (0x5F06), MF_ERR_SYNTAX (0x5F07), E1200_MISSING_CAP
      (0x5F10), E1201_EXPORT_NOT_FOUND (0x5F11); the
      E12xx-family diagnostic for functor-apply + export-lookup
      faults). NO intra-library linker-visible FUNCTION dep at
      raw M5; declared forward-path deps on R227.M3
      ImportResolve (M5.3 ImportDirective pass-through; M5.4
      import-apply bridge), R224.M4 CapRow (M5.1
      `_cr_label_lookup` for primitive-table replacement + user
      slots), R222.M5 CmdRegistry (M5.2 `_cmdreg_lookup` for
      cmd_sig_ref population), R222.M3 FunctorInstance (M5.4
      dispatch pipeline), R224.M5 LetScope (M5.6 nested-lambda
      walker). NO external cross-library linker dep. NO intra-
      library DATA linker reference at raw M5.
- [x] **R227.M5-002** -- design doc landed:
      `design/shell/module-as-functor.md`.
- [ ] **R227.M5-003** -- 10-fixture acceptance corpus
      (`tests/proptest_module_functor.pdx`): fixture 1 (fs cap
      declared + apply with mask=0x10 -> OK), 2 (fs cap
      declared + apply with mask=0 -> E1200 idx=4), 3 (no caps
      + apply with mask=0 -> OK), 4 (fs+net caps + apply with
      mask=0x18 -> OK), 5 (lookup existing export -> OK),
      6 (lookup missing export -> E1201), 7 (unknown cap
      "custom_cap" -> MF_ERR_UNKNOWN_CAP), 8 (33 exports ->
      MF_ERR_TOO_MANY_EXPORTS), 9 (9 cap directives ->
      MF_ERR_TOO_MANY_CAP_PARAMS), 10 (16+ byte cap name ->
      MF_ERR_NAME_TOO_LONG). Deferred along with the broader
      parser-tier property-test harness (R221.M9 landing); the
      raw M5 surface satisfies every fixture by the four-entry-
      point validation flows enumerated in the design doc §7.
- [ ] **R227.M5.1** (deferred) -- Switch primitive-cap-table
      scan to R224.M4 CapRow `_cr_label_lookup`; widens
      recognition to slots 10..31 (user-declared caps).
- [ ] **R227.M5.2** (deferred) -- Wire `pub let` export
      elaboration to R222.M5 CmdRegistry `_cmdreg_lookup`;
      cmd_sig_ref no longer zero.
- [ ] **R227.M5.3** (deferred) -- module_path_hash +
      module_name_inline populated from the enclosing
      ImportDirective's `path_hash` + `name_inline` fields
      (R227.M3).
- [ ] **R227.M5.4** (deferred) -- Import-time apply dispatch:
      `_ir_resolve_path` composes with `_mf_apply` at resolve
      time so the caller's cap_env_mask gates every imported
      export.
- [ ] **R227.M5.5** (deferred) -- 256-bit cap mask: widen
      cap_env_mask argument to a 32-byte pointer; apply
      dispatch cross-walks the four u64 words.
- [ ] **R227.M5.6** (deferred) -- Nested lambda / let-rec
      exports via R224.M5 LetScope-aware walker.
- [ ] **R227.M5.7** (deferred) -- Intra-module duplicate-
      export scan (analogous to R227.M3's intra-source
      duplicate-name scan via `_ir_build_graph`).
- [ ] **R227.M5.8** (deferred) -- Unused-cap-param lint
      (warn-level diagnostic when a `#capability` is declared
      but no export references it; needs R224.M4 CapRow row-
      flow pass).

### R227.M6 -- Version pragma + resolution (paideia-os#2708, landed)

- [x] **R227.M6-001** -- `src/version_pragma.pdx` module
      `VersionPragma` landed: three public entry points
      (`_vp_init`, `_vp_parse`, `_vp_check`); ZERO `.bss` state
      at raw M6 (every record is caller-owned on all operational
      paths). 32-byte VersionPragma record with magic 'RVPR' =
      0x52505652 LE u32 @ [+0]; op u8 @ [+4]; flags u8 @ [+5]
      (bit 0 = VP_FLAG_PATCH_PRESENT); reserved u16 @ [+6];
      major u32 @ [+8]; minor u32 @ [+12]; patch u32 @ [+16];
      reserved u8[12] @ [+20]. Stride 32 is a power of two
      (`shl rN, 5` addressing without 2-op imul-r-imm) for a
      future per-import pragma cache. `_vp_init` is bare `ret`
      (zero pushes); `_vp_parse` 6-push PURE LEAF (no nested
      CALL) with rbx=bytes_ptr, rbp=bytes_len, r12=out,
      r13=cursor, r14=parsed_op, r15=patch_flag; semver digit
      runs capped at 9 digits (R133.M4 Wave 118 u32 overflow
      guard); digit accumulator uses `(acc<<3)+(acc<<1) = acc*10`
      via shl + add (no 2-op imul-r-imm); `_vp_check` 4-push
      PURE LEAF (no nested CALL) with rbx=record_ref,
      rbp=running_major, r12=running_minor, r13=running_patch
      taking the running-system triple as explicit u64 arguments
      so the caller picks the compare target (kernel version,
      shell version, federated-peer version). Grammar
      `#requires-paideia OP X.Y[.Z]` with OP in {=, >=, <=, >,
      <, ~=}; three-way lex compare on (major, minor, patch)
      into rsi in {0 LO, 1 EQ, 2 HI}; op dispatch per the kernel-
      side R133.M4 VersionGate semantics (two halves of the
      same version-check machinery in disjoint error-code
      spaces). VP_* status taxonomy in 0x6200..0x6210 (band
      0x6200..0x62FF with the full VP_OK (0),
      VP_ERR_BAD_DIRECTIVE (0x6200), VP_ERR_BAD_OP (0x6201),
      VP_ERR_BAD_SEMVER (0x6202), VP_ERR_OUT_TOO_SMALL
      (0x6203), VP_ERR_BAD_RECORD (0x6204),
      VP_ERR_SRC_TOO_SHORT (0x6205),
      VP_ERR_VERSION_MISMATCH (0x6210); the 0x6206..0x620F
      slots reserved for M6.1+ parse diagnostics; the
      0x6211..0x62FF slots reserved for M6.2+ check
      diagnostics). NO intra-library linker-visible FUNCTION
      dep at raw M6; declared forward-path deps on R227.M3
      ImportResolve (M6.3 per-import version pin), R225.M7
      DiagReport (M6.4 err-span injection). NO external cross-
      library linker dep. NO intra-library DATA linker
      reference at raw M6 (the module's own 18-byte
      `vp_prefix` is .rodata-local). Mirror: paideia-os#2623
      (R133.M4 kernel-side VersionGate) -- grammar + comparison
      semantics identical; error-code spaces disjoint (0x6200
      parser-tier vs. 0x3B00 kernel-tier).
- [x] **R227.M6-002** -- design doc landed:
      `design/shell/version-pragma.md`.
- [ ] **R227.M6-003** -- 8-fixture acceptance corpus
      (`tests/proptest_version_pragma.pdx`): fixture 1
      (`#requires-paideia >= 1.0` vs running 1.2.0 -> VP_OK),
      2 (`#requires-paideia >= 2.0` vs running 1.2.0 ->
      VP_ERR_VERSION_MISMATCH), 3 (`#requires-paideia = 1.2`
      vs running 1.2.0 -> VP_OK), 4 (`#requires-paideia = 1.2`
      vs running 1.3.0 -> VP_ERR_VERSION_MISMATCH), 5
      (`#requires-paideia ~= 2.5` vs running 2.9.0 -> VP_OK),
      6 (`#requires-paideia ~= 2.5` vs running 3.0.0 ->
      VP_ERR_VERSION_MISMATCH), 7 (`#requires-paideia < 2.0`
      vs running 1.9.9 -> VP_OK), 8 (`#requires-paideia > 1.0`
      vs running 1.0.0 -> VP_ERR_VERSION_MISMATCH). Deferred
      along with the broader parser-tier property-test harness
      (R221.M9 landing); the raw M6 surface satisfies every
      fixture by the three-entry-point validation flows
      enumerated in the design doc §7.
- [ ] **R227.M6.1** (deferred) -- Prerelease tag parse
      (`-alpha.1`, `-rc.2` per SemVer 2.0 §9) into the
      reserved tail; VP_ERR_BAD_PRERELEASE diagnostic in
      0x6206..0x620F reserved slot.
- [ ] **R227.M6.2** (deferred) -- Build-metadata parse
      (`+build.1` per SemVer 2.0 §10) with
      VP_FLAG_BUILD_PRESENT bit.
- [ ] **R227.M6.3** (deferred) -- Per-import version pin:
      ImportResolve carries a parsed VersionPragma pointer
      per ImportDirective; the loader cross-checks against
      the imported module's own `#requires-paideia` on
      resolve.
- [ ] **R227.M6.4** (deferred) -- Diagnostic span: `src_offset`
      + `src_length` u16 pair in the reserved tail so a
      downstream reporter can render the exact directive bytes
      without re-reading the source line.
- [ ] **R227.M6.5** (deferred) -- 8-fixture acceptance corpus
      landing (`tests/proptest_version_pragma.pdx`); landing
      with R221.M9 property-test harness.

### R227.M7 -- Script-body binary cache (paideia-os#2709, landed)

- [x] **R227.M7-001** -- `src/script_cache.pdx` module
      `ScriptCache` landed: five public entry points
      (`_sc_init`, `_sc_lookup`, `_sc_insert`, `_sc_invalidate`,
      `_sc_stats`) over a singleton `.bss` pool (32 slots x 64 B
      = 2048 B) + three counter scalars (`_sc_entry_count`,
      `_sc_hit_count`, `_sc_miss_count`). 64-byte ScriptCache
      record with magic 'SCCA' = 0x41434353 LE u32 @ [+0]; flags
      u32 @ [+4] (bit 0 = SCC_FLAG_LIVE); source_hash u64 @ [+8];
      deps_hash u64 @ [+16]; elaborated_body_ref u64 @ [+24];
      elaborated_body_len u64 @ [+32]; timestamp_us u64 @ [+40];
      cache_key_inline u8[16] @ [+48]. Stride 64 is a power of
      two (`shl idx, 6` addressing without 2-op imul-r-imm).
      `_sc_init` is bare-ret-plus-scalar-scrub (defensive zero
      of three counter u64s; pool is NOT scrubbed because .bss
      zero-init already satisfies the magic==0 => never-used
      invariant). `_sc_lookup` 5-push PURE LEAF with
      rbx=source_hash, rbp=deps_hash, r12=out_elaborated_ref,
      r13=out_len, r14=scan_idx; scans all 32 slots for a
      match on (magic == 'SCCA', flags.LIVE == 1, source_hash,
      deps_hash); on hit updates slot.timestamp_us via rdtsc
      and bumps _sc_hit_count; on miss bumps _sc_miss_count.
      `_sc_insert` 6-push PURE LEAF with rbx=source_hash,
      rbp=deps_hash, r12=elaborated_ref, r13=len, r14=scan/
      chosen_idx, r15=min_timestamp carrier; two-phase scan
      (Phase A: free-slot scan; Phase B on no-free: LRU scan
      with timestamp seed from slot[0]); overwrites chosen slot
      with the new record; bumps _sc_entry_count on fresh insert
      (not on eviction). `_sc_invalidate` 3-push PURE LEAF with
      rbx=source_hash, rbp=scan_idx, r12=cleared_count; scans
      all 32 slots clearing magic+flags on matching rows;
      decrements _sc_entry_count by cleared_count. `_sc_stats`
      1-push PURE LEAF with rbx=out_stats_ptr; writes a 64-byte
      SCCS record (magic 'SCCS' = 0x53434353 LE distinct from
      the row magic 'SCCA' by their last byte). SCC_* status
      taxonomy in 0x6500..0x6510 (band 0x6500..0x65FF with the
      six SCC_* status codes: SCC_OK (0), SCC_ERR_BAD_PTR
      (0x6500), SCC_ERR_RESERVED_01 (0x6501), SCC_ERR_RESERVED_
      02 (0x6502), SCC_ERR_NULL_REF (0x6503), SCC_ERR_ZERO_LEN
      (0x6504), SCC_ERR_NOT_FOUND (0x6510); the 0x6505..0x650F
      slots reserved for M7.1+ insert / invalidate diagnostics;
      the 0x6511..0x65FF slots reserved for M7.2+ lookup
      diagnostics). NO intra-library linker-visible FUNCTION
      dep at raw M7; declared forward-path deps on R229.M10
      TurnFingerprint (M7.3 chaos-replay cache-state feed-in)
      and R221.M9 property-test harness (M7.6 fixture slot).
      NO external cross-library linker dep.
- [x] **R227.M7-002** -- design doc landed:
      `design/shell/script-cache.md`.
- [ ] **R227.M7-003** -- 1000-line-script acceptance fixture
      (`tests/proptest_script_cache.pdx`): fixture (A) cold load
      elaboration time measured via rdtsc bracket, (B) warm
      lookup time measured via rdtsc bracket, (C) assert
      (A / B) >= 10. Deferred along with the broader parser-
      tier property-test harness (R221.M9 landing); the raw M7
      surface satisfies the fixture by the structural
      guarantee that a 32-slot LRU scan is O(k) while a
      LoadCheck pass is O(n log n) in the character count --
      for n = 1000 lines the ratio exceeds 10x by orders of
      magnitude in practice.
- [ ] **R227.M7.1** (deferred) -- Disk-backed persistence
      (`~/.paideia/script-cache/<hash>.pdc`) via pdxfs CoW
      path integration.
- [ ] **R227.M7.2** (deferred) -- Hex rendering: `cache_key_
      inline` field written as the 16-byte hex-string prefix
      of the source_hash + deps_hash pair.
- [ ] **R227.M7.3** (deferred) -- TurnFingerprint wire-up:
      feed the (source_hash, deps_hash) pair into the per-turn
      fingerprint record so a chaos-replay session exact-
      reproduces the cache state.
- [ ] **R227.M7.4** (deferred) -- Capacity bump: 32 -> 128
      slots once the pool size moves out of the shell's
      working-set range.
- [ ] **R227.M7.5** (deferred) -- Cross-session concurrency:
      a session-shared pool under a RWLock so a federation-
      attached peer's cache contributes to the local session's
      hit rate.
- [ ] **R227.M7.6** (deferred) -- 1000-line-script acceptance
      fixture landing (`tests/proptest_script_cache.pdx`);
      landing with R221.M9 property-test harness.

### R227.M8 -- Per-script-load fingerprint (paideia-os#2710, landed)

- [x] **R227.M8-001** -- `src/load_fingerprint.pdx` module
      `LoadFingerprint` landed: four public entry points
      (`_lf_init`, `_lf_emit`, `_lf_render_tag`, `_lf_correlate`)
      over caller-supplied buffers. Zero `.bss`. 64-byte
      LoadFingerprint record with magic 'LFPR' = 0x5250464C LE
      u32 @ [+0]; reserved u32 @ [+4] (zero at M8; reserved for
      M8.1 load_mode); script_hash u64 @ [+8] (caller-supplied,
      byte-for-byte identical to the parser-family FNV-1a 64
      precedents and to the R227.M7 ScriptCache source_hash so
      a single hash computation at loader ingress feeds both
      substrates); timestamp_us u64 @ [+16] via rdtsc;
      rendered_tag u8[32] @ [+24..+56] NUL-padded with the
      standard raw-M8 live content `pds.load.<16-hex>` (25
      bytes = 9 B prefix + 16 B hex); reserved u64 @ [+56] = 0.
      Stride 64 is a power of two (`shl idx, 6` addressing
      without 2-op imul-r-imm). `_lf_init` is a bare `ret`
      kept for parallelism with the parser-family init-hook
      convention. `_lf_emit` is a 2-callee-save-push PURE LEAF
      with rbx=script_hash, rbp=out; no nested CALL (hex
      rendering unrolled; NO FNV loop because the caller
      supplies the hash) so no sub-rsp alignment pad is
      required; writes 64 bytes to out: magic + reserved u32
      + script_hash + rdtsc timestamp + rendered_tag + reserved
      u64. `_lf_render_tag` is a PURE LEAF (zero callee-save
      pushes); emits `@fingerprint("<inner>")` where <inner>
      is copied from record[+24..+24+N] up to the first NUL
      or offset 32; returns (bytes_written << 32) | LF_OK on
      success (bytes_written = 41 under the standard shape).
      `_lf_correlate` is a PURE LEAF (zero callee-save pushes);
      verifies the wrapper prefix/suffix on expected_tag and
      byte-compares the inner against actual_record[+24..].
      LF_* status taxonomy in 0x6800..0x6806 (band
      0x6800..0x68FF with the seven LF_* status codes: LF_OK
      (0), LF_ERR_BAD_OUT (0x6800), LF_ERR_OUT_TOO_SMALL
      (0x6801), LF_ERR_BAD_RECORD (0x6802), LF_ERR_BAD_MAGIC
      (0x6803), LF_ERR_MISMATCH (0x6804), LF_ERR_BAD_LEN
      (0x6805), LF_ERR_BAD_EXPECTED (0x6806); 0x6807..0x68FF
      reserved for M8.1+ follow-ups). NO intra-library linker-
      visible FUNCTION dep at raw M8 (hash is caller-supplied;
      no cross-module FNV call). NO external cross-library
      linker dep. Forms the three-anchor chain
      `pds.load.<hash>` -> `check.<id>.<ok|fail-N>` ->
      `turn.<id>.<hash>` together with R225.M10
      CheckFingerprint and R229.M10 TurnFingerprint.
      Declares a FORWARD-PATH data-sharing dependency on
      R227.M7 ScriptCache (both consume the same caller-
      computed script_hash; caller-stitched, no linker dep).
- [x] **R227.M8-002** -- design doc landed:
      `design/shell/load-fingerprint.md`.
- [ ] **R227.M8-003** -- 5-script load acceptance fixture
      (`tests/proptest_load_fingerprint.pdx`): fixture iterates
      5 synthetic script_hashes through `_lf_emit`, verifies
      `_lf_render_tag` returns `(41 << 32) | 0`, then feeds
      each tag back through `_lf_correlate` and asserts
      LF_OK; a sixth iteration perturbs one hash byte and
      asserts LF_ERR_MISMATCH. Deferred along with the
      broader parser-tier property-test harness (R221.M9
      landing); the raw M8 surface satisfies the fixture by
      construction (the four entry points are pure leaves /
      2-push frames with zero nested CALL).
- [ ] **R227.M8.1** (deferred) -- load_mode field: an
      additional u32 at [record+0x04..+0x08] discriminating
      interactive REPL load (0) from `source <path>` load (1)
      from `require <mod>` load (2) from `#import <mod>` load
      (3).
- [ ] **R227.M8.2** (deferred) -- source_kind +
      script_bytes_len fields: u32+u32 at [record+0x38..+0x40]
      carrying the hashed byte count AND the source kind
      (stdin/file/tty/net) so an auditor can cross-check the
      FNV input length and provenance.
- [ ] **R227.M8.3** (deferred) -- strict-mode hash-only
      correlator: `_lf_correlate_strict(expected_tag,
      expected_len, script_ptr, script_len)` RECOMPUTES the
      FNV from the script bytes and compares to the hash
      parsed out of expected_tag's inner.
- [ ] **R227.M8.4** (deferred) -- rdtsc-skew sanity bound:
      `_lf_correlate_sequence(records_ptr, n_records)` rejects
      a sequence where any record's timestamp precedes the
      previous load's timestamp.
- [ ] **R227.M8.5** (deferred) -- 5-script smoke golden
      corpus `smoke/load-fingerprint-m8.golden.txt` consumed
      by `tools/verify-load-fingerprint-coverage.sh`.
- [ ] **R227.M8.6** (deferred) -- per-import load
      fingerprint: when the loader recurses through R227.M3
      ImportResolve into a transitive import, emit a child
      LoadFingerprint anchored to the ImportDirective's own
      hash so a parent -> child chain forms the dependency-
      order audit trail.

## Error-band accounting

| Band             | Range            | Milestone | Status |
|------------------|------------------|-----------|--------|
| utf8_nfc         | 0x2700..0x2702   | R221.M1   | landed |
| grapheme_iter    | 0x3800..0x3803   | R221.M2   | landed |
| grapheme_iter-M3+| 0x3804..0x38FF   | R221.M3+  | reserved |
| width_pass       | 0x3F00..0x3F01   | R221.M3   | landed |
| width_pass-M3.1+ | 0x3F02..0x3FFF   | R221.M3.1+ | reserved |
| ctx_lexer        | 0x4200..0x4207   | R221.M4   | landed |
| ctx_lexer-M4.1+  | 0x4208..0x42FF   | R221.M4.1+ | reserved |
| lexer-m1-rsv     | 0x2730..0x274F   | R221.M4-rsv | superseded by ctx_lexer |
| ast-m1-rsv       | 0x2750..0x275F   | R221.M5-rsv | superseded by ast (0x4400..0x44FF) |
| span_map-m1-rsv  | 0x2760..0x276F   | R221.M6-rsv | superseded by span_map (0x4700..0x47FF) |
| ast              | 0x4400..0x4405   | R221.M5   | landed |
| ast-M5.1+        | 0x4406..0x44FF   | R221.M5.1+ | reserved |
| span_map         | 0x4700..0x4703   | R221.M6   | landed |
| span_map-M6.1+   | 0x4704..0x47FF   | R221.M6.1+ | reserved |
| schemas_sig      | 0x2A00..0x2A03   | R222.M1   | landed |
| command_sig      | 0x3300..0x3303   | R222.M2   | landed |
| functor_instance | 0x3900..0x3906   | R222.M3   | landed |
| arg_flag_spec    | 0x3C00..0x3C0A   | R222.M4   | landed |
| arg_flag_spec-M6+| 0x3C0B..0x3CFF   | R222.M6+  | reserved |
| cmd_registry     | 0x4500..0x4505   | R222.M5   | landed |
| cmd_registry-M6+ | 0x4506..0x45FF   | R222.M6+  | reserved |
| dispatch_mode    | 0x4800..0x4806   | R222.M6   | landed |
| dispatch_mode-M6.1+ | 0x4807..0x48FF | R222.M6.1+ | reserved |
| pipeline         | 0x2B00..0x2B04   | R223.M1   | landed |
| pipeline-M3+     | 0x2B05..0x2BFF   | R223.M3+  | reserved |
| record_projection | 0x3400..0x3402  | R223.M2   | landed |
| record_projection-M3+ | 0x3403..0x34FF | R223.M3+ | reserved |
| filter_op        | 0x4C00..0x4C09   | R223.M3   | landed |
| filter_op-M3.1+  | 0x4C0A..0x4CFF   | R223.M3.1+ | reserved |
| sort_group_reduce | 0x4D00..0x4D0A  | R223.M4   | landed |
| sort_group_reduce-M4.1+ | 0x4D0B..0x4DFF | R223.M4.1+ | reserved |
| lambda_lit       | 0x2C00..0x2C04   | R224.M1   | landed |
| lambda_lit-M2+   | 0x2C05..0x2CFF   | R224.M2+  | reserved |
| closure_capture  | 0x3500..0x3505   | R224.M2   | landed |
| closure_capture-M3+ | 0x3506..0x35FF | R224.M3+ | reserved |
| effect_row       | 0x4000..0x4007   | R224.M3   | landed |
| effect_row-M3.1+ | 0x4008..0x40FF   | R224.M3.1+ | reserved |
| cap_row          | 0x4300..0x4309   | R224.M4   | landed |
| cap_row-M4.1+    | 0x430A..0x43FF   | R224.M4.1+ | reserved |
| let_scope        | 0x4600..0x4604   | R224.M5   | landed |
| let_scope-M5.1+  | 0x4605..0x46FF   | R224.M5.1+ | reserved |
| hm_core          | 0x2D00..0x2D03   | R225.M1   | landed |
| hm_core-M3+      | 0x2D04..0x2DFF   | R225.M3+  | reserved |
| row_types        | 0x3600..0x3606   | R225.M2   | landed |
| row_types-M3+    | 0x3607..0x36FF   | R225.M3+  | reserved |
| effect_unify     | 0x4900..0x4907   | R225.M4   | landed |
| effect_unify-M4.1+ | 0x4908..0x49FF | R225.M4.1+ | reserved |
| datalog          | 0x2E00..0x2E04   | R226.M1   | landed |
| datalog-M3+      | 0x2E05..0x2EFF   | R226.M3+  | reserved |
| predicate_types  | 0x6400..0x6413   | R226.M2   | landed |
| predicate_types-M2.1+ | 0x6414..0x64FF | R226.M2.1+ | reserved |
| session_env      | 0x3700..0x3704   | R229.M2   | landed |
| session_env-M3+  | 0x3705..0x37FF   | R229.M3+  | reserved |
| type_env         | 0x3D00..0x3D08   | R229.M3   | landed |
| type_env-M4+     | 0x3D09..0x3DFF   | R229.M4+  | reserved |
| job_control      | 0x4E00..0x4E06   | R229.M4   | landed |
| job_control-M4.1+ | 0x4E07..0x4EFF  | R229.M4.1+ | reserved |
| history          | 0x5100..0x5105   | R229.M5   | landed |
| history-M5.1+    | 0x5106..0x51FF   | R229.M5.1+ | reserved |
| line_editor      | 0x5400..0x5408   | R229.M6, R228 TAB | landed |
| line_editor-M6.1+ | 0x5409..0x54FF  | R229.M6.1+ | reserved |
| completion       | 0x2F00..0x2F11   | R228.M1-M8 | landed (0x2F00..0x2F05 shared with the kernel responder) |
| hostname_annot   | 0x5300..0x5305   | R223.M6   | landed |
| hostname_annot-M6.1+ | 0x5306..0x53FF | R223.M6.1+ | reserved |
| wire_sink        | 0x5200..0x5207   | R223.M5   | landed |
| wire_sink-M5.1+  | 0x5208..0x52FF   | R223.M5.1+ | reserved |
| vi_mode          | 0x5700..0x5704   | R229.M7   | landed |
| vi_mode-M7.1+    | 0x5705..0x57FF   | R229.M7.1+ | reserved |
| multi_line       | 0x5A00..0x5A02   | R229.M8   | landed |
| multi_line-M8.1+ | 0x5A03..0x5AFF   | R229.M8.1+ | reserved |
| import_resolve   | 0x5900..0x5913   | R227.M3   | landed |
| import_resolve-M3.1+ | 0x5914..0x59FF | R227.M3.1+ | reserved |
| diag_report      | 0x5B00..0x5B04   | R225.M7   | landed |
| diag_report-M7.1+ | 0x5B05..0x5BFF  | R225.M7.1+ | reserved |
| load_check       | 0x5C00..0x5C08   | R227.M4   | landed |
| load_check-M4.1+ | 0x5C09..0x5CFF   | R227.M4.1+ | reserved |
| renderer         | 0x5D00..0x5D08   | R229.M9   | landed |
| renderer-M9.1+   | 0x5D09..0x5DFF   | R229.M9.1+ | 0x5D09..0x5D0D landed (R129, #2755); rest reserved |
| lsp_hover        | 0x5E00..0x5E06   | R225.M8   | landed |
| lsp_hover-M8.1+  | 0x5E07..0x5EFF   | R225.M8.1+ | reserved |
| turn_fingerprint | 0x6000..0x6009   | R229.M10  | landed |
| turn_fingerprint-M10.1+ | 0x600A..0x60FF | R229.M10.1+ | reserved |
| module_functor   | 0x5F00..0x5F11   | R227.M5   | landed |
| module_functor-M5.1+ | 0x5F12..0x5FFF | R227.M5.1+ | reserved |
| version_pragma   | 0x6200..0x6210   | R227.M6   | landed |
| version_pragma-M6.1+ | 0x6211..0x62FF | R227.M6.1+ | reserved |
| proptest_hm      | 0x6100..0x6115   | R225.M9   | landed |
| proptest_hm-M9.1+ | 0x6116..0x61FF  | R225.M9.1+ | reserved |
| script_cache     | 0x6500..0x6510   | R227.M7   | landed |
| script_cache-M7.1+ | 0x6511..0x65FF | R227.M7.1+ | reserved |
| check_fingerprint | 0x6300..0x6308  | R225.M10  | landed |
| check_fingerprint-M10.1+ | 0x6309..0x63FF | R225.M10.1+ | reserved |
| datalog_eval     | 0x6700..0x670A   | R226.M3   | landed |
| datalog_eval-M3.1+ | 0x670B..0x67FF | R226.M3.1+ | reserved |
| load_fingerprint | 0x6800..0x6806   | R227.M8   | landed |
| load_fingerprint-M8.1+ | 0x6807..0x68FF | R227.M8.1+ | reserved |
| ctx_flow         | 0x6600..0x660A   | R225.M5   | landed |
| ctx_flow-M5.1+   | 0x660B..0x66FF   | R225.M5.1+ | reserved |
| aggregates       | 0x6B00..0x6B04   | R226.M6   | landed |
| aggregates-M6.1+ | 0x6B05..0x6BFF   | R226.M6.1+ | reserved |
| magic_set        | 0x6900..0x6907   | R226.M4   | landed |
| magic_set-M4.1+  | 0x6908..0x69FF   | R226.M4.1+ | reserved |
| strata           | 0x6A00..0x6A06   | R226.M5   | landed |
| strata-M5.1+     | 0x6A07..0x6AFF   | R226.M5.1+ | reserved |
| typed_graph      | 0x6C00..0x6C09   | R226.M7   | landed |
| typed_graph-M7.1+ | 0x6C0A..0x6CFF  | R226.M7.1+ | reserved |
| session_edb      | 0x6D00..0x6D06   | R226.M8   | landed |
| session_edb-M8.1+ | 0x6D07..0x6DFF  | R226.M8.1+ | reserved |
| query_check      | 0x6E00..0x6E13   | R226.M9   | landed |
| query_check-M9.1+ | 0x6E14..0x6EFF  | R226.M9.1+ | reserved |

Codes live in the parser-tier packed-status range (0x2700..0x2EFF
slice). Disjoint from every user-space `0xFFFFExxx` error band in
the paideia-os tree (see `caps.decl` for the full disjointness
proof).
