# SPEC-004 — Queueing, storage & delivery infrastructure

| | |
|---|---|
| Status | Active |
| Owner | mlops-platform |
| Anchors verified | branch `feature/sdd-and-skills` |

## Context

The pipeline's durability, poison-message handling, storage cost decay and
deployment path are all IaC-defined (`iac/`, region `us-east-1`).

## Goals / Non-goals

- Goals: at-least-once delivery with a poison-message escape hatch, cost
  attribution by construction, encrypted storage with automatic tiering,
  keyless CI/CD.
- Non-goals: multi-region, cross-account replication.

## Requirements

- **REQ-INF-1** Ingestion queue uses long polling (20s) and a redrive policy
  parking messages in a DLQ after 5 receives; a CloudWatch alarm fires when
  the DLQ is non-empty.
- **REQ-INF-2** The worker deletes a message only after a successful commit;
  unprocessable messages are left for redrive (never deleted, never ack'd).
- **REQ-INF-3** Data lake: SSE-KMS, versioning, public access blocked,
  TLS-only bucket policy. Staging/prod use a CMK with rotation; dev uses the
  AWS-managed `aws/s3` key by default (`enable_customer_managed_key`).
- **REQ-INF-4** Lifecycle: `tenants/` objects transition STANDARD→IA (30d)
  →GLACIER (180d); noncurrent versions expire at 30d; incomplete multipart
  uploads abort at 7d.
- **REQ-INF-5** All resources inherit the five `app:*` tags via provider
  `default_tags` — no per-resource `app:*` tags anywhere.
- **REQ-INF-6** CI: PRs run Go/Python lint+tests, `terraform validate`,
  `tflint`, and post a plan comment; merge to main applies Terraform and
  rolls both ECS services. AWS auth is GitHub OIDC (no static keys).
- **REQ-INF-7** Secrets (when introduced) are SSM SecureStrings at
  `/projects/multi-tenant-ingestion/<NAME>` declared in Terraform with
  `ignore_changes = [value]`; values set manually (see `iac/README.md`).
- **REQ-INF-8** Queue-health alarms notify the ops SNS topic (with
  `ok_actions` and `treat_missing_data = notBreaching`):
  oldest-message age > threshold (worker stalled), sustained backlog,
  DLQ non-empty, and DLQ *rising* (growth-rate metric math — active
  poisoning, distinct from a parked one-off).
- **REQ-INF-9** Two CloudWatch dashboards exist per env: **business**
  (estimated AWS charges by service, ingested volume/day, data-lake size by
  storage tier, object count, Cost Explorer tag link) and **ops** (queue
  depth + oldest-message age, throughput, DLQ depth, throttled requests,
  redacted records, alarm status). Billing widgets read `AWS/Billing` in
  us-east-1 and require billing alerts enabled once per account.
- **REQ-INF-10** Both services log the canonical envelope (`service`, `env`,
  snake_case `msg` event name; see SPEC-001 REQ-API-9, SPEC-002 REQ-RED-9/10)
  to stdout, captured into per-service CloudWatch log groups
  (`.../ingestion`, `.../worker`). Metric filters match on `$.msg` (not
  free text) and lift `tenant_throttled` → `ThrottledRequests`,
  `record_redacted` → `RedactedRecords`, `record_unprocessable` →
  `UnprocessableRecords`, all in the `Ingestion/<env>` namespace. Event
  names + these metric names are a compatibility contract — renaming either
  must move filters and dashboards atomically.
- **REQ-INF-11** Five saved CloudWatch Logs Insights queries
  (`aws_cloudwatch_query_definition`, named `<app>-<env>/<slice>`) give
  on-call the standard slices without hand-written queries: `by-tenant`,
  `by-failure-mode`, `by-language`, `by-client`, `by-serving-model`. Each
  filters/groups on canonical envelope keys only.
- **REQ-INF-12** The IaC is **multi-cloud**: two sibling root modules
  (`iac/aws`, `iac/azure`) with identical variable names and symmetric
  outputs; both must `terraform validate` in CI on every change; a resource
  added to one root is added to the other in the same change or the gap is
  recorded in `docs/cloud-portability.md`. The Azure root mirrors every
  capability (Service Bus ≙ SQS+DLQ, Blob+CMK+lifecycle ≙ S3+KMS, ABAC ≙
  prefix IAM, Monitor/Log Analytics ≙ CloudWatch, saved searches ≙ saved
  queries) with the documented gaps (no message-age metric, no metric math).
- **REQ-INF-13** The app layer selects its cloud backend from
  `CLOUD_PROVIDER` (`aws`|`azure`; unset = legacy/local behavior; unknown
  values fail fast). Adapters: `queue.FromEnv` →
  `SQSPublisher`/`ServiceBusPublisher`; `committer_from_env` →
  `S3Committer`/`BlobCommitter`; worker main → `run_sqs_loop`/
  `run_servicebus_loop` (Azure dead-letters poison messages explicitly).
  Azure SDKs are lazily imported — local dev/tests need neither cloud's SDK
  credentials.

## Anchors

| Req | Implementation | Tests / gates |
|---|---|---|
| REQ-INF-1 | `iac/aws/sqs.tf` | `terraform validate`; alarm resource review |
| REQ-INF-2 | `worker/worker.py` `run_sqs_loop` | poison path: except-branch leaves message |
| REQ-INF-3 | `iac/aws/s3.tf` (KMS, versioning, policy) | validate + plan review |
| REQ-INF-4 | `iac/aws/s3.tf` lifecycle rule | validate + plan review |
| REQ-INF-5 | `iac/aws/main.tf` `default_tags` | grep: no `app:` tags outside main.tf |
| REQ-INF-6 | `.github/workflows/ci-cd.yml` | CI run itself |
| REQ-INF-7 | convention in `iac/README.md` | n/a (none declared yet) |
| REQ-INF-8 | `iac/aws/observability.tf` alarms; `iac/aws/sqs.tf` `dlq_not_empty` | validate + plan review |
| REQ-INF-9 | `iac/aws/observability.tf` `aws_cloudwatch_dashboard.business` / `.ops` | validate + console review after apply |
| REQ-INF-10 | `iac/aws/observability.tf` log groups + `throttled`/`redacted`/`unprocessable` metric filters; emitters in `server.go`/`worker.py` | `server_test.go`, `test_worker.py` structured-event tests; live E2E in `.plan/standardized-logging.md` |
| REQ-INF-11 | `iac/aws/queries.tf` `aws_cloudwatch_query_definition.oncall`; Azure twin `iac/azure/queries.tf` | `terraform validate`; query text review against emitted field names |
| REQ-INF-12 | `iac/aws/*` + `iac/azure/*`; CI matrix in `.github/workflows/ci-cd.yml` | `terraform validate` both roots (CI matrix) |
| REQ-INF-13 | `ingestion/queue/fromenv.go`, `queue/servicebus.go`; `worker/storage.py` `BlobCommitter`/`committer_from_env`; `worker/worker.py` `run_servicebus_loop`/`handle_servicebus_message` | `queue/queue_test.go` `TestFromEnv*`, `TestServiceBusPublisher*`; `worker/tests/test_azure_adapters.py` |

## Verification

```bash
for root in iac/aws iac/azure; do
  (cd "$root" && terraform fmt -check -recursive \
    && terraform init -backend=false && terraform validate)
done
grep -rn '"app:' iac/ --include='*.tf' | grep -v main.tf && echo "TAG VIOLATION" || echo ok
cd ingestion && go test -race ./queue/...     # provider selection + adapters
cd ../worker && python3 -m unittest tests.test_azure_adapters
```

## Open questions

- DLQ redrive-to-source automation after worker fixes?
