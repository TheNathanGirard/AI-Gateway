variable "deployment" {
  description = "Target APIM and Foundry settings for the Microsoft Decision API."
  type = object({
    apim_resource_id = string
    foundry_endpoint = string
    api_name         = optional(string, "decision-inference-api")
    api_path         = optional(string, "foundry/decision")
    backend_name     = optional(string)
    auth_type        = optional(string, "EntraID")
    tenant_id        = optional(string, "")
    allowed_group_id = optional(string, "")
  })
  nullable = false
}
