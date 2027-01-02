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
    defaults = {
      id                = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.App/managedEnvironments/assist"
      default_domain    = "example.japaneast.azurecontainerapps.io"
      static_ip_address = "203.0.113.20"
    }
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
  mock_data "azurerm_app_service_certificate_order" {
    defaults = {
      certificates = [{
        certificate_name      = "livekit"
        key_vault_id          = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.KeyVault/vaults/CERT-abcd1234"
        key_vault_secret_name = "livekit-example"
        provisioning_state    = "KeyVaultCertificateImportSucceeded"
      }]
    }
  }
  mock_resource "azurerm_network_security_group" {
    defaults = { id = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.Network/networkSecurityGroups/livekit" }
  }
  mock_resource "azurerm_network_interface" {
    defaults = { id = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.Network/networkInterfaces/livekit", private_ip_address = "10.20.0.4" }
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
        certificate_vault = {
          id  = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.KeyVault/vaults/cert-abcd1234"
          uri = "https://cert-abcd1234.vault.azure.net/"
        }
        can_start_jobs = true
        google = {
          project         = "example"
          service_account = "translator@example.iam.gserviceaccount.com"
          provider        = "projects/1/locations/global/workloadIdentityPools/azure/providers/azure"
          audience        = "api://77777777-7777-7777-7777-777777777777"
        }
        azure_ai_url = "https://assist-abcd1234.openai.azure.com/openai/v1"
        azure_speech = {
          url         = "https://assist-abcd1234.cognitiveservices.azure.com"
          resource_id = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.CognitiveServices/accounts/assist-abcd1234"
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
    error_message = "録画を指定しないときに、保存先を渡しています"
  }
  assert {
    condition     = length(module.livekit) + length(azurerm_storage_account.recordings) + length(azurerm_container_app_job.recorder) == 0
    error_message = "使わないものを作ろうとしています"
  }
  assert {
    condition     = azurerm_postgresql_flexible_server.main.public_network_access_enabled == false
    error_message = "データベースがインターネットに公開されます"
  }
  assert {
    condition     = one([for e in azurerm_container_app.agent[0].template[0].container[0].env : e.value if e.name == "TRANSLATION_ENGINE"]) == "fake"
    error_message = "指定した翻訳の種類が渡っていません"
  }
}

run "gemini" {
  variables {
    translation_engine = "gemini"
  }
  assert {
    condition     = one([for e in azurerm_container_app.agent[0].template[0].container[0].env : e.value if e.name == "GOOGLE_FEDERATION_PROVIDER"]) == "projects/1/locations/global/workloadIdentityPools/azure/providers/azure"
    error_message = "Google Cloudへの接続の設定が渡っていません"
  }
  assert {
    condition     = one([for e in azurerm_container_app.api.template[0].container[0].env : e.value if e.name == "MAX_TRANSLATED_CALLS"]) == "5"
    error_message = "翻訳エージェントが1つなら、通話は5組までです"
  }
  assert {
    condition     = one([for e in azurerm_container_app.api.template[0].container[0].env : e.value if e.name == "GEMINI_CONNECTIONS"]) == "20"
    error_message = "Geminiの同時接続の上限が、APIに渡っていません"
  }
}

run "more_connections_than_agents" {
  command = plan
  variables {
    translation_engine = "gemini"
    gemini_connections = 120
    agent_replicas     = 2
  }
  assert {
    condition     = one([for e in azurerm_container_app.api.template[0].container[0].env : e.value if e.name == "MAX_TRANSLATED_CALLS"]) == "10"
    error_message = "翻訳エージェントで受けられる数を超えて、通話を受け付けています"
  }
}

run "more_agents_than_connections" {
  command = plan
  variables {
    translation_engine = "gemini"
    gemini_connections = 20
    agent_replicas     = 4
  }
  assert {
    condition     = one([for e in azurerm_container_app.api.template[0].container[0].env : e.value if e.name == "MAX_TRANSLATED_CALLS"]) == "10"
    error_message = "Geminiにつなげる数を超えて、通話を受け付けています"
  }
}

run "always_keep_spare_connections" {
  command = plan
  variables {
    translation_engine          = "gemini"
    gemini_connections_per_call = 6
  }
  assert {
    condition     = one([for e in azurerm_container_app.api.template[0].container[0].env : e.value if e.name == "MAX_TRANSLATED_CALLS"]) == "3"
    error_message = "接続をいつも待たせておける数を超えて、通話を受け付けています"
  }
}

run "summary_is_off_by_default" {
  assert {
    condition     = one([for e in azurerm_container_app.api.template[0].container[0].env : e.value if e.name == "SUMMARY_ENGINE"]) == "off" && !contains([for e in azurerm_container_app.api.template[0].container[0].env : e.name], "GOOGLE_CLOUD_PROJECT")
    error_message = "指定していないのに、要約を作ろうとしています"
  }
}

run "summary" {
  variables {
    summary_engine = "gemini"
  }
  assert {
    condition = { for e in azurerm_container_app.api.template[0].container[0].env : e.name => e.value if contains(["SUMMARY_ENGINE", "GOOGLE_CLOUD_PROJECT", "GOOGLE_FEDERATION_PROVIDER", "AZURE_CLIENT_ID"], e.name) } == {
      SUMMARY_ENGINE             = "gemini"
      GOOGLE_CLOUD_PROJECT       = "example"
      GOOGLE_FEDERATION_PROVIDER = "projects/1/locations/global/workloadIdentityPools/azure/providers/azure"
      AZURE_CLIENT_ID            = "55555555-5555-5555-5555-555555555555"
    }
    error_message = "APIがGoogle Cloudにつながりません"
  }
}

run "assist_can_be_turned_off" {
  variables {
    assist_engine = "off"
    assist_voice  = "off"
  }
  assert {
    condition     = one([for e in azurerm_container_app.api.template[0].container[0].env : e.value if e.name == "ASSIST_ENGINE"]) == "off" && !contains([for e in azurerm_container_app.api.template[0].container[0].env : e.name], "GOOGLE_CLOUD_PROJECT")
    error_message = "止めたのに、画像をAIに送れるようになっています"
  }
}

run "assist" {
  variables {
    assist_engine = "gemini"
  }
  assert {
    condition = { for e in azurerm_container_app.api.template[0].container[0].env : e.name => e.value if contains(["ASSIST_ENGINE", "GOOGLE_CLOUD_PROJECT", "GOOGLE_FEDERATION_PROVIDER", "AZURE_CLIENT_ID"], e.name) } == {
      ASSIST_ENGINE              = "gemini"
      GOOGLE_CLOUD_PROJECT       = "example"
      GOOGLE_FEDERATION_PROVIDER = "projects/1/locations/global/workloadIdentityPools/azure/providers/azure"
      AZURE_CLIENT_ID            = "55555555-5555-5555-5555-555555555555"
    }
    error_message = "APIがGoogle Cloudにつながりません"
  }
}

run "assist_on_azure" {
  variables {
    assist_engine = "azure"
  }
  assert {
    condition = { for e in azurerm_container_app.api.template[0].container[0].env : e.name => e.value if contains(["ASSIST_ENGINE", "ASSIST_URL", "GOOGLE_CLOUD_PROJECT", "AZURE_CLIENT_ID"], e.name) } == {
      ASSIST_ENGINE   = "azure"
      ASSIST_URL      = "https://assist-abcd1234.openai.azure.com/openai/v1"
      AZURE_CLIENT_ID = "55555555-5555-5555-5555-555555555555"
    }
    error_message = "APIがAzureのAIにつながらないか、使わないGoogle Cloudの設定が渡っています"
  }
}

run "assist_voice_on_azure" {
  variables {
    assist_engine = "azure"
    assist_voice  = "azure"
  }
  assert {
    condition = { for e in azurerm_container_app.api.template[0].container[0].env : e.name => e.value if contains(["ASSIST_VOICE", "SPEECH_URL", "SPEECH_RESOURCE_ID", "AZURE_CLIENT_ID"], e.name) } == {
      ASSIST_VOICE       = "azure"
      SPEECH_URL         = "https://assist-abcd1234.cognitiveservices.azure.com"
      SPEECH_RESOURCE_ID = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.CognitiveServices/accounts/assist-abcd1234"
      AZURE_CLIENT_ID    = "55555555-5555-5555-5555-555555555555"
    }
    error_message = "APIがAzureの声につながりません"
  }
}

run "stopped" {
  variables {
    running = false
  }
  assert {
    condition     = azurerm_container_app.api.template[0].min_replicas == 0 && azurerm_container_app.agent[0].template[0].min_replicas == 0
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

run "rejects_more_apis_than_the_database_can_serve" {
  command = plan
  variables {
    api_replicas = 4
  }
  expect_failures = [var.api_replicas]
}

run "rejects_any_origin" {
  command = plan
  variables {
    allowed_origins = ["*"]
  }
  expect_failures = [var.allowed_origins]
}

run "livekit_demo" {
  variables {
    livekit_demo  = true
    livekit_cloud = null
  }
  assert {
    condition     = length(azurerm_container_app.agent) + length(module.livekit) == 0 && output.apps == ["api", "livekit"]
    error_message = "翻訳エージェントは、LiveKitと同じアプリの中だけで動かします"
  }
  assert {
    condition     = one([for e in azurerm_container_app.api.template[0].container[0].env : e.value if e.name == "LIVEKIT_URL"]) == "wss://livekit.example.japaneast.azurecontainerapps.io"
    error_message = "アプリに、デモ用のLiveKitの場所を伝えていません"
  }
  assert {
    condition     = one([for s in azurerm_container_app.api.secret : s.key_vault_secret_id if s.name == "livekit-api-secret"]) == "https://assist-abcd1234.vault.azure.net/secrets/livekit-server-secret"
    error_message = "LiveKit Cloudの秘密の値を使おうとしています"
  }
  assert {
    condition = [
      for app in jsondecode(azurerm_resource_group_template_deployment.livekit_demo[0].template_content).resources :
      [app.name, app.properties.configuration.ingress.targetPort, app.properties.configuration.ingress.additionalPortMappings]
    ] == [["livekit", 7880, [{ external = true, targetPort = 7881, exposedPort = 7881 }]]]
    error_message = "通話の開始か、映像と音声のポートが、外から届きません"
  }
  assert {
    condition = [
      for app in jsondecode(azurerm_resource_group_template_deployment.livekit_demo[0].template_content).resources : {
        for c in app.properties.template.containers : c.name => {
          for e in c.env : e.name => try(e.value, "秘密の値: ${e.secretRef}") if contains(["LIVEKIT_URL", "LIVEKIT_API_SECRET", "API_URL"], e.name)
        }
      }
      ] == [{
        livekit = { LIVEKIT_API_SECRET = "秘密の値: livekit-api-secret" }
        agent = {
          API_URL            = "https://api.example.japaneast.azurecontainerapps.io"
          LIVEKIT_API_SECRET = "秘密の値: livekit-api-secret"
          LIVEKIT_URL        = "ws://localhost:7880"
        }
    }]
    error_message = "LiveKitか翻訳エージェントに渡す値が違います"
  }
  assert {
    condition = yamldecode(one([
      for e in jsondecode(azurerm_resource_group_template_deployment.livekit_demo[0].template_content).resources[0].properties.template.containers[0].env : e.value if e.name == "LIVEKIT_CONFIG"
      ])) == {
      port = 7880
      rtc  = { tcp_port = 7881, force_tcp = true, node_ip = "203.0.113.20", advertise_internal_ip = true }
      webhook = {
        api_key = "assist"
        urls    = ["https://api.example.japaneast.azurecontainerapps.io/v1/livekit/webhook"]
      }
    }
    error_message = "LiveKitの設定が違います"
  }
}

run "livekit_demo_can_be_stopped" {
  variables {
    livekit_demo = true
    running      = false
  }
  assert {
    condition     = jsondecode(azurerm_resource_group_template_deployment.livekit_demo[0].template_content).resources[0].properties.template.scale == { minReplicas = 0, maxReplicas = 1 }
    error_message = "止めても、デモ用のLiveKitが動き続けます"
  }
}

run "livekit_demo_has_no_recording_and_one_agent" {
  command = plan
  variables {
    livekit_demo   = true
    recording      = { storage_account = "examplerecordings" }
    agent_replicas = 2
  }
  expect_failures = [var.livekit_demo]
}

run "needs_livekit" {
  command = plan
  variables {
    livekit_cloud = null
  }
  expect_failures = [var.livekit_server]
}

run "assist_needs_the_ai_first" {
  command = plan
  variables {
    translation_engine = "fake"
    assist_engine      = "azure"
    assist_voice       = "azure"
  }
  override_data {
    target = data.terraform_remote_state.setup
    values = {
      outputs = {
        app = {
          location            = "japaneast"
          resource_group      = "remote-assist"
          suffix              = "abcd1234"
          registry            = "assistabcd1234.azurecr.io"
          key_vault_id        = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.KeyVault/vaults/assist-abcd1234"
          key_vault_uri       = "https://assist-abcd1234.vault.azure.net/"
          server_identity     = { id = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.ManagedIdentity/userAssignedIdentities/assist", client_id = "a" }
          livekit_identity_id = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.ManagedIdentity/userAssignedIdentities/livekit"
          google              = null
        }
      }
    }
  }
  expect_failures = [azurerm_container_app.api]
}

run "recording_needs_the_permission_first" {
  command = plan
  variables {
    recording          = { storage_account = "examplerecordings" }
    translation_engine = "fake"
    assist_engine      = "off"
    assist_voice       = "off"
  }
  override_data {
    target = data.terraform_remote_state.setup
    values = {
      outputs = {
        app = {
          location            = "japaneast"
          resource_group      = "remote-assist"
          suffix              = "abcd1234"
          registry            = "assistabcd1234.azurecr.io"
          key_vault_id        = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.KeyVault/vaults/assist-abcd1234"
          key_vault_uri       = "https://assist-abcd1234.vault.azure.net/"
          server_identity     = { id = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.ManagedIdentity/userAssignedIdentities/assist", client_id = "a" }
          livekit_identity_id = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.ManagedIdentity/userAssignedIdentities/livekit"
          google              = null
        }
      }
    }
  }
  expect_failures = [azurerm_container_app_job.recorder]
}

run "recording_works_with_livekit_cloud" {
  variables {
    recording = { storage_account = "examplerecordings" }
  }
  assert {
    condition = { for e in azurerm_container_app.api.template[0].container[0].env : e.name => e.value if contains(["AZURE_STORAGE_ACCOUNT", "RECORDER_JOB", "AZURE_CLIENT_ID"], e.name) } == {
      AZURE_STORAGE_ACCOUNT = "examplerecordings"
      RECORDER_JOB          = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.App/jobs/recorder"
      AZURE_CLIENT_ID       = "55555555-5555-5555-5555-555555555555"
    }
    error_message = "APIが録画係を起動できません"
  }
  assert {
    condition     = azurerm_storage_account.recordings[0].location == "japaneast" && azurerm_storage_account.recordings[0].account_replication_type == "LRS"
    error_message = "録画が日本の外に置かれます"
  }
  assert {
    condition     = azurerm_container_app_job.recorder[0].name == "recorder" && azurerm_container_app_job.recorder[0].template[0].container[0].image == azurerm_container_app.api.template[0].container[0].image
    error_message = "録画係の名前か版が、APIと合っていません"
  }
  assert {
    condition     = alltrue([for e in azurerm_container_app_job.recorder[0].template[0].container[0].env : !strcontains(e.name, "STORAGE")])
    error_message = "録画係には保存先の鍵を渡しません。1つのファイルだけに書けるURLを、APIが渡します"
  }
}

run "own_livekit_server" {
  variables {
    recording = { storage_account = "examplerecordings" } # 録画の保存先は、作ると消せない
    livekit_server = {
      dns_label        = "example-livekit"
      domain           = "livekit.example.co.jp"
      certificate      = "livekit"
      admin_public_key = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQDAlmfXMELrm1AYB94exvNTYG+KZUWwqlSqp/mNi8WLhPqtXasea89ILLpUb8g5Wz42mGN1O6DQtAboPogkELzbVWsBHKfiU0yziG6zVVpYD4K/2BsKVFSoeSAtWZ4iOZrvkzrRVGEeZ+vnOL6lx+mdMxaevpCGctPY5V75ecXZKGmEdir51oSTpNWmLw+RO35e55b8BqtApX26UlKoZQetab5WxG5f1yet49vM4CjmYH+pX93Ht9IcP+vXbkqifRgyzB3Ks11rsOaa/acuUd/W1tvP1plqv95KaDv66DnAab43XTnI2G+fr6lI3I9tZ6skjsFKZPd8VIleYl9EZxyn example"
    }
  }
  assert {
    condition     = one([for e in azurerm_container_app.api.template[0].container[0].env : e.value if e.name == "LIVEKIT_URL"]) == "wss://livekit.example.co.jp"
    error_message = "自社のLiveKitにつながりません"
  }
  assert {
    condition     = one([for s in azurerm_container_app.api.secret : s.key_vault_secret_id if s.name == "livekit-api-secret"]) == "https://assist-abcd1234.vault.azure.net/secrets/livekit-server-secret"
    error_message = "自社のLiveKitの秘密の値を使っていません"
  }
  assert {
    condition = [
      for f in jsondecode(trimprefix(base64decode(module.livekit[0].custom_data), "#cloud-config\n")).write_files :
      base64decode(f.content) if f.path == "/opt/livekit/settings"
      ] == [<<-EOT
      CERTIFICATE_URL=https://cert-abcd1234.vault.azure.net/secrets/livekit-example
      DOMAIN=livekit.example.co.jp
      LIVEKIT_API_KEY=assist
      PRIVATE_IP=10.20.0.4
      PUBLIC_IP=203.0.113.10
      SECRET_URL=https://assist-abcd1234.vault.azure.net/secrets/livekit-server-secret
      WEBHOOK_URL=https://api.example.japaneast.azurecontainerapps.io/v1/livekit/webhook
      EOT
    ]
    error_message = "VMに渡す設定が違います"
  }
  assert {
    condition     = length(module.livekit[0].custom_data) <= 65535 # Azureが受け取れる大きさ
    error_message = "VMに渡すファイルが大きすぎます"
  }
}

run "own_livekit_server_needs_the_certificate_in_our_vault" {
  command = plan
  variables {
    recording = { storage_account = "examplerecordings" } # 録画の保存先は、作ると消せない
    livekit_server = {
      dns_label        = "example-livekit"
      domain           = "livekit.example.co.jp"
      certificate      = "livekit"
      admin_public_key = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQDAlmfXMELrm1AYB94exvNTYG+KZUWwqlSqp/mNi8WLhPqtXasea89ILLpUb8g5Wz42mGN1O6DQtAboPogkELzbVWsBHKfiU0yziG6zVVpYD4K/2BsKVFSoeSAtWZ4iOZrvkzrRVGEeZ+vnOL6lx+mdMxaevpCGctPY5V75ecXZKGmEdir51oSTpNWmLw+RO35e55b8BqtApX26UlKoZQetab5WxG5f1yet49vM4CjmYH+pX93Ht9IcP+vXbkqifRgyzB3Ks11rsOaa/acuUd/W1tvP1plqv95KaDv66DnAab43XTnI2G+fr6lI3I9tZ6skjsFKZPd8VIleYl9EZxyn example"
    }
  }
  override_data {
    target = data.azurerm_app_service_certificate_order.livekit
    values = {
      certificates = [{
        certificate_name      = "livekit"
        key_vault_id          = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.KeyVault/vaults/assist-abcd1234"
        key_vault_secret_name = "livekit-example"
        provisioning_state    = "KeyVaultCertificateImportSucceeded"
      }]
    }
  }
  expect_failures = [data.azurerm_app_service_certificate_order.livekit]
}

run "own_livekit_server_without_livekit_cloud" {
  variables {
    recording     = { storage_account = "examplerecordings" } # 録画の保存先は、作ると消せない
    livekit_cloud = null
    livekit_server = {
      dns_label        = "example-livekit"
      domain           = "livekit.example.co.jp"
      certificate      = "livekit"
      admin_public_key = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQDAlmfXMELrm1AYB94exvNTYG+KZUWwqlSqp/mNi8WLhPqtXasea89ILLpUb8g5Wz42mGN1O6DQtAboPogkELzbVWsBHKfiU0yziG6zVVpYD4K/2BsKVFSoeSAtWZ4iOZrvkzrRVGEeZ+vnOL6lx+mdMxaevpCGctPY5V75ecXZKGmEdir51oSTpNWmLw+RO35e55b8BqtApX26UlKoZQetab5WxG5f1yet49vM4CjmYH+pX93Ht9IcP+vXbkqifRgyzB3Ks11rsOaa/acuUd/W1tvP1plqv95KaDv66DnAab43XTnI2G+fr6lI3I9tZ6skjsFKZPd8VIleYl9EZxyn example"
    }
  }
  assert {
    condition     = one([for e in azurerm_container_app.agent[0].template[0].container[0].env : e.value if e.name == "LIVEKIT_URL"]) == "wss://livekit.example.co.jp"
    error_message = "LiveKit Cloudなしで、自社のホスト名につながりません"
  }
}
