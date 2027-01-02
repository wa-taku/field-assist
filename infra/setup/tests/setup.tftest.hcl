# 実際のクラウドには触れず、作る内容だけを確かめる

mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id       = "11111111-1111-1111-1111-111111111111"
      subscription_id = "22222222-2222-2222-2222-222222222222"
      object_id       = "33333333-3333-3333-3333-333333333333"
    }
  }
  mock_resource "azurerm_resource_group" {
    defaults = { id = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist" }
  }
  mock_resource "azurerm_container_registry" {
    defaults = {
      id           = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.ContainerRegistry/registries/assist"
      login_server = "assist.azurecr.io"
    }
  }
  mock_resource "azurerm_cognitive_account" {
    defaults = { id = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.CognitiveServices/accounts/assist" }
  }
  mock_resource "azurerm_key_vault" {
    defaults = { id = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.KeyVault/vaults/assist" }
  }
  mock_resource "azurerm_key_vault_secret" {
    defaults = {
      resource_versionless_id = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.KeyVault/vaults/assist/secrets/one"
    }
  }
  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/remote-assist/providers/Microsoft.ManagedIdentity/userAssignedIdentities/assist"
      principal_id = "44444444-4444-4444-4444-444444444444"
      client_id    = "55555555-5555-5555-5555-555555555555"
    }
  }
}
mock_provider "azuread" {
  mock_data "azuread_service_principal" {
    defaults = { object_id = "88888888-8888-8888-8888-888888888888" }
  }
  mock_resource "azuread_application_registration" {
    defaults = {
      id        = "/applications/66666666-6666-6666-6666-666666666666"
      client_id = "77777777-7777-7777-7777-777777777777"
    }
  }
}
mock_provider "google" {
  mock_resource "google_iam_workload_identity_pool" {
    defaults = { name = "projects/1/locations/global/workloadIdentityPools/azure" }
  }
  mock_resource "google_service_account" {
    defaults = {
      name   = "projects/example/serviceAccounts/translator@example.iam.gserviceaccount.com"
      email  = "translator@example.iam.gserviceaccount.com"
      member = "serviceAccount:translator@example.iam.gserviceaccount.com"
    }
  }
}
mock_provider "time" {}

variables {
  state_storage_account = "examplestate"
}

run "cicd_cannot_grant_permissions" {
  assert {
    condition     = sort([for r in azurerm_role_assignment.deploy : r.role_definition_name]) == tolist(["Contributor", "Key Vault Secrets User", "Storage Blob Data Contributor"])
    error_message = "CI/CDの権限が増えています。権限を配る役割（Ownerなど）は与えません"
  }
  assert {
    condition     = endswith(azurerm_role_assignment.deploy["resources"].scope, "/resourceGroups/remote-assist")
    error_message = "CI/CDが触れるのは、このサービスのリソースグループだけにします"
  }
  assert {
    condition     = endswith(azurerm_role_assignment.deploy["secrets"].scope, "/secrets/one")
    error_message = "CI/CDが読める秘密の値は、データベースのパスワードだけにします"
  }
}

run "server_can_only_start_jobs" {
  assert {
    condition     = toset(azurerm_role_definition.start_jobs.permissions[0].actions) == toset(["Microsoft.App/jobs/read", "Microsoft.App/jobs/start/action"])
    error_message = "サーバーに、ジョブを変えたり秘密の値を読んだりする権限を与えません"
  }
  assert {
    condition     = azurerm_role_assignment.server_jobs.principal_id == azurerm_user_assigned_identity.server.principal_id && output.app.can_start_jobs
    error_message = "録画係を起動できません"
  }
}

run "only_main_branch_can_deploy" {
  assert {
    condition     = azurerm_federated_identity_credential.github[0].subject == "repo:wa-taku@107201387/field-assist@1512706680:ref:refs/heads/main"
    error_message = "mainブランチ以外からデプロイできる設定になっています"
  }
  assert {
    condition     = length(azurerm_federated_identity_credential.azure_devops) == 0
    error_message = "使っていないAzure Pipelinesに許可を与えています"
  }
}

run "generated_secrets_are_not_in_state" {
  assert {
    condition     = alltrue([for s in azurerm_key_vault_secret.generated : s.value == null])
    error_message = "秘密の値がstateに残ります"
  }
  assert {
    condition     = toset(keys(azurerm_key_vault_secret.generated)) == toset(["access-code", "database-password", "livekit-server-secret", "session-secret"])
    error_message = "infra/app が読む秘密の値と、名前が合っていません"
  }
}

run "google_is_optional" {
  variables {
    google_project = null
  }
  assert {
    condition     = output.app.google == null && length(google_project_service.main) == 0
    error_message = "google_project を指定しないときに、Google Cloudを触ろうとしています"
  }
}

run "google_trusts_only_the_server" {
  variables {
    google_project = "example"
  }
  assert {
    condition     = google_iam_workload_identity_pool_provider.azure[0].attribute_condition == "assertion.sub == '44444444-4444-4444-4444-444444444444'"
    error_message = "サーバーのID以外がGeminiを使えます"
  }
  assert {
    condition     = google_iam_workload_identity_pool_provider.azure[0].oidc[0].allowed_audiences == tolist(["api://77777777-7777-7777-7777-777777777777"])
    error_message = "身分証の宛先が違います"
  }
  assert {
    condition     = google_service_account_iam_member.azure[0].member == "principal://iam.googleapis.com/projects/1/locations/global/workloadIdentityPools/azure/subject/44444444-4444-4444-4444-444444444444"
    error_message = "許可する相手の書き方が違います"
  }
}

run "azure_ai_is_optional" {
  variables {
    azure_ai = false
  }
  assert {
    condition     = output.app.azure_ai_url == null && output.app.azure_speech == null && length(azurerm_cognitive_account.ai) == 0 && length(azurerm_role_assignment.ai) == 0
    error_message = "azure_ai を指定しないときに、AIを置こうとしています"
  }
}

run "azure_ai_stays_in_asia_pacific_without_keys" {
  variables {
    azure_ai = true
  }
  assert {
    condition     = azurerm_cognitive_account.ai[0].location == "japaneast" && !azurerm_cognitive_account.ai[0].local_auth_enabled
    error_message = "AIを東日本の外に置くか、鍵で使えるようにしています"
  }
  assert {
    condition     = length(azurerm_cognitive_deployment.ai) == 2 && alltrue([for d in azurerm_cognitive_deployment.ai : d.sku[0].name == "DataZoneStandard"])
    error_message = "画像をアジア太平洋の外で処理する設定になっています"
  }
  assert {
    condition     = toset([for r in azurerm_role_assignment.ai : r.role_definition_name]) == toset(["Cognitive Services OpenAI User", "Cognitive Services Speech User"])
    error_message = "AIに質問する、声を使う、のほかの権限を与えています"
  }
  assert {
    condition     = startswith(output.app.azure_ai_url, "https://assist-") && endswith(output.app.azure_ai_url, ".openai.azure.com/openai/v1")
    error_message = "サーバーに渡す接続先が違います"
  }
  assert {
    condition     = endswith(output.app.azure_speech.url, ".cognitiveservices.azure.com") && output.app.azure_speech.resource_id == azurerm_cognitive_account.ai[0].id
    error_message = "声の接続先が違います"
  }
}

run "azure_devops" {
  variables {
    azure_devops = {
      issuer  = "https://login.microsoftonline.com/example/v2.0"
      subject = "/eid1/example"
    }
  }
  assert {
    condition     = azurerm_federated_identity_credential.azure_devops[0].subject == "/eid1/example"
    error_message = "Azure Pipelinesの許可が作られていません"
  }
}

run "rejects_overseas_location" {
  command = plan
  variables {
    location = "eastus"
  }
  expect_failures = [var.location]
}

run "certificate_vault_is_optional" {
  assert {
    condition     = output.app.certificate_vault == null && length(azurerm_key_vault.certificate) + length(azurerm_role_assignment.certificate) == 0
    error_message = "livekit_certificate を指定しないときに、証明書の置き場所を作ろうとしています"
  }
}

run "certificate_vault_is_separate" {
  variables {
    livekit_certificate = true
  }
  assert {
    condition     = azurerm_key_vault.certificate[0].name != azurerm_key_vault.main.name && output.certificate_vault == azurerm_key_vault.certificate[0].name
    error_message = "証明書を、ほかの秘密の値と同じ場所に置いています"
  }
  assert {
    condition = { for name, r in azurerm_role_assignment.certificate : name => [r.role_definition_name, r.principal_id] } == {
      issuer  = ["Key Vault Secrets Officer", "88888888-8888-8888-8888-888888888888"]
      livekit = ["Key Vault Secrets User", "44444444-4444-4444-4444-444444444444"]
    }
    error_message = "証明書を書けるのは発行するサービスだけ、VMは読むだけにします"
  }
}
