variable "server" {
  type = object({
    dns_label        = string
    admin_public_key = string
    domain           = string
    vm_size          = string
  })
}

variable "resource_group" {
  type = string
}

variable "location" {
  type = string
}

variable "identity_id" {
  description = "VMに付けるID。secret_url と certificate_url の値だけを読める"
  type        = string
}

variable "secret_url" {
  description = "LiveKitの秘密の値の、Key Vaultの中のURL"
  type        = string
}

variable "certificate_url" {
  description = "App Service証明書の、Key Vaultの中のURL"
  type        = string
}

variable "webhook_url" {
  description = "通話の始まりや終わりの通知の送り先"
  type        = string
}
