variable "deployment" {
  description = "Target APIM and Foundry settings for the Anthropic API."
  type = object({
    apim_resource_id                = string
    foundry_endpoint                = string
    api_name                        = optional(string, "anthropic-inference-api")
    api_display_name                = optional(string, "Inference API")
    api_path                        = optional(string, "foundry/anthropic")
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
}
