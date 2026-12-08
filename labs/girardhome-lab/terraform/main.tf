data "azurerm_client_config" "current" {}

resource "random_string" "suffix" {
  length  = 8
  lower   = true
  upper   = false
  special = false
}

resource "azurerm_resource_group" "lab" {
  name     = var.resource_group_name
  location = var.resource_group_location
}

resource "azurerm_log_analytics_workspace" "lab" {
  name                = "law-${random_string.suffix.result}"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
}

resource "azurerm_application_insights" "lab" {
  name                = "appi-${random_string.suffix.result}"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  workspace_id        = azurerm_log_analytics_workspace.lab.id
  application_type    = "web"
}

resource "azurerm_api_management" "apim" {
  name                          = "apim-${random_string.suffix.result}"
  location                      = azurerm_resource_group.lab.location
  resource_group_name           = azurerm_resource_group.lab.name
  publisher_name                = "Microsoft"
  publisher_email               = "noreply@microsoft.com"
  sku_name                      = "${var.apim_sku}_1"
  public_network_access_enabled = true
  virtual_network_type          = "None"

  identity {
    type = "SystemAssigned"
  }
}

resource "azurerm_api_management_logger" "appinsights" {
  name                = "appinsights"
  api_management_name = azurerm_api_management.apim.name
  resource_group_name = azurerm_resource_group.lab.name
  resource_id         = azurerm_application_insights.lab.id

  application_insights {
    instrumentation_key = azurerm_application_insights.lab.instrumentation_key
  }
}

resource "azapi_resource" "azure_monitor_logger" {
  type      = "Microsoft.ApiManagement/service/loggers@2024-06-01-preview"
  parent_id = azurerm_api_management.apim.id
  name      = "azuremonitor"

  body = {
    properties = {
      loggerType = "azureMonitor"
      isBuffered = false
    }
  }
}

resource "azurerm_api_management_subscription" "lab" {
  display_name        = var.apim_subscription_display_name
  api_management_name = azurerm_api_management.apim.name
  resource_group_name = azurerm_resource_group.lab.name
  subscription_id     = var.apim_subscription_name
  allow_tracing       = true
  state               = "active"
}

resource "azapi_resource" "foundry" {
  type      = "Microsoft.CognitiveServices/accounts@2025-06-01"
  parent_id = azurerm_resource_group.lab.id
  name      = "foundry1-${random_string.suffix.result}"
  location  = azurerm_resource_group.lab.location

  identity {
    type = "SystemAssigned"
  }

  body = {
    kind = "AIServices"
    sku = {
      name = "S0"
    }
    properties = {
      allowProjectManagement = true
      customSubDomainName    = "foundry1-${random_string.suffix.result}"
      disableLocalAuth       = false
      publicNetworkAccess    = "Enabled"
    }
  }
}

resource "azapi_resource" "foundry_project" {
  type      = "Microsoft.CognitiveServices/accounts/projects@2025-04-01-preview"
  parent_id = azapi_resource.foundry.id
  name      = "${var.foundry_project_name}-foundry1"
  location  = azurerm_resource_group.lab.location

  identity {
    type = "SystemAssigned"
  }

  body = {
    properties = {}
  }

  depends_on = [azapi_resource.foundry]
}

locals {
  openai_models    = [for model in var.models : model if model.publisher != "Anthropic"]
  claude_models    = [for model in var.models : model if model.publisher == "Anthropic"]
  foundry_endpoint = azapi_resource.foundry.output.properties.endpoint
}

resource "azapi_resource" "openai_deployment" {
  for_each = { for model in local.openai_models : model.name => model }

  type      = "Microsoft.CognitiveServices/accounts/deployments@2025-06-01"
  parent_id = azapi_resource.foundry.id
  name      = each.value.name

  body = {
    sku = {
      name     = each.value.sku
      capacity = each.value.capacity
    }
    properties = {
      model = {
        format  = each.value.publisher
        name    = each.value.name
        version = each.value.version
      }
      raiPolicyName = "Microsoft.DefaultV2"
    }
  }
}

resource "azapi_resource" "claude_deployment" {
  for_each = { for model in local.claude_models : model.name => model }

  type                      = "Microsoft.CognitiveServices/accounts/deployments@2025-10-01-preview"
  parent_id                 = azapi_resource.foundry.id
  name                      = each.value.name
  schema_validation_enabled = false

  body = {
    sku = {
      name     = each.value.sku
      capacity = each.value.capacity
    }
    properties = {
      model = {
        format  = "Anthropic"
        name    = each.value.name
        version = each.value.version
      }
      modelProviderData = {
        organizationName = var.claude_organization_name
        countryCode      = var.claude_country_code
        industry         = var.claude_industry
      }
      versionUpgradeOption = "OnceNewDefaultVersionAvailable"
      raiPolicyName        = "Microsoft.DefaultV2"
    }
  }
}

resource "azapi_resource" "decision_deployment" {
  type      = "Microsoft.CognitiveServices/accounts/deployments@2025-06-01"
  parent_id = azapi_resource.foundry.id
  name      = "decision-1-1"

  body = {
    sku = {
      name     = "DataZoneStandard"
      capacity = 10
    }
    properties = {
      model = {
        format  = "Microsoft"
        name    = "Microsoft-Decision-1.1"
        version = "1"
      }
    }
  }

  depends_on = [azapi_resource.openai_deployment]
}

resource "azurerm_role_assignment" "foundry_apim_user" {
  scope                = azapi_resource.foundry.id
  role_definition_name = "Cognitive Services User"
  principal_id         = azurerm_api_management.apim.identity[0].principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "foundry_deployer_project_manager" {
  scope                = azapi_resource.foundry.id
  role_definition_name = "Azure AI Project Manager"
  principal_id         = data.azurerm_client_config.current.object_id
}

locals {
  auth_policy = var.auth_type == "EntraID" ? replace(
    replace(
      file("${path.module}/../entra-policy.xml"),
      "{tenant-id}",
      var.tenant_id
    ),
    "{group-id}",
    var.allowed_group_id
  ) : file("${path.module}/../apikey-policy.xml")
  inference_policy = replace(
    local.auth_policy,
    "{token-rate-limit-enabled}",
    var.token_rate_limit_enabled ? "true" : "false"
  )

  openai_policy = replace(local.inference_policy, "{backend-id}", "foundry1-${random_string.suffix.result}")
  claude_policy = replace(local.inference_policy, "{backend-id}", "foundry1-${random_string.suffix.result}-anthropic")
  decision_policy = replace(
    local.inference_policy,
    "{backend-id}",
    "foundry1-${random_string.suffix.result}-decision"
  )
}

resource "azapi_resource" "openai_backend" {
  type                      = "Microsoft.ApiManagement/service/backends@2024-06-01-preview"
  parent_id                 = azurerm_api_management.apim.id
  name                      = "foundry1-${random_string.suffix.result}"
  schema_validation_enabled = false

  body = {
    properties = {
      description = "Foundry OpenAI-compatible inference backend"
      url         = "${local.foundry_endpoint}openai/v1"
      protocol    = "http"
      credentials = {
        managedIdentity = {
          resource = "https://cognitiveservices.azure.com"
        }
      }
    }
  }

  depends_on = [azurerm_role_assignment.foundry_apim_user]
}

resource "azapi_resource" "claude_backend" {
  type                      = "Microsoft.ApiManagement/service/backends@2024-06-01-preview"
  parent_id                 = azurerm_api_management.apim.id
  name                      = "foundry1-${random_string.suffix.result}-anthropic"
  schema_validation_enabled = false

  body = {
    properties = {
      description = "Foundry Anthropic Messages API backend"
      url         = "${local.foundry_endpoint}anthropic"
      protocol    = "http"
      credentials = {
        managedIdentity = {
          resource = "https://cognitiveservices.azure.com"
        }
      }
    }
  }

  depends_on = [azurerm_role_assignment.foundry_apim_user]
}

resource "azapi_resource" "decision_backend" {
  type                      = "Microsoft.ApiManagement/service/backends@2024-06-01-preview"
  parent_id                 = azurerm_api_management.apim.id
  name                      = "foundry1-${random_string.suffix.result}-decision"
  schema_validation_enabled = false

  body = {
    properties = {
      description = "Foundry Microsoft Decision API backend"
      url         = "${local.foundry_endpoint}providers/microsoft/v1/systemone"
      protocol    = "http"
      credentials = {
        managedIdentity = {
          resource = "https://cognitiveservices.azure.com"
        }
      }
    }
  }

  depends_on = [azurerm_role_assignment.foundry_apim_user]
}

resource "azapi_resource" "openai_api" {
  type                      = "Microsoft.ApiManagement/service/apis@2025-03-01-preview"
  parent_id                 = azurerm_api_management.apim.id
  name                      = "inference-api"
  schema_validation_enabled = false

  body = {
    properties = {
      apiType              = "http"
      type                 = "http"
      description          = "Microsoft Foundry OpenAI-compatible inference API"
      displayName          = "Inference API"
      format               = "openapi+json"
      path                 = "${var.inference_api_path}/openai/v1"
      protocols            = ["https"]
      subscriptionRequired = var.auth_type == "ApiKey"
      subscriptionKeyParameterNames = {
        header = "api-key"
        query  = "api-key"
        bearer = var.auth_type == "ApiKey" ? "enabled" : "disabled"
      }
      value = jsonencode(jsondecode(file("${path.module}/../../../modules/apim/v3/specs/AIFoundryOpenAIV1.json")))
    }
  }
}

resource "azapi_resource" "openai_api_policy" {
  type      = "Microsoft.ApiManagement/service/apis/policies@2024-06-01-preview"
  parent_id = azapi_resource.openai_api.id
  name      = "policy"

  body = {
    properties = {
      format = "rawxml"
      value  = local.openai_policy
    }
  }
}

resource "azapi_resource" "openai_api_diagnostic" {
  type      = "Microsoft.ApiManagement/service/apis/diagnostics@2024-06-01-preview"
  parent_id = azapi_resource.openai_api.id
  name      = "azuremonitor"

  body = {
    properties = {
      alwaysLog   = "allErrors"
      verbosity   = "verbose"
      logClientIp = true
      loggerId    = azapi_resource.azure_monitor_logger.id
      sampling = {
        samplingType = "fixed"
        percentage   = 100
      }
      frontend = {
        request  = { headers = [], body = { bytes = 0 } }
        response = { headers = [], body = { bytes = 0 } }
      }
      backend = {
        request  = { headers = [], body = { bytes = 0 } }
        response = { headers = [], body = { bytes = 0 } }
      }
      largeLanguageModel = {
        logs      = "enabled"
        requests  = { messages = "all", maxSizeInBytes = 262144 }
        responses = { messages = "all", maxSizeInBytes = 262144 }
      }
    }
  }
}

resource "azapi_resource" "claude_api" {
  type                      = "Microsoft.ApiManagement/service/apis@2025-03-01-preview"
  parent_id                 = azurerm_api_management.apim.id
  name                      = "anthropic-inference-api"
  schema_validation_enabled = false

  body = {
    properties = {
      apiType              = "http"
      type                 = "http"
      description          = "Anthropic Messages API (Claude models)"
      displayName          = "Anthropic Inference API"
      format               = "openapi+json"
      path                 = "${var.inference_api_path}/anthropic"
      protocols            = ["https"]
      subscriptionRequired = var.auth_type == "ApiKey"
      subscriptionKeyParameterNames = {
        header = "api-key"
        query  = "api-key"
        bearer = var.auth_type == "ApiKey" ? "enabled" : "disabled"
      }
      value = jsonencode(jsondecode(file("${path.module}/../../../modules/apim/v3/specs/PassThrough.json")))
    }
  }
}

resource "azapi_resource" "claude_api_policy" {
  type      = "Microsoft.ApiManagement/service/apis/policies@2024-06-01-preview"
  parent_id = azapi_resource.claude_api.id
  name      = "policy"

  body = {
    properties = {
      format = "rawxml"
      value  = local.claude_policy
    }
  }
}

resource "azapi_resource" "claude_api_diagnostic" {
  type      = "Microsoft.ApiManagement/service/apis/diagnostics@2024-06-01-preview"
  parent_id = azapi_resource.claude_api.id
  name      = "azuremonitor"

  body = {
    properties = {
      alwaysLog   = "allErrors"
      verbosity   = "verbose"
      logClientIp = true
      loggerId    = azapi_resource.azure_monitor_logger.id
      sampling = {
        samplingType = "fixed"
        percentage   = 100
      }
      frontend = {
        request  = { headers = [], body = { bytes = 0 } }
        response = { headers = [], body = { bytes = 0 } }
      }
      backend = {
        request  = { headers = [], body = { bytes = 0 } }
        response = { headers = [], body = { bytes = 0 } }
      }
      largeLanguageModel = {
        logs      = "enabled"
        requests  = { messages = "all", maxSizeInBytes = 262144 }
        responses = { messages = "all", maxSizeInBytes = 262144 }
      }
    }
  }
}

resource "azapi_resource" "decision_api" {
  type                      = "Microsoft.ApiManagement/service/apis@2025-03-01-preview"
  parent_id                 = azurerm_api_management.apim.id
  name                      = "decision-api"
  schema_validation_enabled = false

  body = {
    properties = {
      apiType              = "http"
      type                 = "http"
      description          = "Microsoft Decision API"
      displayName          = "Decision API"
      format               = "openapi+json"
      path                 = "${var.inference_api_path}/decision"
      protocols            = ["https"]
      subscriptionRequired = var.auth_type == "ApiKey"
      subscriptionKeyParameterNames = {
        header = "api-key"
        query  = "api-key"
        bearer = var.auth_type == "ApiKey" ? "enabled" : "disabled"
      }
      value = jsonencode(jsondecode(file("${path.module}/../../../modules/apim/v3/specs/PassThrough.json")))
    }
  }
}

resource "azapi_resource" "decision_api_policy" {
  type      = "Microsoft.ApiManagement/service/apis/policies@2024-06-01-preview"
  parent_id = azapi_resource.decision_api.id
  name      = "policy"

  body = {
    properties = {
      format = "rawxml"
      value  = local.decision_policy
    }
  }
}

resource "azapi_resource" "prm_api" {
  count = var.auth_type == "EntraID" ? 1 : 0

  type      = "Microsoft.ApiManagement/service/apis@2024-06-01-preview"
  parent_id = azurerm_api_management.apim.id
  name      = "oauth-protected-resource-metadata"

  body = {
    properties = {
      displayName          = "OAuth Protected Resource Metadata"
      description          = "RFC 9728 Protected Resource Metadata"
      subscriptionRequired = false
      path                 = "/.well-known/oauth-protected-resource"
      protocols            = ["https"]
    }
  }
}

resource "azapi_resource" "prm_operation" {
  count = var.auth_type == "EntraID" ? 1 : 0

  type      = "Microsoft.ApiManagement/service/apis/operations@2024-06-01-preview"
  parent_id = azapi_resource.prm_api[0].id
  name      = "get-oauth-protected-resource"

  body = {
    properties = {
      displayName = "Get Protected Resource Metadata"
      method      = "GET"
      urlTemplate = "/"
      description = "Returns RFC 9728 protected resource metadata"
    }
  }
}

resource "azapi_resource" "prm_operation_policy" {
  count = var.auth_type == "EntraID" ? 1 : 0

  type      = "Microsoft.ApiManagement/service/apis/operations/policies@2024-06-01-preview"
  parent_id = azapi_resource.prm_operation[0].id
  name      = "policy"

  body = {
    properties = {
      format = "rawxml"
      value  = replace(file("${path.module}/../prm-policy.xml"), "{tenant-id}", var.tenant_id)
    }
  }
}

resource "random_uuid" "workbook" {}

resource "azapi_resource" "finops_workbook" {
  type      = "Microsoft.Insights/workbooks@2023-06-01"
  parent_id = azurerm_resource_group.lab.id
  name      = random_uuid.workbook.result
  location  = azurerm_resource_group.lab.location

  body = {
    kind = "shared"
    properties = {
      displayName    = "Copilot FinOps - per-developer usage & cost"
      serializedData = replace(file("${path.module}/../workbook.json"), "{workspaceResourceId}", azurerm_log_analytics_workspace.lab.id)
      category       = "workbook"
      sourceId       = azurerm_application_insights.lab.id
      version        = "Notebook/1.0"
    }
  }
}
