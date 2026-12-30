# 最初に1回だけ、サブスクリプションの所有者が動かす。手順は docs/setup-terraform.md
#
# 権限を配る操作はすべてここに集める。CI/CDが動かす infra/app には、権限を配る力を持たせない

terraform {
  required_version = ">= 1.11" # 秘密の値をstateに残さない機能（write-only）に必要

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.16"
    }
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 3.10"
    }
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.14"
    }
  }

  # storage_account_name は init の -backend-config で渡す
  backend "azurerm" {
    container_name   = "tfstate"
    key              = "setup.tfstate"
    use_azuread_auth = true
  }
}

provider "azurerm" {
  # 使うものだけを、サブスクリプションで有効にする
  resource_provider_registrations = "none"
  resource_providers_to_register = [
    "Microsoft.App",
    "Microsoft.CertificateRegistration",
    "Microsoft.CognitiveServices",
    "Microsoft.Compute",
    "Microsoft.ContainerRegistry",
    "Microsoft.DBforPostgreSQL",
    "Microsoft.KeyVault",
    "Microsoft.ManagedIdentity",
    "Microsoft.Network",
    "Microsoft.OperationalInsights",
    "Microsoft.Storage",
  ]
  features {}
}

provider "google" {
  project = var.google_project

  # 使わないときも、値がないとログインを求めて止まる
  access_token = var.google_project == null ? "unused" : null
}
