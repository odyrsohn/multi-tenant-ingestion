# SPEC-003 — Tenant isolation (storage + IAM)

| | |
|---|---|
| Status | Active |
| Owner | mlops-platform |
| Anchors verified | branch `feature/sdd-and-skills` |

## Context

One bucket serves all tenants; isolation must therefore be structural
(prefix scheme + IAM), not a matter of application discipline.

## Goals / Non-goals

- Goals: a tenant credential physically cannot read or write another
  tenant's data; tenant IDs cannot traverse the prefix scheme.
- Non-goals: per-tenant KMS keys, per-tenant buckets.

## Requirements

- **REQ-ISO-1** Every stored object is keyed
  `tenants/<tenant_id>/YYYY/MM/DD/<record_id>.json`.
- **REQ-ISO-2** Tenant IDs containing `/`, `..`, or empty are rejected
  before any storage operation.
- **REQ-ISO-3** Each tenant in the `tenants` variable gets an IAM policy
  allowing object access only under its own prefix, and `s3:ListBucket`
  only with an `s3:prefix` condition on that prefix.
- **REQ-ISO-4** The worker runtime role may write only under `tenants/*`
  (never bucket-wide), and the ingestion role may only `sqs:SendMessage`.
- **REQ-ISO-5** Compute-side isolation: rate-limit budgets are per tenant
  (see SPEC-001 REQ-API-4).

## Anchors

| Req | Implementation | Tests |
|---|---|---|
| REQ-ISO-1 | `worker/storage.py` `object_key` | `tests/test_worker.py` `test_key_is_tenant_prefixed`, `test_local_commit_lands_under_tenant_prefix` |
| REQ-ISO-2 | `object_key` validation | `test_path_traversal_rejected` |
| REQ-ISO-3 | `iac/aws/iam.tf` `aws_iam_policy.tenant_prefix` | `terraform validate` + plan review |
| REQ-ISO-4 | `iac/aws/iam.tf` worker/ingestion role policies | plan review |
| REQ-ISO-5 | see SPEC-001 anchors | `TestTenantIsolation` |

## Verification

```bash
cd worker && python3 -m unittest discover -s tests
cd ../iac && terraform init -backend=false && terraform validate
```

## Open questions

- Object tagging (`tenant_id=` put tag) is applied by `S3Committer` — should
  lifecycle/analytics key off tags instead of prefixes anywhere?
