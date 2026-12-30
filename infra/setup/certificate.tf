# LiveKitを自社のVMで動かすときに使う、App Service証明書の置き場所（docs/setup-livekit-vm.md）。
# 証明書はAzure Portalで購入し、保存先にこのKey Vaultを選ぶ。
# 発行するサービスには、中の値をすべて読み書きできる権限が要るので、ほかの秘密の値とは分ける

resource "azurerm_key_vault" "certificate" {
  count = var.livekit_certificate ? 1 : 0

  name                       = "cert-${random_string.suffix.result}"
  resource_group_name        = azurerm_resource_group.main.name
  location                   = azurerm_resource_group.main.location
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = true
  soft_delete_retention_days = 7
}

# App Service証明書を発行、更新するAzureのサービス。IDは、どの会社でも同じ
data "azuread_service_principal" "app_service_certificate" {
  count = var.livekit_certificate ? 1 : 0

  client_id = "f3c21649-0979-4721-ac85-b0216b2cf413"
}

resource "azurerm_role_assignment" "certificate" {
  for_each = var.livekit_certificate ? {
    issuer  = { role = "Key Vault Secrets Officer", principal = data.azuread_service_principal.app_service_certificate[0].object_id }
    livekit = { role = "Key Vault Secrets User", principal = azurerm_user_assigned_identity.livekit.principal_id }
  } : {}

  scope                = azurerm_key_vault.certificate[0].id
  role_definition_name = each.value.role
  principal_id         = each.value.principal
  principal_type       = "ServicePrincipal"
}
