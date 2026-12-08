# OpenCode with Microsoft Foundry through API Management and Entra ID

This guide connects OpenCode CLI to an OpenAI-compatible model deployed in
Microsoft Foundry through the `girardhome-lab` Azure API Management (APIM)
gateway. OpenCode uses the signed-in developer's Microsoft Entra ID access token;
it does not use a Foundry API key or an APIM subscription key.

The examples use the **OpenCode v2 configuration format** and Bash. Check
`opencode --version` first; older releases use a different configuration schema.
The Responses API provider was tested with OpenCode v2.2.7 and the lab's
`gpt-6.1-sol` deployment.

## Architecture

1. The developer signs in with Azure CLI and obtains a short-lived access token
   for `https://cognitiveservices.azure.com`.
2. OpenCode sends that token as `Authorization: Bearer ...` to the APIM
   `/foundry/openai/v1/responses` operation.
3. APIM validates the tenant and audience, checks the developer's Entra group
   membership through Microsoft Graph, and applies per-user limits and metrics.
4. APIM selects a backend configured with its managed identity. That identity,
   rather than the developer's token, authenticates the backend request to Foundry.

The caller token is intended for this lab's gateway policy; its audience is not
the APIM hostname. Do not give developers Foundry data-plane access merely to
make this gateway flow work. The lab's no-bypass design also depends on avoiding
other direct Foundry access paths, such as user role assignments and resource keys.

## Prerequisites

- Deploy [girardhome-lab](girardhome-lab.ipynb) with `auth_type = "EntraID"`
  and `inference_api_type = "AzureOpenAIV1"`. Complete the notebook's Graph
  permission grant and verify its deployed API authentication settings. The
  template disables subscription requirements and bearer subscription-key
  recognition for EntraID while retaining the Entra authorization policy.
- The signed-in developer must be a member of the lab's authorized
  `girardhome-lab-users` group, or the group configured for your deployment.
  APIM's managed identity needs the notebook's Microsoft Graph
  `GroupMember.Read.All` application permission with admin consent, as well as
  the Foundry data-plane role assigned by the lab. Group results are cached for
  one hour; allow for Graph propagation as well.
- An OpenAI-compatible Responses API model must be deployed and available through the
  gateway. Use its **deployment name**, not necessarily its underlying model
  name. For coding, choose a model that supports streaming and tool calling.
- Install [OpenCode](https://opencode.ai/docs/) and the
  [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli). The
  commands below also use `curl` and `jq`. Your machine must reach Entra and the
  HTTPS APIM gateway.

The defaults below assume the notebook's `inference_api_path = "foundry"`.
If yours differs, substitute your path everywhere. Retrieve the gateway URL
from the notebook's `apim_resource_gateway_url` output or the APIM portal. It
is the gateway host, not the Foundry resource endpoint.

## 1. Sign in and acquire a token

In the terminal **where you will launch OpenCode**, substitute your tenant,
gateway host, and model deployment name:

```bash
az login --tenant "<tenant-id>"
# If needed, select the subscription associated with this tenant:
az account set --subscription "<subscription-id>"

export APIM_BASE_URL="https://<apim-name>.azure-api.net/foundry/openai/v1"
export APIM_MODEL="<deployment-name>"
```

Confirm `az account show --query '{tenant:tenantId,subscription:id,user:user.name}'`
shows the intended tenant and user. Acquire the developer token without printing it:

```bash
unset APIM_ENTRA_TOKEN
if APIM_ENTRA_TOKEN=$(az account get-access-token \
  --resource https://cognitiveservices.azure.com \
  --query accessToken --output tsv) && [ -n "$APIM_ENTRA_TOKEN" ]; then
  export APIM_ENTRA_TOKEN
else
  unset APIM_ENTRA_TOKEN
  echo "Failed to obtain an Entra access token; check Azure CLI sign-in." >&2
  return 1 2>/dev/null || exit 1
fi
```

Use an interactive **user** login: this lab authorizes a user object ID against
the group. A service principal or managed identity login is not equivalent to
that user-membership flow. Follow your organization's tenant, MFA, and
conditional-access requirements.

Treat the token as a secret. Do not paste it into configuration, source control,
logs, screenshots, issue reports, or `opencode auth login`; avoid shell tracing
(`set -x`). Environment variables can be visible to processes running as your
user. Use trusted machines and trusted OpenCode plugins.

## 2. Configure OpenCode

Create or merge the following into the global
`~/.config/opencode/opencode.json` (or use a project `opencode.json`).
Replace `<deployment-name>` in **both** locations with the actual deployment
name, for example `gpt-6.1-sol` if that is your deployed name:

```json
{
  "$schema": "https://opencode.ai/config.json",
  "model": "apim-foundry/<deployment-name>",
  "providers": {
    "apim-foundry": {
      "name": "Foundry via APIM (Entra ID)",
      "package": "@opencode/ai/providers/openai/responses",
      "env": ["APIM_ENTRA_TOKEN"],
      "settings": {
        "baseURL": "{env:APIM_BASE_URL}"
      },
      "models": {
        "<deployment-name>": {
          "name": "Foundry coding model"
        }
      }
    }
  }
}
```

`apim-foundry` is the OpenCode provider ID; the model map key is the
deployment ID sent in the request body. The Responses package appends
`/responses` to `baseURL`, so do **not** include the operation in the configured
base URL. This is the Foundry OpenAI **v1** interface and does not need a dated
`api-version` query parameter. Configure accurate model capabilities and limits
when needed; OpenCode's defaults are assumptions, not discovery.

The package must match the model and API exposed by your gateway. For example,
the lab's `gpt-6.1-sol` rejects tool calls with reasoning enabled on Chat
Completions, and does not accept `reasoning_effort: none`; use Responses for
that deployment. Other models may require a different package or API.

The config contains only an environment-variable **name**, not the token.
OpenCode reads the variable in the server process. A saved account for the same
provider can take precedence over the environment connection; remove or switch
that account if necessary using `opencode auth list` and `opencode auth logout`.
Do not use `/connect` to save this short-lived token.

## 3. Test the gateway and OpenCode

If upgrading an existing deployment, first check its live settings as described
in [Subscription-key 401](#subscription-key-401). Changing the local template
alone does not update a previously deployed API.

First, test the exact Responses endpoint with the same token and deployment.
This prints the model response, not the token; the Authorization header can
still be visible to local processes while `curl` runs.

```bash
jq -n --arg model "$APIM_MODEL" \
  '{model: $model, input: "Reply with OK."}' |
  curl --fail-with-body --silent --show-error \
    "$APIM_BASE_URL/responses" \
    -H "Authorization: Bearer $APIM_ENTRA_TOKEN" \
    -H "Content-Type: application/json" \
    --data-binary @-
```

Then launch a **private standalone server** in the same terminal, so it inherits
the current token and URL rather than reusing a shared background server:

```bash
opencode --standalone
```

To hide OpenCode's free models from `/models`, set
`OPENCODE_DISABLE_FREE_MODELS=1` on the server process when launching:

```bash
OPENCODE_DISABLE_FREE_MODELS=1 opencode --standalone
```

For subsequent standalone sessions, you can instead add
`export OPENCODE_DISABLE_FREE_MODELS=1` to your shell startup file and open a
new terminal. This setting hides free `opencode` and `opencode-go` models; it
does not hide all paid or third-party models. See
[OpenCode's free models documentation](https://opencode.ai/docs/models/#free-models).

If you use a shared OpenCode server for other workflows, configure this
non-secret setting separately with
`opencode service set env OPENCODE_DISABLE_FREE_MODELS 1`. This stops the
running shared service; the next OpenCode command starts it with the setting.
Do not store the short-lived Entra token in the shared service.

In OpenCode, use `/models` to select `apim-foundry/<deployment-name>` and ask
it a question. Alternatively, run a noninteractive smoke test:

```bash
opencode run --standalone --model "apim-foundry/$APIM_MODEL" "Reply with OK."
```

Confirm the APIM logs or the lab's FinOps workbook show traffic for the
developer and deployment. For end-to-end validation, also try a small
tool-using task and a streamed response. A successful `curl` request alone
does not prove that the model supports OpenCode's tool and streaming requests.
Inference requests can incur charges.

## 4. Token expiration and subsequent sessions

This configuration passes a **snapshot** of the access token; it does not
automatically refresh it during a running OpenCode server. Before expiry, exit
OpenCode, repeat the token acquisition in step 1, and start a new standalone
session. If Azure CLI requires renewed interactive authentication, run
`az login --tenant "<tenant-id>"` again first. Long-running requests can fail
when the token expires. Unset the variable when finished:

```bash
unset APIM_ENTRA_TOKEN
```

Unsetting it does not erase it from already-running processes. Do not set it
with `opencode service set env`: that configures the shared service, and a
static token still expires. The separate Azure provider configuration below uses
Azure CLI to refresh its tokens.

## Optional: Claude models through the Azure provider

The lab's Claude deployments use the Anthropic Messages API, not the OpenAI
Responses API. The project [OpenCode configuration](../../opencode.json)
registers the lab's Claude Opus, Sonnet, and Haiku deployments under OpenCode's
built-in `azure` provider. Its existing GPT default remains unchanged. This
configuration is separate from the `apim-foundry` static-token example above.

Deploy the lab's Anthropic API and Claude models, including any required
Marketplace terms and attestation, and use the exact deployed names. Export
both API base URLs in the terminal that starts the standalone server:

```bash
export APIM_BASE_URL="https://<apim-name>.azure-api.net/foundry/openai/v1"
export APIM_ANTHROPIC_BASE_URL="https://<apim-name>.azure-api.net/foundry/anthropic/v1"
```

Replace `foundry` if your API prefix differs. The Azure Messages package
appends `/messages`; do not include it in `APIM_ANTHROPIC_BASE_URL`. Verify the
live Anthropic API's Entra policy and disabled subscription requirement, just
as for the OpenAI API.

Sign in as the authorized user with Azure CLI and start OpenCode in standalone
mode. Use `/connect` to select **Azure** and **Microsoft Entra ID (Azure CLI)**,
then use `/models` to select `azure/claude-opus-5-5`, `azure/claude-sonnet-5-5`,
or `azure/claude-haiku-5-5`. The Azure provider obtains and refreshes the caller
token through Azure CLI; reauthentication may still be required by your tenant.
The APIM hostname causes it to request the Cognitive Services audience expected
by the lab policy. Start a new standalone server after changing environment
variables.

For a direct gateway smoke test, acquire `APIM_ENTRA_TOKEN` as in step 1 and
run:

```bash
jq -n --arg model "claude-sonnet-5-5" \
  '{model: $model, max_tokens: 1024, messages: [{role: "user", content: "Reply with OK."}]}' |
  curl --fail-with-body --silent --show-error \
    "$APIM_ANTHROPIC_BASE_URL/messages" \
    -H "Authorization: Bearer $APIM_ENTRA_TOKEN" \
    -H "anthropic-version: 2023-06-01" \
    -H "Content-Type: application/json" \
    --data-binary @-
```

Use your deployment name if different. The temporary token is only needed for
this curl test, not the Azure provider; unset it afterwards. Then test the
model in OpenCode, including a tool-using task, and confirm the request in APIM
logs. The curl test alone does not validate OpenCode's streaming or tool calls.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| `401 Access denied due to invalid subscription key` | See [Subscription-key 401](#subscription-key-401). APIM can mistake the Entra bearer token for a subscription key before evaluating the Entra policy. |
| `401 Unauthorized` | Reacquire the token in the correct tenant and restart OpenCode. The gateway expects the Cognitive Services audience above. Check that the inference API no longer requires a subscription and that its Entra policy is deployed. |
| `403 Forbidden` | Verify the signed-in user's membership in the configured group, Graph application permission and admin consent. Allow for Graph propagation and the one-hour APIM membership cache. Check APIM diagnostics if the Graph call itself fails. |
| `404` | Check the gateway host, API prefix, and `/openai/v1/responses` operation. Do not use the Foundry host as the OpenCode base URL or append the operation twice. |
| `429` | Check the lab's per-user token limit and Foundry deployment quota; wait for the applicable limit to reset or ask the administrator. |
| Model unavailable | Check that `model` and `models` use the exact same provider/deployment IDs, the environment variables were exported before starting the standalone server, and no higher-precedence config overrides them. |
| `400`, tool errors, or streaming errors | Verify the deployment supports the OpenAI v1 Responses API, tools, streaming, and the request parameters OpenCode sends. Check APIM and Foundry diagnostics without logging credentials or sensitive prompts. |
| Direct Foundry request fails | Expected if the developer has no direct Foundry data-plane permission and the gateway's managed identity has access. Investigate any unexpected successful bypass. |

### Subscription-key 401

The message `Access denied due to invalid subscription key` comes from APIM's
subscription-key check, not OpenCode. An older deployment or redeployment may
have restored `subscriptionRequired=true`. If bearer subscription-key
recognition is enabled, APIM can also interpret the Entra access token as a
subscription key. Do not replace the Entra token with a subscription key in
this Entra-only setup.

An APIM administrator can inspect the live API using the resource group and
APIM service name from the notebook:

```bash
RESOURCE_GROUP="<resource-group>"
APIM_NAME="<apim-service-name>"
SUBSCRIPTION_ID=$(az account show --query id -o tsv)
API_URL="https://management.azure.com/subscriptions/$SUBSCRIPTION_ID/resourceGroups/$RESOURCE_GROUP/providers/Microsoft.ApiManagement/service/$APIM_NAME/apis/inference-api"
az rest --method get --url "$API_URL?api-version=2025-03-01-preview" \
  --query '{path:properties.path,subscriptionRequired:properties.subscriptionRequired,keys:properties.subscriptionKeyParameterNames}'
```

For EntraID, the expected path is `foundry/openai/v1` (unless customized),
`subscriptionRequired` is `false`, and `keys.bearer` is `disabled` or `null`
(the disabled default). Confirm the deployed API-level policy still validates
the intended Entra tenant and audience and performs the group check **before**
disabling the subscription requirement. An API without a subscription
requirement and without that policy could be accessed anonymously.

For an existing deployment, an administrator can use an
[APIM API update](https://learn.microsoft.com/rest/api/apimanagement/api/update)
with the current API ETag in `If-Match` to set `subscriptionRequired` to
`false` and `subscriptionKeyParameterNames.bearer` to `disabled`, preserving
the existing header and query names. Apply this only to the intended API and
read it back afterwards. Alternatively, redeploy the updated lab template after
reviewing all changes it would make. In `ApiKey` mode both settings remain
enabled, so do not apply the Entra-only change to an API-key deployment.

Retry a request without a token and an invalid-token request: both must still
return 401 from the Entra policy. Then retry the authorized curl test above.
If the response changes to an Entra 401, a group 403, or a backend error, use
the corresponding troubleshooting row and APIM diagnostics.

The lab also exposes RFC 9728 metadata for discovery-capable clients. OpenCode's
[documented automatic OAuth discovery](https://opencode.ai/docs/mcp-servers/#oauth)
is for **remote MCP servers**; it is not a substitute for configuring a model
provider's Entra credentials as above. The OpenAI-compatible Responses API and
the lab's Anthropic Messages API use separate paths and request schemas. Do not
point the Responses provider at `/foundry/anthropic`.

## References

- [OpenCode providers and custom endpoints](https://opencode.ai/docs/providers/)
- [OpenCode provider accounts and Azure CLI authentication](https://opencode.ai/docs/cli/providers/)
- [OpenCode configuration and variable substitution](https://opencode.ai/docs/config/)
- [Microsoft Foundry OpenAI v1 API](https://learn.microsoft.com/azure/foundry/openai/api-version-lifecycle)
- [Lab Entra policy](entra-policy.xml) and [deployment template](main.bicep)
