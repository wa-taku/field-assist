data "azurerm_client_config" "current" {}

resource "azurerm_resource_group" "main" {
  name     = var.resource_group
  location = var.location
}

# Azure全体で重ならない名前にする
resource "random_string" "suffix" {
  length  = 8
  upper   = false
  special = false
}

# ---- サーバーのプログラムの置き場所 ----

resource "azurerm_container_registry" "main" {
  name                = "assist${random_string.suffix.result}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  sku                 = "Basic"
  admin_enabled       = false
}

# ---- サーバーに付けるID。パスワードなしで、必要なものだけを読ませる ----

resource "azurerm_user_assigned_identity" "server" {
  name                = "assist"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
}

# LiveKitを自社のVMで動かすときに、そのVMに付ける
resource "azurerm_user_assigned_identity" "livekit" {
  name                = "livekit"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
}

resource "azurerm_role_assignment" "server_pull" {
  scope                = azurerm_container_registry.main.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_user_assigned_identity.server.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "server_secrets" {
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.server.principal_id
  principal_type       = "ServicePrincipal"
}

# 録画係のジョブを起動する権限。用意された役割は、ジョブの秘密の値を直接読めるので使わない。
# 起動のときに中身を差し替えることはできるが、読めるのは、サーバーのIDが元から読める値だけ
resource "azurerm_role_definition" "start_jobs" {
  name        = "assist-${random_string.suffix.result}-start-jobs"
  scope       = azurerm_resource_group.main.id
  description = "Container Appsのジョブを起動する"

  permissions {
    actions = ["Microsoft.App/jobs/read", "Microsoft.App/jobs/start/action"]
  }
  assignable_scopes = [azurerm_resource_group.main.id]
}

resource "azurerm_role_assignment" "server_jobs" {
  scope              = azurerm_resource_group.main.id
  role_definition_id = azurerm_role_definition.start_jobs.role_definition_resource_id
  principal_id       = azurerm_user_assigned_identity.server.principal_id
  principal_type     = "ServicePrincipal"
}

resource "azurerm_role_assignment" "livekit_secret" {
  scope                = azurerm_key_vault_secret.generated["livekit-server-secret"].resource_versionless_id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.livekit.principal_id
  principal_type       = "ServicePrincipal"
}

# ---- 秘密の値。ここで作り、stateにもCI/CDにも残さない ----

resource "azurerm_key_vault" "main" {
  name                       = "assist-${random_string.suffix.result}"
  resource_group_name        = azurerm_resource_group.main.name
  location                   = azurerm_resource_group.main.location
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = true
  soft_delete_retention_days = 7
}

resource "azurerm_role_assignment" "owner_secrets" {
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

# 権限が行き渡る前に書き込むと断られるので、少し待つ
resource "time_sleep" "owner_secrets" {
  create_duration = "120s"
  triggers        = { role = azurerm_role_assignment.owner_secrets.id }
}

locals {
  # 名前と長さ。サインインのコードは、スマートフォンで打てるように短めの小文字と数字にする
  generated_secrets = {
    access-code           = 20
    database-password     = 40
    livekit-server-secret = 40
    session-secret        = 40
  }
}

ephemeral "random_password" "generated" {
  for_each = local.generated_secrets

  length      = each.value
  special     = false
  upper       = each.key != "access-code"
  min_lower   = 1
  min_upper   = each.key != "access-code" ? 1 : 0
  min_numeric = 1
}

resource "azurerm_key_vault_secret" "generated" {
  for_each = local.generated_secrets

  name             = each.key
  key_vault_id     = azurerm_key_vault.main.id
  value_wo         = ephemeral.random_password.generated[each.key].result
  value_wo_version = 1

  depends_on = [time_sleep.owner_secrets]
}
