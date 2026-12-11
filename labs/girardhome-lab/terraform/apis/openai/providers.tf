terraform {
  required_version = ">= 1.6"

  required_providers {
    azapi = {
      source  = "Azure/azapi"
      version = ">= 2.3.0, < 3.0"
    }
  }
}

provider "azapi" {
  subscription_id            = try(split("/", var.deployment.apim_resource_id)[2], null)
  skip_provider_registration = true
}
