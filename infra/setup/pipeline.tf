# CI/CDに付けるID。パスワードは作らず、許した相手だけがその場で権限を受け取る

resource "azurerm_user_assigned_identity" "deploy" {
  name                = "assist-deploy"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
}

resource "azurerm_federated_identity_credential" "github" {
  count = var.github_subject == null ? 0 : 1

  name                      = "github"
  user_assigned_identity_id = azurerm_user_assigned_identity.deploy.id
  issuer                    = "https://token.actions.githubusercontent.com"
  subject                   = var.github_subject
  audience                  = ["api://AzureADTokenExchange"]
}

resource "azurerm_federated_identity_credential" "azure_devops" {
  count = var.azure_devops == null ? 0 : 1

  name                      = "azure-devops"
  user_assigned_identity_id = azurerm_user_assigned_identity.deploy.id
  issuer                    = var.azure_devops.issuer
  subject                   = var.azure_devops.subject
  audience                  = ["api://AzureADTokenExchange"]

  depends_on = [azurerm_federated_identity_credential.github] # 同じIDには1つずつしか登録できない
}

locals {
  state_container_id = join("/", [
    "/subscriptions/${data.azurerm_client_config.current.subscription_id}",
    "resourceGroups/${var.state_resource_group}",
    "providers/Microsoft.Storage/storageAccounts/${var.state_storage_account}",
    "blobServices/default/containers/tfstate",
  ])

  # 権限を配る力は入れない
  deploy_roles = {
    resources = { scope = azurerm_resource_group.main.id, role = "Contributor" }
    state     = { scope = local.state_container_id, role = "Storage Blob Data Contributor" }
    secrets = {
      scope = azurerm_key_vault_secret.generated["database-password"].resource_versionless_id
      role  = "Key Vault Secrets User"
    }
  }
}

resource "azurerm_role_assignment" "deploy" {
  for_each = local.deploy_roles

  scope                = each.value.scope
  role_definition_name = each.value.role
  principal_id         = azurerm_user_assigned_identity.deploy.principal_id
  principal_type       = "ServicePrincipal"
}
