# Deploy individual Girardhome APIs to an existing APIM service

Each directory below is a separate Terraform root with its own state. Run it
from the repository checkout: the inference roots reuse the lab policies and
the shared OpenAPI definitions included in the repo.

| Terraform root | Default API name | Public path | Foundry backend path |
| --- | --- | --- | --- |
| [`openai/`](openai/) | `inference-api` | `/foundry/openai/v1` | `/openai/v1` |
| [`anthropic/`](anthropic/) | `anthropic-inference-api` | `/foundry/anthropic` | `/anthropic` |
| [`decision/`](decision/) | `decision-inference-api` | `/foundry/decision` | `/providers/microsoft/v1/systemone` |
| [`oauth-discovery/`](oauth-discovery/) | `oauth-protected-resource-metadata` | `/.well-known/oauth-protected-resource` | — |

The inference roots manage the API and its operations (imported from OpenAPI),
API-level XML policy, and a dedicated APIM backend. OpenAI and Anthropic can
also manage API-level diagnostics. OAuth discovery manages an anonymous GET
operation and its operation-level policy.

## Prerequisites

- Terraform 1.6+ and an Azure login authorized to manage APIs and their
  dependencies on the target APIM service. The full `apim_resource_id` selects
  the Azure subscription and resource group. Use an APIM SKU that supports the
  selected backend, policy, and diagnostic settings.
- For inference, an existing reachable Foundry endpoint with the required
  model deployments. The target APIM service's system-assigned managed identity
  needs `Cognitive Services User` on the Foundry account.
- In `EntraID` mode, supply the tenant and approved group IDs. The APIM managed
  identity needs Microsoft Graph `GroupMember.Read.All` application permission
  with admin consent. Deploy `oauth-discovery/` once per gateway, using the
  tenant advertised by the Entra inference APIs' shared discovery URL.
- In `ApiKey` mode, set `auth_type = "ApiKey"` and omit the tenant and group
  fields. Callers need an existing APIM subscription covering the API. Keys
  are accepted in `Authorization: Bearer`, the `api-key` header, or the
  `api-key` query parameter.

The gateway, resource group, identities and grants, Foundry and its models,
products, subscriptions, loggers, and monitoring infrastructure are managed
separately. The API and operation policies retain `<base />` and therefore
inherit the target gateway's applicable parent policies.

## Plan and deploy

For each API you need, run the following from its Terraform root:

```sh
az login
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars with the target values.
terraform init
terraform plan
terraform apply
```

The inference `foundry_endpoint` is the account HTTPS origin, without the API
path; Terraform appends the backend path in the table. A dedicated backend's
default name is `<api_name>-backend`. Set `backend_name` to adopt a different
existing dedicated backend. Keep API names, public paths, backend ownership, and
state distinct across deployments. For remote state, use a separate state key
for each API root and target gateway.

OpenAI and Anthropic apply the lab's 100,000 tokens/minute per-caller limit
by default. Set `token_rate_limit_enabled = false` to disable throttling while
retaining the token metrics and FinOps trace. Decision uses its own limit of
60 requests/minute per caller and emits no LLM token metrics.

To attach OpenAI or Anthropic diagnostics, set `azure_monitor_logger_id`
and/or `application_insights_logger_id` to full ARM IDs of the corresponding
existing loggers on the target APIM service. Azure Monitor LLM diagnostics
include message content. Application Insights body capture defaults to zero;
set `application_insights_body_bytes = 8192` to match the Bicep lab setting.
The target gateway's telemetry settings must already support the selected
diagnostics and metrics.

## Adopt APIs already on the target

Use their actual Azure names in `terraform.tfvars` before importing. For
example, existing Decision APIs from the full-lab Terraform use `decision-api`,
while Bicep uses `decision-inference-api`. Use a new API ID and route for a
side-by-side rollout. For an in-place change, review the first plan before
applying: OpenAPI import can change the operation set, and the API settings
and policy are separate writes. If another state manages these resources,
coordinate removing them from that state without deleting them before adopting
them here.

From the appropriate inference root, set shell variables to match the target
(`APIM_ID`, `API_NAME`, and `BACKEND_NAME`), then import only the resources that
already exist:

```sh
API_ID="$APIM_ID/apis/$API_NAME"
terraform import module.inference.azapi_resource.api "$API_ID"
terraform import module.inference.azapi_resource.backend "$APIM_ID/backends/$BACKEND_NAME"
terraform import module.inference.azapi_resource.policy "$API_ID/policies/policy"

# OpenAI/Anthropic only, when the corresponding logger variable is set:
terraform import 'module.inference.azapi_resource.azure_monitor_diagnostic[0]' "$API_ID/diagnostics/azuremonitor"
terraform import 'module.inference.azapi_resource.application_insights_diagnostic[0]' "$API_ID/diagnostics/applicationinsights"
```

From `oauth-discovery/`, use the same `APIM_ID` and the discovery `API_NAME`:

```sh
API_ID="$APIM_ID/apis/$API_NAME"
OPERATION_ID="$API_ID/operations/get-oauth-protected-resource"
terraform import azapi_resource.api "$API_ID"
terraform import azapi_resource.operation "$OPERATION_ID"
terraform import azapi_resource.policy "$OPERATION_ID/policies/policy"
```

After deployment, use the lab's [endpoint tests](../../tests/README.md) to
verify live routing, authentication, and discovery.
