# APIと翻訳エージェント、データベース。CI/CDが ci/deploy.sh で動かす。手順は docs/setup-terraform.md

terraform {
  required_version = ">= 1.11" # 秘密の値をstateに残さない機能（write-only）に必要

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.16"
    }
  }

  # storage_account_name は init の -backend-config で渡す
  backend "azurerm" {
    container_name   = "tfstate"
    key              = "app.tfstate"
    use_azuread_auth = true
  }
}

provider "azurerm" {
  resource_provider_registrations = "none" # infra/setup で済ませてある
  features {}
}
