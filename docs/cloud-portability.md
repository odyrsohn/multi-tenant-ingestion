# Cloud Portability — AWS ↔ Azure

Both providers are first-class deployment targets. Terraform lives in two
sibling root modules with identical variable/output conventions:

```
iac/aws/     S3 backend        us-east-1        provider default_tags
iac/azure/   azurerm backend   eastus           local.common_tags on every resource
```

The app layer never references a provider directly — cloud calls sit behind
interfaces whose implementation is chosen by **one env var,
`CLOUD_PROVIDER=aws|azure`** (unset = local/dev fallbacks). Switching clouds
is configuration: deploy the other root, point the services at its outputs.

## Service translation table

| Concept | AWS | Azure | Notes / gotchas |
|---|---|---|---|
| Object storage (data lake) | **S3** bucket | **Blob Storage** container | Same object model. Azure storage-account names: 3–24 lowercase alphanumerics, globally unique — no dots/dashes like bucket names. |
| Message queue + DLQ | **SQS** + separate DLQ + redrive policy | **Service Bus** queue | The DLQ is *built into* the queue (`<queue>/$DeadLetterQueue`); `max_delivery_count` ≙ `maxReceiveCount`. Consumers can also dead-letter poison messages *explicitly* — richer than SQS redrive. |
| Server-side encryption key | **KMS** CMK | **Key Vault** key (CMK) | Azure CMK requires Key Vault purge protection + the storage account's managed identity holding `Key Vault Crypto Service Encryption User`. |
| Prefix-scoped access | **IAM** policy with `s3:prefix` condition | **RBAC + ABAC** role-assignment condition on blob path | Same isolation guarantee, different syntax: `@Resource[...blobs:path] StringStartsWith 'tenants/<id>/'`. |
| Identity for workloads | IAM role (task role) | **Managed identity** (user-assigned) | Both injected at runtime; no static keys. |
| Credential chain (SDKs) | AWS default chain (env → profile → IMDS/IRSA) | **`DefaultAzureCredential`** (env → managed identity → `az login`) | Direct conceptual equivalents. |
| Secrets | **SSM Parameter Store** SecureString | **Key Vault** secret | Same convention here: Terraform declares with `ignore_changes = [value]`; values set manually. |
| Containers: registry | **ECR** | **ACR** | |
| Containers: runtime | **ECS Fargate** service | **Container Apps** | Container Apps env replaces cluster+task-def+service triplet. |
| Storage lifecycle tiers | STANDARD → STANDARD_IA → GLACIER | **Hot → Cool → Archive** access tiers | Same decay curve via `azurerm_storage_management_policy`. |
| Soft delete / recovery | S3 versioning + noncurrent expiration | Blob **versioning** + delete-retention + version delete-after-days | |
| Metrics + alarms | **CloudWatch** metrics/alarms | **Azure Monitor** metric alerts | Gap: Azure metric alerts have no `RATE()` metric math (dlq-rising is approximated by absolute threshold); Service Bus has **no oldest-message-age metric** (queue-message-age alarm has no direct translation — backlog is the proxy). |
| Logs + ad-hoc queries | **CloudWatch Logs** + Logs Insights | **Log Analytics** + KQL | Container stdout lands in `ContainerAppConsoleLogs_CL.Log_s`; the JSON envelope parses via `parse_json()` — the five saved on-call slices exist on both clouds. |
| Saved queries | `aws_cloudwatch_query_definition` | `azurerm_log_analytics_saved_search` | Same names on both: by-tenant, by-failure-mode, by-language, by-client, by-serving-model. |
| Alert fan-out | **SNS** topic + email subscription | **Action Group** + email receiver | |
| Dashboards | CloudWatch dashboard JSON | `azurerm_portal_dashboard` JSON | Azure dashboard JSON is markedly more verbose; deep analytics intentionally live in Log Analytics instead. |
| Cost attribution | Cost-allocation **tags** + Cost Explorer | Resource **tags** + Cost Management | Tag keys (`app:*`) identical. Enforcement differs: AWS = provider `default_tags` (by construction); Azure = `local.common_tags` convention + optional Azure Policy "inherit tag from resource group". |
| Budgets | AWS Budgets | `azurerm_consumption_budget_resource_group` | |
| Terraform state | S3 backend + DynamoDB lock table | `azurerm` backend | Blob **leases give locking natively** — no separate lock table. |
| CI auth | GitHub OIDC → IAM role | GitHub OIDC → **federated credential** on an Entra app (`azure/login`) | Both keyless. |

## App-layer provider matrix (this repo)

| Seam | AWS impl | Azure impl | Selecting env vars |
|---|---|---|---|
| `queue.Publisher` (Go, `ingestion/queue/`) | `SQSPublisher` | `ServiceBusPublisher` (`servicebus.go`) | `CLOUD_PROVIDER` + `SQS_QUEUE_URL` \| `SERVICEBUS_NAMESPACE`+`SERVICEBUS_QUEUE` |
| Consume loop (Py, `worker/worker.py`) | `run_sqs_loop` | `run_servicebus_loop` | same |
| Committer (Py, `worker/storage.py`) | `S3Committer` | `BlobCommitter` | `DATA_LAKE_BUCKET` \| `BLOB_ACCOUNT_URL`+`BLOB_CONTAINER` |

Selection lives in `queue.FromEnv` (Go) and `committer_from_env` /
`worker.main` (Python). Unset `CLOUD_PROVIDER` preserves the legacy/dev
behavior exactly (SQS if `SQS_QUEUE_URL` set, else local log-sink /
filesystem). Unknown providers fail fast — no silent defaults.

Behavioral difference worth knowing: on Azure the worker **explicitly
dead-letters** poison messages with a reason
(`handle_servicebus_message`), while on AWS poison messages are simply not
acked and the redrive policy moves them after 5 receives. Same end state
(parked for forensics), different mechanism.

## First deployment on Azure

```bash
cd iac/azure
terraform init          # azurerm backend (bootstrap the state SA once, out-of-band)
terraform apply
# push images to the ACR output, then containers pick up
# CLOUD_PROVIDER=azure + Service Bus/Blob endpoints from the task env (containerapps.tf)
```

CI: set the repo variable `CLOUD_PROVIDER=azure` and the `AZURE_CLIENT_ID` /
`AZURE_TENANT_ID` / `AZURE_SUBSCRIPTION_ID` secrets (federated credential).
Both roots are always `terraform validate`d in CI regardless of the active
provider.

## Known translation gaps (this repo)

1. **No oldest-message-age metric** on Service Bus — the AWS
   `queue-message-age` alarm's closest proxy is the sustained-backlog alert.
2. **No metric math** in Azure metric alerts — `dlq-rising` is an absolute
   threshold, not a `RATE()` computation.
3. **tflint** runs on the AWS root only (Azure ruleset not configured).
4. Billing-metrics widget (AWS `AWS/Billing` namespace) has no Azure metric
   equivalent — the consumption budget + Cost Management fill that role.
5. **Customer-managed key is optional on AWS only**: dev defaults to the
   AWS-managed key (`enable_customer_managed_key`) to save $1/month.
   `iac/azure` always creates its Key Vault CMK.
