# LiveKitと録画サーバーを動かすVMと、録画専用のストレージ。録画中の一時ファイルも、このVMの中だけに置く

terraform {
  required_providers {
    azurerm = {
      source = "hashicorp/azurerm"
    }
  }
}

locals {
  name    = "livekit"
  api_key = "assist"
  host    = coalesce(var.server.domain, azurerm_public_ip.main.fqdn)
  files   = "${path.module}/../../../server/livekit"
}

# ---- 録画の保存先 ----

resource "azurerm_storage_account" "recordings" {
  name                            = var.server.storage_account
  resource_group_name             = var.resource_group
  location                        = var.location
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
  name               = "recordings"
  storage_account_id = azurerm_storage_account.recordings.id

  lifecycle {
    prevent_destroy = true
  }
}

# ---- ネットワーク ----

resource "azurerm_public_ip" "main" {
  name                = local.name
  resource_group_name = var.resource_group
  location            = var.location
  allocation_method   = "Static"
  sku                 = "Standard"
  domain_name_label   = var.server.dns_label
}

resource "azurerm_virtual_network" "main" {
  name                = local.name
  resource_group_name = var.resource_group
  location            = var.location
  address_space       = ["10.20.0.0/24"]
}

resource "azurerm_subnet" "main" {
  name                 = "default"
  resource_group_name  = var.resource_group
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = ["10.20.0.0/24"]
}

resource "azurerm_network_security_group" "main" {
  name                = local.name
  resource_group_name = var.resource_group
  location            = var.location
}

resource "azurerm_network_security_rule" "inbound" {
  for_each = {
    web       = { priority = 100, protocol = "Tcp", ports = ["80", "443"] } # 80は証明書の取得に使う
    media-udp = { priority = 110, protocol = "Udp", ports = ["7882"] }
    media-tcp = { priority = 120, protocol = "Tcp", ports = ["7881"] } # UDPが通らない回線で使う
  }

  name                        = each.key
  resource_group_name         = var.resource_group
  network_security_group_name = azurerm_network_security_group.main.name
  priority                    = each.value.priority
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = each.value.protocol
  source_address_prefix       = "*"
  source_port_range           = "*"
  destination_address_prefix  = "*"
  destination_port_ranges     = each.value.ports
}

resource "azurerm_subnet_network_security_group_association" "main" {
  subnet_id                 = azurerm_subnet.main.id
  network_security_group_id = azurerm_network_security_group.main.id
}

resource "azurerm_network_interface" "main" {
  name                = local.name
  resource_group_name = var.resource_group
  location            = var.location

  ip_configuration {
    name                          = "default"
    subnet_id                     = azurerm_subnet.main.id
    private_ip_address_allocation = "Dynamic"
    public_ip_address_id          = azurerm_public_ip.main.id
  }
}

# ---- VM ----

locals {
  # start.sh が、ここにLiveKitの秘密の値を足して .env にする
  settings = join("", [for name, value in {
    DOMAIN          = local.host
    PUBLIC_IP       = azurerm_public_ip.main.ip_address
    LIVEKIT_API_KEY = local.api_key
    WEBHOOK_URL     = var.webhook_url
  } : "${name}=${value}\n"])

  # 最初の起動のときだけ動く設定（cloud-init）。JSONはYAMLとしても読める
  first_boot = {
    package_update = true
    packages       = ["docker.io", "docker-compose-v2", "jq"]
    write_files = [
      for file in [
        { name = "compose.yaml", content = filebase64("${local.files}/compose.yaml"), mode = "0644" },
        { name = "Caddyfile", content = filebase64("${local.files}/Caddyfile"), mode = "0644" },
        { name = "settings", content = base64encode(local.settings), mode = "0644" },
        { name = "start.sh", content = filebase64("${path.module}/start.sh"), mode = "0755" },
      ] : { path = "/opt/livekit/${file.name}", encoding = "b64", content = file.content, permissions = file.mode }
    ]
    runcmd = [["/opt/livekit/start.sh", var.secret_url]]
  }
}

resource "azurerm_linux_virtual_machine" "main" {
  name                  = local.name
  resource_group_name   = var.resource_group
  location              = var.location
  size                  = var.server.vm_size
  network_interface_ids = [azurerm_network_interface.main.id]
  secure_boot_enabled   = true
  vtpm_enabled          = true
  custom_data           = base64encode("#cloud-config\n${jsonencode(local.first_boot)}")

  admin_username = "azureuser"
  admin_ssh_key {
    username   = "azureuser"
    public_key = var.server.admin_public_key
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [var.identity_id]
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = "server"
    version   = "latest"
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
    disk_size_gb         = 64 # 録画の一時ファイルは、1時間あたり約1.2GB
  }

  lifecycle {
    # 設定ファイルが変わっても、通話中のVMを勝手に作り直さない。作り直し方は docs/setup-terraform.md
    ignore_changes = [custom_data]
  }
}
