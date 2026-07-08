# IAM roles/policies translation: user-assigned managed identities + Azure
# RBAC role assignments. Tenant isolation (the s3:prefix-conditioned IAM
# policies) translates to ABAC conditions on role assignments — the role
# only applies to blobs whose path sits under the tenant's own prefix.

resource "azurerm_user_assigned_identity" "ingestion" {
  name                = "${var.app_name}-${var.env}-ingestion"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = local.common_tags
}

resource "azurerm_user_assigned_identity" "worker" {
  name                = "${var.app_name}-${var.env}-worker"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = local.common_tags
}

# Ingestion API: send-only on the queue (== sqs:SendMessage-only policy).
resource "azurerm_role_assignment" "ingestion_sb_sender" {
  scope                = azurerm_servicebus_queue.ingestion.id
  role_definition_name = "Azure Service Bus Data Sender"
  principal_id         = azurerm_user_assigned_identity.ingestion.principal_id
}

# Worker: receive from the queue, write anywhere under tenants/ in the lake.
resource "azurerm_role_assignment" "worker_sb_receiver" {
  scope                = azurerm_servicebus_queue.ingestion.id
  role_definition_name = "Azure Service Bus Data Receiver"
  principal_id         = azurerm_user_assigned_identity.worker.principal_id
}

resource "azurerm_role_assignment" "worker_blob_writer" {
  scope                = azurerm_storage_container.data_lake.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_user_assigned_identity.worker.principal_id

  condition_version = "2.0"
  # Writes are only valid under tenants/ — the worker-role analogue of the
  # AWS policy resource "arn:...:data-lake/tenants/*".
  condition = <<-EOT
    (
      (!(ActionMatches{'Microsoft.Storage/storageAccounts/blobServices/containers/blobs/write'}))
      OR
      (@Resource[Microsoft.Storage/storageAccounts/blobServices/containers/blobs:path] StringStartsWith 'tenants/')
    )
  EOT
}

# Per-tenant consumer access: ABAC pins each external principal to exactly
# its own tenants/<id>/ prefix (translation of aws_iam_policy.tenant_prefix).
# Assignments are created only for tenants whose principal id is provided.
resource "azurerm_role_assignment" "tenant_prefix" {
  for_each = var.tenant_principal_ids

  scope                = azurerm_storage_container.data_lake.id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = each.value

  condition_version = "2.0"
  condition         = <<-EOT
    (
      (!(ActionMatches{'Microsoft.Storage/storageAccounts/blobServices/containers/blobs/read'}))
      OR
      (@Resource[Microsoft.Storage/storageAccounts/blobServices/containers/blobs:path] StringStartsWith 'tenants/${each.key}/')
    )
  EOT
}
