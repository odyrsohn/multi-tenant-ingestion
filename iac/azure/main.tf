provider "azurerm" {
  features {
    key_vault {
      purge_soft_delete_on_destroy = false
    }
  }
}

data "azurerm_client_config" "current" {}

# FinOps mandate: same five cost tags as the AWS root. azurerm has no
# provider-level default_tags — tags are applied via local.common_tags on
# every resource AND on the resource group; Azure Policy tag-inheritance is
# the enforcement equivalent (see docs/cloud-portability.md).
locals {
  common_tags = {
    "app:name"        = var.app_name
    "app:projectName" = var.project_name
    "app:component"   = var.component
    "app:teamName"    = var.team_name
    "app:env"         = var.env
  }

  # Storage account names: 3-24 chars, lowercase alphanumeric, globally
  # unique — the naming constraint AWS bucket names don't have.
  storage_account_name = replace("${var.app_name}${var.env}lake", "-", "")
}

resource "azurerm_resource_group" "this" {
  name     = "${var.app_name}-${var.env}"
  location = var.location
  tags     = local.common_tags
}
