deployment = {
  apim_resource_id = "/subscriptions/1926e7d3-0c1f-41f7-ad81-77aa61a73146/resourceGroups/lab-girardhome-lab/providers/Microsoft.ApiManagement/service/apim-w3j4tdrz4efv6"
  foundry_endpoint = "https://foundry1-w3j4tdrz4efv6.cognitiveservices.azure.com"
  auth_type        = "EntraID"
  tenant_id        = "17222713-21da-4892-a9a5-a3526f1da7ce"
  allowed_group_id = "9e9da75f-06c0-4788-b8f8-2b23a2880dc9"

  api_name         = "ai-coding-openai-v1"
  api_display_name = "AI Coding OpenAI v1"
  api_path         = "coding/openai/v1"

  # This is the existing backend. For an independent API deployment, also change
  # backend_name (or omit it to default to "<api_name>-backend") before applying.
  backend_name             = "be-ai-fdy-prod-scus-01-openai-v1"
  token_rate_limit_enabled = false

  # Reuse the existing APIM loggers and match current diagnostic body capture.
  azure_monitor_logger_id         = "/subscriptions/1926e7d3-0c1f-41f7-ad81-77aa61a73146/resourceGroups/lab-girardhome-lab/providers/Microsoft.ApiManagement/service/apim-w3j4tdrz4efv6/loggers/azuremonitor"
  application_insights_logger_id  = "/subscriptions/1926e7d3-0c1f-41f7-ad81-77aa61a73146/resourceGroups/lab-girardhome-lab/providers/Microsoft.ApiManagement/service/apim-w3j4tdrz4efv6/loggers/appinsights-logger"
  application_insights_body_bytes = 8192
}
