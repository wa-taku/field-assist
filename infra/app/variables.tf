# ---- CI/CDが渡す ----

variable "state_storage_account" {
  description = "stateの保存先のストレージアカウント"
  type        = string
}

variable "image_tag" {
  description = "登録したイメージの版"
  type        = string

  validation {
    condition     = length(var.image_tag) > 0
    error_message = "登録したイメージの版を指定してください。"
  }
}

# ---- ここから下は settings.auto.tfvars に書く ----

variable "livekit_cloud" {
  description = "LiveKit Cloudのプロジェクト。秘密の値は、Key Vaultの livekit-api-secret に入れる"
  type = object({
    url     = string
    api_key = string
  })
  default = null

  validation {
    condition     = var.livekit_cloud == null || can(regex("^wss://.+", var.livekit_cloud.url))
    error_message = "url は wss:// で始まるURLにしてください。"
  }
}

variable "livekit_server" {
  description = "LiveKitを自社のVMで動かす。指定すると livekit_cloud より優先する"
  type = object({
    dns_label        = string # <この名前>.japaneast.cloudapp.azure.com になる
    admin_public_key = string # 管理用のSSH公開鍵。SSHのポートは開けない
    domain           = string # 自社のホスト名。dns_label の名前にCNAMEで向ける
    certificate      = string # domain のために購入したApp Service証明書の名前
    vm_size          = optional(string, "Standard_D2s_v5")
  })
  default = null

  validation {
    condition     = var.livekit_server != null || var.livekit_cloud != null || var.livekit_demo
    error_message = "livekit_cloud、livekit_server、livekit_demo のどれかを指定してください。"
  }
  validation {
    condition     = !var.livekit_demo || var.livekit_server == null
    error_message = "livekit_demo と livekit_server は、どちらか1つにしてください。"
  }
}

variable "livekit_demo" {
  description = "LiveKitもContainer Appsで動かす。証明書は要らないが、443番しか通さないネットワークからは通話できない。デモ専用"
  type        = bool
  default     = false

  validation {
    condition     = !var.livekit_demo || var.recording == null
    error_message = "デモ用の構成（livekit_demo）では、録画を使えません。recording を消してください。"
  }
  validation {
    condition     = !var.livekit_demo || var.agent_replicas == 1
    error_message = "デモ用の構成（livekit_demo）では、LiveKitも翻訳エージェントも1つだけです。agent_replicas を1にしてください。"
  }
}

variable "recording" {
  description = "指定すると、録画を使えるようになる。先に infra/setup の terraform apply が必要"
  type = object({
    storage_account = string # 録画専用の保存先。小文字と数字。Azure全体で重複できない
  })
  default = null

  validation {
    condition     = var.recording == null || can(regex("^[a-z0-9]{3,24}$", var.recording.storage_account))
    error_message = "storage_account は、小文字と数字だけの3〜24文字にしてください。"
  }
}

variable "entra" {
  description = "指定すると、共通のコードの代わりにEntra External IDでサインインする"
  type = object({
    tenant_id        = string
    tenant_subdomain = string
    api_client_id    = string
    app_client_id    = string
  })
  default = null
}

variable "translation_engine" {
  description = "fake = テスト用の決まった文を返す / gemini = 本物の翻訳"
  type        = string
  default     = "fake"

  validation {
    condition     = contains(["fake", "gemini"], var.translation_engine)
    error_message = "fake か gemini にしてください。"
  }
}

variable "summary_engine" {
  description = "通話後の要約と作業報告。off = 作らない / fake = テスト用 / gemini = 本物"
  type        = string
  default     = "off"

  validation {
    condition     = contains(["off", "fake", "gemini"], var.summary_engine)
    error_message = "off、fake、gemini のどれかにしてください。"
  }
}

variable "assist_engine" {
  description = "映像を見て答える作業支援AI。off = 使わない / fake = テスト用 / azure = 本物 / gemini = 本物（画像が国外に残りうる）"
  type        = string
  default     = "off"

  validation {
    condition     = contains(["off", "fake", "azure", "gemini"], var.assist_engine)
    error_message = "off、fake、azure、gemini のどれかにしてください。"
  }
}

variable "assist_voice" {
  description = "写真についての質問を声でして、答えを声で聞く。off = 使わない / fake = テスト用 / azure = 本物"
  type        = string
  default     = "off"

  validation {
    condition     = contains(["off", "fake", "azure"], var.assist_voice)
    error_message = "off、fake、azure のどれかにしてください。"
  }
}

variable "allowed_origins" {
  description = "APIを使えるブラウザ版の置き場所。スマートフォンのアプリには関係しない"
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for o in var.allowed_origins : can(regex("^(https://[^/*]+|http://localhost:[0-9]+)$", o))])
    error_message = "https://（ホスト名） か http://localhost:（ポート） の形で、最後に / を付けずに入れてください。"
  }
}

variable "running" {
  description = "falseにすると、APIも翻訳エージェントも止まる"
  type        = bool
  default     = true
}

variable "api_replicas" {
  description = "APIの数。2つ以上にすると、1つが落ちても使える"
  type        = number
  default     = 1

  validation {
    condition     = var.api_replicas >= 1 && var.api_replicas <= 3
    error_message = "1から3にしてください。APIは1つで最大10本の接続を使い、いまのデータベース（B1ms）で使えるのは35本までです。増やすときは、main.tfのデータベースも大きくしてください。"
  }
}

variable "gemini_connections" {
  description = "Geminiに同時につなげる数の上限。Google Cloudで認められた数に合わせる。超える通話は受け付けない"
  type        = number
  default     = 20

  validation {
    condition     = var.gemini_connections >= 6
    error_message = "1組だけの通話でも6本ほど使うので、6以上にしてください。"
  }
}

variable "gemini_connections_per_call" {
  description = "1組の通話に見込むGeminiの接続の数。6にすると受け付ける通話が減り、いつも接続を待たせて訳を早く出せる"
  type        = number
  default     = 2

  validation {
    condition     = var.gemini_connections_per_call >= 2 && var.gemini_connections_per_call <= 6
    error_message = "2から6にしてください。2より少ないと、混んだときに訳が抜けます。"
  }
}

variable "agent_replicas" {
  description = "翻訳エージェントの数。1つで5組まで通話できる。Geminiの同時接続の上限も合わせて引き上げる"
  type        = number
  default     = 1

  validation {
    condition     = var.agent_replicas >= 1 && var.agent_replicas <= 100
    error_message = "1から100にしてください。"
  }
}
