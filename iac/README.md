# IaC — multi-tenant-ingestion

Terraform stack (S3 backend, `us-east-1`).

```bash
terraform init
terraform plan
terraform apply
```

## Secrets (SSM Parameter Store)

This stack currently needs no runtime secrets — service configuration
(`SQS_QUEUE_URL`, `DATA_LAKE_BUCKET`, rate-limit tuning) is non-secret and
declared in the IaC / passed as env vars.

When a secret is introduced, follow the shared convention: declare an
`aws_ssm_parameter` SecureString at `/projects/multi-tenant-ingestion/<NAME>`
with `lifecycle { ignore_changes = [value] }`, wire it into the task
definition's `secrets` block, and set the value manually:

```bash
aws ssm put-parameter --name /projects/multi-tenant-ingestion/<NAME> \
  --type SecureString --value '<secret>' --overwrite
```
