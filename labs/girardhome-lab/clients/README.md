# OpenCode and Claude Code through APIM

These instructions use Bash, Python 3, Azure CLI, OpenCode **V2**, and the
Claude Code CLI. Both clients send inference to APIM. APIM authenticates the
caller, applies the selected policy, and supplies its own managed-identity
credential to Foundry.

No launcher deploys resources, grants roles, changes quotas, saves access
tokens, or edits global CLI settings. Model requests can incur charges.

## 1. Verify the actual deployment

Retrieve selected Bicep deployment outputs without displaying subscription keys:

```bash
az deployment group show \
  --resource-group "<resource-group>" \
  --name "<deployment-name>" \
  --query 'properties.outputs.{Gateway:apimResourceGatewayURL.value,Auth:authType.value,Foundry:foundryAccountName.value,Models:modelDeployments.value[].name}' \
  --output json
```

For Terraform, use the corresponding nonsecret outputs or Azure portal. Do not
dump all outputs: they can contain subscription keys.

Confirm the deployed `authType`: **EntraID** or **ApiKey**. Changing an environment
variable does not change the deployed policy. Check that the Responses and
Anthropic APIs exist and that the model names are actual **deployment names**.

| Use | Base URL | Operation appended |
|---|---|---|
| OpenCode Responses | `<gateway>/foundry/openai/v1` | `/responses` |
| OpenCode Azure Messages, if configured | `<gateway>/foundry/anthropic/v1` | `/messages` |
| Claude Code generic gateway | `<gateway>/foundry/anthropic` | `/v1/messages` |

Replace `foundry` throughout if your API prefix differs. Use the **APIM host**,
not `<account>.services.ai.azure.com`. Do not duplicate `/v1` or an operation.

For Entra, the approved developer needs group membership, not direct Foundry
data-plane permissions. APIM needs the Graph application permission/admin
consent and Foundry role configured in the notebook. The inference APIs must
disable subscription requirements and bearer subscription-key recognition.
Group results are cached for an hour.

## 2. Set nonsecret environment values

From the repository root:

```bash
cd labs/girardhome-lab
cp clients/apim.env.example clients/.env
```

Edit `clients/.env` with your gateway, auth mode, tenant UUID, Foundry account
name, and deployment names. The repository already ignores `.env` files.
This is a shell script: source only a file you own and have reviewed.

```bash
source clients/.env
opencode --version
claude --version
```

Do not put tokens or keys in that file. Do not use `set -x`, print the full
environment, or share HTTP wire logs containing credentials.

If `APIM_GATEWAY_URL` is unset, the Claude launcher can derive the gateway and
API prefix from an existing `APIM_BASE_URL`. It rejects conflicting OpenAI and
Anthropic URLs, non-HTTPS URLs, embedded credentials, queries, and fragments.
It accepts custom APIM domains; it does not verify which service owns the host.

### EntraID mode

```bash
az login --tenant "$APIM_TENANT_ID"
az account set --subscription "<subscription-id>"
az account show --query '{tenant:tenantId,subscription:id,user:user.name}' --output json
```

Use an approved **interactive user**, not a service principal. The gateway
expects the Cognitive Services token audience:
`https://cognitiveservices.azure.com`.

### ApiKey mode

Read an APIM subscription key securely for this terminal session:

```bash
read -r -s -p "APIM subscription key: " APIM_API_KEY
printf '\n'
export APIM_API_KEY
```

Use an **APIM** key, not a Foundry or Anthropic key. In this mode APIM must
require subscriptions and enable bearer subscription-key recognition.
Both client recipes use bearer authentication. Your lab's normal key header is
`api-key`; Claude's `ANTHROPIC_API_KEY` uses `x-api-key`, which is different.
Prefer a secret manager for ongoing use.

## 3. OpenCode: EntraID with automatic credential refresh

The lab-local [`.opencode/opencode.json`](../.opencode/opencode.json) registers
`azure/gpt-6.1-sol` with:

- `@opencode/ai/providers/azure/responses`
- `baseURL` from `APIM_BASE_URL`
- HTTP transport and uncompressed JSON
- Explicit `modelID: gpt-6.1-sol`

Start from **this lab directory** so the configuration is discovered:

```bash
opencode --standalone
```

Inside OpenCode:

1. `/connect` → **Azure** → **Microsoft Entra ID (Azure CLI)**.
2. If asked for the resource name, enter the **Foundry account name**, not the
   APIM hostname. The custom base URL keeps inference on the gateway.
3. `/models` → `azure/gpt-6.1-sol`.
4. Ask for a short response, then a small tool-using task.

The Azure provider obtains/renews Entra credentials through Azure CLI.
Tenant/MFA policy may still require reauthentication. A saved Azure API-key
account is not equivalent to this Entra connection; inspect `/connect` or
`opencode auth list` if authentication is unexpected.

For a small noninteractive test after connecting:

```bash
opencode run --standalone --model azure/gpt-6.1-sol \
  "Reply with OK. Do not use tools."
```

Use Responses for the lab's Sol deployment: the existing
[OpenCode guide](../opencode-entra-apim.md) documents limitations with
reasoning-enabled tool calls on Chat Completions.

If your deployment name differs, edit the `modelID` in the lab-local config.
Preserve unrelated global settings and other model entries. Custom model aliases
may need accurate catalog capability/limit metadata; do not invent those limits.

### OpenCode ApiKey alternative

The passive [opencode-apikey.json](opencode-apikey.json) example defines
`apim-foundry/gpt-6.1-sol` with the Responses runtime and `env: ["APIM_API_KEY"]`.
It is **not loaded automatically**.

Merge its `providers.apim-foundry` entry and default `model` into the active
lab `.opencode/opencode.json`, preserving unrelated entries. Do not merely put
it in a root `opencode.json`: the lab `.opencode` file has higher precedence.
Then run:

```bash
opencode run --standalone --model apim-foundry/gpt-6.1-sol \
  "Reply with OK. Do not use tools."
```

For interactive sessions, select `apim-foundry/gpt-6.1-sol` through `/models`
before submitting a prompt. A saved account for this provider can override its
environment credential; use the CLI account controls rather than editing its
database.

### OpenCode scope and environment

The lab configuration applies when OpenCode runs in this directory or its
descendants, not when started at the repository root. To use the same setup
elsewhere, merge it into your chosen project/global config explicitly.

Config-file changes reload automatically; `/reload` can force a reload.
Environment exports cannot change an already-running server's environment.
Start a new standalone process after changing URLs or environment credentials.
Do not save short-lived Entra tokens with `opencode service set env`.

## 4. Claude Code: foreground launcher with a credential helper

From the lab directory:

```bash
python3 scripts/start-claude.py
```

The launcher:

- Routes to `<gateway>/<prefix>/anthropic`.
- Pins the Opus, Sonnet, and Haiku aliases to your configured deployment names.
- Starts on `APIM_CLAUDE_MODEL` (default `claude-sonnet-5-5`).
- Uses [apim-credential.py](../scripts/apim-credential.py) as `apiKeyHelper`.
- Clears conflicting Anthropic/cloud-provider credentials in the **child**
  environment and overrides those settings for this launch.
- Creates a permission-restricted temporary settings file containing **no
  credential**, and removes it when the foreground process exits.
- Does not overwrite `~/.claude/settings.json`, global saved accounts, or
  existing project settings.

In Entra mode the helper requests the current Cognitive Services access token
through Azure CLI; it never uses the default credential chain. If
`APIM_TENANT_ID` is absent, it uses the current CLI account tenant, which must
match the gateway tenant. Claude caches helper output for five minutes and
invokes it again when needed. Interactive `az login` may still be required.

In ApiKey mode the helper reads `APIM_API_KEY` from its process environment.
The helper prints **only the credential** to stdout because Claude consumes it.
**Do not run it manually or capture its output in a shared log.** Errors are
redacted and sent to stderr.

Example small noninteractive request:

```bash
python3 scripts/start-claude.py -- -p "Reply with OK. Do not use tools."
```

The prompt and any additional CLI arguments are forwarded. The launcher does
not bypass tool permission checks. It deliberately rejects cloud, desktop,
background, and replacement-settings options: a background process cannot rely
on the temporary settings file after the foreground launcher exits.

Run `/status` inside Claude Code and confirm:

- The Anthropic base URL is your APIM URL.
- The credential source is the helper.
- The selected model is a deployment you configured.

Managed policies or an existing enterprise gateway sign-in can still supersede
this setup. This is not an organization-wide provider enforcement mechanism.
Do not remove managed policy or saved accounts blindly to resolve a conflict.

### Manual Claude alternative

For a terminal-only ApiKey setup:

```bash
export ANTHROPIC_BASE_URL="$APIM_CLAUDE_BASE_URL"
export ANTHROPIC_AUTH_TOKEN="$APIM_API_KEY"
claude --model "$APIM_CLAUDE_MODEL"
```

For Entra, a static `ANTHROPIC_AUTH_TOKEN` also works, but it expires and does
not refresh automatically. Prefer the launcher/helper.

If you choose to install the helper in global Claude settings yourself, use
an **absolute** command such as
`python3 /absolute/repository/path/labs/girardhome-lab/scripts/apim-credential.py`,
set the nonsecret gateway/model/tenant environment values, and remove static
credential conflicts. Claude settings do not support OpenCode's `{env:...}`
substitution syntax. Global modifications are not performed by this setup.

## 5. Validate inference, streaming, and reporting

The commands above make real billable inference calls. We do not run them
automatically during setup. A plain text response is not a full tool/streaming
compatibility check.

Use the [endpoint test suite](../tests/README.md) to validate the gateway:

```bash
# From the repository root, using a Python environment with tests/requirements.txt:
python -m pytest labs/girardhome-lab/tests
# After configuring APIM_OPENAI_MODELS / APIM_CLAUDE_MODELS:
python -m pytest labs/girardhome-lab/tests --live
python -m pytest labs/girardhome-lab/tests --live --streaming -m streaming
```

The tests default to offline. Their model variables are plural comma-separated
lists; the CLI launcher's model variables are singular deployment selections.

Confirm traffic in **Azure Monitor → Workbooks → Copilot FinOps - per-developer
usage & cost**. Allow ingestion time. Entra attributes by user `oid`; ApiKey
attributes by subscription. The governance chart estimates peak token usage;
it is not a live remaining-token counter.

## 6. Troubleshooting and token usage

| Symptom | Check |
|---|---|
| Subscription-key 401 in Entra mode | Deployed subscription requirement/bearer-key setting; local template changes do not update Azure |
| Other 401 | Expired credential, wrong tenant/audience, auth mode or header |
| 403 | Approved group, Graph permission/admin consent, propagation and one-hour membership cache |
| 404 | Gateway prefix, duplicated `/v1`, wrong operation or deployment |
| Sol tool errors | Responses runtime, model capabilities, streaming/tool support |
| Claude unsupported-field 400 | Beta/header/body compatibility with your Foundry model |
| 429 | APIM caller limit versus Foundry quota; inspect request IDs and `Retry-After` |
| Launcher configuration error | Auth mode, consistent HTTPS URLs, tenant, key presence, and CLI on PATH |
| Claude login/managed-policy conflict | `/status`, managed policy and existing gateway sign-in; do not overwrite accounts blindly |
| TLS errors | Configure the organization's trusted CA; do not disable verification |

If the Foundry backend rejects experimental Claude fields, try
`CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1` in the launching shell. This disables
features and may increase upfront MCP-tool context; it is not a universal
default. Preserve `anthropic-version`, supported `anthropic-beta` values, tool
schemas, cache markers, SSE events, and useful error/retry headers at the gateway.

Both coding agents resend retained context and can make multiple model calls
for one prompt. Their traffic shares the lab's caller counter across OpenAI
and Claude. The original policy ceiling is 100,000 TPM; verify the live policy
if you changed it. Use focused reads, shorter sessions, compaction, and
appropriate reasoning effort. Prompt caching can reduce cost but is not a
guaranteed exemption from APIM's token limit.

When finished with a terminal-only API-key setup:

```bash
unset APIM_API_KEY ANTHROPIC_AUTH_TOKEN
```

Already-running processes retain their inherited environment until they exit.
The gateway's existing logging settings can capture prompts and caller
identity; use synthetic test prompts and review data-handling policy.

## References

- [OpenCode provider configuration](https://opencode.ai/docs/providers)
- [OpenCode CLI authentication](https://opencode.ai/docs/cli/providers)
- [Claude Code gateway setup](https://code.claude.com/docs/en/llm-gateway-connect)
- [Claude Code gateway compatibility](https://code.claude.com/docs/en/llm-gateway-protocol)
- [Claude Code Foundry integration](https://code.claude.com/docs/en/microsoft-foundry)

The recipes above use a generic APIM Anthropic gateway for Claude, not direct
Foundry integration. Pointing `ANTHROPIC_FOUNDRY_RESOURCE` at the backend instead
would require direct backend access and could bypass gateway governance.
