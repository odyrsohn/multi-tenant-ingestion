# multi-tenant-ingestion

Multi-tenant LLM traffic ingestion (Go) → queue → PII redaction worker
(Python) → tenant-isolated data lake. **Multi-cloud**: Terraform in
`iac/aws` (us-east-1) AND `iac/azure` (eastus) — both valid targets.
Diagrams: `docs/architecture.md`. Specs: `docs/sdd/`.

## Components & commands

| Component | Path | Test / lint |
|---|---|---|
| Ingestion API (Go 1.25) | `ingestion/` | `go test -race ./...` · `gofmt -l .` · `go vet ./...` |
| Redaction worker (Py 3.12) | `worker/` | `python3 -m unittest discover -s tests` · `ruff check .` · `ruff format --check .` |
| Terraform (BOTH roots) | `iac/aws/`, `iac/azure/` | per root: `terraform fmt -check -recursive` · `terraform init -backend=false && terraform validate` |

Local stack: `docker compose up --build` (LocalStack SQS, API on :8080).
Worker without AWS: `python3 worker/worker.py --local-file <file>.jsonl`.

## Multi-cloud

Two sibling IaC roots — keep them **symmetric**: a resource added to one is
added to the other in the same change, or the gap is recorded in
`docs/cloud-portability.md` (the S3↔Blob / SQS↔Service Bus translation
table lives there). The app layer picks its backend from
`CLOUD_PROVIDER=aws|azure` (unset = local/dev fallbacks; unknown = fail
fast): `queue.FromEnv` (Go), `committer_from_env` + `worker.main` (Python).
Azure SDKs are lazily imported exactly like boto3 — tests never need cloud
credentials.

## Hard conventions

- **Tags**: every AWS resource inherits the five `app:*` cost tags from the
  provider `default_tags` block in `iac/aws/main.tf`. Never set `app:*` tags on
  individual resources.
- **Tenant isolation**: all objects live under `tenants/<tenant_id>/...`;
  IAM in `iac/aws/iam.tf` is prefix-scoped per tenant. `worker/storage.py::object_key`
  rejects tenant IDs containing `/` or `..` — keep it that way.
- **Redaction is byte-level and in place**: `worker/redaction.py` masks a
  `bytearray` through `memoryview`; never introduce a code path that copies
  the full payload. New patterns must fit within `MAX_PII_SPAN` (64 bytes)
  or raise it deliberately (it sizes the chunk-overlap carry).
- **Over-masking is the safe direction**: false-positive masking of digit
  runs is acceptable; leaking PII is not. Tests assert on matcher stats when
  patterns overlap (see `test_redaction.py::test_credit_card_requires_luhn`).
- **Secrets**: none today. If one is added, declare an SSM SecureString at
  `/projects/multi-tenant-ingestion/<NAME>` with `ignore_changes = [value]`
  (see `iac/README.md`) — never a plain env var or tfvars entry.
- **Rate limiter**: per-tenant token bucket in `ingestion/ratelimit/`; lazy
  refill, no timer goroutines, janitor evicts idle tenants. Tune via
  `TENANT_RATE_PER_SEC` / `TENANT_BURST` env vars, not code constants.

## Workflow

- PRs run lint/tests, `terraform validate`, `tflint`, and post a
  `terraform plan` comment; merge to `main` applies and deploys (OIDC).
- `.claude/skills/` holds step-by-step guides for the five most common
  changes (new PII pattern, new tenant, rate-limit tuning, new IaC
  resource, local E2E smoke).
- Specs in `docs/sdd/specs/` are spec-anchored: behavior changes start by
  updating the matching `SPEC-*` requirement and its Anchors table.

## Test data

`tools/trafficgen/` generates synthetic traffic (failure/PII/safety mixes,
Zipf tenants, `--seed` deterministic; default `--langs`/`--clients`/`--models`
mixes so every generated record carries all five on-call slice dimensions)
with three sinks (`dir`/`api`/`s3`) and a `verify` leak-scanner for the lake.
Run its tests from `tools/trafficgen/`: `python3 -m unittest discover -s tests`.

## Structured logging (canonical envelope)

Both services emit single-line JSON: `time`, `level`, `msg` (a **stable
snake_case event name**, not prose), `service`, `env`, plus whichever
slice-dimension keys are known: `tenant_id`, `failure_mode`, `lang`,
`client_platform`/`client_os_version`, `serving_model`, `record_id`. Go uses
`log/slog` with base attrs via `.With(...)`; Python uses `worker/obslog.py`
(`configure()` once, `log_event(logger, "event_name", **fields)`
everywhere). **Never log prompt/response content.**

Event names + field keys are a compatibility contract — CloudWatch metric
filters (`iac/aws/observability.tf`) and the five saved Logs Insights queries
(`iac/aws/queries.tf`: `by-tenant`, `by-failure-mode`, `by-language`,
`by-client`, `by-serving-model`) match on them. Renaming one means moving
the filter/query in the same change. Full design: `.plan/standardized-logging.md`.
