# Streamed Datalog results and per-query fingerprints (R226.M10, R226.M11)

**Status:** Landed — 2c5f6f09
**Issues:** paideia-os#2701 (M10), paideia-os#2702 (M11); umbrella #2490.
**Code:** `tools/user/libpdx-pds-parser/src/datalog_stream.pdx` (module `DatalogStream`),
`src/datalog_fingerprint.pdx` (module `DatalogFingerprint`).
**Test:** `tools/user/libpdx-pds-parser/tests/test_datalog_stream.pdx`.

## 1. Progress frames (M10)

`_dqs_query` scans DatalogEval's IDB for one predicate and passes frames to a sink. Each frame is a `'DPRG'` header
(`DQS_OFF_*`) followed by the facts that matched. A frame is sent when it is full, or after `DQS_HEARTBEAT_SLOTS`
scanned slots. A `FINAL` frame always ends the query.

Frames are paced by work done, not by elapsed time. The library has no timer, and host and kernel clocks disagree.
A heartbeat counted in scanned slots is deterministic, so tests can assert the exact frame sequence. A renderer
that wants a time-based refresh merges frames on its own side.

The header carries scanned and total slots, which give a progress fraction. It also carries a cumulative emitted
count, so a lost frame can be detected. The scan covers the IDB as it was when the query started. If the sink
returns non-zero, the scan stops after that frame. A cancelled query has no complete result set, so it emits no
fingerprint.

## 2. Query fingerprint (M11)

A completed query writes a 64 B `'DQFP'` record (`DQF_OFF_*`) whose rendered tag is
`@fingerprint("dlg.<query-id>.<result-count>")`. The record has the same layout as CheckFingerprint
(`check-fingerprint.md`). `_dqf_correlate` is the debugger's check: it renders the record and compares the
result byte for byte with the claimed tag, then re-derives the record from its own query id and count, so a forged
record (tag text, hash or count altered) fails. A claimed count that the run did not produce fails.

The tag carries the count rather than a hash of the content. The question it answers is "did this query run, and
did it return N rows". The record also holds a hash of the inner tag, which ties a log line to its record.

## 3. Forward path

- Use the REPL renderer's typed stream as the sink.
- Once rule firing lands (R226.M3), stream each fixpoint round's delta instead of the final IDB.
- The fingerprint-coverage gate skips `tools/user` satellites. When a boot image links this library, add a smoke
  golden that asserts a `dlg.` tag.
