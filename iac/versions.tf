terraform {
  required_version = ">= 1.9.0" # cross-variable validation

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.40"
    }
  }

  # Configured at init: env/<env>.backend.hcl plus storage_account_name (scripts/bootstrap-state.sh).
  backend "azurerm" {}
}

provider "azurerm" {
  storage_use_azuread = true

  features {
    resource_group {
      prevent_deletion_if_contains_resources = true
    }
  }
}

data "azurerm_client_config" "current" {}
