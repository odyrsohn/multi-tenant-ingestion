# S3 data lake + KMS CMK translation: Storage account + blob container with
# a Key Vault customer-managed key, blob versioning (the soft-delete
# mechanism), and a lifecycle management policy (Hot -> Cool -> Archive; the
# Azure access tiers map to STANDARD -> STANDARD_IA -> GLACIER).
resource "azurerm_key_vault" "this" {
  name                = replace("${var.app_name}-${var.env}-kv", "-", "")
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  sku_name            = "standard"

  # CMK usage requires soft delete + purge protection.
  purge_protection_enabled   = true
  rbac_authorization_enabled = true
  tags                       = local.common_tags
}

# Terraform's own identity needs crypto rights to create the key.
resource "azurerm_role_assignment" "deployer_kv_admin" {
  scope                = azurerm_key_vault.this.id
  role_definition_name = "Key Vault Crypto Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "azurerm_key_vault_key" "data_lake" {
  name         = "data-lake-cmk"
  key_vault_id = azurerm_key_vault.this.id
  key_type     = "RSA"
  key_size     = 2048
  key_opts     = ["decrypt", "encrypt", "sign", "unwrapKey", "verify", "wrapKey"]

  depends_on = [azurerm_role_assignment.deployer_kv_admin]
}

resource "azurerm_storage_account" "data_lake" {
  name                     = local.storage_account_name
  resource_group_name      = azurerm_resource_group.this.name
  location                 = azurerm_resource_group.this.location
  account_tier             = "Standard"
  account_replication_type = "LRS"

  min_tls_version                 = "TLS1_2" # == the S3 TLS-only bucket policy
  allow_nested_items_to_be_public = false    # == S3 public access block
  shared_access_key_enabled       = true

  blob_properties {
    versioning_enabled = true # == S3 versioning (soft delete)
    delete_retention_policy {
      days = 7
    }
  }

  identity {
    type = "SystemAssigned"
  }

  tags = local.common_tags
}

# CMK wiring: storage account's identity must be able to use the key.
resource "azurerm_role_assignment" "storage_kv_crypto" {
  scope                = azurerm_key_vault.this.id
  role_definition_name = "Key Vault Crypto Service Encryption User"
  principal_id         = azurerm_storage_account.data_lake.identity[0].principal_id
}

resource "azurerm_storage_account_customer_managed_key" "data_lake" {
  storage_account_id = azurerm_storage_account.data_lake.id
  key_vault_id       = azurerm_key_vault.this.id
  key_name           = azurerm_key_vault_key.data_lake.name

  depends_on = [azurerm_role_assignment.storage_kv_crypto]
}

resource "azurerm_storage_container" "data_lake" {
  name                  = "data-lake"
  storage_account_id    = azurerm_storage_account.data_lake.id
  container_access_type = "private"
}

# Lifecycle: same decay curve as the AWS root (IA at 30d, Glacier at 180d,
# noncurrent-version wipe at 30d) expressed as Azure access tiers.
resource "azurerm_storage_management_policy" "data_lake" {
  storage_account_id = azurerm_storage_account.data_lake.id

  rule {
    name    = "tiering-and-hygiene"
    enabled = true

    filters {
      prefix_match = ["data-lake/tenants/"]
      blob_types   = ["blockBlob"]
    }

    actions {
      base_blob {
        tier_to_cool_after_days_since_modification_greater_than    = 30
        tier_to_archive_after_days_since_modification_greater_than = 180
      }
      version {
        delete_after_days_since_creation = 30 # == noncurrent_version_expiration
      }
    }
  }
}
