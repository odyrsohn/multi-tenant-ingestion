---
name: tune-rate-limits
description: Change per-tenant rate limiting (rate, burst, idle eviction) on the ingestion API. Use when a tenant hits 429s legitimately or when protecting the queue from a noisy tenant.
---

# Tune per-tenant rate limits

The limiter is a per-tenant token bucket (`ingestion/ratelimit/ratelimit.go`):
lazy refill on access, one janitor goroutine, idle tenants evicted. Limits
are runtime configuration, NOT code constants.
Spec anchor: `docs/sdd/specs/SPEC-001-ingestion-api.md` (REQ-API-3..5).

## Steps

1. **Config change (normal case)** — set env vars where the API runs:
   - `TENANT_RATE_PER_SEC` (default 50) — sustained tokens/second/tenant
   - `TENANT_BURST` (default 100) — bucket capacity (max burst)
   Locations: `docker-compose.yml` (local), the ingestion task/service env
   in the deployment target (CI deploy job rolls ECS service `ingestion`
   on cluster `llm-ingestion`).
2. **Semantics to keep in mind**:
   - Limits are per `tenant_id`, isolated — one tenant exhausting its bucket
     never affects another (`TestTenantIsolation`).
   - 429 responses carry `Retry-After: 1`.
   - Idle TTL (10 min) is set in `ingestion/main.go` where `ratelimit.New`
     is called; change there if tenant cardinality/memory is a concern.
3. **Behavioral change (rare)** — anything beyond numbers (per-tenant
   overrides, weighted tiers) goes in `ratelimit.go`; keep the lock pattern
   (RWMutex map + per-bucket mutex) and extend `ratelimit_test.go`,
   including the concurrency test.

## Verify

```bash
cd ingestion && go test -race ./...
# live check of the 429 path:
TENANT_RATE_PER_SEC=1 TENANT_BURST=2 go run . &
for i in 1 2 3; do curl -s -o /dev/null -w "%{http_code}\n" \
  -X POST localhost:8080/v1/ingest -d '{"tenant_id":"t","prompt":"x"}'; done
# expect: 202 202 429
```
