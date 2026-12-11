module "inference" {
  source = "../_inference"

  deployment     = var.deployment
  display_name   = var.deployment.api_display_name
  description    = "Microsoft Foundry OpenAI-compatible inference API"
  backend_path   = "openai/v1"
  openapi        = jsonencode(jsondecode(file("${path.module}/../../../../../modules/apim/v3/specs/AIFoundryOpenAIV1.json")))
  entra_policy   = file("${path.module}/../../../entra-policy.xml")
  api_key_policy = file("${path.module}/../../../apikey-policy.xml")
}
