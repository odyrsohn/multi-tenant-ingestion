---
name: run-e2e-smoke
description: Run the local end-to-end smoke test (ingest → rate limit → redact → tenant-prefixed commit). Use before merging any change to the API, worker, or redaction logic.
---

# Local E2E smoke test

Two modes. Run at least the fast one before merging pipeline changes.

## Fast mode (no Docker, ~30s)

```bash
# 1. API in local log-sink mode (no SQS): rate-limit path
cd ingestion
INGEST_LOG_SAMPLE=1 TENANT_RATE_PER_SEC=1 TENANT_BURST=2 go run . > /tmp/api.log 2>&1 &
for i in 1 2 3; do curl -s -o /dev/null -w "req$i: %{http_code}\n" \
  -X POST localhost:8080/v1/ingest \
  -d '{"tenant_id":"acme","prompt":"my ssn is 123-45-6789","response":"ok","lang":"es","model":"claude-sonnet-5","client":{"platform":"aaos","os_version":"12"}}'; done
curl -s -o /dev/null -w "other-tenant: %{http_code}\n" \
  -X POST localhost:8080/v1/ingest -d '{"tenant_id":"globex","prompt":"x"}'
kill %1
# expect: 202 202 429, other-tenant 202 (isolation)
grep '"msg":"record_ingested"' /tmp/api.log | grep -q '"lang":"es"' && echo "slice dims logged" || echo "MISSING SLICE DIMS"
grep '"msg":"tenant_throttled"' /tmp/api.log | grep -q '"failure_mode":"rate_limited"' && echo "throttle event ok" || echo "MISSING THROTTLE EVENT"

# 2. Worker file mode: redaction + tenant-prefixed commit
cd ../worker
cat > /tmp/smoke.jsonl <<'EOF'
{"tenant_id":"acme","prompt":"ssn 123-45-6789 email a@b.co","response":"noted","lang":"es","model":"claude-sonnet-5","client":{"platform":"aaos","os_version":"12"}}
EOF
LOCAL_DATA_DIR=/tmp/smoke-lake python3 worker.py --local-file /tmp/smoke.jsonl > /tmp/worker.log 2>&1
# expect: /tmp/smoke-lake/tenants/acme/YYYY/MM/DD/*.json with masked values
grep -r "123-45-6789" /tmp/smoke-lake && echo "LEAK!" || echo "clean"
grep '"msg": "record_redacted"' /tmp/worker.log | grep -q '"lang": "es"' && echo "slice dims logged" || echo "MISSING SLICE DIMS"
```

## Full mode (Docker + LocalStack)

```bash
docker compose up --build
curl -s -X POST localhost:8080/v1/ingest \
  -d '{"tenant_id":"acme","prompt":"my ssn is 123-45-6789","response":"noted"}'
# expect {"status":"queued"}; worker container logs the redaction and commit
```

## Pass criteria

- 429 only after burst is exhausted, with `Retry-After` header; other
  tenants unaffected.
- No raw PII in committed objects; object keys start `tenants/<tenant_id>/`.
- Unit suites green: `cd ingestion && go test -race ./...`,
  `cd worker && python3 -m unittest discover -s tests`.
