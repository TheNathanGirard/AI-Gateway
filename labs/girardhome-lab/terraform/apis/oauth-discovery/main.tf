resource "azapi_resource" "api" {
  type      = "Microsoft.ApiManagement/service/apis@2024-06-01-preview"
  parent_id = var.apim_resource_id
  name      = var.api_name

  body = {
    properties = {
      displayName          = "OAuth Protected Resource Metadata"
      description          = "RFC 9728 Protected Resource Metadata for OAuth discovery"
      subscriptionRequired = false
      path                 = "/.well-known/oauth-protected-resource"
      protocols            = ["https"]
    }
  }
}

resource "azapi_resource" "operation" {
  type      = "Microsoft.ApiManagement/service/apis/operations@2024-06-01-preview"
  parent_id = azapi_resource.api.id
  name      = "get-oauth-protected-resource"

  body = {
    properties = {
      displayName = "Get Protected Resource Metadata"
      method      = "GET"
      urlTemplate = "/"
      description = "Returns the Protected Resource Metadata document (RFC 9728)"
    }
  }
}

resource "azapi_resource" "policy" {
  type      = "Microsoft.ApiManagement/service/apis/operations/policies@2024-06-01-preview"
  parent_id = azapi_resource.operation.id
  name      = "policy"

  body = {
    properties = {
      format = "rawxml"
      value  = replace(file("${path.module}/../../../prm-policy.xml"), "{tenant-id}", var.tenant_id)
    }
  }
}
