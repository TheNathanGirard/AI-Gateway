module "inference" {
  source = "../_inference"

  deployment     = var.deployment
  display_name   = var.deployment.api_display_name
  description    = "Anthropic Messages API (Claude models)"
  backend_path   = "anthropic"
  openapi        = jsonencode(jsondecode(file("${path.module}/../../../../../modules/apim/v3/specs/PassThrough.json")))
  entra_policy   = file("${path.module}/../../../entra-policy.xml")
  api_key_policy = file("${path.module}/../../../apikey-policy.xml")
}
