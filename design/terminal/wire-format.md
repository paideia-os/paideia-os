# PaideiaOS — Terminal: Pipeline Record Wire Format

**Status:** Landed — `tools/user/libpdx-pipeline-rt/src/boundary_codec.pdx` (§1.1)
**Date:** 2026-06-17
**Scope:** Cap'n Proto schema for pipeline records at process/host boundaries. Addresses SH-O2.

---

## 0. Decisions summary

| # | Choice | Rationale |
|---|---|---|
| WF-D1 | Cap'n Proto-based per Q13 | Standard |
| WF-D2 | Each record has schema id + payload | Self-describing |
| WF-D3 | Schemas registered in FS schema registry | Lookup |

---

## 1. Wire format

```capnp
struct PipelineRecord {
  schemaId @0 :SchemaId;
  schemaVersion @1 :SemVer;
  payload @2 :Data;       # Cap'n Proto-encoded per schema
  capabilities @3 :List(CapabilityAttestation);  # for cap-bearing records
  metadata @4 :Metadata;
}
```

### 1.1 Concrete v1 schema (R121.M3, `libpdx-pipeline-rt` `BoundaryCodec`)

```capnp
using SchemaId = UInt64;               # 0 is "no schema" and is refused
using SemVer   = UInt32;               # major << 16 | minor << 8 | patch
using Metadata = Data;                 # opaque until the schema registry defines it

struct PipelineRecord {
  schemaId      @0 :SchemaId;
  schemaVersion @1 :SemVer;
  payload       @2 :Data;
  capabilities  @3 :List(CapabilityAttestation);
  metadata      @4 :Metadata;
  flags         @5 :UInt16;            # bit 0: payload starts with the LAM word
}

struct CapabilityAttestation {         # settles WF-O1; 16 bytes, the LamEnvelope layout
  kindId   @0 :UInt32;
  rights   @1 :UInt16;
  flags    @2 :UInt16;                 # bit 0 transferable, bit 1 revocable
  attestId @3 :UInt64;                 # opaque sender id; the receiver re-mints, never trusts it
}
```

- A frame is one unpacked single-segment message. The encoder writes a fixed-shape pre-order layout
  (2 data and 3 pointer words, no trailing-zero truncation), so equal records give equal bytes; the
  decoder follows pointers but refuses a root with smaller sections.
- WF-D1.a: when `capabilities` is non-empty, `payload`'s first 8 bytes are the LAM word
  (`lam_envelope.pdx`) and `flags` bit 0 is set. The decoder refuses a frame where the flag, the list
  length, the word's own fields, or its rights union over the attestations disagree.

---

## 2. Schema lookup

The receiver looks up `schemaId` in the FS schema registry to decode `payload`.

---

## 3. Versioning

Receiver supports a range of compatible schema versions (per FS schema-evolution doc).

---

## 4. Open issues

| ID | Issue |
|---|---|
| WF-O1 | Settled by §1.1 `CapabilityAttestation`. |

---

*End of document.*
