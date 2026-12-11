module "inference" {
  source = "../_inference"

  deployment     = var.deployment
  display_name   = "Decision API"
  description    = "Microsoft Decision API"
  backend_path   = "providers/microsoft/v1/systemone"
  openapi        = jsonencode(jsondecode(file("${path.module}/../../../../../modules/apim/v3/specs/PassThrough.json")))
  entra_policy   = file("${path.module}/entra-policy.xml")
  api_key_policy = file("${path.module}/apikey-policy.xml")
}
