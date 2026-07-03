# SPEC-001 — Ingestion API & per-tenant rate limiting

| | |
|---|---|
| Status | Active |
| Owner | mlops-platform |
| Anchors verified | branch `feature/sdd-and-skills` |

## Context

Production LLM traffic (prompt/response pairs) enters the platform through
one HTTP API. The API must protect the downstream queue from noisy tenants
without letting one tenant's burst starve another, and must fail loudly on
malformed input rather than enqueue garbage.

## Goals / Non-goals

- Goals: validated ingestion, per-tenant fairness, bounded memory at any
  tenant cardinality, honest error semantics.
- Non-goals: authn/z (upstream gateway concern), payload transformation
  (worker concern), durability beyond the SQS handoff.

## Requirements

- **REQ-API-1** `POST /v1/ingest` accepts a JSON record and returns `202`
  with `{"status":"queued"}` after a successful queue publish.
- **REQ-API-2** Malformed JSON → `400`; missing `tenant_id` or both
  `prompt`+`response` empty → `422`; queue publish failure → `502`.
  Request bodies are capped at 1 MiB.
- **REQ-API-3** Rate limiting is a token bucket evaluated **per tenant_id**:
  sustained `TENANT_RATE_PER_SEC` tokens/s, burst capacity `TENANT_BURST`.
  Exhaustion → `429` with a `Retry-After` header.
- **REQ-API-4** One tenant's consumption never affects another tenant's
  budget (isolation).
- **REQ-API-5** Limiter memory is bounded: buckets refill lazily (no timer
  per tenant) and tenants idle past the TTL are evicted by a single janitor.
- **REQ-API-6** Records are enqueued with the tenant as an SQS message
  attribute and a server-set `received_at` (UTC).
- **REQ-API-7** Without `SQS_QUEUE_URL` the API runs in a local log-sink
  mode (dev), logging instead of publishing.

## Design notes

Bucket state: `map[tenant]*bucket` behind RWMutex with per-bucket mutex;
refill amount computed from elapsed time on access. Janitor interval is half
the idle TTL. Graceful shutdown drains via `http.Server.Shutdown`.

## Anchors

| Req | Implementation | Tests |
|---|---|---|
| REQ-API-1 | `ingestion/server/server.go` `handleIngest` | `server/server_test.go` `TestIngestAccepted` |
| REQ-API-2 | `ingestion/server/server.go` `handleIngest`, `maxBodyBytes` | `TestValidation`, `TestQueueFailureReturns502` |
| REQ-API-3 | `ingestion/ratelimit/ratelimit.go` `Allow`; env in `main.go` | `ratelimit_test.go` `TestBurstThenExhaust`, `TestRefill`; `server_test.go` `TestRateLimitReturns429` |
| REQ-API-4 | `ratelimit.go` per-tenant buckets | `TestTenantIsolation` |
| REQ-API-5 | `ratelimit.go` `janitor`, `evictIdle` | `TestEviction`, `TestConcurrentAccess` |
| REQ-API-6 | `ingestion/queue/queue.go` `SQSPublisher.Publish` | covered via `capturePublisher` in server tests |
| REQ-API-7 | `ingestion/queue/queue.go` `LogPublisher`; wiring in `main.go` | manual (see skill `run-e2e-smoke`) |

## Verification

```bash
cd ingestion && gofmt -l . && go vet ./... && go test -race ./...
# live 429 semantics: .claude/skills/run-e2e-smoke
```

## Open questions

- Should 429 include the estimated refill time instead of a fixed
  `Retry-After: 1`?
