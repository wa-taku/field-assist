output "url" {
  value = "wss://${local.host}"
}

output "api_key" {
  value = local.api_key
}

output "public_host" {
  value = azurerm_public_ip.main.fqdn
}

output "storage_key" {
  value     = azurerm_storage_account.recordings.primary_access_key
  sensitive = true
}

output "custom_data" {
  description = "VMの最初の起動の設定。テストで中身を確かめる"
  value       = azurerm_linux_virtual_machine.main.custom_data
  sensitive   = true
}
