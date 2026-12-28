# 実際のクラウドには触れず、作る内容だけを確かめる

mock_provider "azurerm" {
  mock_resource "azurerm_subnet" {
    defaults = { id = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.Network/virtualNetworks/assist/subnets/one" }
  }
  mock_resource "azurerm_virtual_network" {
    defaults = { id = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.Network/virtualNetworks/assist" }
  }
  mock_resource "azurerm_private_dns_zone" {
    defaults = { id = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.Network/privateDnsZones/assist.private.postgres.database.azure.com" }
  }
  mock_resource "azurerm_postgresql_flexible_server" {
    defaults = {
      id   = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.DBforPostgreSQL/flexibleServers/assist"
      fqdn = "assist-abcd1234.postgres.database.azure.com"
    }
  }
  mock_resource "azurerm_log_analytics_workspace" {
    defaults = { id = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.OperationalInsights/workspaces/assist" }
  }
  mock_resource "azurerm_container_app_environment" {
    defaults = { id = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.App/managedEnvironments/assist" }
  }
  mock_resource "azurerm_container_app" {
    defaults = {
      ingress = { fqdn = "api.example.japaneast.azurecontainerapps.io" }
    }
  }
  mock_resource "azurerm_storage_account" {
    defaults = {
      id                 = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.Storage/storageAccounts/examplerecordings"
      primary_access_key = "c3RvcmFnZS1rZXk="
    }
  }
  mock_resource "azurerm_public_ip" {
    defaults = {
      id         = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.Network/publicIPAddresses/livekit"
      ip_address = "203.0.113.10"
      fqdn       = "example-livekit.japaneast.cloudapp.azure.com"
    }
  }
  mock_resource "azurerm_network_security_group" {
    defaults = { id = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.Network/networkSecurityGroups/livekit" }
  }
  mock_resource "azurerm_network_interface" {
    defaults = { id = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.Network/networkInterfaces/livekit" }
  }
}

override_data {
  target = data.terraform_remote_state.setup
  values = {
    outputs = {
      app = {
        location       = "japaneast"
        resource_group = "remote-assist"
        suffix         = "abcd1234"
        registry       = "assistabcd1234.azurecr.io"
        key_vault_id   = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.KeyVault/vaults/assist-abcd1234"
        key_vault_uri  = "https://assist-abcd1234.vault.azure.net/"
        server_identity = {
          id        = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.ManagedIdentity/userAssignedIdentities/assist"
          client_id = "55555555-5555-5555-5555-555555555555"
        }
        livekit_identity_id = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.ManagedIdentity/userAssignedIdentities/livekit"
        google = {
          project         = "example"
          service_account = "translator@example.iam.gserviceaccount.com"
          provider        = "projects/1/locations/global/workloadIdentityPools/azure/providers/azure"
          audience        = "api://77777777-7777-7777-7777-777777777777"
        }
      }
    }
  }
}

variables {
  state_storage_account = "examplestate"
  image_tag             = "test"
  livekit_cloud = {
    url     = "wss://example.livekit.cloud"
    api_key = "example"
  }
}

run "livekit_cloud" {
  variables {
    translation_engine = "fake"
  }
  assert {
    condition = { for s in azurerm_container_app.api.secret : s.name => s.key_vault_secret_id } == {
      access-code        = "https://assist-abcd1234.vault.azure.net/secrets/access-code"
      database-password  = "https://assist-abcd1234.vault.azure.net/secrets/database-password"
      livekit-api-secret = "https://assist-abcd1234.vault.azure.net/secrets/livekit-api-secret"
      session-secret     = "https://assist-abcd1234.vault.azure.net/secrets/session-secret"
    }
    error_message = "秘密の値は、Key Vaultから読ませます"
  }
  assert {
    condition     = alltrue([for e in azurerm_container_app.api.template[0].container[0].env : !strcontains(e.name, "STORAGE")])
    error_message = "LiveKit Cloudでは、録画の保存先を渡しません（渡すと録画できてしまうため）"
  }
  assert {
    condition     = length(module.livekit) == 0
    error_message = "使わないVMを作ろうとしています"
  }
  assert {
    condition     = azurerm_postgresql_flexible_server.main.public_network_access_enabled == false
    error_message = "データベースがインターネットに公開されます"
  }
  assert {
    condition     = one([for e in azurerm_container_app.agent.template[0].container[0].env : e.value if e.name == "TRANSLATION_ENGINE"]) == "fake"
    error_message = "指定した翻訳の種類が渡っていません"
  }
}

run "gemini" {
  variables {
    translation_engine = "gemini"
  }
  assert {
    condition     = one([for e in azurerm_container_app.agent.template[0].container[0].env : e.value if e.name == "GOOGLE_FEDERATION_PROVIDER"]) == "projects/1/locations/global/workloadIdentityPools/azure/providers/azure"
    error_message = "Google Cloudへの接続の設定が渡っていません"
  }
}

run "stopped" {
  variables {
    running = false
  }
  assert {
    condition     = azurerm_container_app.api.template[0].min_replicas == 0 && azurerm_container_app.agent.template[0].min_replicas == 0
    error_message = "running = false で止まりません"
  }
}

run "entra" {
  variables {
    entra = {
      tenant_id        = "a"
      tenant_subdomain = "b"
      api_client_id    = "c"
      app_client_id    = "d"
    }
  }
  assert {
    condition     = !contains([for s in azurerm_container_app.api.secret : s.name], "access-code")
    error_message = "External IDを使うときは、共通のコードを渡しません"
  }
}

run "browser" {
  variables {
    allowed_origins = ["http://localhost:8080", "https://app.example.co.jp"]
  }
  assert {
    condition     = one([for e in azurerm_container_app.api.template[0].container[0].env : e.value if e.name == "ALLOWED_ORIGINS"]) == "http://localhost:8080,https://app.example.co.jp"
    error_message = "ブラウザの許可がAPIに渡っていません"
  }
}

run "rejects_any_origin" {
  command = plan
  variables {
    allowed_origins = ["*"]
  }
  expect_failures = [var.allowed_origins]
}

run "own_livekit_server" {
  variables {
    livekit_server = {
      dns_label        = "example-livekit"
      storage_account  = "examplerecordings"
      admin_public_key = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQDAlmfXMELrm1AYB94exvNTYG+KZUWwqlSqp/mNi8WLhPqtXasea89ILLpUb8g5Wz42mGN1O6DQtAboPogkELzbVWsBHKfiU0yziG6zVVpYD4K/2BsKVFSoeSAtWZ4iOZrvkzrRVGEeZ+vnOL6lx+mdMxaevpCGctPY5V75ecXZKGmEdir51oSTpNWmLw+RO35e55b8BqtApX26UlKoZQetab5WxG5f1yet49vM4CjmYH+pX93Ht9IcP+vXbkqifRgyzB3Ks11rsOaa/acuUd/W1tvP1plqv95KaDv66DnAab43XTnI2G+fr6lI3I9tZ6skjsFKZPd8VIleYl9EZxyn example"
    }
  }
  assert {
    condition     = one([for e in azurerm_container_app.api.template[0].container[0].env : e.value if e.name == "LIVEKIT_URL"]) == "wss://example-livekit.japaneast.cloudapp.azure.com"
    error_message = "自社のLiveKitにつながりません"
  }
  assert {
    condition     = one([for s in azurerm_container_app.api.secret : s.key_vault_secret_id if s.name == "livekit-api-secret"]) == "https://assist-abcd1234.vault.azure.net/secrets/livekit-server-secret"
    error_message = "自社のLiveKitの秘密の値を使っていません"
  }
  assert {
    condition     = one([for e in azurerm_container_app.api.template[0].container[0].env : e.value if e.name == "AZURE_STORAGE_ACCOUNT"]) == "examplerecordings"
    error_message = "録画の保存先が渡っていません"
  }
  assert {
    condition = [
      for f in jsondecode(trimprefix(base64decode(module.livekit[0].custom_data), "#cloud-config\n")).write_files :
      base64decode(f.content) if f.path == "/opt/livekit/settings"
      ] == [<<-EOT
      DOMAIN=example-livekit.japaneast.cloudapp.azure.com
      LIVEKIT_API_KEY=assist
      PUBLIC_IP=203.0.113.10
      WEBHOOK_URL=https://api.example.japaneast.azurecontainerapps.io/v1/livekit/webhook
      EOT
    ]
    error_message = "VMに渡す設定が違います"
  }
}

run "needs_livekit" {
  command = plan
  variables {
    livekit_cloud = null
  }
  expect_failures = [var.livekit_server]
}
