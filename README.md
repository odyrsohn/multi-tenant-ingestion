# Multi-Tenant LLM Ingestion & PII Redaction Pipeline

Production LLM traffic (prompts/responses) enters through a rate-limited Go
API, flows through SQS, is scrubbed of PII by a streaming Python worker, and
lands in a tenant-isolated S3 data lake.

```
client ──POST /v1/ingest──▶ ingestion (Go)          worker (Python)
                            │ per-tenant             │ zero-copy PII redaction
                            │ token-bucket           │
                            ▼                        ▼
                           SQS ────────────▶ consume ──▶ S3 tenants/<tenant_id>/...
                            │ (redrive x5)
                            ▼
                           DLQ
```

Diagrams: [docs/architecture.md](docs/architecture.md)

## Repository layout

```
├── ingestion/           Go API: validation, per-tenant token-bucket limiter, SQS publish
│   ├── ratelimit/       lock-striped lazy-refill token buckets, idle-tenant eviction
│   ├── queue/           SQS publisher + local log sink
│   └── server/          HTTP handlers
├── worker/              Python worker: zero-copy streaming redaction, S3 commit
│   ├── redaction.py     in-place bytearray/memoryview masking, chunk-overlap streaming
│   ├── storage.py       tenant-prefixed committers (S3 / local)
│   └── worker.py        SQS loop + --local-file dev mode
├── iac/aws/             Terraform: SQS+DLQ, S3 data lake, per-tenant IAM, default_tags
├── iac/azure/           Terraform twin: Service Bus, Blob+CMK, ABAC, Monitor (see below)
├── .github/workflows/   lint/test → tf validate both roots → plan/apply active provider
├── docs/finops-policy.md
└── docker-compose.yml   full local stack via LocalStack
```

## Multi-cloud (AWS + Azure)

Both providers are valid deployment targets: two sibling Terraform roots
with identical conventions, and the app layer switches backends with one
env var (`CLOUD_PROVIDER=aws|azure` — SQS↔Service Bus publisher/consumer,
S3↔Blob committer, selected at startup, lazily imported). The full service
translation table (S3↔Blob, SQS↔Service Bus, IAM↔ABAC, KMS↔Key Vault,
CloudWatch↔Azure Monitor, …), env matrix, and known gaps live in
[docs/cloud-portability.md](docs/cloud-portability.md).

## Local setup

```bash
docker compose up --build         # ingestion :8080, worker, LocalStack SQS

curl -s -X POST localhost:8080/v1/ingest \
  -d '{"tenant_id":"acme","prompt":"my ssn is 123-45-6789","response":"noted"}'
# → {"status":"queued"}; worker logs a redaction and commits to /data
```

Without Docker:

```bash
cd ingestion && go test ./... && go run .                    # local log-sink mode
cd worker && python -m unittest discover -s tests            # no AWS deps needed
python worker/worker.py --local-file samples.jsonl           # file-based dev run
```

Hammer one tenant to see the 429 path: the limiter defaults to
`TENANT_RATE_PER_SEC=50`, `TENANT_BURST=100`, isolated per `tenant_id`.

## Synthetic traffic & leak verification

`tools/trafficgen/` generates realistic traffic (configurable mix of healthy
records, failure shapes, embedded PII, safety tripwires; Zipf tenant skew;
deterministic seeds) and leak-scans the lake after redaction:

```bash
cd tools/trafficgen
python3 trafficgen.py generate --mode dir --count 1000 --seed 42 --out /tmp/t
for f in /tmp/t/*.jsonl; do LOCAL_DATA_DIR=/tmp/lake python3 ../../worker/worker.py --local-file "$f"; done
python3 trafficgen.py verify --lake /tmp/lake     # exit 1 on any PII leak
```

`--mode api` drives the live API (tallies 202/429), `--mode s3` feeds a
deployed lake. Details: [tools/trafficgen/README.md](tools/trafficgen/README.md).

## Dashboards & alarms

Terraform provisions two CloudWatch dashboards per env: **`…-business`**
(estimated charges by service, ingested volume/day, lake size by storage
tier + Cost Explorer tag link) and **`…-ops`** (queue depth, oldest-message
age, throughput, DLQ, throttles, redactions, alarm status). Queue-health
alarms (message age, backlog, DLQ non-empty, DLQ rising) notify the
the account-wide `critical-alerts` SNS topic (aya-ops `infra/alerts`).

## Structured logging & on-call slicing

Both services emit single-line JSON with a canonical envelope (`service`,
`env`, a stable snake_case `msg` event name) plus, whenever known, five
slice dimensions: `tenant_id`, `failure_mode`, `lang`, `client_platform`/
`client_os_version`, `serving_model`. Five saved CloudWatch Logs Insights
queries (`iac/aws/queries.tf`) answer the standard on-call questions —
"Tenant A only", "which failure mode", "Spanish-only", "AAOS 12 only",
"model A vs model B" — by editing one literal. Details:
[.claude/skills/slice-logs-oncall](.claude/skills/slice-logs-oncall/SKILL.md),
design: [.plan/standardized-logging.md](.plan/standardized-logging.md).

## Deployment

1. PR → CI runs Go/Python lint+tests, `terraform validate`, `tflint`, and
   posts `terraform plan` as a PR comment.
2. Merge to `main` → `terraform apply`, then both images are built, pushed to
   ECR, and the ECS services are rolled.
3. Auth is GitHub OIDC → AWS IAM roles (`AWS_TERRAFORM_ROLE_ARN`,
   `AWS_DEPLOY_ROLE_ARN` secrets); no static keys.

Runtime configuration comes from Terraform outputs: `SQS_QUEUE_URL` (both
services) and `DATA_LAKE_BUCKET` (worker).

## Tenant isolation

- Storage: every object keyed `tenants/<tenant_id>/YYYY/MM/DD/<id>.json`;
  per-tenant IAM policies (`iac/aws/iam.tf`) allow access only within the
  tenant's own prefix, with `s3:prefix`-conditioned listing.
- Compute: the token bucket is evaluated per `tenant_id` in memory (native
  mutexes + lazy refill, no Redis), so one noisy tenant cannot starve others.

## FinOps strategy (highlight)

Every resource inherits `app:name`, `app:projectName`, `app:component`,
`app:teamName`, `app:env` via the AWS provider `default_tags` block — cost
attribution is guaranteed by construction. Combined with S3 lifecycle tiering
(IA at 30d, Glacier at 180d) and SQS long polling, the pipeline's storage and
queue spend stays flat as tenant volume grows. Full policy:
[docs/finops-policy.md](docs/finops-policy.md).
