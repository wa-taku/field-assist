# 録画の保存先と、録画係。録画も、録っている途中のファイルも、ここ（日本）にだけ置く

resource "azurerm_storage_account" "recordings" {
  count = var.recording == null ? 0 : 1

  name                            = var.recording.storage_account
  resource_group_name             = local.setup.resource_group
  location                        = local.setup.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS" # 同じ地域の中だけで複製する
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false

  # アプリで消した録画や、期限の過ぎた録画がAzureに残らないよう、削除の取り消し（soft delete）は付けない

  lifecycle {
    prevent_destroy = true # 録画を、設定の間違いで消さない
  }
}

resource "azurerm_storage_container" "recordings" {
  count = var.recording == null ? 0 : 1

  name               = "recordings"
  storage_account_id = azurerm_storage_account.recordings[0].id

  lifecycle {
    prevent_destroy = true
  }
}

locals {
  # 録画係がAPIの場所を知る必要があるので、APIから先に作る。ジョブのIDは、決まった形から組み立てる
  recorder_job    = "recorder"
  recorder_job_id = "${dirname(dirname(azurerm_container_app_environment.main.id))}/jobs/${local.recorder_job}"
}

# 1つの通話につき1つ動く。録画しない間は動かず、費用もかからない
resource "azurerm_container_app_job" "recorder" {
  count = var.recording == null ? 0 : 1

  name                         = local.recorder_job
  resource_group_name          = local.setup.resource_group
  location                     = local.setup.location
  container_app_environment_id = azurerm_container_app_environment.main.id
  workload_profile_name        = "Consumption"

  # recorder/main.py の LIFETIME_SECONDS（12時間）+ MAX_SECONDS（3時間）より長くする
  replica_timeout_in_seconds = 16 * 3600
  replica_retry_limit        = 0 # 落ちたときは、APIが気付いて起動し直す

  manual_trigger_config {
    parallelism              = 1
    replica_completion_count = 1
  }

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
    container {
      name    = "recorder"
      image   = local.image
      command = ["python", "-m", "recorder.main", "--once"]
      cpu     = 1 # 平均は約0.5コア。動きの激しい映像でも遅れないようにする
      memory  = "2Gi"

      env {
        name  = "LIVEKIT_URL"
        value = local.livekit.url
      }
      env {
        name  = "API_URL"
        value = "https://${azurerm_container_app.api.ingress[0].fqdn}"
      }
      env {
        name        = "LIVEKIT_API_SECRET"
        secret_name = "livekit-api-secret"
      }
    }
  }

  lifecycle {
    precondition {
      condition     = try(local.setup.can_start_jobs, false)
      error_message = "録画を使うには、先に infra/setup で terraform apply を動かし、録画係を起動する権限を付けてください。"
    }
  }
}
