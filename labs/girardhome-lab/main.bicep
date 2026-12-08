// ------------------
//    PARAMETERS
// ------------------

@description('Configuration array for AI Foundry resources')
param aiServicesConfig array = []

@description('Configuration array for the model deployments')
param modelsConfig array = []

@description('The SKU of the API Management instance')
param apimSku string

@description('Configuration array for APIM subscriptions')
param apimSubscriptionsConfig array = []

@description('The inference API type')
param inferenceAPIType string = 'AzureOpenAIV1'

@description('The path to the inference API in the APIM service')
param inferenceAPIPath string = 'foundry'

@description('AI Foundry project name')
param foundryProjectName string = 'default'

@description('The authentication type the gateway enforces: EntraID (developer token + group check + MI swap + PRM discovery) or ApiKey (APIM subscription key + MI swap)')
@allowed([
  'EntraID'
  'ApiKey'
])
param authType string = 'EntraID'

@description('The Entra tenant id used to validate the developer token (EntraID auth only)')
param tenantId string = ''

@description('The object id of the Entra security group whose members may use the gateway (EntraID auth only)')
param allowedGroupId string = ''

@description('Whether APIM enforces the per-caller 100,000 tokens-per-minute limit. Token metering remains enabled when this is false.')
param tokenRateLimitEnabled bool = true

@description('Organization legal name sent to Anthropic as model-provider attestation data for Claude (Anthropic) deployments')
param claudeOrganizationName string = ''

@description('Two-letter country code sent to Anthropic as model-provider attestation data for Claude (Anthropic) deployments')
param claudeCountryCode string = ''

@description('Lowercase industry value sent to Anthropic as model-provider attestation data for Claude (Anthropic) deployments')
param claudeIndustry string = ''

// ------------------
//    RESOURCES
// ------------------

// 1. Log Analytics Workspace
module lawModule '../../modules/operational-insights/v1/workspaces.bicep' = {
  name: 'lawModule'
}

// 2. Application Insights
module appInsightsModule '../../modules/monitor/v1/appinsights.bicep' = {
  name: 'appInsightsModule'
  params: {
    lawId: lawModule.outputs.id
    customMetricsOptedInType: 'WithDimensions'
  }
}

// 3. API Management
module apimModule '../../modules/apim/v3/apim.bicep' = {
  name: 'apimModule'
  params: {
    apimSku: apimSku
    apimSubscriptionsConfig: apimSubscriptionsConfig
    lawId: lawModule.outputs.id
    appInsightsId: appInsightsModule.outputs.id
    appInsightsInstrumentationKey: appInsightsModule.outputs.instrumentationKey
  }
}

// 4. AI Foundry
module foundryModule '../../modules/cognitive-services/v3/foundry.bicep' = {
  name: 'foundryModule'
  params: {
    aiServicesConfig: aiServicesConfig
    modelsConfig: modelsConfig
    apimPrincipalId: apimModule.outputs.principalId
    foundryProjectName: foundryProjectName
    claudeOrganizationName: claudeOrganizationName
    claudeCountryCode: claudeCountryCode
    claudeIndustry: claudeIndustry
  }
}

resource decisionAccount 'Microsoft.CognitiveServices/accounts@2025-06-01' existing = {
  name: '${aiServicesConfig[0].name}-${uniqueString(subscription().id, resourceGroup().id)}'
}

resource decisionModel 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = {
  parent: decisionAccount
  name: 'decision-1-1'
  sku: {
    name: 'DataZoneStandard'
    capacity: 10
  }
  properties: {
    model: {
      format: 'Microsoft'
      name: 'Microsoft-Decision-1.1'
      version: '1'
    }
  }
  dependsOn: [
    foundryModule
  ]
}

// 5. APIM Inference API
// The policy is the gateway's authentication gate. For EntraID, the {tenant-id} and
// {group-id} placeholders are substituted here; {backend-id} is substituted inside the
// module. Both policies configure the backend with APIM's managed-identity credentials,
// which performs the token swap (caller credential -> APIM MI token) when calling Foundry
// and emit the SAME copilot token metrics + trace, so one FinOps workbook serves both.
var selectedInferencePolicyXml = (authType == 'EntraID') ? replace(replace(loadTextContent('entra-policy.xml'), '{tenant-id}', tenantId), '{group-id}', allowedGroupId) : loadTextContent('apikey-policy.xml')
var inferenceAPIPolicyXml = replace(selectedInferencePolicyXml, '{token-rate-limit-enabled}', tokenRateLimitEnabled ? 'true' : 'false')

module inferenceAPIModule '../../modules/apim/v3/inference-api.bicep' = {
  name: 'inferenceAPIModule'
  params: {
    policyXml: inferenceAPIPolicyXml
    apimLoggerId: apimModule.outputs.loggerId
    appInsightsId: appInsightsModule.outputs.id
    appInsightsInstrumentationKey: appInsightsModule.outputs.instrumentationKey
    aiServicesConfig: foundryModule.outputs.extendedAIServicesConfig
    inferenceAPIType: inferenceAPIType
    inferenceAPIPath: inferenceAPIPath
    subscriptionRequired: authType == 'ApiKey'
    subscriptionKeyBearerEnabled: authType == 'ApiKey'
  }
}

// 5b. APIM Anthropic (Claude) Messages API
// Claude models are reachable on Foundry at a different path (/anthropic, the Messages API)
// than the OpenAI-compatible surface above, so they get their own APIM API + backend.
// backendNameSuffix keeps the generated backend resource name distinct from the backend
// inferenceAPIModule creates for the SAME Foundry account/endpoint above. Auth, metering
// and the managed-identity token swap work identically to the OpenAI surface — same policy,
// same Cognitive Services User role already granted to APIM's identity on the whole account.
module claudeInferenceAPIModule '../../modules/apim/v3/inference-api.bicep' = {
  name: 'claudeInferenceAPIModule'
  params: {
    policyXml: inferenceAPIPolicyXml
    apimLoggerId: apimModule.outputs.loggerId
    appInsightsId: appInsightsModule.outputs.id
    appInsightsInstrumentationKey: appInsightsModule.outputs.instrumentationKey
    aiServicesConfig: foundryModule.outputs.extendedAIServicesConfig
    backendNameSuffix: '-anthropic'
    inferenceAPIType: 'Anthropic'
    inferenceAPIPath: inferenceAPIPath
    inferenceAPIName: 'anthropic-inference-api'
    inferenceAPIDescription: 'Anthropic Messages API (Claude models)'
    inferenceAPIDisplayName: 'Anthropic Inference API'
    subscriptionRequired: authType == 'ApiKey'
    subscriptionKeyBearerEnabled: authType == 'ApiKey'
  }
}

module decisionApi 'decision-api.bicep' = {
  name: 'decisionApi'
  params: {
    apimName: apimModule.outputs.name
    foundryAccountName: foundryModule.outputs.extendedAIServicesConfig[0].cognitiveServiceName
    apiPath: '${inferenceAPIPath}/decision'
    authType: authType
    tenantId: tenantId
    allowedGroupId: allowedGroupId
  }
}

// 6. PRM discovery endpoint (RFC 9728) — EntraID auth only
// An anonymous API served at https://<gateway>/.well-known/oauth-protected-resource.
// Discovery-capable clients (GitHub Copilot BYOK, OpenCode, ...) fetch it after a 401
// to learn the resource + authorization server, then run interactive OAuth + PKCE.
// API-key auth has no interactive OAuth flow, so this is skipped in that mode.
resource apimServiceRef 'Microsoft.ApiManagement/service@2024-06-01-preview' existing = {
  name: 'apim-${uniqueString(subscription().id, resourceGroup().id)}'
  dependsOn: [
    apimModule
  ]
}

resource prmApi 'Microsoft.ApiManagement/service/apis@2024-06-01-preview' = if (authType == 'EntraID') {
  parent: apimServiceRef
  name: 'oauth-protected-resource-metadata'
  properties: {
    displayName: 'OAuth Protected Resource Metadata'
    description: 'RFC 9728 Protected Resource Metadata for OAuth discovery'
    subscriptionRequired: false
    path: '/.well-known/oauth-protected-resource'
    protocols: [
      'https'
    ]
  }
  dependsOn: [
    inferenceAPIModule
  ]
}

resource prmOperation 'Microsoft.ApiManagement/service/apis/operations@2024-06-01-preview' = if (authType == 'EntraID') {
  parent: prmApi
  name: 'get-oauth-protected-resource'
  properties: {
    displayName: 'Get Protected Resource Metadata'
    method: 'GET'
    urlTemplate: '/'
    description: 'Returns the Protected Resource Metadata document (RFC 9728)'
  }
}

resource prmOperationPolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2024-06-01-preview' = if (authType == 'EntraID') {
  parent: prmOperation
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: replace(loadTextContent('prm-policy.xml'), '{tenant-id}', tenantId)
  }
}

// 7. FinOps workbook
// Renders per-developer usage & cost reports from the telemetry the gateway already
// emits (per-user token metrics + the copilot-finops trace joined to the LLM logs).
// No data seeding - every widget is driven by real gateway traffic. Bound to App
// Insights, which is workspace-based, so customMetrics and the ApiManagementGateway*
// tables are queryable together.
resource finOpsWorkbook 'Microsoft.Insights/workbooks@2023-06-01' = {
  name: guid(resourceGroup().id, 'girardhome-lab-finops')
  location: resourceGroup().location
  kind: 'shared'
  properties: {
    displayName: 'Copilot FinOps - per-developer usage & cost'
    serializedData: replace(loadTextContent('workbook.json'), '{workspaceResourceId}', lawModule.outputs.id)
    category: 'workbook'
    sourceId: appInsightsModule.outputs.id
    version: 'Notebook/1.0'
  }
}

// ------------------
//    OUTPUTS
// ------------------

output logAnalyticsWorkspaceId string = lawModule.outputs.customerId
output applicationInsightsAppId string = appInsightsModule.outputs.appId
output apimServiceId string = apimModule.outputs.id
output apimResourceGatewayURL string = apimModule.outputs.gatewayUrl
output apimSubscriptions array = apimModule.outputs.apimSubscriptions

// Used by the notebook to grant the APIM managed identity the Graph permission
output apimPrincipalId string = apimModule.outputs.principalId

// Used by the notebook to demonstrate the "no bypass" behaviour (direct call => 401)
output foundryEndpoint string = foundryModule.outputs.extendedAIServicesConfig[0].endpoint

// Used by the notebook for the native Claude Code <-> Foundry integration (ANTHROPIC_FOUNDRY_RESOURCE)
output foundryAccountName string = foundryModule.outputs.extendedAIServicesConfig[0].cognitiveServiceName

// Used by the notebook to pick out the deployed Claude (Anthropic) model names/deployments
output modelDeployments array = concat(foundryModule.outputs.extendedAIServicesConfig[0].modelDeployments, [
  {
    name: decisionModel.name
    resourceId: decisionModel.id
    modelName: decisionModel.properties.model.name
    modelVersion: decisionModel.properties.model.version
    modelFormat: decisionModel.properties.model.format
    description: 'Microsoft Decision scoring model'
    supportedEndpoints: ['/providers/microsoft/v1/systemone']
    policies: []
  }
])

// Used by the notebook to open the FinOps workbook in the Azure portal
output finOpsWorkbookId string = finOpsWorkbook.id

// The authentication mode the gateway was deployed with (EntraID or ApiKey)
output authType string = authType

// Whether the shared APIM policy enforces the per-caller token rate limit
output tokenRateLimitEnabled bool = tokenRateLimitEnabled

// PRM (RFC 9728) discovery document — clients fetch this after a 401 to start OAuth
// (EntraID auth only; empty for ApiKey since there is no interactive OAuth flow)
output prmDiscoveryUrl string = (authType == 'EntraID') ? '${apimModule.outputs.gatewayUrl}/.well-known/oauth-protected-resource' : ''
