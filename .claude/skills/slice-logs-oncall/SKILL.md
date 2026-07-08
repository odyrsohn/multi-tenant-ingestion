---
name: slice-logs-oncall
description: Slice ingestion/worker logs by tenant, failure mode, language, client/environment, or serving model during an on-call investigation. Use when someone reports "Tenant X is seeing failures" or asks to filter by language/platform/model.
---

# Slice logs for on-call debugging

Both services emit one canonical JSON envelope (`service`, `env`, snake_case
`msg` event name, plus slice-dimension keys). Spec anchors:
`docs/sdd/specs/SPEC-001-ingestion-api.md` REQ-API-9,
`SPEC-002-pii-redaction.md` REQ-RED-9/10, `SPEC-004-pipeline-infra.md`
REQ-INF-10/11. Design: `.plan/standardized-logging.md`.

## Fastest path: saved queries

Terraform provisions five saved Logs Insights queries
(`<app>-<env>/<slice>` in the CloudWatch console → Logs Insights → Saved
queries → log groups `.../ingestion` + `.../worker`):

| Query | Answers |
|---|---|
| `by-tenant` | "Show me only Tenant A's logs" — edit the `tenant_id` literal, run |
| `by-failure-mode` | "Filter to hallucination / ASR-TTS-style failures" — edit the `failure_mode` values |
| `by-language` | "Spanish-only regressions" — edit the `lang` regex |
| `by-client` | "AAOS 12 only" — edit `client_platform`/`client_os_version` |
| `by-serving-model` | "Compare model X vs Y" — groups by `serving_model` already |

Open one, edit the literal filter value, run. No new query-writing needed
for the common case.

## Hand-written query template

```
fields @timestamp, service, msg, tenant_id, failure_mode, lang, client_platform, client_os_version, serving_model, record_id
| filter tenant_id = "TENANT_A"          # any subset of these filters
  and failure_mode = "rate_limited"
  and lang like /^es/
  and client_platform = "aaos"
| sort @timestamp desc
| limit 200
```

Combine filters freely — they're just JSON field equality/regex on the
envelope. `stats count() by <dim>, bin(5m)` turns any slice into a rate
chart.

## Live events you'll see

| Event | Service | Key fields |
|---|---|---|
| `tenant_throttled` | ingestion-api | `tenant_id`, `failure_mode=rate_limited` |
| `publish_failed` | ingestion-api | `tenant_id`, `failure_mode=publish_error` |
| `record_ingested` (sampled) | ingestion-api | `tenant_id`, `lang`, `serving_model`, `client_platform`, `client_os_version` |
| `record_redacted` | redaction-worker | `tenant_id`, `record_id`, `lang`, `client_platform`, `serving_model`, `hits`, `hits_by_kind` |
| `record_unprocessable` | redaction-worker | `failure_mode=poison_message`, `message_id`, `error` |

`record_ingested` is sampled (`INGEST_LOG_SAMPLE`, default 1-in-100) — for
an exact per-request audit trail of one tenant during an outage, correlate
with `record_redacted`/`record_unprocessable` instead, or temporarily set
`INGEST_LOG_SAMPLE=1` on the task and redeploy.

## Extending

New slice dimension → add the field to `Record`/`Client` (Go) and thread it
through `obslog.log_event` calls (Python), then add a saved query in
`iac/aws/queries.tf`. Never repurpose an existing key for a new meaning.
