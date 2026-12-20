# Pipeline stage runtime: producer pacing and stage fingerprints (R223.M8, R223.M9)

**Status:** Landed — 2c5f6f09

Parent: paideia-os#2487. Milestones: paideia-os#2673 (M8), paideia-os#2674 (M9).
Code: `tools/user/libpdx-pds-parser/src/pipeline_pacer.pdx`, `src/pipeline_stage_fp.pdx`.

## 1. Producer pacing (M8)

The kernel owns the slot-cap economy (`design/ipc/wait-free-dataflow.md` §8.7). The shell owns
the decision of when a producer stage runs. `PipelinePacer` is the producer's credit wallet.
It holds at most `capacity` tokens; a further deposit means a credit was duplicated and is
refused (§8.5).

Producer loop:

```
tok = _pp_withdraw(pp)
if tok == 0:                        # paused
    drain: while (t = slot_cap_acquire(edge)) != SCAP_EAGAIN: _pp_deposit(pp, t)
    tok = _pp_withdraw(pp)
    if tok == 0: yield to the consumer   # WaitOn(slot_return) once the syscall exists
slot_cap_send(edge, tok, record)
```

The pacer has hysteresis. It pauses when its wallet empties and resumes only once `resume_mark`
credits are banked. A slow consumer then wakes the producer once per `resume_mark` records,
not once per record. Memory in flight is bounded by `capacity` records by construction, so there is
no OOM path to test.

## 2. Stage fingerprints (M9)

Every stage emits a 64-byte record at open and at close. The close record carries `n_in`, `n_out`
and FNV-1a folds of the record hashes it consumed and produced. The serial form uses the P9
wrapper, as `TurnFingerprint` and `CheckFingerprint` do:

```
@fingerprint("stg.<pipeline>.<stage>.o")
@fingerprint("stg.<pipeline>.<stage>.c.<n_out>")
```

The module also carries the static R220.M10 anchor `@fingerprint("pipeline.stage.v1")`. The anchor
puts the record version into `.rodata` of every binary that links the module.

`_psf_verify_run` is the debugger's correlation hook. It accepts a pipeline's log only if:

- it has exactly 2N records, all from one pipeline;
- the opens appear in stage order and then the closes in stage order;
- `seq` equals each record's position;
- every open is empty;
- stage k's `(n_in, in_hash)` equals stage k-1's `(n_out, out_hash)`.

The hash chain is the anti-fabrication property. A log that was not produced by running the
records through the stages cannot satisfy it.

## 3. Test levels

| Acceptance as written | Adapted to |
|---|---|
| M8: 10k-record pipeline, slow consumer, no OOM, pauses observed | L1 `tests/pipeline/pacer_slot_cap_synth.pdx` (pacer + kernel economy, consumer drains 1 per 3 ticks) and `tests/kernel/ipc/slot_cap_synth.pdx` |
| M9: 20-pipeline smoke emits 2N fingerprints, debugger correlates | L1 `tests/test_pipeline_stage_fp.pdx` (20 pipelines, 1..16 stages, 292 records, correlator plus 7 forgeries) |

Neither library is linked into a boot image yet, so no QEMU smoke can observe them.

## 4. Transport selection

A line with a `|` token is a pipeline before it is a builtin call. `dispatch_line` leaves it to
`exec_child`, and each stage runs in its own forked child: a builtin `argv[0]` runs there
(`sh_stage_run_builtin`) and exits with its status, and anything else is exec'd. POSIX shells run a
builtin pipeline element in a subshell for the same reason. So `cd` or `exit` in a pipeline changes only
that child; without a `|` they still run in the shell.

`a | b` runs over a typed pipe-edge boundary pair only when the two stages agree on a record schema;
otherwise it is a byte pipe. Each typed tool declares its schema in its own image, so no environment
setting or registry is involved. The declaration is a `PT_NOTE` from section `.pdx.pipe`: owner `PDX`,
type `PIPE`, and an 8-byte descriptor holding the input schema and then the output schema (u32 each,
0 meaning none). `SH_PIPE_NOTE_SIZES` and `SH_PIPE_NOTE_TAG` in `src/user/dispatch.pdx` hold the
header words.

The shell (`sh_pipe_typed_schema`) reads both images before it forks. It picks the typed pipe when `a`'s
output schema is nonzero and equals `b`'s input schema, and mints the pair at that schema. A stage
without a note, an unreadable image or any mismatch falls back to the byte pipe, so `ls | cat` is
unchanged. A builtin stage has no image, so it declares no schema and always takes the byte pipe.

Basis: duality of the two ends of a channel (session types, Honda 1993), with the schema checked at
composition time, as Nushell and PowerShell do for structured pipelines.

Witness: `boot_r129_kitty_probe` (`pdx-produce | pdx-consume`, golden
`tests/pipeline/expected-shell-typed-pipe.golden`). `boot_r119_shell_fd_hygiene` pipes the `echo`
builtin into `cat` over the byte pipe. Its golden wants cat's copy of the text between cat's exec line
and the shell's pipe line. The inject's doubled spaces keep the typed echo of a line from matching
that output.
