---
name: add-pii-pattern
description: Add or change a PII detection/masking pattern in the redaction worker. Use when a new PII class (e.g. IBAN, license plate, phone format) must be masked, or an existing pattern over/under-matches.
---

# Add a PII redaction pattern

Spec anchor: `docs/sdd/specs/SPEC-002-pii-redaction.md` (REQ-RED-*). Update
the spec's Requirements + Anchors table in the same change.

## Steps

1. **Pattern** — add a byte-level regex to `PII_PATTERNS` in
   `worker/redaction.py`. Rules:
   - `rb"..."` bytes pattern (the pipeline never decodes; that is what keeps
     it zero-copy).
   - Longest possible match must fit `MAX_PII_SPAN` (64). If it can't,
     raise `MAX_PII_SPAN` explicitly — it sizes the chunk-overlap carry in
     `redact_stream`, so document why in a comment.
   - Prefer `\b` anchors to cut false positives; over-masking is acceptable,
     leaking is not.
2. **Validation hook (optional)** — checksum-style validation goes inside
   `redact_inplace`, following the `credit_card` + `luhn_valid` example
   (skip the mask only when validation fails; other patterns may still
   mask the span — that's fine).
3. **Tests** — extend `worker/tests/test_redaction.py`:
   - positive: pattern masked, buffer length preserved, no copy (`id()` check
     pattern already exists).
   - negative: near-miss text untouched (assert via `stats.hits`, not raw
     bytes, if other patterns can also match the text).
   - boundary: if the token can exceed ~32 bytes, add a chunk-straddling
     case modeled on `TestStreaming.test_boundary_straddling_match`.
4. **Mirror the shape in autorater** (optional but expected for leak
   detection): the `pii_leak` rules in the autorater repo's
   `miner/miner/safety.py` mirror these shapes as str-regexes.

## Verify

```bash
cd worker
python3 -m unittest discover -s tests
ruff check . && ruff format --check .
python3 worker.py --local-file /tmp/sample.jsonl   # eyeball hits in the log
```
