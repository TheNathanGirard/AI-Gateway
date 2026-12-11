---
name: girardhome-lab (GitHub Copilot BYOK → Foundry, South Central US)
architectureDiagram: images/ghcp-byok-foundry.gif
categories:
  - Governance & Responsible AI
  - Platform Capabilities
services:
  - Azure AI Foundry
  - Entra ID
  - Managed Identity
  - Microsoft Graph
  - Azure Monitor
  - Application Insights
shortDescription: Govern GitHub Copilot's BYOK access to private Foundry models (GPT + Claude) through APIM using an identity swap, deployed to South Central US with DataZoneStandard.
detailedDescription: Let developers use your own Azure AI Foundry models inside GitHub Copilot, Claude Code, Codex and OpenCode - using APIKeys or keyless with Entra-only - while a central Azure API Management gateway enforces per-user authorization, token limits, usage metering and no-bypass. Identity, not the network, makes the gateway non-bypassable. This variant of the ghcp-byok-foundry lab is pinned to the South Central US region and deploys OpenAI (gpt-6.1-terra/gpt-6.1-sol/gpt-6.2-sol/gpt-6.2-astra) and Azure-hosted Claude (Opus/Sonnet/Haiku 5.5) models, all available with the DataZoneStandard SKU in that region.
tags: []
authors:
  - Nathan Girard
---

# APIM ❤️ AI Foundry

## [girardhome-lab: GitHub Copilot BYOK → Foundry lab (South Central US, DataZoneStandard)](girardhome-lab.ipynb)

[![flow](../../images/ghcp-byok-foundry.gif)](girardhome-lab.ipynb)

For a shareable, developer-focused view of the gateway endpoints and their uses, see the [Developer API Map](diagrams/developer-api.md).

For an alternative, standalone Terraform deployment, see the [Terraform configuration](terraform/README.md).
To deploy individual APIs to an existing gateway, see the [API-only Terraform configurations](terraform/apis/README.md).

The lab also deploys **Microsoft-Decision-1.1** as `decision-1-1` with DataZoneStandard capacity 10. Send Decision API requests to `POST <gateway>/foundry/decision` with `"model": "decision-1-1"`; the gateway forwards them to the Foundry `systemone` endpoint. See the [Microsoft Decision API guide](https://learn.microsoft.com/azure/foundry/foundry-models/how-to/use-foundry-models-microsoft-decision) for the request schema. The endpoint uses the selected authentication mode and limits each caller to 60 requests per minute. Its token usage is not included in the LLM token limits, token metrics, or FinOps chargeback reports, because APIM's LLM token policies do not support the Decision API schema.

This is a **South Central US** variant of the [ghcp-byok-foundry](../ghcp-byok-foundry/README.md) lab: the Foundry resource is deployed to `southcentralus`, and every model is deployed with the **DataZoneStandard** SKU rather than GlobalStandard. Only models confirmed to be available for DataZoneStandard deployment in South Central US are used — see the [region availability for Foundry Models sold by Azure](https://learn.microsoft.com/azure/ai-foundry/openai/concepts/models-sold-directly-by-azure-region-availability) page for the current matrix before adding or changing a model. Alongside the OpenAI models (`gpt-6.1-terra`, `gpt-6.1-sol`, `gpt-6.2-sol`, `gpt-6.2-astra`), the lab also deploys **Claude Opus 5.5, Sonnet 5.5 and Haiku 5.5** — the **Hosted on Azure** (`model.version = "2"`) option, not Anthropic-hosted — on the same Foundry account. Claude answers on a different surface (the Anthropic **Messages API**, `/anthropic/v1/messages`), so it gets its own APIM API + backend (`claudeInferenceAPIModule` in [main.bicep](main.bicep)) wired with the SAME auth policy, managed-identity token swap and FinOps metering as the OpenAI models. Deploying Claude requires accepting Anthropic's Azure Marketplace commercial terms; every Claude request carries the `claude_organization_name` / `claude_country_code` / `claude_industry` attestation values set in the notebook's initialization cell.

Let developers use **your own Azure AI Foundry model inside GitHub Copilot** (keyless, Entra-only), with a central **Azure API Management** gateway enforcing four things that don't come together out of the box:

1. **Dual Authentication mode** - Entra-only auth, no API keys or ApiKey.
2. **Per-user authorization** - only members of an approved security group may use the model.
3. **Central governance** - per-developer token limits + usage metering for cost/audit.
4. **No bypass** - the model can only be reached through the gateway.

This lab builds on the great work by [@angangwa](https://github.com/angangwa) **Option A** from [copilot-byok-foundry-apim](https://github.com/angangwa/copilot-byok-foundry-apim). At the gateway, APIM authenticates the developer, asks **Microsoft Graph** whether they belong to the approved `*-users` group, applies a per-developer token limit and usage metric, then **discards the developer's token and substitutes its own managed-identity token** to call Foundry. Because the developer has no RBAC role on Foundry, a direct call bypassing the gateway is rejected (`401`) - **identity**, not the network, makes the gateway non-bypassable. No private networking is required, so the cheaper **Basic v2** APIM tier suffices.

### How it works

```mermaid
sequenceDiagram
    participant Dev as VS Code Copilot (BYOK)
    participant Entra as Entra ID
    participant APIM as APIM gateway (Basic v2 + MI)
    participant Graph as Microsoft Graph
    participant F as Foundry (GPT 6.1 / GPT 6.2 deployments)

    Dev->>Entra: sign in → token (aud=cognitiveservices)
    Entra-->>Dev: developer token (contains user's oid)
    Dev->>APIM: POST /foundry/openai/v1/chat/completions + Bearer(dev token)
    APIM->>APIM: 1) validate-azure-ad-token (tenant + audience) - else 401
    APIM->>Graph: 2) is oid a member of the approved group? (APIM MI token, cached 1h)
    Graph-->>APIM: yes / no - if no → 403
    APIM->>APIM: 3) per-user token limit + emit metric (keyed on oid) - else 429
    APIM->>F: 4) drop dev token, attach APIM MI token → forward
    F-->>APIM: chat completion (+ token usage)
    APIM-->>Dev: completion
    Dev-->>F: direct call (bypass) → 401 (dev has no role on Foundry)
```

### 🔑 Choosing the auth mode (`authType`)

The `auth_type` parameter in the notebook's initialization cell selects how callers authenticate - the rest of the lab (managed-identity swap, metering, FinOps reports and workbook) is identical either way:

- **`EntraID`** (default) - the keyless GitHub Copilot BYOK experience described above: developer Entra token → Graph group check → optional per-user token limit → MI swap, plus RFC 9728 metadata for discovery-capable clients. Deploys [entra-policy.xml](entra-policy.xml), disables the subscription requirement and disables bearer subscription-key recognition.
- **`ApiKey`** - callers present an **APIM subscription key** instead of an Entra token (a shared/service-key experience). No group check or discovery; the API requires a subscription and accepts the key as a bearer token. Deploys [apikey-policy.xml](apikey-policy.xml).

The per-caller 100,000 TPM limit is controlled by `tokenRateLimitEnabled` in
Bicep, or `token_rate_limit_enabled` in Terraform. It defaults to `true`. Set it
to `false` to disable throttling while retaining authorization, usage
metering, FinOps telemetry, and the managed-identity backend swap.

Both policies emit the **same** `copilot` token metrics and `copilot-finops` trace (dimensioned by `oid`, `developerName`, `model`) - in `ApiKey` mode the subscription **id** and **name** map onto `oid`/`developerName` - so the shared FinOps reports and Azure Monitor workbook work unchanged for either mode. In `ApiKey` mode the notebook automatically skips the Entra-only steps (group creation, Graph grant, token acquisition, discovery and bypass tests). The deployment configures API subscription settings for the selected mode.

### 📊 FinOps reports

Because the gateway meters every call by the developer's `oid`, `developerName` and `model` - and emits a `copilot-finops` trace that ties the router's *served* model back to the developer - Copilot → Foundry spend can be attributed to the **individual developer**. The lab surfaces this two ways, both driven by **real gateway traffic (no seeding)**:

- **In-notebook reports** - a per-developer chargeback report (token breakdown × estimated cost, with an editable price table) and a live-routing report (served model vs requested deployment, per developer) run inline via KQL.
- **Azure Monitor workbook** - a parameterized *Copilot FinOps - per-developer usage & cost* workbook (deployed by [main.bicep](main.bicep) from [workbook.json](workbook.json)) with executive summary, usage concentration (Pareto/leaderboard), model mix, live routing, chargeback and rate-limit governance. Adjust the **time range**, **price table** (USD per 1M tokens; cached input discounted) and **budget** at the top and everything recomputes live.

Cost is a token × price *estimate* that discounts cached input tokens (the gateway already emits a `Prompt Cached Tokens` metric - no policy change needed). Prices default to editable list-price placeholders; change them to your negotiated rates. Attribution needs no request/response body capture, so there's no PII in the logs.

**Future work: Decision usage in FinOps**

- [ ] Emit Decision input and output token metrics from successful responses, attributed to the caller and model.
- [ ] Update the notebook and workbook queries to include Decision usage and apply model-specific pricing.
- [ ] Update routing and governance reports to account for the Decision API's separate request limit and telemetry.

Decision usage remains excluded from the current token metrics and FinOps reports until this work is completed.

### 🔎 OAuth discovery (RFC 9728)

The gateway advertises **Protected Resource Metadata** for clients that support
discovery for this inference endpoint. This does not by itself establish that
a particular model provider supports OAuth discovery:

```mermaid
sequenceDiagram
    participant Client as Discovery-capable client
    participant APIM as APIM gateway
    participant Entra as Entra ID (authorization server)

    Client->>APIM: POST /foundry/openai/v1/chat/completions (no token)
    APIM-->>Client: 401 + WWW-Authenticate: Bearer …, resource_metadata="…/.well-known/oauth-protected-resource"
    Client->>APIM: GET /.well-known/oauth-protected-resource (anonymous)
    APIM-->>Client: 200 { resource, authorization_servers, scopes_supported }
    Client->>Entra: interactive OAuth + PKCE (aud = resource)
    Entra-->>Client: access token
    Client->>APIM: retry with Bearer token → 200
```

The 401 hint is added in [entra-policy.xml](entra-policy.xml)'s `on-error`; the anonymous metadata endpoint is an APIM API served at `/.well-known/oauth-protected-resource` from [prm-policy.xml](prm-policy.xml) (both wired by [main.bicep](main.bicep)).

The metadata's `resource` is `https://cognitiveservices.azure.com` (without a
trailing slash), matching the audience validated by the gateway.

### 🧩 Use it from OpenCode CLI

For an Entra-authenticated OpenAI-compatible model provider, see the
[OpenCode and APIM setup guide](opencode-entra-apim.md). OpenCode's documented
automatic OAuth discovery applies to remote MCP servers; do not assume the
inference provider automatically signs in or refreshes tokens from this metadata.

For both CLIs, lab-local OpenCode configuration, and a refreshing Claude Code
credential helper, see [OpenCode and Claude Code through APIM](clients/README.md).

### 🧩 Use it from GitHub Copilot CLI (BYOK)

[Copilot CLI](https://docs.github.com/en/copilot/how-tos/copilot-cli/customize-copilot/add-llm-models) supports BYOK via a `providers.json` file (`~/.copilot/providers.json`, or the path set in `COPILOT_PROVIDERS_CONFIG`). This lab's `AzureOpenAIV1` inference type exposes the unified `/openai/v1/chat/completions` surface, so the gateway is wire-compatible with the CLI's **`openai`** provider type (not its `azure` type, which targets the older deployment-path API shape).

- **`ApiKey` mode** works out of the box - the inference API has `subscriptionKeyParameterNames.bearer: 'enabled'` ([inference-api.bicep](../../modules/apim/v3/inference-api.bicep)), so the subscription key is accepted as a standard `Authorization: Bearer <key>` header, exactly what the CLI's `openai` provider sends. The notebook's [🧩 Use it from GitHub Copilot CLI](girardhome-lab.ipynb) cell generates a ready-to-use `providers.json` snippet from this deployment's outputs.
- **`EntraID` mode is not automatic for the CLI.** VS Code performs the full interactive Entra OAuth + PKCE flow and refreshes tokens for you; Copilot CLI's `providers.json` only accepts a static `bearerToken`, and Entra access tokens expire in ~60-90 minutes. Prefer `ApiKey` mode when targeting the CLI.

### 🧩 Use it from the Claude Code CLI

[Claude Code](https://code.claude.com/docs) talks to any Anthropic-Messages-API-compatible endpoint via two generic environment variables — `ANTHROPIC_BASE_URL` (the base URL; `/v1/messages` is appended automatically) and `ANTHROPIC_AUTH_TOKEN` (sent as a bearer token). Point both at the gateway's Claude path (`<gateway>/foundry/anthropic`) so Claude Code's traffic is metered, attributed and governed exactly like the OpenAI-compatible models — same policy, same FinOps workbook, same no-bypass guarantee.

- **`ApiKey` mode** works out of the box — the APIM subscription key doubles as the bearer token, same `bearer: 'enabled'` mechanism used by Copilot CLI above. The notebook's [🧩 Use it from the Claude Code CLI](girardhome-lab.ipynb) cell prints ready-to-export environment variables.
- **`EntraID` mode** can use the [Claude Code launcher and credential helper](clients/README.md#4-claude-code-foreground-launcher-with-a-credential-helper), which obtains current Cognitive Services tokens through Azure CLI. A static `ANTHROPIC_AUTH_TOKEN` export does not refresh automatically.

Select a deployed family with `claude --model claude-opus-5-5` (or `claude-sonnet-5-5` / `claude-haiku-5-5`).

### Prerequisites

- [Python 3.12 or later version](https://www.python.org/) installed
- [VS Code](https://code.visualstudio.com/) installed with the [Jupyter notebook extension](https://marketplace.visualstudio.com/items?itemName=ms-toolsai.jupyter) enabled
- [uv](https://docs.astral.sh/uv/) - run `uv sync` from the repo root to install dependencies
- [An Azure Subscription](https://azure.microsoft.com/free/) with [Contributor](https://learn.microsoft.com/en-us/azure/role-based-access-control/built-in-roles/privileged#contributor) + [RBAC Administrator](https://learn.microsoft.com/en-us/azure/role-based-access-control/built-in-roles/privileged#role-based-access-control-administrator) or [Owner](https://learn.microsoft.com/en-us/azure/role-based-access-control/built-in-roles/privileged#owner) roles
- **Microsoft Entra privileges** to create a security group and to grant an application permission (`GroupMember.Read.All`) with admin consent (e.g. *Privileged Role Administrator* / *Global Administrator*)
- [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) installed and [Signed into your Azure subscription](https://learn.microsoft.com/cli/azure/authenticate-azure-cli-interactively)
- Azure CLI extensions `application-insights` and `log-analytics` for the FinOps notebook queries. The dev container installs both; the latter is a preview extension. Outside the dev container, after `uv sync`, install them with `.venv/bin/az extension add --name application-insights --upgrade --allow-preview false --yes` and `.venv/bin/az extension add --name log-analytics --upgrade --allow-preview true --yes` from the repository root.

### 🚀 Get started

Proceed by opening the [Jupyter notebook](girardhome-lab.ipynb), and follow the steps provided.

The deployment cell compiles Bicep and submits the template as a JSON object with the Azure management SDK, avoiding the ARM request-size limit caused by Azure CLI template string serialization. It uses the active Azure CLI login and waits up to one hour; a timeout does not cancel the deployment, so check its Azure status before retrying. Review the Claude organization, country and industry attestation values before running the cell: provisioning Claude can accept Anthropic's Azure Marketplace commercial terms on your organization's behalf. Deployment validation does not guarantee model availability, quota, Marketplace eligibility or successful provisioning.

After deployment succeeds, rerun the outputs cell to obtain both gateway API base URLs, the Foundry account and endpoint, deployed model names and resource IDs, and the Entra discovery URL. The cell rejects stale or incomplete outputs and does not print subscription keys. The no-bypass test requires a separate identity without Foundry data-plane access; the deployer's own roles may allow direct access.

### 🧪 Repeatable endpoint tests

See [APIM endpoint tests](tests/README.md) for the standalone pytest suite.
Default runs validate helpers offline; deployed-endpoint tests require `--live`.
Streaming, bypass, isolated rate-limit checks, telemetry, and the experimental
Decision endpoint each require a separate opt-in flag. The suite does not deploy
resources or change gateway policies.

### 🔄 Import APIs into an existing gateway

See [APIM API migration](migration/README.md) to export individual APIs and
policies from a new APIM instance and import them into an existing APIM instance,
explicitly routing to your **existing Foundry backend**. The PowerShell/Azure CLI
workflow defaults to preview and includes backups, dependency mappings,
configuration verification, and guarded rollback.

### 🗑️ Clean up resources

When you're finished with the lab, you should remove all your deployed resources from Azure to avoid extra charges and keep your Azure subscription uncluttered.
Use the [clean-up-resources notebook](clean-up-resources.ipynb) for that.
