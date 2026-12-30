# LiveKitを動かすVM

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
  files   = "${path.module}/../../../server/livekit"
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
    web       = { priority = 100, protocol = "Tcp", ports = ["443"] } # 通話の開始と、中継（TURN）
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
    DOMAIN          = var.server.domain
    PUBLIC_IP       = azurerm_public_ip.main.ip_address
    PRIVATE_IP      = azurerm_network_interface.main.private_ip_address
    LIVEKIT_API_KEY = local.api_key
    WEBHOOK_URL     = var.webhook_url
    SECRET_URL      = var.secret_url
    CERTIFICATE_URL = var.certificate_url
  } : "${name}=${value}\n"])

  # 証明書は約半年ごとに新しくなる。毎日、日本時間の午前3時17分に確かめ、変わっていれば入れ替える
  renewal = "17 18 * * * root /opt/livekit/renew.sh 2>&1 | logger -t livekit-certificate\n"

  # 最初の起動のときだけ動く設定（cloud-init）。JSONはYAMLとしても読める
  first_boot = {
    package_update = true
    packages       = ["cron", "docker.io", "docker-compose-v2", "jq"]
    write_files = [
      for path, file in merge(
        { for name in ["compose.yaml", "Caddyfile", "godaddy-chain.pem", "godaddy-root.pem"] :
        "/opt/livekit/${name}" => { content = filebase64("${local.files}/${name}"), mode = "0644" } },
        { for name in ["start.sh", "renew.sh", "secret.sh"] :
        "/opt/livekit/${name}" => { content = filebase64("${path.module}/${name}"), mode = "0755" } },
        {
          "/opt/livekit/certificate.sh"     = { content = filebase64("${local.files}/certificate.sh"), mode = "0755" }
          "/opt/livekit/settings"           = { content = base64encode(local.settings), mode = "0644" }
          "/etc/cron.d/livekit-certificate" = { content = base64encode(local.renewal), mode = "0644" }
        },
      ) : { path = path, encoding = "b64", content = file.content, permissions = file.mode }
    ]
    runcmd = [["/opt/livekit/start.sh"]]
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
    disk_size_gb         = 32
  }

  lifecycle {
    # 設定ファイルが変わっても、通話中のVMを勝手に作り直さない。作り直し方は docs/setup-livekit-vm.md
    ignore_changes = [custom_data]
  }
}
