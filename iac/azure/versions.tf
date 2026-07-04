terraform {
  required_version = ">= 1.6.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }

  # Remote state — storage account/container are bootstrapped out-of-band.
  # Blob leases provide state locking natively (the azurerm-backend
  # equivalent of the S3 backend's DynamoDB lock table).
  backend "azurerm" {
    resource_group_name  = "mlops-terraform-state"
    storage_account_name = "mlopstfstate"
    container_name       = "tfstate"
    key                  = "multi-tenant-ingestion.tfstate"
  }
}
