# IaC — multi-tenant-ingestion (multi-cloud)

Two sibling Terraform roots — **both are valid deployment targets**; pick
one per environment. Full service mapping: [docs/cloud-portability.md](../docs/cloud-portability.md).

| Root | Backend | Region | Notes |
|---|---|---|---|
| `aws/` | S3 (+ DynamoDB lock) | us-east-1 | provider `default_tags` |
| `azure/` | azurerm (blob-lease locking) | eastus | `local.common_tags` per resource |

```bash
cd iac/aws   && terraform init && terraform plan && terraform apply
cd iac/azure && terraform init && terraform plan && terraform apply
```

CI validates **both** roots on every PR; plan/apply/deploy run against the
provider selected by the repo variable `CLOUD_PROVIDER` (default `aws`).
Convention: a resource added to one root is added to the other in the same
change, or the gap is recorded in `docs/cloud-portability.md`.

## Secrets

This stack currently needs no runtime secrets on either provider — service
configuration (queue endpoints, storage names, rate-limit tuning) is
non-secret and declared in the IaC / injected as env vars.

When a secret is introduced, follow the shared convention on the active
provider:

**AWS** — SSM SecureString at `/projects/multi-tenant-ingestion/<NAME>`
with `lifecycle { ignore_changes = [value] }`:

```bash
aws ssm put-parameter --name /projects/multi-tenant-ingestion/<NAME> \
  --type SecureString --value '<secret>' --overwrite
```

**Azure** — Key Vault secret (vault already provisioned for the storage
CMK) with `ignore_changes = [value]`:

```bash
az keyvault secret set --vault-name llmingestiondevkv \
  --name <NAME> --value '<secret>'
```
