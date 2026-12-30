output "pipeline_variables" {
  description = "GitHubのSecretsに登録する値。これだけではAzureに入れないが、公開のログに出さないように伏せる"
  value = {
    AZURE_CLIENT_ID       = azurerm_user_assigned_identity.deploy.client_id
    AZURE_TENANT_ID       = data.azurerm_client_config.current.tenant_id
    AZURE_SUBSCRIPTION_ID = data.azurerm_client_config.current.subscription_id
    STATE_STORAGE_ACCOUNT = var.state_storage_account
  }
}

output "key_vault" {
  description = "秘密の値を入れるKey Vaultの名前"
  value       = azurerm_key_vault.main.name
}

output "certificate_vault" {
  description = "App Service証明書の保存先に選ぶKey Vaultの名前"
  value       = var.livekit_certificate ? azurerm_key_vault.certificate[0].name : null
}

# infra/app が、stateを通して読む
output "app" {
  description = "infra/app に渡す値"
  value = {
    location       = azurerm_resource_group.main.location
    resource_group = azurerm_resource_group.main.name
    suffix         = random_string.suffix.result
    registry       = azurerm_container_registry.main.login_server
    key_vault_id   = azurerm_key_vault.main.id
    key_vault_uri  = azurerm_key_vault.main.vault_uri

    server_identity = {
      id        = azurerm_user_assigned_identity.server.id
      client_id = azurerm_user_assigned_identity.server.client_id
    }
    livekit_identity_id = azurerm_user_assigned_identity.livekit.id
    certificate_vault = var.livekit_certificate ? {
      id  = azurerm_key_vault.certificate[0].id
      uri = azurerm_key_vault.certificate[0].vault_uri
    } : null
    can_start_jobs = azurerm_role_assignment.server_jobs.id != "" # 録画係を起動する権限を付けた後だけtrue

    google = var.google_project == null ? null : {
      project         = var.google_project
      service_account = google_service_account.translator[0].email
      provider        = google_iam_workload_identity_pool_provider.azure[0].name
      audience        = azuread_application_identifier_uri.google[0].identifier_uri
    }
    azure_ai_url = var.azure_ai ? "https://${azurerm_cognitive_account.ai[0].custom_subdomain_name}.openai.azure.com/openai/v1" : null
    azure_speech = var.azure_ai ? {
      url         = "https://${azurerm_cognitive_account.ai[0].custom_subdomain_name}.cognitiveservices.azure.com"
      resource_id = azurerm_cognitive_account.ai[0].id
    } : null
  }
}
