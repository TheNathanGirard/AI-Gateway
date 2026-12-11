output "api_id" {
  value = azapi_resource.api.id
}

output "discovery_path" {
  value = azapi_resource.api.body.properties.path
}
