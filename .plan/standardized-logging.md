# Plan — Standardized, sliceable logging (multi-tenant-ingestion)

Goal: every service emits single-line JSON logs with one canonical envelope
so on-call can slice instantly by **tenant**, **failure mode**, **language**,
**client/environment**, and **serving model** — in CloudWatch Logs Insights,
without grepping or re-deploying.

## Canonical log envelope (shared across all three repos)

Every log line is JSON with:

| Key | Req | Notes |
|---|---|---|
| `time`, `level`, `msg` | ✔ | `msg` is a **stable snake_case event name** (machine key, not prose): `record_ingested`, `tenant_throttled`, `record_redacted`, `publish_failed`, … |
| `service` | ✔ | `ingestion-api` \| `redaction-worker` |
| `env` | ✔ | dev/staging/prod (from env var) |
| `tenant_id` | when known | slice dim 1 |
| `failure_mode` | on failures | slice dim 2 — standardized key name everywhere (not `failure_type`/`error`) |
| `lang` | when known | slice dim 3 — BCP-47 (`es`, `en-US`), `und` if absent |
| `client_platform`, `client_os_version` | when known | slice dim 4 — normalized lowercase (`aaos`/`chromeos`/`ios`/`android`), version string |
| `serving_model` | when known | slice dim 5 — the model that served the traffic (NOT the judge) |
| `record_id` | when known | correlation across services |

Rules: never log prompt/response content (PII); ids and metadata only.
Event names and slice keys are a compatibility contract (metric filters,
saved queries, dashboards depend on them).

## Gap analysis (today)

| Where | State | Problem |
|---|---|---|
| `ingestion/main.go` | slog JSON | ✔ format, but no `service`/`env` base attrs; event msgs are prose |
| `ingestion/server/server.go` | `tenant throttled` event | prose msg; no lang/client/model on any event |
| Record schema (`server.go::Record`) | has `model` (unused downstream), `metadata` | **no `lang`, no `client`** — dims 3/4 cannot exist until the schema carries them |
| `worker/worker.py` | **plain-text logs** (`logging.basicConfig(format=...)`) | not JSON ⇒ not sliceable; redaction event is prose with `tenant=` inline |
| `iac/observability.tf` | `RedactedRecords` filter matches text term `redacted`; throttle filter matches `{ $.msg = "tenant throttled" }` | both tied to prose msgs; must migrate with the event-name change |

## Work items

1. **Schema (the enabler)** — extend `Record` in `ingestion/server/server.go`:
   `lang string`, `client struct{ Platform, OSVersion, AppVersion string }`;
   normalize on ingest (lowercase platform, trim lang); keep all optional.
   Propagates automatically through SQS → worker → lake (worker copies the
   record). Update SPEC-001 REQ-API-* + tests.
2. **Go logger base attrs** — in `main.go`:
   `logger = slog.New(handler).With("service", "ingestion-api", "env", os.Getenv("APP_ENV"))`.
   Rename event msgs to snake_case: `tenant_throttled`, `publish_failed`,
   `server_started`. Add sampled `record_ingested` (1-in-N via env
   `INGEST_LOG_SAMPLE`, default 100 — cost control) carrying all five dims.
3. **Python worker JSON logging** — add `worker/obslog.py`: a
   `logging.Formatter` emitting the envelope (service=`redaction-worker`),
   plus helper `log_event(msg, **fields)`. Convert `worker.py`/`storage.py`
   logs. New event `record_redacted`: `tenant_id`, `record_id`, `lang`,
   `client_platform`, `serving_model`, `hits` (per-kind counts), never the
   content.
4. **Metric-filter migration** (breaking rename — do atomically with 2/3):
   in `iac/observability.tf` change patterns to
   `{ $.msg = "tenant_throttled" }` and `{ $.msg = "record_redacted" }`.
   Update SPEC-004 REQ-INF-10 anchors.
5. **Saved Logs Insights queries** (`aws_cloudwatch_query_definition`, new
   `iac/queries.tf`) — the on-call menu, one per slice question:
   - `by-tenant`: `fields @timestamp, msg, failure_mode, record_id | filter tenant_id = "TENANT_A" | sort @timestamp desc`
   - `by-failure-mode`: `filter ispresent(failure_mode) | stats count() by failure_mode, bin(5m)`
   - `by-language`: `filter lang like /^es/ and ispresent(failure_mode) | stats count() by failure_mode`
   - `by-client`: `filter client_platform = "aaos" and client_os_version like /^12/ | stats count() by msg, tenant_id`
   - `by-model`: `filter ispresent(serving_model) | stats count() by serving_model, failure_mode`
6. **trafficgen** — generate the new dims: `--langs es=30,en=60,de=10`,
   client mix (`aaos:12`, `aaos:13`, `chromeos:120`, `ios:17`), serving
   model mix (`claude-sonnet-5`, `oss-fallback-7b`); `verify` asserts the
   fields survive the pipeline into the lake. Update shape tests.
7. **Docs**: SPEC-001/002/004 requirement + anchor updates; CLAUDE.md
   contract section gains the envelope keys; `run-e2e-smoke` skill asserts
   one sliceable event.

## Acceptance (the five on-call questions, answered here)

1. Tenant outage → run saved query `by-tenant` with the tenant id.
2. Failure mode → `by-failure-mode` (this repo surfaces worker/API failure
   modes; hallucination/ASR-TTS classifications live in the autorater repo,
   same key name so cross-account Logs Insights works).
3. Spanish-only regressions → `by-language` (`lang` now flows from ingest).
4. AAOS 12 / ChromeOS → `by-client`.
5. Model comparison → `by-model` on `serving_model`.

## Rollout order & risks

1→2→3 (schema + emitters), then 4 (filters, same deploy), then 5–7.
Risk: metric-filter rename briefly zeroes `ThrottledRequests`/`RedactedRecords`
history continuity — acceptable; note in the PR. Log volume: `record_ingested`
is sampled; redaction events only fire on hits.
