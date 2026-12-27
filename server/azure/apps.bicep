// APIと翻訳エージェント。先に infra.bicep で土台を作り、コンテナのイメージを登録しておく
// 値は azure/.env に書き、apps.bicepparam から読む。手順は docs/setup-azure-api.md

param location string = resourceGroup().location

@description('登録したイメージの版')
@minLength(1)
param imageTag string

@secure()
@minLength(32)
param databasePassword string

// ---- LiveKit（LiveKit Cloud、または server/livekit で作ったもの） ----

@description('wss:// で始まるURL')
@minLength(10)
param livekitUrl string

@minLength(1)
param livekitApiKey string

@secure()
@minLength(32)
param livekitApiSecret string

@description('録画の保存先。server/livekit で作ったストレージアカウントの名前。LiveKit Cloudでは使わない')
param recordingStorageAccount string = ''

// ---- サインイン ----

@description('共通のコード。インターネットから誰でも試せるため、推測できない長いものにする')
@secure()
@minLength(20)
param accessCode string

@secure()
@minLength(32)
param sessionSecret string

@description('入れると、共通のコードの代わりにEntra External IDでサインインする。残りの3つも必要')
param entraTenantId string = ''
param entraTenantSubdomain string = ''
param entraApiClientId string = ''
param entraAppClientId string = ''

// ---- 翻訳 ----

@allowed(['fake', 'gemini'])
param translationEngine string = 'fake'
param googleCloudProject string = ''
param googleFederationProvider string = ''
param googleFederationAudience string = ''
param googleServiceAccount string = ''

// ---- 台数 ----

@description('falseにすると、APIも翻訳エージェントも止まる')
param running bool = true

@description('APIの数。2つ以上にすると、1つが落ちても使える')
@minValue(1)
@maxValue(10)
param apiReplicas int = 1

@description('翻訳エージェントの数。1つで5組まで通話できる。Geminiの同時接続の上限も合わせて引き上げる')
@minValue(1)
@maxValue(100)
param agentReplicas int = 1

// 1コアで測ると、5組でCPUを7割使い、7組では上限で待たされる時間が半分を超えた
var callsPerAgent = 5

var name = 'assist'
var unique = uniqueString(resourceGroup().id) // infra.bicep と同じ名前になる

resource registry 'Microsoft.ContainerRegistry/registries@2023-07-01' existing = {
  name: '${name}${unique}'
}

resource identity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' existing = {
  name: name
}

resource postgres 'Microsoft.DBforPostgreSQL/flexibleServers@2024-08-01' existing = {
  name: '${name}-${unique}'
}

resource environment 'Microsoft.App/managedEnvironments@2024-03-01' existing = {
  name: name
}

var records = !empty(recordingStorageAccount)

resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' existing = if (records) {
  name: recordingStorageAccount
}

var image = '${registry.properties.loginServer}/remote-assist-server:${imageTag}'
var registries = [{ server: registry.properties.loginServer, identity: identity.id }]
var identities = { type: 'UserAssigned', userAssignedIdentities: { '${identity.id}': {} } }

var databaseUrl = 'postgresql://${name}:${uriComponent(databasePassword)}@${postgres.properties.fullyQualifiedDomainName}/${name}?sslmode=require'

var usesEntra = !empty(entraTenantId)
var signInSecrets = usesEntra
  ? []
  : [
      { name: 'access-code', value: accessCode }
      { name: 'session-secret', value: sessionSecret }
    ]
var signIn = usesEntra
  ? [
      { name: 'ENTRA_TENANT_ID', value: entraTenantId }
      { name: 'ENTRA_TENANT_SUBDOMAIN', value: entraTenantSubdomain }
      { name: 'ENTRA_API_CLIENT_ID', value: entraApiClientId }
      { name: 'ENTRA_APP_CLIENT_ID', value: entraAppClientId }
    ]
  : [
      { name: 'ACCESS_CODE', secretRef: 'access-code' }
      { name: 'SESSION_SECRET', secretRef: 'session-secret' }
    ]
var recordingSecrets = records ? [{ name: 'storage-key', value: storage!.listKeys().keys[0].value }] : []
var recording = records
  ? [
      { name: 'AZURE_STORAGE_ACCOUNT', value: recordingStorageAccount }
      { name: 'AZURE_STORAGE_KEY', secretRef: 'storage-key' }
    ]
  : []
var livekit = [
  { name: 'LIVEKIT_URL', value: livekitUrl }
  { name: 'LIVEKIT_API_KEY', value: livekitApiKey }
  { name: 'LIVEKIT_API_SECRET', secretRef: 'livekit-api-secret' }
]

resource api 'Microsoft.App/containerApps@2024-03-01' = {
  name: 'api'
  location: location
  identity: identities
  properties: {
    environmentId: environment.id
    workloadProfileName: 'Consumption'
    configuration: {
      ingress: { external: true, targetPort: 8000, allowInsecure: false }
      registries: registries
      secrets: concat(
        [
          { name: 'database-url', value: databaseUrl }
          { name: 'livekit-api-secret', value: livekitApiSecret }
        ],
        signInSecrets,
        recordingSecrets
      )
    }
    template: {
      containers: [
        {
          name: 'api'
          image: image
          command: ['uvicorn', '--factory', 'api.main:app_from_env', '--host', '0.0.0.0', '--port', '8000']
          resources: { cpu: json('0.25'), memory: '0.5Gi' }
          env: concat(
            livekit,
            [
              { name: 'DATABASE_URL', secretRef: 'database-url' }
              { name: 'SWEEP_SECONDS', value: '2' } // LiveKitからの通知を設定しなくても動くように、短い間隔で様子を見る
            ],
            signIn,
            recording
          )
          probes: [{ type: 'Liveness', httpGet: { path: '/healthz', port: 8000 } }]
        }
      ]
      // 通話の見回りを続けるため、使われていないときも1つは動かす
      scale: { minReplicas: running ? apiReplicas : 0, maxReplicas: apiReplicas }
    }
  }
}

resource agent 'Microsoft.App/containerApps@2024-03-01' = {
  name: 'agent'
  location: location
  identity: identities
  properties: {
    environmentId: environment.id
    workloadProfileName: 'Consumption'
    configuration: {
      registries: registries
      secrets: [{ name: 'livekit-api-secret', value: livekitApiSecret }]
    }
    template: {
      containers: [
        {
          name: 'agent'
          image: image
          command: ['python', '-m', 'agent.main', 'start']
          resources: { cpu: json('1.0'), memory: '2Gi' }
          env: concat(livekit, [
            { name: 'API_URL', value: 'https://${api.properties.configuration.ingress.fqdn}' }
            { name: 'MAX_CALLS_PER_AGENT', value: string(callsPerAgent) }
            { name: 'TRANSLATION_ENGINE', value: translationEngine }
            { name: 'GOOGLE_CLOUD_PROJECT', value: googleCloudProject }
            { name: 'GOOGLE_FEDERATION_PROVIDER', value: googleFederationProvider }
            { name: 'GOOGLE_FEDERATION_AUDIENCE', value: googleFederationAudience }
            { name: 'GOOGLE_SERVICE_ACCOUNT', value: googleServiceAccount }
            { name: 'AZURE_CLIENT_ID', value: identity.properties.clientId }
          ])
          probes: [{ type: 'Liveness', httpGet: { path: '/', port: 8081 }, initialDelaySeconds: 10 }]
        }
      ]
      // 減らすときに通話の途中の翻訳を止めないよう、自動では増減させない
      scale: { minReplicas: running ? agentReplicas : 0, maxReplicas: agentReplicas }
      terminationGracePeriodSeconds: 600 // 更新するとき、続いている通話の翻訳が終わるのを待つ
    }
  }
}

output url string = 'https://${api.properties.configuration.ingress.fqdn}'
