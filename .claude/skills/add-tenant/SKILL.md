---
name: add-tenant
description: Onboard a new tenant to the ingestion pipeline (scoped IAM policy + data-lake prefix). Use when a tenant/customer is added or removed.
---

# Onboard a tenant

Tenants are pure configuration — no application code changes. Isolation is
enforced by IAM prefix policies, not app logic.
Spec anchor: `docs/sdd/specs/SPEC-003-tenant-isolation.md`.

## Steps

1. Add the tenant ID to the `tenants` list in `iac/variables.tf` (or the
   env tfvars if one is in use). IDs must be path-safe: no `/`, no `..`
   (`worker/storage.py::object_key` rejects them at runtime anyway).
2. `terraform plan` — expect exactly one new resource:
   `aws_iam_policy.tenant_prefix["<id>"]` scoping S3 access to
   `tenants/<id>/*` with `s3:prefix`-conditioned listing.
3. Apply via the normal flow (merge to main → CI applies). The policy ARN
   appears in the `tenant_policy_arns` output; attach it to the tenant's
   consumer principal out-of-band.
4. Removal is the reverse: delete from the list. The tenant's data is NOT
   deleted by this — data deletion is the data-versioning repo's wipeout
   engine's job.

## Verify

```bash
cd iac
terraform init -backend=false && terraform validate
terraform plan   # review: only tenant_prefix policy added/destroyed
# smoke: records for the new tenant land under the right prefix
curl -s -X POST localhost:8080/v1/ingest \
  -d '{"tenant_id":"<id>","prompt":"x","response":"y"}'   # expect 202
```
