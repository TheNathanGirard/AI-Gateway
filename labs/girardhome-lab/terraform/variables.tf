variable "resource_group_name" {
  type    = string
  default = "lab-girardhome-lab"
}

variable "resource_group_location" {
  type    = string
  default = "southcentralus"
}

variable "auth_type" {
  type    = string
  default = "EntraID"

  validation {
    condition     = contains(["EntraID", "ApiKey"], var.auth_type)
    error_message = "auth_type must be either EntraID or ApiKey."
  }
}

variable "tenant_id" {
  type    = string
  default = ""
}

variable "allowed_group_id" {
  type    = string
  default = ""
}

variable "token_rate_limit_enabled" {
  description = "Enforce the per-caller 100,000 tokens-per-minute APIM limit. Token metering remains enabled when false."
  type        = bool
  default     = true
}

variable "apim_sku" {
  type    = string
  default = "BasicV2"
}

variable "foundry_project_name" {
  type    = string
  default = "girardhome-lab"
}

variable "inference_api_path" {
  type    = string
  default = "foundry"
}

variable "claude_organization_name" {
  type    = string
  default = "Girardhome"
}

variable "claude_country_code" {
  type    = string
  default = "US"
}

variable "claude_industry" {
  type    = string
  default = "other"
}

variable "models" {
  type = list(object({
    name      = string
    publisher = string
    version   = string
    sku       = string
    capacity  = number
  }))
  default = [
    {
      name      = "gpt-6.1-terra"
      publisher = "OpenAI"
      version   = "2026-10-26"
      sku       = "DataZoneStandard"
      capacity  = 667
    },
    {
      name      = "gpt-6.1-sol"
      publisher = "OpenAI"
      version   = "2026-09-29"
      sku       = "DataZoneStandard"
      capacity  = 650
    },
    {
      name      = "gpt-6.2-sol"
      publisher = "OpenAI"
      version   = "2026-11-17"
      sku       = "DataZoneStandard"
      capacity  = 333
    },
    {
      name      = "gpt-6.2-astra"
      publisher = "OpenAI"
      version   = "2026-11-17"
      sku       = "DataZoneStandard"
      capacity  = 333
    },
    {
      name      = "claude-opus-5-5"
      publisher = "Anthropic"
      version   = "2"
      sku       = "DataZoneStandard"
      capacity  = 25
    },
    {
      name      = "claude-sonnet-5-5"
      publisher = "Anthropic"
      version   = "2"
      sku       = "DataZoneStandard"
      capacity  = 25
    },
    {
      name      = "claude-haiku-5-5"
      publisher = "Anthropic"
      version   = "2"
      sku       = "DataZoneStandard"
      capacity  = 25
    }
  ]
}

variable "apim_subscription_name" {
  type    = string
  default = "subscription1"
}

variable "apim_subscription_display_name" {
  type    = string
  default = "Subscription 1"
}
