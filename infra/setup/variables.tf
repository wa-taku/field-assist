variable "location" {
  description = "置き場所。字幕の履歴や録画を国外に置かないため、日本以外は選べない"
  type        = string
  default     = "japaneast"

  validation {
    condition     = contains(["japaneast", "japanwest"], var.location)
    error_message = "japaneast か japanwest にしてください。"
  }
}

variable "resource_group" {
  description = "作るリソースグループの名前"
  type        = string
  default     = "remote-assist"
}

variable "state_resource_group" {
  description = "stateの保存先のリソースグループ。infra/state.sh で作る"
  type        = string
  default     = "remote-assist-state"
}

variable "state_storage_account" {
  description = "stateの保存先のストレージアカウント。infra/state.sh で作る"
  type        = string
}

variable "github_subject" {
  description = "デプロイを許すGitHub Actionsの名乗り。使わないならnull"
  type        = string
  default     = null

  validation {
    # 2026年7月15日より後に作ったリポジトリは、名前の後ろに @ID が付く
    condition     = var.github_subject == null || can(regex("^repo:[^/]+/[^:]+:.+", var.github_subject))
    error_message = "repo:所有者@ID/リポジトリ@ID:ref:refs/heads/main の形にしてください。"
  }
}

variable "azure_devops" {
  description = "デプロイを許すAzure Pipelinesのサービス接続。サービス接続を作る画面に出る値。使わないならnull"
  type = object({
    issuer  = string
    subject = string
  })
  default = null
}

variable "google_project" {
  description = "Geminiを使うGoogle CloudのプロジェクトID。テスト用の翻訳だけで動かす間はnull"
  type        = string
  default     = null
}

variable "azure_ai" {
  description = "写真や映像を見て答えるAIを、Azureに置くか"
  type        = bool
  default     = false
}

variable "livekit_certificate" {
  description = "LiveKitを自社のVMで動かすための、App Service証明書の置き場所を作るか"
  type        = bool
  default     = false
}
