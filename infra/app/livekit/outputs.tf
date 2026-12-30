output "url" {
  value = "wss://${var.server.domain}"
}

output "api_key" {
  value = local.api_key
}

output "public_host" {
  value = azurerm_public_ip.main.fqdn
}

output "custom_data" {
  description = "VMの最初の起動の設定。テストで中身を確かめる"
  value       = azurerm_linux_virtual_machine.main.custom_data
  sensitive   = true
}
