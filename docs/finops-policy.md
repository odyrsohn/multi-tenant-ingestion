# FinOps Policy — Multi-Tenant Ingestion Pipeline

**Status:** Mandatory. PRs that add untagged infrastructure fail review.

## The rule

All AWS resources in this project inherit five tags from the Terraform
provider `default_tags` block (`iac/aws/main.tf`):

| Tag               | Example                  | Answers                        |
|-------------------|--------------------------|--------------------------------|
| `app:name`        | `llm-ingestion`          | Which application spends this? |
| `app:projectName` | `multi-tenant-ingestion` | Which initiative funds it?     |
| `app:component`   | `ingestion-pipeline`     | Which subsystem?               |
| `app:teamName`    | `mlops-platform`         | Who owns and pays?             |
| `app:env`         | `dev` / `staging` / `prod` | Production or burn-down?     |

Because they are set at the *provider* level, no engineer can create a
resource in this stack that escapes cost attribution — new resources are
tagged by construction, not by convention.

## How the tags map to cost controls

1. **Cost-allocation tags.** All five keys are activated in the Billing
   console. From that point every line item in Cost Explorer and CUR exports
   is filterable by them.
2. **Dashboard filtering.** Cost Explorer grouped by `app:component` splits
   queue spend (SQS) from storage spend (S3/KMS) at a glance; grouping by
   `app:env` separates production cost from development noise.
3. **Granular budgets.** AWS Budgets are scoped per `app:teamName` +
   `app:env` pair, so the mlops-platform team gets alerted on *its* prod
   overrun — not on an account-wide aggregate someone else caused.
4. **Real-time exploration.** Because tags arrive with the resource (not
   backfilled), anomaly detection and hourly CUR queries see attribution
   immediately — an SQS retention misconfiguration shows up as an
   `app:component=ingestion-pipeline` spike within hours, not at month close.

## Storage-side cost design

- S3 lifecycle rules transition redacted records `STANDARD → STANDARD_IA
  (30d) → GLACIER (180d)` and expire noncurrent versions after 30 days.
- SQS long polling (20s) minimizes empty-receive request charges.
- Per-tenant prefixes make tenant-level cost splits possible via S3 Storage
  Lens / inventory grouped on the `tenants/<tenant_id>/` prefix.

## Ownership

The tag values are Terraform variables with enforced validation. Changing a
tag value is a reviewed infrastructure change, giving finance a stable,
auditable dimension set.
