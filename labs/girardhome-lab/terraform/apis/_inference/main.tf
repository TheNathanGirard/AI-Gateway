terraform {
  required_providers {
    azapi = {
      source  = "Azure/azapi"
      version = ">= 2.3.0, < 3.0"
    }
  }
}

locals {
  deployment   = var.deployment
  use_api_key  = local.deployment.auth_type == "ApiKey"
  backend_name = coalesce(local.deployment.backend_name, "${local.deployment.api_name}-backend")
  policy_xml = replace(
    replace(
      replace(
        replace(local.use_api_key ? var.api_key_policy : var.entra_policy, "{tenant-id}", local.deployment.tenant_id),
        "{group-id}", local.deployment.allowed_group_id
      ),
      "{token-rate-limit-enabled}", tostring(local.deployment.token_rate_limit_enabled)
    ),
    "{backend-id}", azapi_resource.backend.name
  )
}

resource "azapi_resource" "backend" {
  type                      = "Microsoft.ApiManagement/service/backends@2024-06-01-preview"
  parent_id                 = local.deployment.apim_resource_id
  name                      = local.backend_name
  schema_validation_enabled = false

  body = {
    properties = {
      description = "${var.display_name} Foundry backend"
      url         = "${trimsuffix(local.deployment.foundry_endpoint, "/")}/${var.backend_path}"
      protocol    = "http"
      credentials = {
        managedIdentity = {
          resource = "https://cognitiveservices.azure.com"
        }
      }
    }
  }
}

resource "azapi_resource" "api" {
  type                      = "Microsoft.ApiManagement/service/apis@2025-03-01-preview"
  parent_id                 = local.deployment.apim_resource_id
  name                      = local.deployment.api_name
  schema_validation_enabled = false

  body = {
    properties = {
      apiType              = "http"
      type                 = "http"
      description          = var.description
      displayName          = var.display_name
      format               = "openapi+json"
      path                 = local.deployment.api_path
      protocols            = ["https"]
      subscriptionRequired = local.use_api_key
      subscriptionKeyParameterNames = {
        header = "api-key"
        query  = "api-key"
        bearer = local.use_api_key ? "enabled" : "disabled"
      }
      value = var.openapi
    }
  }
}

resource "azapi_resource" "policy" {
  type      = "Microsoft.ApiManagement/service/apis/policies@2024-06-01-preview"
  parent_id = azapi_resource.api.id
  name      = "policy"

  body = {
    properties = {
      format = "rawxml"
      value  = local.policy_xml
    }
  }
}

locals {
  empty_log_settings = {
    headers = []
    body    = { bytes = 0 }
  }
  app_insights_log_settings = {
    headers = ["Content-type", "User-agent", "x-ms-region", "x-ratelimit-remaining-tokens", "x-ratelimit-remaining-requests"]
    body    = { bytes = local.deployment.application_insights_body_bytes }
  }
}

resource "azapi_resource" "azure_monitor_diagnostic" {
  count = local.deployment.azure_monitor_logger_id == null ? 0 : 1

  type                      = "Microsoft.ApiManagement/service/apis/diagnostics@2024-06-01-preview"
  parent_id                 = azapi_resource.api.id
  name                      = "azuremonitor"
  schema_validation_enabled = false

  body = {
    properties = {
      alwaysLog   = "allErrors"
      verbosity   = "verbose"
      logClientIp = true
      loggerId    = local.deployment.azure_monitor_logger_id
      sampling    = { samplingType = "fixed", percentage = 100 }
      frontend    = { request = local.empty_log_settings, response = local.empty_log_settings }
      backend     = { request = local.empty_log_settings, response = local.empty_log_settings }
      largeLanguageModel = {
        logs      = "enabled"
        requests  = { messages = "all", maxSizeInBytes = 262144 }
        responses = { messages = "all", maxSizeInBytes = 262144 }
      }
    }
  }
}

resource "azapi_resource" "application_insights_diagnostic" {
  count = local.deployment.application_insights_logger_id == null ? 0 : 1

  type      = "Microsoft.ApiManagement/service/apis/diagnostics@2022-08-01"
  parent_id = azapi_resource.api.id
  name      = "applicationinsights"

  body = {
    properties = {
      alwaysLog               = "allErrors"
      verbosity               = "verbose"
      logClientIp             = true
      loggerId                = local.deployment.application_insights_logger_id
      httpCorrelationProtocol = "W3C"
      metrics                 = true
      sampling                = { samplingType = "fixed", percentage = 100 }
      frontend                = { request = local.app_insights_log_settings, response = local.app_insights_log_settings }
      backend                 = { request = local.app_insights_log_settings, response = local.app_insights_log_settings }
    }
  }
}
