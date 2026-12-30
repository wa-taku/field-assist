# 写真や映像を見て答える作業支援AI（Microsoft Foundry）。置くだけなら費用はかからず、質問した分だけかかる

locals {
  # どちらも、国外に残りうるキャッシュを止められるモデル。GPT-5.5以前は止められないので置かない
  azure_ai_models = var.azure_ai ? {
    "gpt-6-luna"    = "2026-09-22"
    "gpt-6.1-terra" = "2026-10-26"
  } : {}
}

resource "azurerm_cognitive_account" "ai" {
  count = var.azure_ai ? 1 : 0

  name                  = "assist-${random_string.suffix.result}"
  resource_group_name   = azurerm_resource_group.main.name
  location              = azurerm_resource_group.main.location # 保存されるデータは、この場所の地域に残る
  kind                  = "AIServices"
  sku_name              = "S0"
  custom_subdomain_name = "assist-${random_string.suffix.result}"
  local_auth_enabled    = false # 鍵では使えなくし、下で許可したIDだけに使わせる
}

resource "azurerm_cognitive_deployment" "ai" {
  for_each = local.azure_ai_models

  name                   = each.key
  cognitive_account_id   = azurerm_cognitive_account.ai[0].id
  version_upgrade_option = "OnceCurrentVersionExpired" # 写真で確かめた版を、勝手に替えない

  model {
    format  = "OpenAI"
    name    = each.key
    version = each.value
  }
  sku {
    name     = "DataZoneStandard" # アジア太平洋の中だけで処理する。Global〜 にすると、世界のどこかになる
    capacity = 50                 # 1分に使える量（千トークン）
  }
}

# 写真について聞く権限と、声を文字にして答えを読み上げる権限。設定を変える権限は与えない
resource "azurerm_role_assignment" "ai" {
  for_each = var.azure_ai ? {
    server        = { id = azurerm_user_assigned_identity.server.principal_id, type = "ServicePrincipal", role = "Cognitive Services OpenAI User" }
    server_speech = { id = azurerm_user_assigned_identity.server.principal_id, type = "ServicePrincipal", role = "Cognitive Services Speech User" }
    owner         = { id = data.azurerm_client_config.current.object_id, type = null, role = "Cognitive Services OpenAI User" } # 手元のPCから試すとき
    owner_speech  = { id = data.azurerm_client_config.current.object_id, type = null, role = "Cognitive Services Speech User" }
  } : {}

  scope                = azurerm_cognitive_account.ai[0].id
  role_definition_name = each.value.role
  principal_id         = each.value.id
  principal_type       = each.value.type
}
