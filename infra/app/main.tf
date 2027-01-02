# 権限、秘密の値の置き場所、レジストリは infra/setup が作る。その名前を、stateを通して受け取る
data "terraform_remote_state" "setup" {
  backend = "azurerm"
  config = {
    storage_account_name = var.state_storage_account
    container_name       = "tfstate"
    key                  = "setup.tfstate"
    use_azuread_auth     = true
  }
}

locals {
  name  = "assist"
  setup = data.terraform_remote_state.setup.outputs.app
}

# ---- ネットワーク。データベースには、この中からだけつながる ----

resource "azurerm_virtual_network" "main" {
  name                = local.name
  resource_group_name = local.setup.resource_group
  location            = local.setup.location
  address_space       = ["10.30.0.0/24"]
}

resource "azurerm_subnet" "apps" {
  name                 = "apps"
  resource_group_name  = local.setup.resource_group
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = ["10.30.0.0/26"] # 後から大きさを変えられない

  delegation {
    name = "apps"
    service_delegation {
      name    = "Microsoft.App/environments"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_subnet" "database" {
  name                 = "database"
  resource_group_name  = local.setup.resource_group
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = ["10.30.0.64/28"]

  delegation {
    name = "database"
    service_delegation {
      name    = "Microsoft.DBforPostgreSQL/flexibleServers"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_private_dns_zone" "database" {
  name                = "${local.name}.private.postgres.database.azure.com"
  resource_group_name = local.setup.resource_group
}

resource "azurerm_private_dns_zone_virtual_network_link" "database" {
  name                = local.name
  private_dns_zone_id = azurerm_private_dns_zone.database.id
  virtual_network_id  = azurerm_virtual_network.main.id
}

# ---- データベース（字幕の履歴、参加の記録） ----

ephemeral "azurerm_key_vault_secret" "database_password" {
  name         = "database-password"
  key_vault_id = local.setup.key_vault_id
}

resource "azurerm_postgresql_flexible_server" "main" {
  name                = "${local.name}-${local.setup.suffix}"
  resource_group_name = local.setup.resource_group
  location            = local.setup.location
  version             = "17"
  sku_name            = "B_Standard_B1ms"
  storage_mb          = 32768

  administrator_login               = local.name
  administrator_password_wo         = ephemeral.azurerm_key_vault_secret.database_password.value
  administrator_password_wo_version = 1

  delegated_subnet_id           = azurerm_subnet.database.id
  private_dns_zone_id           = azurerm_private_dns_zone.database.id
  public_network_access_enabled = false

  backup_retention_days        = 7 # 消した字幕も、この日数だけバックアップに残る
  geo_redundant_backup_enabled = false

  depends_on = [azurerm_private_dns_zone_virtual_network_link.database]

  lifecycle {
    prevent_destroy = true   # 履歴を、設定の間違いで消さない
    ignore_changes  = [zone] # 置く建物は、Azureが決める
  }
}

resource "azurerm_postgresql_flexible_server_database" "main" {
  name      = local.name
  server_id = azurerm_postgresql_flexible_server.main.id
  charset   = "UTF8"
  collation = "en_US.utf8"

  lifecycle {
    prevent_destroy = true
  }
}

# ---- LiveKit ----

# 購入したApp Service証明書。保存先を調べて、VMに教える
data "azurerm_app_service_certificate_order" "livekit" {
  count = var.livekit_server == null ? 0 : 1

  name                = var.livekit_server.certificate
  resource_group_name = local.setup.resource_group

  lifecycle {
    precondition {
      condition     = try(local.setup.certificate_vault, null) != null
      error_message = "先に infra/setup で livekit_certificate = true にして terraform apply を動かし、証明書の置き場所を作ってください。"
    }
    postcondition {
      condition     = try(lower(self.certificates[0].key_vault_id) == lower(local.setup.certificate_vault.id), false)
      error_message = "App Service証明書を、infra/setup が作ったKey Vault（cert-〜）に保存してください。手順は docs/setup-livekit-vm.md にあります。"
    }
  }
}

module "livekit" {
  source = "./livekit"
  count  = var.livekit_server == null ? 0 : 1

  server          = var.livekit_server
  resource_group  = local.setup.resource_group
  location        = local.setup.location
  identity_id     = local.setup.livekit_identity_id
  secret_url      = "${local.setup.key_vault_uri}secrets/livekit-server-secret"
  certificate_url = "${local.setup.certificate_vault.uri}secrets/${data.azurerm_app_service_certificate_order.livekit[0].certificates[0].key_vault_secret_name}"
  webhook_url     = "https://${azurerm_container_app.api.ingress[0].fqdn}/v1/livekit/webhook"
}

locals {
  livekit = (
    var.livekit_demo ? {
      url     = "wss://${local.livekit_demo_host}"
      api_key = "assist"
      secret  = "livekit-server-secret"
    } :
    var.livekit_server != null ? {
      url     = module.livekit[0].url
      api_key = module.livekit[0].api_key
      secret  = "livekit-server-secret"
    } :
    {
      url     = var.livekit_cloud.url
      api_key = var.livekit_cloud.api_key
      secret  = "livekit-api-secret"
    }
  )
}
