// LiveKitと録画サーバーを動かすVMと、録画専用のストレージを作る。手順は docs/setup-azure-livekit.md

@description('置き場所。録画中の一時ファイルも録画も国外に出さないため、日本以外は選べない')
@allowed(['japaneast', 'japanwest'])
param location string = 'japaneast'

@description('接続先の名前。<この名前>.japaneast.cloudapp.azure.com になる')
@minLength(3)
param dnsLabel string

@description('自社のドメインを使う場合のホスト名。空なら、上の名前をそのまま使う')
param domain string = ''

@description('録画専用のストレージアカウントの名前。小文字と数字だけ。Azure全体で重複できない')
@minLength(3)
@maxLength(24)
param storageAccountName string

@description('LiveKitの秘密の値。openssl rand -hex 32 で作る')
@secure()
@minLength(32)
param livekitApiSecret string

@description('VMの管理用のSSH公開鍵。SSHのポートは開けない')
param adminPublicKey string

param adminUsername string = 'azureuser'

@description('録画サーバーは4コア以上が必要')
param vmSize string = 'Standard_D4s_v5'

@description('APIをインターネットに公開済みなら、https://<APIのホスト>/v1/livekit/webhook。後からも設定できる')
param webhookUrl string = ''

var name = 'livekit'
var livekitApiKey = 'assist'
var host = empty(domain) ? ip.properties.dnsSettings.fqdn : domain

// ---- 録画の保存先 ----

resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: storageAccountName
  location: location
  kind: 'StorageV2'
  sku: { name: 'Standard_LRS' } // 同じリージョンの中だけで複製する
  properties: {
    allowBlobPublicAccess: false
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
  }
}

resource blobs 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = {
  parent: storage
  name: 'default'
  properties: {
    // アプリで消した録画や、期限の過ぎた録画が、Azureに残らないようにする
    deleteRetentionPolicy: { enabled: false }
    containerDeleteRetentionPolicy: { enabled: false }
    isVersioningEnabled: false
  }
}

resource recordings 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = {
  parent: blobs
  name: 'recordings'
}

// ---- ネットワーク ----

resource ip 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: name
  location: location
  sku: { name: 'Standard' }
  properties: {
    publicIPAllocationMethod: 'Static'
    dnsSettings: { domainNameLabel: dnsLabel }
  }
}

resource firewall 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: name
  location: location
  properties: {
    securityRules: [
      {
        name: 'web' // 80は証明書の取得に使う
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRanges: ['80', '443']
        }
      }
      {
        name: 'media-udp'
        properties: {
          priority: 110
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Udp'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '7882'
        }
      }
      {
        name: 'media-tcp' // UDPが通らない回線で使う
        properties: {
          priority: 120
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '7881'
        }
      }
    ]
  }
}

resource network 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: name
  location: location
  properties: {
    addressSpace: { addressPrefixes: ['10.20.0.0/24'] }
    subnets: [
      {
        name: 'default'
        properties: {
          addressPrefix: '10.20.0.0/24'
          networkSecurityGroup: { id: firewall.id }
        }
      }
    ]
  }
}

resource nic 'Microsoft.Network/networkInterfaces@2024-05-01' = {
  name: name
  location: location
  properties: {
    ipConfigurations: [
      {
        name: 'default'
        properties: {
          subnet: { id: network.properties.subnets[0].id }
          publicIPAddress: { id: ip.id }
        }
      }
    ]
  }
}

// ---- VM ----

var environment = [
  'DOMAIN=${host}'
  'PUBLIC_IP=${ip.properties.ipAddress}'
  'LIVEKIT_API_KEY=${livekitApiKey}'
  'LIVEKIT_API_SECRET=${livekitApiSecret}'
  'WEBHOOK_URL=${webhookUrl}'
]

// 最初の起動のときだけ動く設定（cloud-init）。JSONはYAMLとしても読める
var firstBoot = {
  package_update: true
  packages: ['docker.io', 'docker-compose-v2']
  write_files: [
    {
      path: '/opt/livekit/compose.yaml'
      encoding: 'b64'
      content: loadFileAsBase64('compose.yaml')
    }
    {
      path: '/opt/livekit/Caddyfile'
      encoding: 'b64'
      content: loadFileAsBase64('Caddyfile')
    }
    {
      path: '/opt/livekit/.env'
      encoding: 'b64'
      content: base64('${join(environment, '\n')}\n')
      permissions: '0600'
    }
  ]
  runcmd: [
    ['docker', 'compose', '--project-directory', '/opt/livekit', 'up', '--detach']
  ]
}

resource vm 'Microsoft.Compute/virtualMachines@2024-07-01' = {
  name: name
  location: location
  properties: {
    hardwareProfile: { vmSize: vmSize }
    securityProfile: {
      securityType: 'TrustedLaunch'
      uefiSettings: { secureBootEnabled: true, vTpmEnabled: true }
    }
    storageProfile: {
      imageReference: {
        publisher: 'Canonical'
        offer: 'ubuntu-24_04-lts'
        sku: 'server'
        version: 'latest'
      }
      osDisk: {
        createOption: 'FromImage'
        diskSizeGB: 64 // 録画の一時ファイルは、1時間あたり約1.2GB
        managedDisk: { storageAccountType: 'StandardSSD_LRS' }
        deleteOption: 'Delete'
      }
    }
    osProfile: {
      computerName: name
      adminUsername: adminUsername
      customData: base64('#cloud-config\n${string(firstBoot)}')
      linuxConfiguration: {
        disablePasswordAuthentication: true
        ssh: {
          publicKeys: [
            {
              path: '/home/${adminUsername}/.ssh/authorized_keys'
              keyData: adminPublicKey
            }
          ]
        }
      }
    }
    networkProfile: { networkInterfaces: [{ id: nic.id }] }
  }
}

output livekitUrl string = 'wss://${host}'
output livekitApiKey string = livekitApiKey
output publicHost string = ip.properties.dnsSettings.fqdn // 自社のドメインを使うなら、ここにCNAMEで向ける
output storageAccount string = storage.name
