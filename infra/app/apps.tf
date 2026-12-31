# ---- コンテナを動かす環境 ----

resource "azurerm_log_analytics_workspace" "main" {
  name                = local.name
  resource_group_name = local.setup.resource_group
  location            = local.setup.location
  sku                 = "PerGB2018"
  retention_in_days   = 30
}

resource "azurerm_container_app_environment" "main" {
  name                               = local.name
  resource_group_name                = local.setup.resource_group
  location                           = local.setup.location
  infrastructure_subnet_id           = azurerm_subnet.apps.id
  infrastructure_resource_group_name = "${local.setup.resource_group}-containers" # Azureが中身を管理する
  logs_destination                   = "log-analytics"
  log_analytics_workspace_id         = azurerm_log_analytics_workspace.main.id

  workload_profile {
    name                  = "Consumption"
    workload_profile_type = "Consumption"
  }
}

locals {
  image = "${local.setup.registry}/remote-assist-server:${var.image_tag}"

  # 1コアで測ると、5組でCPUを7割使い、7組では上限で待たされる時間が半分を超えた
  calls_per_agent = 5

  # 同時に翻訳できる通話の数。Geminiにつなぐのは、混んでいれば1組で平均1本ほど。話す時が重なっても
  # 足りるように、初めは2本で見積もる。超えると全員の訳が抜けるので、APIが断る
  translated_calls = min(
    var.agent_replicas * local.calls_per_agent,
    var.translation_engine == "gemini" ? floor(var.gemini_connections / var.gemini_connections_per_call) : 1000,
  )

  # コンテナの秘密の値の名前 = Key Vaultの中の名前。中身はコンテナがKey Vaultから直接読む
  api_secrets = merge(
    {
      database-password  = "database-password"
      livekit-api-secret = local.livekit.secret
    },
    var.entra == null ? { access-code = "access-code", session-secret = "session-secret" } : {},
  )

  livekit_env = {
    LIVEKIT_URL     = local.livekit.url
    LIVEKIT_API_KEY = local.livekit.api_key
  }

  database_host = azurerm_postgresql_flexible_server.main.fqdn
  api_env = merge(
    local.livekit_env,
    {
      DATABASE_URL  = "postgresql://${local.name}@${local.database_host}/${azurerm_postgresql_flexible_server_database.main.name}?sslmode=require"
      SWEEP_SECONDS = "2" # LiveKitからの通知が届かなくても動くように、短い間隔で様子を見る

      MAX_TRANSLATED_CALLS = tostring(local.translated_calls)

      # 余裕がある間だけ、次の発言のための接続を待たせて、訳を早く出す
      GEMINI_CONNECTIONS = tostring(var.translation_engine == "gemini" ? var.gemini_connections : 0)
    },
    var.entra == null ? {} : {
      ENTRA_TENANT_ID        = var.entra.tenant_id
      ENTRA_TENANT_SUBDOMAIN = var.entra.tenant_subdomain
      ENTRA_API_CLIENT_ID    = var.entra.api_client_id
      ENTRA_APP_CLIENT_ID    = var.entra.app_client_id
    },
    var.recording == null ? {} : {
      AZURE_STORAGE_ACCOUNT = azurerm_storage_account.recordings[0].name
      RECORDER_JOB          = local.recorder_job_id
      AZURE_CLIENT_ID       = local.setup.server_identity.client_id
    },
    { SUMMARY_ENGINE = var.summary_engine },
    var.summary_engine == "gemini" ? local.google_env : {},
    { ASSIST_ENGINE = var.assist_engine },
    var.assist_engine == "gemini" ? local.google_env : {},
    var.assist_engine == "azure" ? {
      ASSIST_URL      = local.azure_ai_url
      AZURE_CLIENT_ID = local.setup.server_identity.client_id
    } : {},
    { ASSIST_VOICE = var.assist_voice },
    var.assist_voice == "azure" ? {
      SPEECH_URL         = try(local.azure_speech.url, null)
      SPEECH_RESOURCE_ID = try(local.azure_speech.resource_id, null)
      AZURE_CLIENT_ID    = local.setup.server_identity.client_id
    } : {},
    length(var.allowed_origins) == 0 ? {} : { ALLOWED_ORIGINS = join(",", var.allowed_origins) },
  )
  api_secret_env = merge(
    {
      PGPASSWORD         = "database-password" # DATABASE_URL にパスワードがないとき、接続の部品がここから読む
      LIVEKIT_API_SECRET = "livekit-api-secret"
    },
    var.entra == null ? { ACCESS_CODE = "access-code", SESSION_SECRET = "session-secret" } : {},
    var.recording == null ? {} : { AZURE_STORAGE_KEY = "storage-key" },
  )

  azure_ai_url = try(local.setup.azure_ai_url, null) # この項目ができる前に infra/setup を動かしたままなら、ない
  azure_speech = try(local.setup.azure_speech, null)

  google = local.setup.google
  google_env = local.google == null ? {} : {
    GOOGLE_CLOUD_PROJECT       = local.google.project
    GOOGLE_SERVICE_ACCOUNT     = local.google.service_account
    GOOGLE_FEDERATION_PROVIDER = local.google.provider
    GOOGLE_FEDERATION_AUDIENCE = local.google.audience
    AZURE_CLIENT_ID            = local.setup.server_identity.client_id
  }
  agent_env = merge(
    local.livekit_env,
    {
      API_URL             = "https://${azurerm_container_app.api.ingress[0].fqdn}"
      MAX_CALLS_PER_AGENT = tostring(local.calls_per_agent)
      TRANSLATION_ENGINE  = var.translation_engine
    },
    var.translation_engine == "gemini" ? local.google_env : {},
  )
}

# ---- API ----

resource "azurerm_container_app" "api" {
  name                         = "api"
  resource_group_name          = local.setup.resource_group
  container_app_environment_id = azurerm_container_app_environment.main.id
  workload_profile_name        = "Consumption"
  revision_mode                = "Single"

  identity {
    type         = "UserAssigned"
    identity_ids = [local.setup.server_identity.id]
  }

  registry {
    server   = local.setup.registry
    identity = local.setup.server_identity.id
  }

  dynamic "secret" {
    for_each = local.api_secrets
    content {
      name                = secret.key
      key_vault_secret_id = "${local.setup.key_vault_uri}secrets/${secret.value}"
      identity            = local.setup.server_identity.id
    }
  }

  dynamic "secret" {
    for_each = azurerm_storage_account.recordings[*].primary_access_key
    content {
      name  = "storage-key"
      value = secret.value
    }
  }

  ingress {
    external_enabled = true
    target_port      = 8000

    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }

  template {
    # 通話の見回りを続けるため、使われていないときも減らさない
    min_replicas = var.running ? var.api_replicas : 0
    max_replicas = var.api_replicas

    container {
      name    = "api"
      image   = local.image
      command = ["uvicorn", "--factory", "api.main:app_from_env", "--host", "0.0.0.0", "--port", "8000"]
      cpu     = 0.25
      memory  = "0.5Gi"

      dynamic "env" {
        for_each = local.api_env
        content {
          name  = env.key
          value = env.value
        }
      }

      dynamic "env" {
        for_each = local.api_secret_env
        content {
          name        = env.key
          secret_name = env.value
        }
      }

      liveness_probe {
        transport = "HTTP"
        path      = "/healthz"
        port      = 8000
      }
    }
  }

  lifecycle {
    precondition {
      condition     = var.translation_engine != "gemini" || local.google != null
      error_message = "本物の翻訳を使うには、infra/setup の google_project を指定して、もう一度動かしてください。"
    }
    precondition {
      condition     = var.summary_engine != "gemini" || local.google != null
      error_message = "要約と作業報告を使うには、infra/setup の google_project を指定して、もう一度動かしてください。"
    }
    precondition {
      condition     = var.assist_engine != "gemini" || local.google != null
      error_message = "作業支援AIを使うには、infra/setup の google_project を指定して、もう一度動かしてください。"
    }
    precondition {
      condition     = var.assist_engine != "azure" || local.azure_ai_url != null
      error_message = "AzureのAIを使うには、infra/setup の azure_ai を true にして、もう一度動かしてください。"
    }
    precondition {
      condition     = var.assist_voice != "azure" || local.azure_speech != null
      error_message = "Azureの声を使うには、infra/setup の azure_ai を true にして、もう一度動かしてください。"
    }
  }
}

# ---- 翻訳エージェント ----

# デモ用の構成では、LiveKitと同じアプリの中で動かす（demo.tf）
resource "azurerm_container_app" "agent" {
  count = var.livekit_demo ? 0 : 1

  name                         = "agent"
  resource_group_name          = local.setup.resource_group
  container_app_environment_id = azurerm_container_app_environment.main.id
  workload_profile_name        = "Consumption"
  revision_mode                = "Single"

  identity {
    type         = "UserAssigned"
    identity_ids = [local.setup.server_identity.id]
  }

  registry {
    server   = local.setup.registry
    identity = local.setup.server_identity.id
  }

  secret {
    name                = "livekit-api-secret"
    key_vault_secret_id = "${local.setup.key_vault_uri}secrets/${local.livekit.secret}"
    identity            = local.setup.server_identity.id
  }

  template {
    # 減らすときに通話の途中の翻訳を止めないよう、自動では増減させない
    min_replicas = var.running ? var.agent_replicas : 0
    max_replicas = var.agent_replicas

    termination_grace_period_seconds = 600 # 更新するとき、続いている通話の翻訳が終わるのを待つ

    container {
      name    = "agent"
      image   = local.image
      command = ["python", "-m", "agent.main", "start"]
      cpu     = 1
      memory  = "2Gi"

      dynamic "env" {
        for_each = local.agent_env
        content {
          name  = env.key
          value = env.value
        }
      }

      env {
        name        = "LIVEKIT_API_SECRET"
        secret_name = "livekit-api-secret"
      }

      liveness_probe {
        transport     = "HTTP"
        path          = "/"
        port          = 8081
        initial_delay = 10
      }
    }
  }
}
