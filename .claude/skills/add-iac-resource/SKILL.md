---
name: add-iac-resource
description: Add or modify Terraform resources in iac/ following this repo's conventions (default_tags, naming, security posture, lifecycle). Use for any infrastructure change.
---

# Add an IaC resource

## Conventions (enforced in review)

1. **Never tag `app:*` manually** — the provider `default_tags` block in
   `iac/main.tf` injects all five cost tags. Adding them per-resource
   causes perpetual plan diffs.
2. **Naming**: `${var.app_name}-${var.env}-<purpose>`; bucket names append
   `-${data.aws_caller_identity.current.account_id}` for global uniqueness.
3. **S3 posture** (copy the `data_lake` bucket block set in `iac/s3.tf`):
   public access block, SSE (KMS for data-bearing buckets), versioning,
   lifecycle rules incl. `abort_incomplete_multipart_upload`.
4. **IAM**: least privilege, resource-scoped ARNs; tenant-facing access must
   be prefix-scoped under `tenants/<id>/` (pattern in `iac/iam.tf`).
5. **Secrets**: SSM SecureString at `/projects/multi-tenant-ingestion/<NAME>`
   with `lifecycle { ignore_changes = [value] }`; consumed via ECS `secrets`
   block. Commands in `iac/README.md`. Plain env vars go in the IaC.
6. **File placement**: one concern per file (`sqs.tf`, `s3.tf`, `iam.tf`);
   new outputs in `outputs.tf` with a description tying them to the env var
   they feed.

## Steps

1. Write the resource in the matching `iac/*.tf` file (or a new one).
2. `terraform fmt -recursive`.
3. Update `docs/sdd/specs/SPEC-004-pipeline-infra.md` Requirements/Anchors
   if the change is behavioral (retention, redrive, encryption, isolation).

## Verify

```bash
cd iac
terraform fmt -check -recursive
terraform init -backend=false && terraform validate
tflint --chdir=. --recursive   # CI runs this; run locally if installed
terraform plan                  # review blast radius before merging
```
