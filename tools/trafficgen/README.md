# trafficgen

Synthetic LLM-traffic generator + lake verifier. Stdlib only (boto3 lazily
for S3 mode). Deterministic with `--seed`.

## Generate

```bash
# feed the worker/miner directly with JSONL files
python3 trafficgen.py generate --mode dir --count 1000 --seed 42 --out ./traffic

# hammer the ingestion API (exercises per-tenant 429s; check the http tally)
python3 trafficgen.py generate --mode api --count 500 --rate 100 \
  --api-url http://localhost:8080/v1/ingest

# feed a deployed miner, bypassing ingestion
python3 trafficgen.py generate --mode s3 --count 200 --bucket <data-lake-bucket>
```

Knobs:

- `--mix healthy=70,loop=6,retrieval=8,truncated=4,pii=6,injection=3,abuse=2,selfharm=1`
  — traffic composition (weights, normalized). Failure shapes intentionally
  match the redactor's patterns and the autorater's detector/safety rules.
- `--tenants 20 --zipf-s 1.2` — tenant count and skew (a few tenants
  dominate; `0` = uniform). Also what makes one tenant hit rate limits
  first.
- `--burst-duplicates 500` — appends near-identical loop failures under
  varying prompts: downstream, the autorater's dedup gate must hold
  `judge_calls` flat while `suppressed_by_dedup` climbs.
- `--rate 50` — records/second pacing (0 = as fast as possible).

## Verify (leak scan)

Run AFTER the worker has processed the traffic:

```bash
python3 trafficgen.py verify --lake /path/to/local/lake   # LocalCommitter output
python3 trafficgen.py verify --bucket <data-lake-bucket>  # deployed lake
```

Exit 1 on any of: raw PII present (email/SSN/Luhn-valid card/VIN) in stored
prompt/response, object stored outside its tenant's `tenants/<id>/` prefix,
or an empty lake. `missing_pii_redacted_flag` is reported but non-fatal.

## Typical loops

```bash
# 1. redaction correctness, no cloud:
python3 trafficgen.py generate --mode dir --count 500 --seed 1 --out /tmp/t
for f in /tmp/t/*.jsonl; do LOCAL_DATA_DIR=/tmp/lake python3 ../../worker/worker.py --local-file "$f"; done
python3 trafficgen.py verify --lake /tmp/lake

# 2. rate limiting: run the API with tight limits, watch the 429 tally:
TENANT_RATE_PER_SEC=5 TENANT_BURST=10 go run .   # in ingestion/
python3 trafficgen.py generate --mode api --count 300 --tenants 3

# 3. autorater cost gate: point the miner's LOCAL_DATA_DIR at --mode dir
#    output with --burst-duplicates 500 and read the miner_stats line.
```
