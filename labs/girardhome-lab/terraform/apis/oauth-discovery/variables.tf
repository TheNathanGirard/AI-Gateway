variable "apim_resource_id" {
  description = "Full ARM resource ID of the existing APIM service."
  type        = string
  nullable    = false

  validation {
    condition     = can(regex("(?i)^/subscriptions/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/resourceGroups/[^/]+/providers/Microsoft\\.ApiManagement/service/[^/]+$", var.apim_resource_id))
    error_message = "apim_resource_id must be the full ARM resource ID of an existing APIM service, without a trailing slash."
  }
}

variable "api_name" {
  description = "ARM resource name of the OAuth metadata API."
  type        = string
  default     = "oauth-protected-resource-metadata"
  nullable    = false

  validation {
    condition     = can(regex("^[a-zA-Z0-9_-]+$", var.api_name))
    error_message = "api_name must be a plain APIM API name."
  }
}

variable "tenant_id" {
  description = "Entra tenant ID advertised by the metadata document."
  type        = string
  nullable    = false

  validation {
    condition     = can(regex("(?i)^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$", var.tenant_id))
    error_message = "tenant_id must be an Entra tenant UUID."
  }
}
