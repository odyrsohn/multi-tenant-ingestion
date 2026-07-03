# SPEC-002 — Zero-copy streaming PII redaction

| | |
|---|---|
| Status | Active |
| Owner | mlops-platform |
| Anchors verified | branch `feature/sdd-and-skills` |

## Context

Telemetry-scale payloads must be scrubbed of PII before long-term storage,
within a tight memory profile. The worker masks in place over a byte buffer
instead of building redacted copies.

## Goals / Non-goals

- Goals: constant-memory streaming, no payload duplication, conservative
  masking (over-mask rather than leak), boundary-safe chunking.
- Non-goals: semantic/NER-grade detection (rule-based only), reversibility.

## Requirements

- **REQ-RED-1** Redaction operates on a `bytearray` via `memoryview`
  in place; the payload body is never duplicated (`id()` stability).
- **REQ-RED-2** Detected spans are replaced with `*` of identical length —
  buffer length never changes.
- **REQ-RED-3** Pattern classes covered: email, SSN, credit card, phone,
  IPv4, VIN (17-char, no I/O/Q). Patterns are byte-level regexes.
- **REQ-RED-4** Credit-card matches must pass Luhn to count as `credit_card`;
  non-Luhn digit runs may still be masked by other matchers (over-masking is
  the safe direction, and is deliberate).
- **REQ-RED-5** Streaming mode consumes fixed-size chunks with a
  `MAX_PII_SPAN` (64-byte) carry so tokens straddling a chunk boundary are
  still seen whole; peak memory is O(chunk_size).
- **REQ-RED-6** Every pattern's longest match fits `MAX_PII_SPAN`; raising
  the constant is a spec-level change.
- **REQ-RED-7** Per-kind hit counts and bytes processed are recorded
  (`RedactionStats`) for observability and tests.
- **REQ-RED-8** `process_record` redacts both `prompt` and `response`,
  marks `pii_redacted: true`, and must not mutate the input record.

## Design notes

The carry tail may mask a *prefix* of a token that independently matches a
pattern (e.g. an email whose TLD-like fragment matches early); the masked
prefix plus non-matching suffix can leak a non-PII fragment. Accepted:
direction of error is over-masking.

## Anchors

| Req | Implementation | Tests |
|---|---|---|
| REQ-RED-1 | `worker/redaction.py` `redact_inplace` | `tests/test_redaction.py` `test_no_copy` |
| REQ-RED-2 | `redact_inplace` mask write | `test_length_preserved` |
| REQ-RED-3 | `PII_PATTERNS` | `test_email_masked`, `test_ssn_and_vin_masked` |
| REQ-RED-4 | `luhn_valid` + gate in `redact_inplace` | `test_credit_card_requires_luhn`, `TestLuhn` |
| REQ-RED-5 | `redact_stream` | `TestStreaming.test_boundary_straddling_match`, `test_large_stream_constant_output` |
| REQ-RED-6 | `MAX_PII_SPAN`; ctor guard | `test_chunk_size_must_exceed_overlap` |
| REQ-RED-7 | `RedactionStats` | asserted across `TestStreaming` |
| REQ-RED-8 | `worker/worker.py` `process_record` | `tests/test_worker.py` `TestProcessRecord` |

## Verification

```bash
cd worker && python3 -m unittest discover -s tests && ruff check .
```

## Open questions

- Pluggable NER stage behind the same in-place masking contract?
