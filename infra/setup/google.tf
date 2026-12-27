# 鍵のファイルを作らずに、サーバーのIDだけにGeminiを使わせる

locals {
  google = var.google_project == null ? 0 : 1
}

# ---- Googleに見せる身分証の宛先 ----

resource "azuread_application_registration" "google" {
  count = local.google

  display_name                   = "remote-assist-google"
  requested_access_token_version = 1 # 発行者が https://sts.windows.net/ になる形式
}

resource "azuread_application_identifier_uri" "google" {
  count = local.google

  application_id = azuread_application_registration.google[0].id
  identifier_uri = "api://${azuread_application_registration.google[0].client_id}"
}

resource "azuread_service_principal" "google" {
  count = local.google

  client_id = azuread_application_registration.google[0].client_id
}

# ---- Google Cloud側の許可 ----

resource "google_project_service" "main" {
  for_each = local.google == 0 ? [] : toset([
    "aiplatform.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "sts.googleapis.com",
  ])

  service            = each.key
  disable_on_destroy = false # 同じプロジェクトのほかの用途を止めない
}

resource "google_service_account" "translator" {
  count = local.google

  account_id   = "translator"
  display_name = "遠隔支援の翻訳"
  depends_on   = [google_project_service.main]
}

resource "google_project_iam_member" "translator" {
  count = local.google

  project = var.google_project
  role    = "roles/aiplatform.user"
  member  = google_service_account.translator[0].member
}

resource "google_iam_workload_identity_pool" "azure" {
  count = local.google

  workload_identity_pool_id = "azure"
  depends_on                = [google_project_service.main]
}

resource "google_iam_workload_identity_pool_provider" "azure" {
  count = local.google

  workload_identity_pool_id          = google_iam_workload_identity_pool.azure[0].workload_identity_pool_id
  workload_identity_pool_provider_id = "azure"
  attribute_mapping                  = { "google.subject" = "assertion.sub" }
  attribute_condition                = "assertion.sub == '${azurerm_user_assigned_identity.server.principal_id}'"

  oidc {
    issuer_uri        = "https://sts.windows.net/${data.azurerm_client_config.current.tenant_id}/"
    allowed_audiences = [azuread_application_identifier_uri.google[0].identifier_uri]
  }
}

resource "google_service_account_iam_member" "azure" {
  count = local.google

  service_account_id = google_service_account.translator[0].name
  role               = "roles/iam.workloadIdentityUser"
  member = join("/", [
    "principal://iam.googleapis.com",
    google_iam_workload_identity_pool.azure[0].name,
    "subject/${azurerm_user_assigned_identity.server.principal_id}",
  ])
}
