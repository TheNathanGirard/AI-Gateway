output "log_analytics_workspace_id" {
  value = azurerm_log_analytics_workspace.lab.id
}

output "application_insights_app_id" {
  value = azurerm_application_insights.lab.app_id
}

output "apim_service_id" {
  value = azurerm_api_management.apim.id
}

output "apim_resource_gateway_url" {
  value = azurerm_api_management.apim.gateway_url
}

output "apim_subscription_key" {
  value     = azurerm_api_management_subscription.lab.primary_key
  sensitive = true
}

output "apim_principal_id" {
  value = azurerm_api_management.apim.identity[0].principal_id
}

output "foundry_endpoint" {
  value = local.foundry_endpoint
}

output "foundry_account_name" {
  value = azapi_resource.foundry.name
}

output "finops_workbook_id" {
  value = azapi_resource.finops_workbook.id
}

output "auth_type" {
  value = var.auth_type
}

output "token_rate_limit_enabled" {
  value = var.token_rate_limit_enabled
}

output "prm_discovery_url" {
  value = var.auth_type == "EntraID" ? "${azurerm_api_management.apim.gateway_url}/.well-known/oauth-protected-resource" : ""
}
