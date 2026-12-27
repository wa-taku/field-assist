// APIと翻訳エージェントの土台。手順は docs/setup-azure-api.md

@description('置き場所。字幕の履歴を国外に置かないため、日本以外は選べない')
@allowed(['japaneast', 'japanwest'])
param location string = 'japaneast'

@description('データベースのパスワード。openssl rand -hex 24 で作る')
@secure()
@minLength(32)
param databasePassword string

var name = 'assist'
var unique = uniqueString(resourceGroup().id) // Azure全体で重ならない名前にする

// ---- コンテナの置き場所と、コンテナに付けるID ----

resource registry 'Microsoft.ContainerRegistry/registries@2023-07-01' = {
  name: '${name}${unique}'
  location: location
  sku: { name: 'Basic' }
  properties: { adminUserEnabled: false }
}

resource identity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: name
  location: location
}

resource pullRole 'Microsoft.Authorization/roleDefinitions@2022-04-01' existing = {
  scope: subscription()
  name: '7f951dda-4ed3-4680-a7ca-43fe172d538d' // AcrPull
}

resource pull 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: registry
  name: guid(registry.id, identity.id, pullRole.id)
  properties: {
    roleDefinitionId: pullRole.id
    principalId: identity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

// ---- ネットワーク。データベースには、この中からだけつながる ----

resource network 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: name
  location: location
  properties: {
    addressSpace: { addressPrefixes: ['10.30.0.0/24'] }
    subnets: [
      {
        name: 'apps' // 後から大きさを変えられない
        properties: {
          addressPrefix: '10.30.0.0/26'
          delegations: [{ name: 'apps', properties: { serviceName: 'Microsoft.App/environments' } }]
        }
      }
      {
        name: 'database'
        properties: {
          addressPrefix: '10.30.0.64/28'
          delegations: [
            {
              name: 'database'
              properties: { serviceName: 'Microsoft.DBforPostgreSQL/flexibleServers' }
            }
          ]
        }
      }
    ]
  }

  resource apps 'subnets' existing = { name: 'apps' }
  resource database 'subnets' existing = { name: 'database' }
}

resource dns 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: '${name}.private.postgres.database.azure.com'
  location: 'global'

  resource link 'virtualNetworkLinks' = {
    name: name
    location: 'global'
    properties: {
      registrationEnabled: false
      virtualNetwork: { id: network.id }
    }
  }
}

// ---- データベース（字幕の履歴、参加の記録） ----

resource postgres 'Microsoft.DBforPostgreSQL/flexibleServers@2024-08-01' = {
  name: '${name}-${unique}'
  location: location
  sku: { name: 'Standard_B1ms', tier: 'Burstable' }
  properties: {
    version: '17'
    administratorLogin: name
    administratorLoginPassword: databasePassword
    storage: { storageSizeGB: 32 }
    network: {
      delegatedSubnetResourceId: network::database.id
      privateDnsZoneArmResourceId: dns.id
    }
    highAvailability: { mode: 'Disabled' }
    backup: {
      backupRetentionDays: 7 // 消した字幕も、この日数だけバックアップに残る
      geoRedundantBackup: 'Disabled'
    }
  }
  dependsOn: [dns::link]

  resource database 'databases' = {
    name: name
    properties: { charset: 'UTF8', collation: 'en_US.utf8' }
  }
}

// ---- コンテナを動かす環境 ----

resource logs 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: name
  location: location
  properties: {
    sku: { name: 'PerGB2018' }
    retentionInDays: 30
  }
}

resource environment 'Microsoft.App/managedEnvironments@2024-03-01' = {
  name: name
  location: location
  properties: {
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsConfiguration: {
        customerId: logs.properties.customerId
        sharedKey: logs.listKeys().primarySharedKey
      }
    }
    vnetConfiguration: {
      infrastructureSubnetId: network::apps.id
      internal: false
    }
    workloadProfiles: [{ name: 'Consumption', workloadProfileType: 'Consumption' }]
  }
}

output registry string = registry.name
output databaseServer string = postgres.name
output tenantId string = tenant().tenantId
output identityObjectId string = identity.properties.principalId // Google Cloudで許可するID
