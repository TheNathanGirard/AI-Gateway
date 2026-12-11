variable "deployment" {
  type = object({
    apim_resource_id                = string
    api_name                        = string
    api_path                        = string
    foundry_endpoint                = string
    backend_name                    = optional(string)
    auth_type                       = optional(string, "EntraID")
    tenant_id                       = optional(string, "")
    allowed_group_id                = optional(string, "")
    token_rate_limit_enabled        = optional(bool, true)
    azure_monitor_logger_id         = optional(string)
    application_insights_logger_id  = optional(string)
    application_insights_body_bytes = optional(number, 0)
  })
  nullable = false

  validation {
    condition     = can(regex("(?i)^/subscriptions/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/resourceGroups/[^/]+/providers/Microsoft\\.ApiManagement/service/[^/]+$", var.deployment.apim_resource_id))
    error_message = "apim_resource_id must be the full ARM resource ID of an existing APIM service, without a trailing slash."
  }

  validation {
    condition = (
      can(regex("^[a-zA-Z0-9_-]+$", var.deployment.api_name)) &&
      can(regex("^[a-zA-Z0-9_-]+$", coalesce(var.deployment.backend_name, var.deployment.api_name))) &&
      can(regex("^[^/ ?#]+(/[^/ ?#]+)*$", var.deployment.api_path))
    )
    error_message = "Use plain APIM API/backend names and an API path without leading or trailing slashes."
  }

  validation {
    condition     = can(regex("^https://[a-zA-Z0-9.-]+/?$", var.deployment.foundry_endpoint))
    error_message = "foundry_endpoint must be the HTTPS origin of the existing Foundry account, without a path."
  }

  validation {
    condition = (
      contains(["EntraID", "ApiKey"], var.deployment.auth_type) &&
      (var.deployment.auth_type != "EntraID" || alltrue([
        for id in [var.deployment.tenant_id, var.deployment.allowed_group_id] :
        can(regex("(?i)^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$", id))
      ]))
    )
    error_message = "auth_type must be EntraID or ApiKey. EntraID requires tenant_id and allowed_group_id UUIDs."
  }

  validation {
    condition = alltrue([
      for id in [var.deployment.azure_monitor_logger_id, var.deployment.application_insights_logger_id] :
      id == null ? true : (
        startswith(lower(id), "${lower(var.deployment.apim_resource_id)}/loggers/") &&
        can(regex("^[^/]+$", trimprefix(lower(id), "${lower(var.deployment.apim_resource_id)}/loggers/")))
      )
    ])
    error_message = "Logger IDs must be full ARM IDs of existing loggers on the target APIM service."
  }

  validation {
    condition = (
      var.deployment.application_insights_body_bytes >= 0 &&
      var.deployment.application_insights_body_bytes <= 8192 &&
      floor(var.deployment.application_insights_body_bytes) == var.deployment.application_insights_body_bytes
    )
    error_message = "application_insights_body_bytes must be a whole number from 0 to 8192."
  }
}

variable "display_name" {
  type = string
}

variable "description" {
  type = string
}

variable "backend_path" {
  type = string
}

variable "openapi" {
  type = string
}

variable "entra_policy" {
  type = string
}

variable "api_key_policy" {
  type = string
}
