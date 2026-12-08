

@description('Configuration array for the model deployments')
param modelsConfig array = []

param cognitiveServiceName string

@description('Organization legal name sent to Anthropic as model-provider attestation data for Claude (Anthropic) deployments')
param claudeOrganizationName string = ''

@description('Two-letter country code sent to Anthropic as model-provider attestation data for Claude (Anthropic) deployments')
param claudeCountryCode string = ''

@description('Lowercase industry value sent to Anthropic as model-provider attestation data for Claude (Anthropic) deployments')
param claudeIndustry string = ''

resource cognitiveService 'Microsoft.CognitiveServices/accounts@2025-06-01' existing = {
  name: cognitiveServiceName
}

// Claude (Anthropic) models require the modelProviderData attestation block, which is only
// available starting API version 2025-10-01-preview. Everything else stays on the module's
// existing 2025-06-01 contract so non-Anthropic deployments are unaffected.
var isAnthropicModel = [for model in modelsConfig: (model.?publisher ?? model.?format ?? '') == 'Anthropic']

@batchSize(1)
resource modelDeployment 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = [for (model, i) in modelsConfig: if(!isAnthropicModel[i] && contains(cognitiveService.name, modelsConfig[i].?aiservice != null ? modelsConfig[i].aiservice : '' )) {
  name: model.name
  parent: cognitiveService
  sku: {
    name: model.sku
    capacity: model.capacity
  }
  properties: {
    model: {
      format: model.?publisher ?? model.?format
      name: model.name
      version: model.version
    }
    raiPolicyName: 'Microsoft.DefaultV2'
  }
}]

@batchSize(1)
resource anthropicModelDeployment 'Microsoft.CognitiveServices/accounts/deployments@2025-10-01-preview' = [for (model, i) in modelsConfig: if(isAnthropicModel[i] && contains(cognitiveService.name, modelsConfig[i].?aiservice != null ? modelsConfig[i].aiservice : '' )) {
  name: model.name
  parent: cognitiveService
  sku: {
    name: model.sku
    capacity: model.capacity
  }
  properties: {
    model: {
      format: 'Anthropic'
      name: model.name
      version: model.version
    }
    // modelProviderData is a 2025-10-01-preview property not yet reflected in Bicep's bundled
    // type definitions, hence the (harmless) BCP037 warning on build.
    #disable-next-line BCP037
    modelProviderData: {
      organizationName: claudeOrganizationName
      countryCode: claudeCountryCode
      industry: claudeIndustry
    }
    versionUpgradeOption: 'OnceNewDefaultVersionAvailable'
    raiPolicyName: 'Microsoft.DefaultV2'
  }
}]

output modelDeployments array = [for (model, i) in modelsConfig: {
  name: isAnthropicModel[i] ? anthropicModelDeployment[i].name : modelDeployment[i].name
  resourceId: isAnthropicModel[i] ? anthropicModelDeployment[i].id : modelDeployment[i].id
  modelName: isAnthropicModel[i] ? anthropicModelDeployment[i].properties.model.name : modelDeployment[i].properties.model.name
  modelVersion: isAnthropicModel[i] ? anthropicModelDeployment[i].properties.model.version : modelDeployment[i].properties.model.version
  modelFormat: isAnthropicModel[i] ? anthropicModelDeployment[i].properties.model.format : modelDeployment[i].properties.model.format
  description: modelsConfig[i].?description ?? null
  supportedEndpoints: isAnthropicModel[i] ? ['/anthropic/v1/messages'] : concat(
    (modelDeployment[i].properties.?capabilities.?chatCompletion ?? 'false') == 'true' ? ['/openai/v1/chat/completions'] : [],
    (modelDeployment[i].properties.?capabilities.?responses ?? 'false') == 'true' ? ['/openai/v1/responses'] : []
  )
  policies: modelsConfig[i].?policies ?? []
}]
