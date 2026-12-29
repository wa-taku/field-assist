output "url" {
  description = "アプリの接続先（クラウド）に入れるURL"
  value       = "https://${azurerm_container_app.api.ingress[0].fqdn}"
  sensitive   = true # 反映のログに出さない。見るときは terraform output -raw url
}

output "resource_group" {
  value = local.setup.resource_group
}

output "running" {
  value = var.running
}

output "livekit_public_host" {
  description = "自社のドメインを使うとき、CNAMEで向ける先"
  value       = one(module.livekit[*].public_host)
}
