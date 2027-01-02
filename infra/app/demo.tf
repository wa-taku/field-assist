# LiveKitもContainer Appsで動かす、デモ用の構成。手順は docs/setup-livekit-demo.md
# HTTPSはAzureが用意するので、自社のドメインも証明書も要らない。映像と音声は、TCPだけで送る

locals {
  livekit_demo_app = "livekit"

  # アプリが入る前に決まっている必要があるので、できた後に調べず、決まった形から組み立てる
  livekit_demo_host = "${local.livekit_demo_app}.${azurerm_container_app_environment.main.default_domain}"

  livekit_demo_config = yamlencode({
    port = 7880
    rtc = {
      tcp_port              = 7881
      force_tcp             = true # Container AppsはUDPを受けられない
      node_ip               = azurerm_container_app_environment.main.static_ip_address
      advertise_internal_ip = true # 同じアプリの中の翻訳エージェントが、外に出ずにつながる
    }
    webhook = {
      api_key = local.livekit.api_key
      urls    = ["https://${azurerm_container_app.api.ingress[0].fqdn}/v1/livekit/webhook"]
    }
  })

  livekit_demo_template = {
    "$schema"      = "https://schema.management.azure.com/schemas/2019-04-01/deploymentTemplate.json#"
    contentVersion = "1.0.0.0"
    resources = [{
      type       = "Microsoft.App/containerApps"
      apiVersion = "2026-07-01"
      name       = local.livekit_demo_app
      location   = local.setup.location
      identity = {
        type                   = "UserAssigned"
        userAssignedIdentities = { (local.setup.server_identity.id) = {} }
      }
      properties = {
        environmentId       = azurerm_container_app_environment.main.id
        workloadProfileName = "Consumption"
        configuration = {
          activeRevisionsMode = "Single"
          ingress = {
            external   = true
            transport  = "http" # 通話の開始（WebSocket）
            targetPort = 7880
            traffic    = [{ latestRevision = true, weight = 100 }]

            # 映像と音声
            additionalPortMappings = [{ external = true, targetPort = 7881, exposedPort = 7881 }]
          }
          registries = [{ server = local.setup.registry, identity = local.setup.server_identity.id }]
          secrets = [{
            name        = "livekit-api-secret"
            keyVaultUrl = "${local.setup.key_vault_uri}secrets/${local.livekit.secret}"
            identity    = local.setup.server_identity.id
          }]
        }
        template = {
          terminationGracePeriodSeconds = 600                                                    # 更新するとき、続いている通話が終わるのを待つ
          scale                         = { minReplicas = var.running ? 1 : 0, maxReplicas = 1 } # 2つにすると、同じ通話の人が別々のLiveKitに分かれる
          containers = [
            {
              name      = "livekit"
              image     = "livekit/livekit-server:v1.14.1"
              command   = ["/bin/sh", "-c", "export LIVEKIT_KEYS=\"${local.livekit.api_key}: $LIVEKIT_API_SECRET\"; exec /livekit-server"]
              resources = { cpu = 0.5, memory = "1Gi" }
              env = [
                { name = "LIVEKIT_CONFIG", value = local.livekit_demo_config },
                { name = "LIVEKIT_API_SECRET", secretRef = "livekit-api-secret" },
              ]
              probes = [{ type = "Liveness", httpGet = { path = "/", port = 7880 } }]
            },
            {
              name      = "agent"
              image     = local.image
              command   = ["python", "-m", "agent.main", "start"]
              resources = { cpu = 1, memory = "2Gi" }
              env = concat(
                [for name, value in merge(local.agent_env, { LIVEKIT_URL = "ws://localhost:7880" }) : { name = name, value = value }],
                [{ name = "LIVEKIT_API_SECRET", secretRef = "livekit-api-secret" }],
              )
              probes = [{ type = "Liveness", httpGet = { path = "/", port = 8081 }, initialDelaySeconds = 10 }]
            },
          ]
        }
      }
    }]
  }
}

# azurerm_container_app は、2つ目のTCPポート（additionalPortMappings）に対応していない。Azureのテンプレートで作る
resource "azurerm_resource_group_template_deployment" "livekit_demo" {
  count = var.livekit_demo ? 1 : 0

  name                = "livekit-demo"
  resource_group_name = local.setup.resource_group
  deployment_mode     = "Incremental" # ほかのものには触れない
  template_content    = jsonencode(local.livekit_demo_template)
}
