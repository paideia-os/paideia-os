# Emitted-vs-asserted fingerprint coverage

**Issue:** #1578. **Gate:** `tools/gates/verify-fingerprint-coverage.py`, run by
`tools/build.sh` and the push hook. **Exemptions:** `tools/gates/rules/fingerprint-allowlist.tsv`.

---

## 1. The defect class

Every subsystem in this kernel announces itself on the serial line with a
`... OK` marker. A smoke mode passes by finding an ordered subsequence of
those markers in the log. The failure this document is about is a marker
that is **emitted and asserted nowhere**.

It is invisible by construction. The marker appears in the log whether or
not anything checks it, so reading the boot log to confirm a subsystem
works proves *nothing* about whether the test suite would notice its
absence. A regression in that subsystem leaves the entire matrix green.

It has now happened twice:

* `3212fdb` found two (`R30 KIND_OP_REGION OK`, `R17 BIN TRUE SEED OK`).
* #1578 found **seven** more by mechanical sweep over all 156 production
  markers — `PAT INIT OK`, `HPET INIT OK`, `M1 S1 OK`, `PF COW FLIP OK`,
  `KPTI STACKS OK`, `KPTI ISR OK`, `KPTI DESC OK`.

Three of the seven are KPTI, the kernel/user page-table isolation
boundary. Had `kpti_stacks`/`isr`/`desc` setup silently stopped running,
nothing in the 14-mode matrix would have said so.

Two occurrences of one defect class is the argument for a gate rather
than a third fix.

---

## 2. Matching semantics

`tools/run-smoke.sh` does ordered **substring** matching of golden lines
against the serial log. The gate pairs by prefix instead, because a
substring pairing would let a golden `INIT OK` cover every `* INIT OK`
marker. An emitted marker `M` is asserted if some golden line `A` satisfies

* `M.startswith(A)` — the golden asserts a prefix of the marker
  (`PAT INIT OK` vs emitted `PAT INIT OK slot4=WC`), **or**
* `A.startswith(M)` — the marker is a static prefix and the golden
  additionally pins the runtime value suffix (emitted tag
  `M8 MAXLINE OK` vs golden `M8 MAXLINE OK len=0x`),

**and** `A` itself contains the `OK` token as a whole word. That last
clause is not decoration: without it the one-character golden line `B`
(the first boot byte) is a prefix of `BLOB SIG OK` and silently "covers"
it. It also means a perturbed golden line — `R30 GPIO PAD OKZZ` — stops
being an assertion at all, so tampering with a golden trips the gate
directly.

Only goldens a smoke mode loads count: the check column of
`tools/smoke/modes.tsv`, read as `run-smoke.sh` reads it (paths under
`tests/`; a `seq` row names child modes, whose own rows load their
goldens). A golden nothing loads asserts nothing, however well it
matches. `run-smoke.sh` asserts every non-empty line, so a line starting
with `#` is an assertion too.

The same pairing runs the other way: every `OK` line of a loaded golden
must pair with some emitted marker. A line nothing emits is an assertion
that can only fail.

---

## 3. Extraction

| Source | Form |
|---|---|
| `*.S` | `.ascii` / `.asciz "..."` |
| `*.pdx` | `let NAME : [u8; N] = "..."` |
| `*.pdx` | `let NAME : [u8; N] = [ 0xNNu8, ... ]` |

The byte-array form matters: `src/kernel/boot/verify_self.pdx` declares
`R28 EFI SIGNATURE OK` that way, and the first pass of the #1578 sweep
missed it for exactly that reason.

Scope is `src/`, `tools/` (minus the compiler and the `tools/user`
satellites, pruned at `tools/` only) and `tests/`. `target/` is pruned everywhere;
`build/` is not, because `tools/build/` is source. Escapes are decoded in one pass,
so `\\n` is a backslash and an `n`. The 156 markers under `src/` and
`tools/` are the production set; the 22 under `tests/` are synth-witness
markers and are handled by the allowlist below.

---

## 4. The vacuity guard

The gate runs a self-test first (`--self-test` runs only that): a fixture tree plus one planted
violation per failure mode, each expected to raise its own error class, so a checker that
stops catching one fails the build.

The gate fails if it finds fewer than `MIN_EMITTED` markers or fewer than
`MIN_ASSERTED` lines in loaded goldens, or if any one extraction form finds
nothing. A future refactor of the tag declaration style would otherwise make
the regexes stop matching (or a `modes.tsv` change would stop it loading any
golden), and the gate would "pass" by scanning nothing — which is the failure
mode it exists to prevent, arriving silently. Same shape as the ISR-allowlist
vacuity guards in `tools/build.sh`.

---

## 5. The allowlist, and why it is not a silent exemption

Some markers genuinely cannot be asserted by any mode, some golden
lines have no emitter yet, and some goldens wait for a witness no mode
can run yet. Each gets a row in
`tools/gates/rules/fingerprint-allowlist.tsv` — kind (`unasserted`,
`unemitted`, or `unloaded` for a golden file no mode loads), exact text
or path, and a one-line reason saying *why*. An `unemitted` line in a
loaded golden means its mode cannot pass; the gate's summary names
those modes. Rows are listed individually, never by directory, so a
**new** marker still trips the gate. Two hygiene checks keep the list honest and both fail the build:

* **stale** — a row whose text is no longer in the tree;
* **redundant** — a row whose text *has since become* paired.
  The row is deleted so the pairing is what holds it.

---

## 6. What the gate does not prove

Coverage here means "some golden asserts this string", not "the assertion
bites". Non-vacuousness is a separate, per-marker obligation: perturb the
golden line and watch the owning mode fail. All seven markers added by
#1578 were proved that way, and the ordered-position half of the check
was proved by moving a line rather than changing it. An assertion never
observed failing is not evidence of coverage — that is the whole lesson
of this bug class.
