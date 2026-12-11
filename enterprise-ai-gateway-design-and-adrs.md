# Enterprise AI Gateway — Architecture Design and Decision Records

| Document attribute | Value |
|---|---|
| Status | Proposed design — pending architecture review |
| Version | 0.2 |
| Date | 2026-12-11 |
| Scope | Enterprise AI gateway, API contracts, identity, Foundry backends, backend pools, routing and governance |
| Primary platform | Azure API Management Standard v2 and Azure Foundry |
| Enterprise DNS domain | `fhlbtopeka.ai` |
| Canonical production gateway | `https://api.fhlbtopeka.ai` |

### Revision history

| Version | Date | Summary |
|---|---|---|
| 0.1 | 2026-12-10 | Initial consolidated gateway design and ADR-AI-001–024. |
| 0.2 | 2026-12-11 | Added Foundry backend and deployment naming, managed identities, model routing registry, circuit breaker isolation and pool-first routing with single-region initial membership; added ADR-AI-025–036. |

## 1. Purpose and scope

Establish a centralized, extensible enterprise AI access layer that separates consuming applications from AI providers, model deployments and infrastructure. The gateway provides consistent authentication, authorization, routing, observability, consumption controls and policy enforcement for AI-assisted development, general inference, chat, embeddings, MCP, retrieval-augmented generation (RAG), decision models, agents and future AI capabilities.

The gateway is a policy enforcement and mediation layer, not the primary application orchestration or AI execution runtime. Business logic, retrieval, ingestion, workflow state and tool execution belong in dedicated backend services.

### 1.1 Existing architectural decisions

The following are carried forward from the previously established decision summary. The original signed or approved ADR files were not available in this project context; confirm their exact titles, wording and status against the authoritative records.

| ID | Existing decision summary |
|---|---|
| ADR-AI-001 | Entra ID authentication by default for inference consumers; approved exceptions allowed. |
| ADR-AI-002 | Foundry direct access and key-based authentication disabled where supported; approved exceptions allowed. |
| ADR-AI-003 | Capability-oriented APIs for model access. |
| ADR-AI-004 | US Data Zone processing for proprietary source code. |
| ADR-AI-005 | Stateless inference by default; justified and approved stateful exceptions allowed. |

### 1.2 Design principles

- Use APIM as the mandatory enterprise inference access path, including backend orchestration and agent inference where technically supported. Document, approve and periodically review any exceptions.
- Preserve native model API and MCP wire contracts where required by consuming clients.
- Organize APIs by stable enterprise capability, not by Azure resource, region, model generation or client product.
- Use Azure Foundry as the primary inference platform while allowing approved additional providers.
- Require least privilege, explicit capability entitlements and workload-specific data access controls.
- Default to private ingress, private backend connectivity where supported, and minimal payload retention.
- Treat model selection, failover, processing geography, tool access and state as governance decisions, not merely routing preferences.
- Manage APIs, policy fragments, model mappings and backend configuration as code.
- Route stateless inference through stable logical backend pools from the initial deployment, even when a pool has only one member. Introduce additional Foundry regions only when justified by capacity, availability or recovery requirements.
- Separate frontend capability boundaries from backend destination, protocol and operational boundaries.

## 2. Logical architecture

```mermaid
flowchart TD
    C[Developers, users, applications, agents and automation]
    ID[Microsoft Entra ID]
    GW[Enterprise AI Gateway - Azure APIM Standard v2]
    C -->|Obtain access token| ID
    ID -->|Token| C
    C -->|HTTPS and authorized requests| GW
    GW --> INF[Coding, chat, models and embeddings]
    GW --> MCP[MCP servers and tools]
    GW --> K[Knowledge and document services]
    GW --> A[Agent runtime]
    GW --> D[Decision and workflow services]
    INF --> ROUTE[Authorized model routing registry]
    ROUTE --> POOL[Logical backend pools - one member each initially]
    POOL --> BE[Protocol-specific APIM backend entities]
    BE --> F[Primary Azure Foundry resource - single region]
    POOL -.-> BE2[Future compatible regional backend]
    BE2 -.-> F2[Future secondary Foundry resource]
    MCP --> SYS[Enterprise APIs and systems]
    K --> SEARCH[Search indexes and authorized knowledge stores]
    A -->|Downstream inference and tool calls| GW
    K -->|Downstream embeddings and inference| GW
    D -->|Downstream inference when required| GW
    GW -.-> OBS[Azure Monitor, Log Analytics and cost reporting]
    CAT[API Center and source-controlled capability registry] -.-> GW
```

Place APIM in the connectivity subscription of the Azure landing zone. Place Foundry in the centralized AI subscription/spoke, with other AI services deployed in approved workload or shared-services environments. Use private endpoints, outbound VNet integration and DNS resolution as supported by each selected service and tier. Azure Front Door is reserved for approved future public-facing access; it is not required for the initial private gateway.

## 3. DNS and environment strategy

`fhlbtopeka.ai` is the registered enterprise AI domain. The following names are proposed reservations, not assertions that DNS records or services have already been deployed.

| DNS name | Purpose | Deployment intent |
|---|---|---|
| `fhlbtopeka.ai` | Enterprise AI landing page | Optional |
| `api.fhlbtopeka.ai` | Production AI gateway | Initial |
| `api-dev.fhlbtopeka.ai` | Development AI gateway | Initial / as needed |
| `api-test.fhlbtopeka.ai` | Test AI gateway | As needed |
| `chat.fhlbtopeka.ai` | Enterprise chat user interface | Future / as needed |
| `portal.fhlbtopeka.ai` | AI capability catalog and developer portal | Future / as needed |
| `status.fhlbtopeka.ai` | AI service status | Future / as needed |

Use identical API paths across environments. Consumers select environments by hostname rather than inserting environment names into API paths.

Recommend separate production and non-production APIM instances; whether development and test share an instance and whether the AI gateway shares an existing enterprise APIM deployment remain open decisions. Hostnames alone do not establish security, capacity or change isolation.

### 3.1 DNS and ingress

- Use split-horizon DNS as needed so enterprise clients resolve the gateway custom hostname to the private endpoint or approved private ingress path.
- Maintain publicly resolvable custom-domain records and domain validation where required by APIM Standard v2. Public DNS resolution does not itself authorize public network access.
- Validate current tier-specific custom-domain, certificate, private endpoint and public-network-access requirements before implementing records or disabling public ingress.
- Establish certificate issuance, renewal, ownership and expiration monitoring; preserve the gateway hostname during TLS and routing.
- Disable direct public ingress where supported and validate from both internal and external test clients.
- Reserve any external-facing gateway as a separately approved security boundary; do not publish internal APIs by default.

## 4. Endpoint contract and naming standard

### 4.1 URI conventions

```text
https://api.fhlbtopeka.ai/{capability}/{protocol}/{version}/{operation}
https://api.fhlbtopeka.ai/{capability}/{version}/{resource-or-operation}
https://api.fhlbtopeka.ai/mcp/{server-id}
```

The first pattern serves native provider-compatible APIs; the second serves enterprise-managed APIs; the third serves individually addressable MCP servers. `openai` and `anthropic` identify wire contracts, not necessarily the actual hosting provider. A native `/v1` denotes the upstream protocol contract; it is not an independent enterprise major-version promise. Use APIM revisions for nonbreaking changes and separate enterprise API versions for breaking enterprise-managed contracts.

Use lowercase hyphen-delimited API identifiers and resource identifiers, stable noun-based capability namespaces, documented HTTP methods and protocol-compatible errors. Do not expose environment, region, backend resource or deployment names in production paths. Preserve protocol-defined operation spellings such as `count_tokens` and `chat/completions`.

### 4.2 Capability registry

| Namespace | Purpose | Suggested phase |
|---|---|---|
| `/coding` | AI-assisted software development | 1 |
| `/models` | General-purpose programmatic model inference | 1 |
| `/mcp` | Remote MCP servers and tools | 1 |
| `/chat` | Conversational AI | 2 |
| `/knowledge` | Enterprise retrieval, search and grounded answers (RAG) | 2 |
| `/embeddings` | Shared vector generation | 2 |
| `/agents` | Agent execution and agent-to-model inference | 3 |
| `/decisions` | Business decision, prediction and scoring services | 3 |
| `/documents` | Document extraction and analysis | 3 |
| `/images` | Image generation and analysis | 4 |
| `/audio` | Audio and speech processing | 4 |
| `/multimodal` | Cross-modality services, if distinct contracts are needed | Reserved |
| `/safety` | Content safety and policy evaluation services | 4 |
| `/evaluations` | AI model and application quality assessment | 4 |
| `/workflows` | Multi-stage AI business processes | Reserved |
| `/catalog` | Authorized model and capability discovery | 2–4 |

**Reconciliation of prior proposals:** use `/knowledge` as the canonical namespace because RAG is an implementation technique; `/rag` remains a possible compatibility alias only if an existing consumer requires it. Use the shorter `/mcp/{server-id}` as the canonical MCP transport URL; rewrite to the backend's actual `/mcp` path where needed. Do not deploy competing aliases automatically. Preserve native chat contracts instead of inventing `/chat/v1/completions` unless an enterprise chat abstraction is explicitly required. These are proposed refinements, pending approval.

## 5. Endpoint registry

All examples are relative to `https://api.fhlbtopeka.ai`. These are design contracts and not verified deployed operations. Publish only operations supported by the backend, client and applicable policies.

### 5.1 Coding, chat and general inference

| Method | Path | Purpose |
|---|---|---|
| POST | `/coding/openai/v1/responses` | Codex and compatible clients |
| POST | `/coding/openai/v1/chat/completions` | Compatible coding clients |
| GET | `/coding/openai/v1/models` | Authorized model discovery |
| POST | `/coding/anthropic/v1/messages` | Claude Code and Anthropic clients |
| POST | `/coding/anthropic/v1/messages/count_tokens` | Token estimation, if supported |
| GET | `/coding/anthropic/v1/models` | Authorized model discovery, if needed and supported |
| POST | `/chat/openai/v1/chat/completions` | Conversational chat clients |
| POST | `/chat/openai/v1/responses` | Responses-compatible chat clients |
| GET | `/chat/openai/v1/models` | Authorized chat models |
| POST | `/chat/anthropic/v1/messages` | Native Anthropic conversational inference |
| GET | `/chat/anthropic/v1/models` | Authorized model discovery, if supported |
| POST | `/models/openai/v1/responses` | General inference |
| POST | `/models/openai/v1/chat/completions` | General compatible inference |
| GET | `/models/openai/v1/models` | Authorized model discovery |
| POST | `/models/anthropic/v1/messages` | General native Anthropic inference |
| GET | `/models/anthropic/v1/models` | Authorized model discovery, if supported |

Proposed client base URLs:

| Client | Base URL | Validation requirement |
|---|---|---|
| Codex | `https://api.fhlbtopeka.ai/coding/openai/v1` | Responses API, streaming, tool calls, token refresh, recognized model IDs and client-specific URL construction |
| Claude Code | `https://api.fhlbtopeka.ai/coding/anthropic` | Native Messages paths, headers, token refresh, streaming, model naming and count-token behavior |
| OpenAI-compatible chat client | `https://api.fhlbtopeka.ai/chat/openai/v1` | Chat or Responses contract supported by the client |

Do not silently translate or downgrade Responses, Messages or Chat Completions features. Gate unified protocol translation behind explicit compatibility testing. Coding-specific policies must enforce approved proprietary-code processing geography, model allowlists, retention controls, token limits and tool restrictions. Access to `/models` or `/chat` must not become a way to bypass coding restrictions: authorize clients and models by capability and enforce data-classification rules in the consumer and gateway governance process.

### 5.2 Embeddings

| Method | Path | Purpose |
|---|---|---|
| POST | `/embeddings/openai/v1/embeddings` | Text vector generation |
| GET | `/embeddings/openai/v1/models` | Approved embedding models |
| POST | `/embeddings/v1/images` | Future enterprise image embeddings |
| POST | `/embeddings/v1/multimodal` | Future multimodal embeddings |

Pin embedding model versions, dimensions and preprocessing settings to the consuming index. Changes may require parallel index creation and re-ingestion before migration. Do not automatically fail over to an embedding model with an incompatible vector space.

### 5.3 MCP servers

Each MCP server has a separate API identity, endpoint, authorization boundary and backend. Use Streamable HTTP where supported; implement the HTTP methods, headers, session handling, protocol negotiation, OAuth discovery and streaming behavior required by the actual MCP contract.

| Canonical transport URL | Candidate integration |
|---|---|
| `/mcp/azure-devops` | Work items, repositories and pipelines |
| `/mcp/github` | Repositories, issues and pull requests |
| `/mcp/azure-inventory` | Read-only cloud inventory |
| `/mcp/azure-management` | Approved resource modifications |
| `/mcp/microsoft-learn` | Documentation lookup |
| `/mcp/rapid7` | Vulnerability management |
| `/mcp/crowdstrike` | Endpoint security |
| `/mcp/security-investigation` | Read-only investigation workflows |
| `/mcp/security-response` | Approved response actions |
| `/mcp/service-desk` | Service management |
| `/mcp/enterprise-architecture` | Architecture standards |
| `/mcp/enterprise-knowledge` | Authorized knowledge retrieval |
| `/mcp/drawio` | Diagramming tools |

These are candidate integrations; native remote MCP server availability is not assumed. APIM may proxy an existing MCP server or expose selected REST operations as tools where supported. A custom adapter may be necessary. MCP URLs may be rewritten to backend-specific transport paths. Do not add an enterprise URL major version solely to mirror MCP protocol-version negotiation.

Enforce server-level, tool-level and resource-level authorization. Separate read and write servers when their privilege boundaries differ. Treat tool results as untrusted content and enforce action approval in the execution service for high-impact operations. Preserve originating user authorization with delegated credentials or supported on-behalf-of flows; use explicitly scoped workload identities for autonomous agents. Never use a privileged shared backend identity as a substitute for the caller's permissions.

### 5.4 Knowledge and RAG

| Method | Path | Purpose |
|---|---|---|
| GET | `/knowledge/v1/corpora` | Discover authorized knowledge collections |
| GET | `/knowledge/v1/corpora/{corpus-id}` | Corpus metadata |
| POST | `/knowledge/v1/search` | Search across approved collections |
| POST | `/knowledge/v1/retrieve` | Retrieve authorized source material |
| POST | `/knowledge/v1/answer` | Generate a grounded answer with citations |
| POST | `/knowledge/v1/rerank` | Rerank retrieved results |
| POST | `/knowledge/v1/ingestion-jobs` | Submit ingestion job |
| GET | `/knowledge/v1/ingestion-jobs/{job-id}` | Ingestion status |

Example grounded-answer request:

```json
{
  "query": "What are the enterprise requirements for privileged access?",
  "corpora": ["security-policies", "enterprise-standards"],
  "max_results": 10,
  "include_citations": true
}
```

Use a dedicated orchestration backend to validate corpus and document authorization, generate query embeddings through APIM, retrieve security-filtered results, assemble context and generate an answer through APIM. Return source references and indicate insufficient evidence instead of fabricating answers. Isolate ingestion privileges from retrieval privileges. Define retention, deletion, indexing and document-level access-control propagation. A hybrid shared/workload-managed RAG approach is recommended but not yet approved.

### 5.5 Agents

| Method | Path | Purpose |
|---|---|---|
| GET | `/agents/v1` | Discover authorized agents |
| POST | `/agents/v1/{agent-id}/invoke` | Bounded synchronous invocation |
| POST | `/agents/v1/{agent-id}/runs` | Start asynchronous execution |
| GET | `/agents/v1/{agent-id}/runs/{run-id}` | Run status |
| POST | `/agents/v1/{agent-id}/runs/{run-id}/cancel` | Cancel a run |
| POST | `/agents/v1/{agent-id}/runs/{run-id}/approve` | Authorized approval checkpoint |
| POST | `/agents/inference/openai/v1/responses` | Agent-to-model inference |
| POST | `/agents/inference/openai/v1/chat/completions` | Compatible agent inference |
| POST | `/agents/inference/anthropic/v1/messages` | Native Anthropic agent inference |

Separate agent invocation from agent-to-model inference. Registered agents use individually attributable workload identities and least-privilege tool access. Set budgets for tokens, steps, duration, concurrency and tool invocations. An asynchronous run should return a durable run identifier and status URL (for example, HTTP 202 with Location); enforce idempotency, authorization, cancellation, retention and approval in the runtime.

Foundry Agent Service and custom runtimes are candidates. Validate that the selected managed runtime can use the gateway for inference and tools in the required network and authentication configuration. If it cannot, document an explicit exception or select a compliant runtime. Persisted run state, approval checkpoints and conversation state require approval under ADR-AI-005.

### 5.6 Decisions

| Method | Path | Purpose |
|---|---|---|
| GET | `/decisions/v1/models` | Discover approved decision services |
| POST | `/decisions/v1/{model-id}/evaluate` | Structured evaluation |
| POST | `/decisions/v1/{model-id}/classify` | Classification |
| POST | `/decisions/v1/{model-id}/score` | Scoring |
| POST | `/decisions/v1/{model-id}/predict` | Prediction |
| POST | `/decisions/v1/cyber-risk/assess` | Illustrative risk assessment |

Expose validated business contracts rather than arbitrary prompts. A decision model may use ML, LLMs, deterministic rules or combinations. Example response:

```json
{
  "decision_id": "dec-103849",
  "recommendation": "prioritize-remediation",
  "risk_score": 87,
  "risk_level": "high",
  "reason_codes": ["INTERNET_EXPOSED", "KNOWN_EXPLOIT", "CRITICAL_BUSINESS_ASSET"],
  "model_version": "2.1",
  "requires_human_review": true
}
```

Require appropriate model validation, documented limitations, version pinning, traceability, explanation or reason codes, human review, change approval and reproducibility where technically feasible. Define downstream accountability for decisions with material business impact. A decision's required audit record is separate from general gateway prompt logging and must follow approved retention controls.

### 5.7 Documents, catalog and future capabilities

| Method | Path | Purpose |
|---|---|---|
| POST | `/documents/v1/extract` | Extract document content |
| POST | `/documents/v1/analyze` | Document analysis |
| POST | `/documents/v1/jobs` | Asynchronous document processing |
| GET | `/documents/v1/jobs/{job-id}` | Job status |
| GET | `/catalog/v1/capabilities` | Authorized service discovery |
| GET | `/catalog/v1/models` | Model registry view |
| GET | `/catalog/v1/agents` | Agent registry view |
| GET | `/catalog/v1/mcp-servers` | MCP server registry view |
| GET | `/catalog/v1/knowledge-corpora` | Knowledge registry view |
| GET | `/catalog/v1/decision-models` | Decision model registry view |

Reserve `/images`, `/audio`, `/multimodal`, `/safety`, `/evaluations` and `/workflows` until specific contracts are approved. Where native SDKs require a protocol-specific URL, expose that contract under the appropriate capability namespace. Apply file size, type, malware-scanning and storage controls to document workflows; use asynchronous processing for large jobs.

## 6. Model abstraction, routing and lifecycle

Model IDs are supplied in the native request body rather than incorporated into DNS names. Maintain an authoritative registry in source control that maps consumer-facing IDs to approved deployment identifiers and policies.

| Proposed alias | Purpose | Lifecycle |
|---|---|---|
| `coding-openai-standard` | Routine development using the OpenAI contract | Floating, controlled |
| `coding-openai-advanced` | Advanced OpenAI-compatible coding | Floating, controlled |
| `coding-anthropic-standard` | Routine Anthropic-compatible coding | Floating, controlled |
| `coding-anthropic-advanced` | Advanced Anthropic-compatible coding | Floating, controlled |
| `chat-fast` | Low-latency conversational inference | Floating, controlled |
| `chat-standard` | General enterprise chat | Floating, controlled |
| `chat-advanced` | Complex conversational analysis | Floating, controlled |
| `reasoning-advanced` | Complex reasoning | Floating, controlled |
| `embedding-standard-v1` | Approved text embedding space | Pinned |
| `agent-standard` | General agent inference | Floating, controlled |
| `agent-advanced` | Advanced agent inference | Floating, controlled |
| `document-analysis` | Document reasoning | Controlled or pinned by use case |

Where native clients require provider model IDs, expose approved specific identifiers with explicit mappings. Aliases are illustrative, not assertions of model deployment or client compatibility. Floating does not mean uncontrolled; changes require testing and approval appropriate to the use case. Pin models for validated decisions, embeddings and workflows that require behavioral stability.

Registry fields: alias, protocol, capability, provider, backend pool ID, deployment identifier, exact provider model/version, deployment SKU, approved data classification, processing geography, retention and state rules, tool/streaming support, lifecycle status, token limits, approved failover targets and service owner. Validate the approved mapping before selecting a pool and rewriting any model identifier. See Section 7.4–7.11 for the backend design.

Failover is permitted only to explicitly approved compatible deployments meeting the same governance requirements. Do not automatically retry non-idempotent agent/tool operations or replay a partially delivered stream. For provider outages or quota exhaustion, fail closed rather than route proprietary data to an unapproved geography or model. Use circuit breakers and bounded retries as supported. Select a logical backend pool for stateless inference even when there is only one eligible backend; use direct routing only for documented exceptions such as project-scoped or stateful services.

## 7. APIM resource and policy organization

### 7.1 API definitions

| APIM API identifier | URL suffix |
|---|---|
| `ai-coding-openai-v1` | `coding/openai/v1` |
| `ai-coding-anthropic-v1` | `coding/anthropic/v1` |
| `ai-chat-openai-v1` | `chat/openai/v1` |
| `ai-chat-anthropic-v1` | `chat/anthropic/v1` |
| `ai-models-openai-v1` | `models/openai/v1` |
| `ai-models-anthropic-v1` | `models/anthropic/v1` |
| `ai-embeddings-openai-v1` | `embeddings/openai/v1` |
| `ai-knowledge-v1` | `knowledge/v1` |
| `ai-agents-v1` | `agents/v1` |
| `ai-agents-inference-openai-v1` | `agents/inference/openai/v1` |
| `ai-agents-inference-anthropic-v1` | `agents/inference/anthropic/v1` |
| `ai-decisions-v1` | `decisions/v1` |
| `ai-documents-v1` | `documents/v1` |
| `ai-catalog-v1` | `catalog/v1` |
| `ai-mcp-{server-id}` | `mcp/{server-id}` |

Use separate API objects when protocol contracts, ownership, authorization or change lifecycles differ. Ensure operation routing and wildcard patterns do not overlap unintentionally. For MCP, test whether the APIM import or generated-server feature imposes an additional path segment and adapt the external contract accordingly.

### 7.2 Products and entitlements

| Product ID | Typical capabilities; explicit grants still required |
|---|---|
| `ai-developer` | Coding, approved models, embeddings, selected MCP |
| `ai-productivity` | Chat, knowledge, approved document analysis |
| `ai-application` | Models, embeddings, knowledge, documents |
| `ai-agent-runtime` | Agent inference, authorized MCP and knowledge |
| `ai-decision-services` | Approved decision APIs |
| `ai-knowledge-services` | Retrieval, search and approved ingestion |
| `ai-tool-integration` | Approved MCP services |
| `ai-security` | Authorized security analysis and investigation |
| `ai-restricted` | Explicitly approved restricted use cases |
| `ai-experimental` | Non-production experiments |
| `ai-administration` | Evaluations and approved administrative functions |

Products provide API packaging and optional subscription-related policy grouping. When subscription keys are not required, do not assume product membership or product-scope policies provide authorization. Enforce identity and entitlements at API/operation scope (with global policy inheritance where appropriate). Validate anonymous/no-subscription access paths. Keep subscription credentials disabled by default unless an exception is approved.

### 7.3 Reusable policy fragments

| Proposed fragment | Responsibility |
|---|---|
| `ai-validate-entra-token` | Token issuer, tenant, audience and signature |
| `ai-validate-entitlement` | Delegated scopes, app roles, client and resource constraints |
| `ai-correlation-context` | Correlation and trace context |
| `ai-model-allowlist` | Authorized model ID and feature checks |
| `ai-model-routing` | Approved alias-to-backend mapping |
| `ai-token-quota` | Identity-based token limits and budgets |
| `ai-token-metrics` | Usage metrics where supported |
| `ai-stateless-enforcement` | Supported request and retention settings |
| `ai-data-residency` | Approved backend geography and data handling |
| `ai-content-safety` | Use-case-specific content safeguards |
| `ai-mcp-authorization` | Server/tool constraints where feasible |
| `ai-backend-authentication` | Approved backend authentication |
| `ai-cost-attribution` | Principal, application and cost-center mapping |
| `ai-error-handling` | Protocol-compatible errors and redaction |

These are custom fragment identifiers, not built-in policy names. Evaluate native APIM policies such as `validate-azure-ad-token`, `authentication-managed-identity`, `llm-token-limit` and relevant metric policies against current tier and protocol support. Preserve inherited baseline policies. Avoid full-body buffering and transformations on streaming paths; test the actual protocol and policy combinations. Put complex authorization, DLP, business logic and tool checks in appropriate backend services rather than relying on APIM alone.

### 7.4 Foundry backend architecture and initial topology

The frontend is capability-oriented; APIM backend entities are organized by destination, native protocol, identity and operational boundary. A backend pool is a stable logical route, not a physical resource or a processing-geography enforcement mechanism. The model routing registry selects an approved pool and deployment after authorization.

The initial production deployment uses **one Foundry resource in one Azure region, three inference backend entities, seven logical pools with one member each, and two backend managed identities**. These counts are a proposed starting inventory, not platform minima. South Central US (`scus`) is an illustrative initial region; use the actual deployed region and approved model availability. East US 2 (`eus2`) is an illustrative future option, not a deployment commitment. Production and non-production remain isolated; the count refers to production only.

```mermaid
flowchart TD
    C[api.fhlbtopeka.ai - capability APIs] --> R[Authorization and model routing registry]
    R --> P1[OpenAI coding standard and advanced pools]
    R --> P2[Anthropic coding standard and advanced pools]
    R --> P3[OpenAI chat and reasoning pools]
    R --> P4[Pinned embedding pool]
    P1 --> O[OpenAI v1 backend]
    P3 --> O
    P2 --> A[Anthropic v1 backend]
    P4 --> E[OpenAI v1 embedding backend]
    O --> F[Primary Foundry resource - single region]
    A --> F
    E --> F
    P1 -.-> X[Future compatible regional backend]
    X -.-> F2[Future Foundry resource]
```

The optional future regional path is shown for one pool only; expand each pool independently. Neither secondary resources nor multi-region APIM are required initially. The initial single-region design accepts a regional/backend availability limitation; a second Foundry resource does not independently protect against APIM outages.

| Proposed Foundry resource | Intent |
|---|---|
| `fdy-ai-prod-scus-01` | Initial production resource |
| `fdy-ai-dev-scus-01` | Development, as needed |
| `fdy-ai-test-scus-01` | Test/validation, as needed |
| `fdy-ai-prod-eus2-01` | Future secondary production resource only if justified |
| `fdy-ai-restricted-prod-scus-01` | Optional dedicated restricted resource |

Share resources across capabilities where practical. Use additional resources for actual security/RBAC boundaries, isolated quotas or provisioned capacity, distinct data-handling requirements, billing boundaries or resilience. APIM backend objects and pools alone do not create independent Foundry quotas or RBAC isolation.

### 7.5 Backend and pool naming standards

Individual inference backend ID:

```text
be-ai-{platform}-{environment}-{region}-{instance}-{protocol}[-{routing-group}]
```

Logical inference backend pool ID:

```text
bp-ai-{environment}-{protocol}-{model-group}-{processing-zone}
```

Project-scoped backend ID:

```text
be-ai-fdy-{environment}-{region}-{instance}-prj-{project}
```

Use lowercase hyphen-delimited names, a two-digit instance identifier, stable region abbreviations and an internal target of no more than 64 characters (validate the actual APIM identifier constraints). Pool names intentionally omit physical region and resource instance. A processing-zone suffix describes required deployment processing geography, not the region hosting the Azure resource.

| Component | Proposed values |
|---|---|
| Platform | `fdy` Foundry; `ais` AI Search; `aml` Machine Learning; `func` Functions; `aca` Container Apps; `aks` Kubernetes; `ext` external; `onprem` on-premises |
| Environment | `prod`, `dev`, `test` |
| Resource region | `scus`, `eus2`, or approved enterprise abbreviation |
| Protocol | `openai-v1`, `anthropic-v1`; pool shorthand `openai`, `anthropic` |
| Processing zone | `usdz`, `eudz`, `global`, `regional`, `onprem` (only where approved) |
| Routing group | Optional `embedding`, `coding`, `chat` or another documented circuit breaker boundary |

For non-inference backends, use the service/contract identifier in place of the protocol suffix. Examples: `be-ai-aca-prod-scus-01-knowledge-v1`, `be-ai-aml-prod-scus-01-risk-v1`, `be-ai-ext-prod-global-01-ado-mcp`, `be-ai-func-prod-scus-01-documents-v1`, `be-ai-aca-prod-scus-01-agents-v1`. External MCP targets and adapters require independent onboarding and validation.

### 7.6 Initial backend entity inventory and configuration

| APIM backend ID | Native runtime URL (illustrative) | Identity |
|---|---|---|
| `be-ai-fdy-prod-scus-01-openai-v1` | `https://fdy-ai-prod-scus-01.services.ai.azure.com/openai/v1` | `id-apim-ai-prod-openai` |
| `be-ai-fdy-prod-scus-01-anthropic-v1` | `https://fdy-ai-prod-scus-01.services.ai.azure.com/anthropic/v1` | `id-apim-ai-prod-anthropic` |
| `be-ai-fdy-prod-scus-01-openai-v1-embedding` | Same OpenAI v1 base URL | `id-apim-ai-prod-openai` |

The embedding entity is a recommended separate circuit breaker boundary. Additional logical entities can share a runtime URL to isolate breaker state when justified. Verify each actual endpoint against the Foundry deployment's advertised API and authentication contract; do not assume every model supports all operations or the illustrated hostname.

| Backend setting | Baseline |
|---|---|
| Type | Single/custom HTTP backend using HTTPS runtime URL |
| TLS | Certificate chain and hostname validation enabled |
| Connectivity | Private endpoints and APIM outbound VNet integration/private DNS where supported |
| Authentication | User-assigned managed identity by default; policy or backend credential configuration as supported |
| API keys | None by default; approved exceptions only |
| URL path | Native API base path; append only the operation path |
| Circuit breaker | Configured per individual backend entity; see Section 7.9 |
| Session affinity | Off for stateless inference |

Project-specific backends, e.g. `be-ai-fdy-prod-scus-01-prj-agents`, may use a project endpoint such as `https://fdy-ai-prod-scus-01.services.ai.azure.com/api/projects/agents` when required by the actual Foundry API. Validate project/agent permissions and state semantics separately; do not automatically pool stateful project operations across resources.

### 7.7 Pool-first routing and initial pool membership

Establish every approved stateless inference route against a stable backend pool from the beginning. APIM supports a pool with one or more backend members (see Microsoft backend documentation in Section 13). Do not create placeholder regional resources or pool members. The seven proposed pools below all initially route to the same primary Foundry resource, but only approved model deployments are eligible through the routing registry.

| Logical backend pool ID | Initial single member |
|---|---|
| `bp-ai-prod-openai-coding-standard-usdz` | `be-ai-fdy-prod-scus-01-openai-v1` |
| `bp-ai-prod-openai-coding-advanced-usdz` | `be-ai-fdy-prod-scus-01-openai-v1` |
| `bp-ai-prod-anthropic-coding-standard-usdz` | `be-ai-fdy-prod-scus-01-anthropic-v1` |
| `bp-ai-prod-anthropic-coding-advanced-usdz` | `be-ai-fdy-prod-scus-01-anthropic-v1` |
| `bp-ai-prod-openai-chat-standard-usdz` | `be-ai-fdy-prod-scus-01-openai-v1` |
| `bp-ai-prod-openai-reasoning-usdz` | `be-ai-fdy-prod-scus-01-openai-v1` |
| `bp-ai-prod-openai-embedding-v1-usdz` | `be-ai-fdy-prod-scus-01-openai-v1-embedding` |

Each initial member uses priority 1 and weight 1, with 100% of eligible traffic directed to that member. Disable session affinity. A single physical backend can be referenced by multiple pools; its breaker state is shared by those routes. The above pools are representative approved model groups; add further pools when other approved aliases require distinct routing boundaries, or reuse a compatible existing pool explicitly. Do not activate routes until the actual deployment, SKU, geography and contract are validated. In particular, a `usdz` name is not proof that a given Anthropic or OpenAI deployment is available in that geography.

| Future mode | Primary member | Secondary member | Behavior |
|---|---|---|---|
| Single region (initial) | Priority 1, weight 1 | None | All eligible traffic to primary |
| Active/passive | Priority 1, weight 1 | Priority 2, weight 1 | Secondary eligible when primary circuit is open/unavailable under pool routing rules |
| Active/active | Priority 1, weight 1 | Priority 1, weight 1 | Approximate equal request distribution |
| Weighted capacity | Priority 1, weight 3 | Priority 1, weight 1 | Approximate 75/25 request distribution |

Add a secondary backend only after validating endpoint contract, model/deployment identifier, exact version where pinned, processing zone, retention, feature support, context window, streaming, identity, network connectivity and capacity. For embeddings require the same embedding space, not just the same dimensions. Native pools forward the same request model identifier to all members; use matching deployment names or a separately validated routing/translation design. Do not automatically fail over between incompatible providers or deployment classes.

Adding a compatible region normally changes only backend entities, RBAC/network configuration and pool membership, not frontend URLs or pool IDs. Priority failover is driven by breaker eligibility; it does not guarantee replay of a failed request or end-to-end disaster recovery. Weights are approximate request shares, not token or cost shares.

Illustrative pool selection after model and consumer authorization:

```xml
<set-backend-service backend-id="bp-ai-prod-openai-coding-advanced-usdz" />
```

Illustrative Bicep for a one-member pool (validate the selected ARM API version and deployment in non-production):

```bicep
param apimName string

resource apim 'Microsoft.ApiManagement/service@2024-05-01' existing = {
  name: apimName
}

resource primaryBackend 'Microsoft.ApiManagement/service/backends@2024-05-01' existing = {
  parent: apim
  name: 'be-ai-fdy-prod-scus-01-openai-v1'
}

resource backendPool 'Microsoft.ApiManagement/service/backends@2024-05-01' = {
  parent: apim
  name: 'bp-ai-prod-openai-coding-advanced-usdz'
  properties: {
    description: 'Advanced coding inference - US Data Zone'
    type: 'Pool'
    pool: {
      services: [
        {
          id: primaryBackend.id
          priority: 1
          weight: 1
        }
      ]
    }
  }
}
```

### 7.8 Model deployment naming and route registry

Proposed Foundry deployment convention: `{provider}-{model}-{enterprise-revision}-{deployment-type}-{zone}`. Use `v1`, `v2` for controlled enterprise revisions; record exact underlying provider model ID and version independently. Example SKU abbreviations: `std` regional standard, `gs` global standard, `dzs` Data Zone Standard, `pt` regional provisioned, `gpt` global provisioned, `dzpt` Data Zone Provisioned. Record the actual Azure SKU in the registry rather than deriving it from a name. The sample names below are placeholders for validated deployments and do not assert model/SKU availability.

| Consumer alias | Foundry deployment name (illustrative) | Pool ID |
|---|---|---|
| `coding-openai-standard` | `openai-gpt-standard-v1-dzs-us` | `bp-ai-prod-openai-coding-standard-usdz` |
| `coding-openai-advanced` | `openai-gpt-advanced-v1-dzs-us` | `bp-ai-prod-openai-coding-advanced-usdz` |
| `coding-anthropic-standard` | `anthropic-claude-sonnet-v1-dzs-us` | `bp-ai-prod-anthropic-coding-standard-usdz` |
| `coding-anthropic-advanced` | `anthropic-claude-opus-v1-dzs-us` | `bp-ai-prod-anthropic-coding-advanced-usdz` |
| `chat-standard` | `openai-gpt-standard-v1-dzs-us` | `bp-ai-prod-openai-chat-standard-usdz` |
| `reasoning-advanced` | `openai-gpt-reasoning-v1-dzs-us` | `bp-ai-prod-openai-reasoning-usdz` |
| `embedding-standard-v1` | `openai-embed-large-v1-dzs-us` | `bp-ai-prod-openai-embedding-v1-usdz` |

Other aliases listed in Section 6 are reserved until explicitly mapped and approved. Identical model deployments across regions should use the same deployment identifier for native pool compatibility. Model-specific client IDs may also be mapped when required by native SDKs.

Example enterprise configuration (not a native APIM schema):

```yaml
schemaVersion: "1.0"
environment: prod
models:
  coding-openai-advanced:
    provider: openai
    protocol: openai-v1
    deployment:
      name: openai-gpt-advanced-v1-dzs-us
      providerModelId: REPLACE_WITH_APPROVED_MODEL
      providerModelVersion: REPLACE_WITH_APPROVED_VERSION
      type: DataZoneStandard
      processingZone: US
    routing:
      backendId: bp-ai-prod-openai-coding-advanced-usdz
      crossProviderFailover: false
    authorization:
      capabilities: [coding]
      requiredPermission: AI.Coding.Invoke
    operations: [responses]
    governance:
      persistentStateAllowed: false
      semanticCachingAllowed: false
      payloadLoggingAllowed: false
    lifecycle:
      status: pending-validation
      versionPolicy: controlled-upgrade
```

The deployment pipeline must reject unresolved placeholders, unauthorized routes and incompatible pool members. Resolve aliases from trusted configuration, not caller-supplied backend identifiers. Rewrite the authorized model ID where needed, preserve streaming and provider response/error contracts, and fail closed on unknown or unauthorized routes.

### 7.9 Circuit breakers, throttling and retries

| Setting | Proposed initial tuning |
|---|---|
| Failure codes | `429`, `500–599`, subject to validation of shared throttling behavior |
| Failure count | 3 |
| Evaluation interval | 30 seconds |
| Default trip duration | 30 seconds |
| Accept Retry-After | Enabled where supported |
| Automatic retry | At most one additional attempt when safe and within the overall deadline |
| Partial streaming response | Never retry after delivery begins |

These are proposed tuning values, not vendor defaults. APIM breaker state is per backend entity and approximate across distributed gateway instances; validate the currently supported rule configuration. With one pool member, opening its breaker makes that route unavailable until recovery; there is no regional failover. A model-specific 429 can affect other pools sharing the same entity. Monitor that blast radius and split high-volume coding or business-critical routes into distinct backend entities if necessary (e.g. `be-ai-fdy-prod-scus-01-openai-v1-coding`). The embedding entity is separated initially for this reason. Separate entities do not create independent provider quotas. Use consumer quotas independently; do not count gateway-generated entitlement errors or consumer rate limit responses as provider outages. Do not retry non-idempotent agent/tool/decision operations or replay partial streams. Validate Retry-After, total timeout, duplicate billing risk and retry behavior before enabling retries.

### 7.10 API-to-backend mapping and URL composition

| Frontend API families | Backend contract / routing |
|---|---|
| `/coding/openai/v1`, `/chat/openai/v1`, `/models/openai/v1`, `/agents/inference/openai/v1` | Authorized OpenAI-compatible pool selected by model registry |
| `/coding/anthropic/v1`, `/chat/anthropic/v1`, `/models/anthropic/v1`, `/agents/inference/anthropic/v1` | Authorized native Anthropic pool selected by model registry |
| `/embeddings/openai/v1` | Pinned embedding pool |
| `/agents/v1` | Approved project-specific backend or custom agent runtime |
| `/knowledge/v1`, `/documents/v1`, `/decisions/v1` | Dedicated orchestration or decision service backends; downstream inference via approved pools |
| `/mcp/{server-id}` | Individually approved MCP server or adapter |

For `https://api.fhlbtopeka.ai/coding/openai/v1/responses`, the APIM API suffix is `coding/openai/v1`, operation template is `/responses`, and the selected backend base path is `/openai/v1`. The resulting backend request is `https://fdy-ai-prod-scus-01.services.ai.azure.com/openai/v1/responses`. For Anthropic, append `/messages` to the `/anthropic/v1` base. Use explicit `rewrite-uri` only when required to align the frontend operation with the native backend path. Validate no duplicated version/path segments or dropped required query parameters. Model discovery must expose only authorized models; do not blindly proxy an unrestricted upstream catalog.

### 7.11 Infrastructure-as-code organization

```text
enterprise-ai-gateway/
  architecture/
    enterprise-ai-gateway-design-and-adrs.md
    adrs/
  config/
    dev/     # backends.yaml, backend-pools.yaml, models.yaml
    test/    # backends.yaml, backend-pools.yaml, models.yaml
    prod/    # backends.yaml, backend-pools.yaml, models.yaml
  infrastructure/
    main.bicep
    modules/ # backends, pools, identities, RBAC, named values
  apis/      # capability-oriented API definitions
  policies/fragments/
  tests/     # Bruno, identity, routing, failover, compatibility
```

Validate every model route and pool member in CI; reject cross-environment routing, unapproved geographies, unsupported protocols, absent deployments and unapproved state/retention differences. Treat adding a region or changing weights as a reviewed configuration change with rollback and post-deployment tests. Keep credentials out of configuration. The Bicep/XML/YAML examples in this document are design illustrations, not tested deployment artifacts.

## 8. Identity and authorization

Register a separate enterprise AI gateway resource application per security environment. Illustrative production Application ID URI: `api://<production-gateway-app-client-id>` (the actual generated application ID is required); a custom URI under a verified domain may be considered if permitted by Entra configuration.

| Permission | Purpose |
|---|---|
| `AI.Coding.Invoke` | Coding inference |
| `AI.Chat.Invoke` | Conversational inference |
| `AI.Models.Invoke` | General inference |
| `AI.Embeddings.Invoke` | Embeddings |
| `AI.Knowledge.Read` | Knowledge retrieval |
| `AI.Knowledge.Ingest` | Ingestion |
| `AI.MCP.Read` | Read-only tool access |
| `AI.MCP.Write` | Approved modifying tools |
| `AI.Agents.Invoke` | Agent execution |
| `AI.Agents.Inference` | Agent-to-model requests |
| `AI.Decisions.Invoke` | Decision services |
| `AI.Documents.Analyze` | Document processing |
| `AI.Restricted.Invoke` | Restricted capabilities |

Use delegated scopes plus user entitlement checks for interactive callers and application roles for workload identities. Sensitive resources require more granular authorization than a broad capability role. Validate tenant, issuer, audience, expiration, token type, client application, principal and relevant `scp` or `roles` claims. Default-deny unauthorized requests and prevent cross-environment token reuse.

| Consumer | Preferred identity |
|---|---|
| Codex / Claude Code | Entra delegated token via supported credential helper or approved broker |
| Native desktop / web app | MSAL-based delegated SSO |
| Azure Functions / Azure workloads | Managed identity |
| Azure DevOps / GitHub Actions | Workload identity federation, where supported |
| Foundry agents / custom agents | Scoped managed or workload identity |
| Legacy clients | Approved, rotated credential exception |

APIM obtains a separate backend access token using its managed identity where supported and appropriate. For user-scoped enterprise data or actions, preserve caller authorization through supported delegated/on-behalf-of flows or an authorization-aware backend. Do not forward gateway-audience tokens to unrelated backend audiences. Validate client-specific OAuth discovery, refresh and header behavior before production use, including MCP clients.

### 8.1 Foundry backend identities and RBAC

Use two production user-assigned managed identities initially, `id-apim-ai-prod-openai` and `id-apim-ai-prod-anthropic`. Reuse the OpenAI identity for the embedding backend unless a separate permission boundary is necessary. Attach these identities to the production APIM instance and grant only approved inference permissions on the relevant Foundry resource(s). Optional identities: `id-apim-ai-prod-restricted`, `id-apim-ai-prod-agents`, `id-apim-ai-dev-inference`, `id-apim-ai-test-inference`. Separate environments and restricted resources must have appropriate independent role assignments.

| Backend surface | Candidate token resource / audience | Candidate RBAC baseline (verify) |
|---|---|---|
| Azure OpenAI API | `https://cognitiveservices.azure.com` | Cognitive Services OpenAI User |
| Foundry Models v1 | `https://ai.azure.com` or endpoint-documented audience | Cognitive Services User or validated least-privilege inference role |
| Native Anthropic Messages | `https://ai.azure.com` or endpoint-documented audience | Appropriate Foundry inference role |
| Foundry project/agent APIs | Endpoint-documented audience | Project/agent-scoped permissions |

The exact audience and role depend on the deployed API surface, not merely the protocol name. Validate real token acquisition and inference for each endpoint before enabling production traffic. In an APIM `authentication-managed-identity` policy, use the documented resource audience without `/.default` and the selected user-assigned identity client ID when required. Ensure the original consumer Authorization header is replaced only after successful gateway authorization; do not pass gateway-audience tokens downstream. Separate protocol identities scoped to the same Foundry resource may still have overlapping access to models. Enforce model allowlists at the gateway and use dedicated Foundry resources where a hard RBAC boundary is required.

## 9. Governance and observability

| Control | Coding | Chat / models | Knowledge | MCP | Decisions | Agents |
|---|---|---|---|---|---|---|
| Entra ID | Required | Required | Required | Required | Required | Required |
| Model allowlist | Required | Required | Required for inference | N/A for tool-only | Required as applicable | Required |
| Processing geography | US Data Zone for proprietary code | By data classification | By data classification | By system/data | By data classification | By data classification |
| Stateless default | Yes | Yes | Yes for inference | Protocol/session specific | Yes for inference | Yes for inference; run state by exception |
| Rate limits | Yes | Yes | Yes | Yes | Yes | Yes |
| Token quotas | Yes | Yes | Yes for inference | N/A for tool-only | As applicable | Yes |
| Semantic cache | Off | Off by default | Off by default | Off | Off | Off |
| Tool/resource authorization | As applicable | As applicable | Corpus/document ACLs | Required | As applicable | Required |
| Human approval | High-risk actions | High-risk actions | Ingestion as needed | High-risk writes | Risk-based | Risk-based |
| Version pinning | Risk-based | Risk-based | Embedding model | Protocol-compatible | Required for validated decisions | Risk-based |

Stateless inference is not a guarantee of zero provider retention. Validate abuse monitoring, provider-side storage, logging, hosted tools and model-specific retention settings separately. Disable persistent response storage where supported and consistent with ADR-AI-005. Enable caching only after isolation across identities, tenants, corpus permissions and model versions has been demonstrated.

Capture metadata: request ID, timestamp, Entra principal and client IDs, capability, operation, requested alias, resolved backend/model/version, processing-geography classification, token usage where supported, estimated cost, latency, status, policy outcomes, retries, agent/run IDs and MCP server/tool identifiers. Preserve correlation across downstream gateway calls; avoid counting the same inference twice in aggregate reporting.

Do not log full prompts, code, document text, model responses, access tokens or sensitive tool parameters by default. Define approved exceptions, redaction, retention, RBAC and audit requirements. Use Azure Monitor/Log Analytics and an authoritative pricing mapping for cost estimation; reconcile with provider billing. Evaluate missing or partial token metrics for streaming, cancellations and nonstandard providers.

## 10. Implementation and validation roadmap

| Phase | Deliverables | Exit criteria |
|---|---|---|
| 0 — Foundation | DNS, certificates, private ingress, Entra registrations, managed identities, IaC, baseline policies, initial Foundry resource, backend entities and single-member pools | Private connectivity, TLS, identity, pool routing and deny-by-default tests pass |
| 1 — Core services | `/coding`, `/models`, `/mcp` | Codex, Claude Code, native model streaming and first approved MCP integrations work with correct authorization |
| 2 — Shared services | `/chat`, `/knowledge`, `/embeddings`, initial `/catalog` | Model entitlements, knowledge ACLs, index pinning and telemetry validated |
| 3 — Advanced services | `/agents`, `/decisions`, `/documents` | Downstream gateway routing, state exceptions, human approvals and model validation proven |
| 4 — Expansion | `/images`, `/audio`, `/safety`, `/evaluations`, optional `/workflows` | New contracts independently reviewed and onboarded |
| 5 — Optional regional/capacity expansion | Secondary Foundry resource, compatible deployments, additional backend entities and approved pool membership updates | Regional eligibility, failover, capacity, breaker isolation and rollback tests pass without changing client contracts |

### 10.1 Required acceptance tests

- DNS/TLS: correct internal resolution, certificate chain, renewal plan, private/public access behavior and environment isolation.
- Identity: missing/expired/incorrect audience or tenant tokens rejected; scopes/roles, client restrictions and user/workload identity boundaries enforced; no-subscription requests cannot bypass policy.
- Native protocols: client URL composition, request/response schemas, model IDs, streaming, tool calls, error responses, credential refresh and unsupported feature behavior.
- Routing: unauthorized model denied; allowed alias resolved; geography and data handling constraints enforced; unapproved failover rejected.
- MCP: initialization, protocol negotiation, supported HTTP methods, authorization discovery where required, session and streaming handling, read/write separation and tool-level permission enforcement.
- Knowledge: unauthorized corpus/document retrieval denied; citations and source permission changes reflected; embedding incompatibilities blocked.
- Agents: downstream inference and tool calls traceable; run ownership, budget limits, cancellation, approval and idempotency validated.
- Decisions: pinned version, structured validation, human-review workflow and approved audit records demonstrated.
- Observability: correlation, usage attribution, failure metrics and redaction tested; sensitive prompts and credentials absent from default logs.
- Resilience: throttling, provider outages, timeouts, streaming interruption and retry safety tested; no bypass of data-residency or authorization requirements.
- Pool-first routing: one-member pools deploy and route successfully; pool references are stable; validate the actual outbound operation path and authorized deployment name; unknown models and unavailable approved capacity fail closed.
- Backend authentication: verify user-assigned identities, endpoint-specific token audiences, least-privilege role assignments, private connectivity and absence of direct/key-based inference access where supported.
- Isolation: demonstrate shared breaker impact and independent embedding breaker behavior; confirm production cannot select non-production backends and pool names alone cannot bypass geography validation.
- Future regional expansion gate: before adding any member, validate equivalent model/version, deployment ID, features, data handling, RBAC and network path; exercise priority/weight behavior and safe retry/rollback. Multi-region tests are deferred until secondary infrastructure exists.

## 11. Architecture decision records

All ADRs below are **Proposed**. ADR-AI-006–024 were drafted on 2026-12-10; ADR-AI-025–036 and the pool-first routing refinements were drafted on 2026-12-11. They are not approved policy until reviewed and accepted by the organization's designated architecture and governance authorities. IDs 006–015 follow the most recent DNS-focused proposal; IDs 016–024 extend it to cover the broader design without reusing the older draft's conflicting numbering. Confirm available IDs against the authoritative ADR registry before adoption.

### ADR-AI-006 — Enterprise AI DNS namespace

- **Status:** Proposed
- **Context:** AI capabilities need an enterprise-owned namespace that is independent of individual Azure resources. The domain `fhlbtopeka.ai` is registered.
- **Decision:** Designate `fhlbtopeka.ai` as the authoritative enterprise AI service namespace. Reserve separate hostnames for gateways, user interfaces and supporting services.
- **Alternatives:** Existing internal/external enterprise domains; vendor-assigned Azure hostnames.
- **Consequences:** Stable branding and portability; requires domain stewardship, DNS governance and certificate lifecycle management.
- **Acceptance:** DNS owner and service inventory assigned; hostname reservation convention approved.

### ADR-AI-007 — Canonical production gateway hostname

- **Status:** Proposed
- **Context:** Consumers require a stable programmatic access endpoint regardless of backend changes.
- **Decision:** Use `https://api.fhlbtopeka.ai` as the canonical production gateway. All capability APIs use this host unless a separately approved security boundary requires another hostname.
- **Alternatives:** Dedicated host per capability; raw APIM service hostname.
- **Consequences:** Fewer certificates and DNS records, consistent client configuration; gateway capacity and blast radius require management.
- **Acceptance:** Custom hostname, TLS and routing validated on the selected APIM tier.

### ADR-AI-008 — Capability-oriented endpoint organization

- **Status:** Proposed
- **Context:** Provider- or model-specific endpoint naming leads to coupling and frequent migrations.
- **Decision:** Extend ADR-AI-003 with the namespace registry in Section 4. Use stable capabilities and separate protocol contracts. Adopt `/knowledge` for RAG and `/mcp/{server-id}` for MCP, subject to compatibility validation.
- **Alternatives:** Model-first, client-first or provider-first routing.
- **Consequences:** Enables policy separation and backend portability, but may duplicate native contracts across capabilities. Shared policy fragments mitigate duplication.
- **Acceptance:** Registry and naming rules approved; API routing and authorization tested across capabilities.

### ADR-AI-009 — Native protocol preservation

- **Status:** Proposed
- **Context:** Codex, Claude Code, native SDKs and MCP clients rely on distinct protocol behavior.
- **Decision:** Preserve native OpenAI Responses/Chat Completions, Anthropic Messages and MCP contracts where required. Allow translation only as a tested, explicitly approved compatibility layer.
- **Alternatives:** Normalize all traffic into one custom schema; expose only a generic proxy.
- **Consequences:** Better feature compatibility; requires multiple API definitions, client regression tests and protocol-specific policies.
- **Acceptance:** Native client compatibility, streaming, errors and tool use validated.

### ADR-AI-010 — Model abstraction and lifecycle

- **Status:** Proposed
- **Context:** Model deployments change more frequently than enterprise API contracts.
- **Decision:** Maintain approved aliases and explicit provider model IDs where needed. Control floating alias changes; pin versions for embeddings and validated decision services. Map requests to a source-controlled model registry.
- **Alternatives:** Expose raw deployment names; alias-only without client compatibility consideration.
- **Consequences:** Reduces client reconfiguration; requires mapping, lifecycle review and model capability testing.
- **Acceptance:** Model allowlists, alias mapping, change process and pinning validated.

### ADR-AI-011 — Environment separation

- **Status:** Proposed
- **Context:** Production inference requires controlled change, security and capacity isolation.
- **Decision:** Use `api-dev.fhlbtopeka.ai`, `api-test.fhlbtopeka.ai` and `api.fhlbtopeka.ai` with equivalent paths and separate production/non-production identities. Recommend separate production and non-production APIM instances; dev/test physical isolation remains to be decided.
- **Alternatives:** Shared APIM for all environments; environment in URL path; separate APIM per environment.
- **Consequences:** Clear environment selection; separate instances increase cost but reduce shared failure and change risk.
- **Acceptance:** Physical isolation choice approved; environment token and backend isolation tested.

### ADR-AI-012 — API versioning and compatibility

- **Status:** Proposed
- **Context:** Enterprise APIs evolve independently of native provider protocols.
- **Decision:** Version enterprise-owned breaking contracts explicitly (e.g., `/knowledge/v1`); use APIM revisions for appropriate nonbreaking changes. Preserve upstream protocol version segments and MCP negotiation.
- **Alternatives:** Unversioned contracts; universal version prefix irrespective of upstream protocol.
- **Consequences:** Parallel compatibility and predictable upgrades; requires deprecation and migration ownership.
- **Acceptance:** Version, revision, deprecation and consumer-notification procedures approved.

### ADR-AI-013 — Private ingress by default

- **Status:** Proposed
- **Context:** The initial gateway serves internal enterprise workloads; registration of a public domain does not justify public access.
- **Decision:** Use private ingress and private backend connectivity where supported. Maintain public DNS/validation records as required by APIM and approve any external access separately.
- **Alternatives:** Public endpoint with token authentication alone; private-only custom DNS without verifying tier support.
- **Consequences:** Reduced exposure; requires private DNS, routing, certificate validation and client network access planning.
- **Acceptance:** Confirm APIM tier behavior, private connectivity and external deny tests.

### ADR-AI-014 — MCP server and tool governance

- **Status:** Proposed
- **Context:** MCP can expose enterprise data and privileged actions to AI clients.
- **Decision:** Individually address MCP servers; independently authorize servers, tools and resources. Separate privilege domains where appropriate and require human approval for high-risk actions. Preserve native transport and OAuth behavior.
- **Alternatives:** One unrestricted aggregated MCP server; shared privileged backend credentials.
- **Consequences:** Improved containment and auditability; increases onboarding and delegated-auth complexity.
- **Acceptance:** Read/write privilege and caller-resource authorization tests pass; approved tools inventoried.

### ADR-AI-015 — Gateway and orchestration separation

- **Status:** Proposed
- **Context:** Complex AI applications require business logic, state, retries and long-running execution.
- **Decision:** APIM provides access enforcement and routing. Dedicated services implement knowledge orchestration, document processing, agent runs, business decisions and workflows. Downstream inference routes through APIM unless an exception is approved.
- **Alternatives:** Implement workflows primarily in APIM policies; allow arbitrary direct inference from backend services.
- **Consequences:** Cleaner ownership and resilience; requires backend services and trace propagation.
- **Acceptance:** Orchestration boundaries documented and downstream inference routing verified.

### ADR-AI-016 — Consumer identity and authorization

- **Status:** Proposed
- **Context:** ADR-AI-001 establishes Entra ID authentication but capability and resource entitlements require a specific enforcement model.
- **Decision:** Use separate environment resource applications, delegated scopes and application roles, with API/operation-level authorization and least privilege. Use APIM products for packaging, not sole authorization; validate keyless paths. Preserve user authorization for downstream data and actions.
- **Alternatives:** Shared API keys; product membership alone; one broad inference role.
- **Consequences:** Better attribution and least privilege; requires token integration, entitlement management and exception handling.
- **Acceptance:** User, workload, cross-environment, missing-role and subscription-free negative tests pass.

### ADR-AI-017 — Enterprise knowledge service architecture

- **Status:** Proposed
- **Context:** RAG applications need governed retrieval and shared embedding capabilities without bypassing corpus permissions.
- **Decision:** Expose `/knowledge` and `/embeddings` as separate service families. Recommend shared enterprise knowledge services plus approved workload-managed RAG implementations; enforce document-level authorization and downstream inference through APIM.
- **Alternatives:** Centralized-only RAG; unrestricted workload-managed RAG.
- **Consequences:** Reuse with workload flexibility; requires corpus governance, ingestion controls and embedding lifecycle management.
- **Acceptance:** Hybrid versus centralized ownership approved; retrieval and embedding controls tested.

### ADR-AI-018 — Agent identity and downstream enforcement

- **Status:** Proposed
- **Context:** Agent invocation and subsequent model/tool requests represent different trust boundaries.
- **Decision:** Separate agent execution from agent inference. Require attributable workload identities, scoped tools, execution budgets, human approval where necessary and mandatory downstream gateway routing where supported. Govern persisted state under ADR-AI-005.
- **Alternatives:** Unrestricted agent identity; direct model access; managed-runtime-only or custom-runtime-only architecture.
- **Consequences:** Stronger control and traceability; some managed runtimes may require an explicit exception or replacement.
- **Acceptance:** Runtime compatibility, downstream routing, budget and approval tests pass.

### ADR-AI-019 — Decision service contracts and governance

- **Status:** Proposed
- **Context:** Business decisions have higher validation and audit requirements than general conversational inference.
- **Decision:** Expose structured decision APIs with validated inputs/outputs, version pinning, traceability, reason codes and risk-based human oversight. Permit LLM, ML and deterministic rules implementations subject to approval.
- **Alternatives:** Free-form prompts as decision interfaces; LLM-only services.
- **Consequences:** Improves repeatability and accountability; requires model validation, governance and retention controls.
- **Acceptance:** Scope of decision services approved; validation and human-review requirements documented.

### ADR-AI-020 — AI observability and cost attribution

- **Status:** Proposed
- **Context:** Enterprise AI adoption requires operational, security and consumption visibility without unnecessary sensitive payload retention.
- **Decision:** Capture identity, capability, model/backend, policy outcomes, usage, latency and correlation metadata. Do not log full prompts/responses or secrets by default. Attribute consumption to applications, users or agents as supported.
- **Alternatives:** Full payload logging; provider billing only; no per-consumer metrics.
- **Consequences:** Improved governance and cost reporting; requires metric validation, access controls and billing reconciliation.
- **Acceptance:** Redaction, streaming metrics, audit and cost attribution validated.

### ADR-AI-021 — Routing, resilience and failover

- **Status:** Proposed
- **Context:** Availability must not override protocol, residency or retention requirements.
- **Decision:** Route stateless inference only to approved model/deployment mappings through logical backend pools (ADR-AI-036). Start with one member per pool in a single region. Restrict future failover to compatible, equally governed targets; prohibit unsafe replay and fail closed when no compliant backend is available.
- **Alternatives:** Unrestricted cheapest/available model routing; no failover.
- **Consequences:** Protects data and contract integrity; availability may be reduced when compliant capacity is exhausted.
- **Acceptance:** Single-member pool, circuit breaker, throttling and retry safety tests pass initially; multi-region failover tests are required before adding secondary members.

### ADR-AI-022 — State, retention and caching enforcement

- **Status:** Proposed
- **Context:** ADR-AI-005 establishes a stateless default, but agent runs and provider retention vary by service.
- **Decision:** Enforce supported no-store settings, review provider retention independently, disable semantic caching by default, and approve scoped stateful exceptions with retention, ownership and access controls.
- **Alternatives:** Persistent state and caching by default; assume stateless means zero retention.
- **Consequences:** Reduced unintended retention and cross-user leakage; some capabilities require explicit exceptions or alternate runtimes.
- **Acceptance:** State, retention, cache isolation and deletion controls documented and validated.

### ADR-AI-023 — APIM governance configuration as code

- **Status:** Proposed
- **Context:** Repeated policies and manual configuration increase drift and bypass risk.
- **Decision:** Maintain APIs, operation contracts, policy fragments, backend definitions, model mappings and entitlements as governed configuration in source control. Apply reviewed deployment pipelines and regression checks.
- **Alternatives:** Manual portal configuration; per-API policy duplication.
- **Consequences:** Better traceability and repeatability; requires pipeline controls and deployment testing.
- **Acceptance:** Repository ownership, review requirements and deployment rollback demonstrated.

### ADR-AI-024 — Capability discovery and onboarding

- **Status:** Proposed
- **Context:** Consumers and administrators need a reliable inventory of approved AI capabilities and contracts.
- **Decision:** Maintain a source-controlled registry and authorized `/catalog` discovery endpoints; integrate with Azure API Center where practical. Require security, compatibility, owner and lifecycle review before publication.
- **Alternatives:** Informal documentation; unrestricted public model listing.
- **Consequences:** Consistent discovery and inventory; requires synchronization, ownership and authorization.
- **Acceptance:** Registry schema, onboarding template and authorization-filtered discovery approved.

### ADR-AI-025 — Backend entity organization

- **Status:** Proposed
- **Context:** Capability APIs often share the same Foundry endpoints; duplicating all backend configuration per API creates drift.
- **Decision:** Organize individual backend entities by destination, native protocol, authentication and operational boundary. Reuse them across capability APIs through approved pool mappings.
- **Alternatives:** Backend per frontend API; one generic backend across all protocols.
- **Consequences:** Less duplication and consistent endpoint management; shared circuit breaker blast radius must be understood.
- **Acceptance:** Backend inventory and API-to-pool mappings reviewed; native operation paths validated.

### ADR-AI-026 — Backend naming standard

- **Status:** Proposed
- **Context:** Resource-specific and logical routing objects must be distinguishable across environments.
- **Decision:** Use `be-ai-{platform}-{environment}-{region}-{instance}-{protocol}[-{routing-group}]` for inference backend entities and `bp-ai-{environment}-{protocol}-{model-group}-{processing-zone}` for pools; use project or service suffixes for applicable other contracts.
- **Alternatives:** Arbitrary names; regional names for logical pools.
- **Consequences:** Predictable inventory and stable regional-independent pool IDs; naming does not establish actual residency.
- **Acceptance:** IaC validates naming and identifier length; registry records actual destination and processing geography.

### ADR-AI-027 — Foundry resource organization

- **Status:** Proposed
- **Context:** Resource proliferation increases cost and administration, while some workloads need strong isolation.
- **Decision:** Start production with one approved Foundry resource in one region. Share across capabilities where practical; introduce additional regional or dedicated resources only for justified capacity, resilience, data handling or security requirements.
- **Alternatives:** Resource per capability; immediate multi-region deployment.
- **Consequences:** Simplifies initial deployment; regional outage and shared capacity risks remain until separately mitigated.
- **Acceptance:** Initial region, quotas, deployments and isolation reviewed; future expansion criteria documented.

### ADR-AI-028 — Backend authentication

- **Status:** Proposed
- **Context:** Backend secrets and shared credentials increase operational and security risk.
- **Decision:** Use managed identities by default for Foundry access, with user-assigned protocol-specific identities initially and dedicated identities where stronger boundaries are justified. Validate actual endpoint audience and minimum role. Document exceptions to keyless access.
- **Alternatives:** System-assigned identity for all routes; API keys by default.
- **Consequences:** Improved credential lifecycle and attribution; separate identities on one resource may have overlapping model permissions.
- **Acceptance:** Backend authentication, RBAC, token replacement and exception controls validated.

### ADR-AI-029 — Backend pool membership

- **Status:** Proposed (revised 2026-12-11)
- **Context:** Pool routing must preserve inference compatibility and governance; additional regions are not initially required.
- **Decision:** Pools shall contain only approved compatible destinations. A pool may initially contain one backend entity, priority 1, weight 1. Additional members require validation of deployment ID/version, protocol, features, processing geography, data handling, capacity, authentication and network connectivity. Embedding pools require equivalent embedding space.
- **Alternatives:** Require two or more regions immediately; pool all resources regardless of model compatibility.
- **Consequences:** Future capacity and resilience expansion without changing pool IDs; single-member pools do not provide failover and shared member breaker state may affect multiple pools.
- **Acceptance:** Initial single-member pool test passes; membership checks and regional expansion gate are enforced.

### ADR-AI-030 — Foundry deployment naming

- **Status:** Proposed
- **Context:** Native pools forward the same deployment identifier to members, while consumers need stable model aliases.
- **Decision:** Standardize deployment identifiers using `{provider}-{model}-{enterprise-revision}-{deployment-type}-{zone}`; record exact provider version and actual SKU. Use matching deployment identifiers on equivalent pool members or an explicitly validated translation design.
- **Alternatives:** Region-specific deployment names for all models; expose raw deployment names directly to consumers.
- **Consequences:** Consistent routing and controlled upgrades; naming and version metadata require maintenance.
- **Acceptance:** Registry and deployment inventory match; equivalent pool members verified.

### ADR-AI-031 — Model routing registry

- **Status:** Proposed
- **Context:** Alias-to-model/backend mappings need repeatable review and change control.
- **Decision:** Maintain source-controlled mappings from authorized consumer model IDs to exact deployments and logical pools, including operations, entitlements, lifecycle, data handling and feature constraints. Generate or deploy reviewed APIM routing configuration from the registry.
- **Alternatives:** Hard-coded per-API manual mappings; caller-selected backend IDs.
- **Consequences:** Predictable model onboarding and migration; registry validation and synchronization are necessary.
- **Acceptance:** CI rejects invalid, unauthorized and cross-environment mappings; unknown models fail closed.

### ADR-AI-032 — Circuit breaker isolation

- **Status:** Proposed
- **Context:** A shared backend breaker can interrupt unrelated models and pools when a single deployment throttles.
- **Decision:** Start with separate OpenAI, Anthropic and embedding backend entities. Introduce additional routing-group entities when critical workload or throttling isolation requires it. Apply tuned breaker rules and bounded safe retries.
- **Alternatives:** One breaker for all inference; backend entity per model from day one.
- **Consequences:** Reduced embedding disruption; shared coding/chat breaker risk remains, and additional entities do not create quota isolation.
- **Acceptance:** Shared and isolated breaker behavior tested; no unsafe streaming retry or unapproved failover.

### ADR-AI-033 — Project-level backend access

- **Status:** Proposed
- **Context:** Foundry agents and project-scoped operations may require different endpoint paths, identity and state boundaries.
- **Decision:** Define project-specific backend entities when the native contract requires them. Keep stateful/project-bound routing deterministic unless a compatible state-sharing design is validated and approved.
- **Alternatives:** Route all project services via generic inference pools.
- **Consequences:** Preserves project isolation and state integrity; extra backend configuration may be necessary.
- **Acceptance:** Project endpoint, RBAC, state and downstream gateway compliance validated.

### ADR-AI-034 — Backend environment isolation

- **Status:** Proposed
- **Context:** Production inference must not inadvertently access experimental models or non-production data.
- **Decision:** Isolate production and non-production backend routes, resources, identities and registry configuration. Validate environment-specific pool membership through IaC and policy tests.
- **Alternatives:** Shared cross-environment backend pools and identities.
- **Consequences:** Reduced cross-environment exposure; additional configuration and resources where required.
- **Acceptance:** Cross-environment token and routing attempts fail; production resource permissions reviewed.

### ADR-AI-035 — Backend URL configuration

- **Status:** Proposed
- **Context:** Native client contracts require correct operation paths and versions.
- **Decision:** Define native API base paths in backend entities, append operation-relative paths, and rewrite only where necessary. Preserve provider-compatible headers, query parameters, streaming and errors.
- **Alternatives:** Root-only backend URLs with per-operation rewrites; universal protocol conversion.
- **Consequences:** Reduced routing complexity; endpoint-specific testing remains required.
- **Acceptance:** Outbound paths, model identifiers and protocol behavior validated for each supported client.

### ADR-AI-036 — Pool-first backend routing

- **Status:** Proposed (2026-12-11)
- **Context:** Initial deployment is single-region, but future capacity or resilience needs may justify an additional Foundry region. Direct backend references would unnecessarily couple routing policy to physical resources.
- **Decision:** All stateless model inference routes shall target logical backend pools from initial deployment. Initially configure each approved pool with one backend member in the primary region. Introduce additional compatible members through reviewed configuration when needed, without changing consumer URLs or pool identifiers. Exceptions for stateful or project-specific deterministic routing require documented approval.
- **Alternatives:** Route directly to individual backends initially and refactor later; deploy multi-region immediately.
- **Consequences:** Stable routing abstraction and independent future expansion of model groups; additional APIM configuration objects, membership governance and no initial regional redundancy.
- **Acceptance:** Seven proposed initial pools (or actual approved model-group inventory) route correctly to single members; future member addition is verified without changing the client contract or stable pool reference. Regional failover testing is required before enabling it.

## 12. Open decisions and implementation dependencies

| Decision / dependency | Proposed direction | Status |
|---|---|---|
| Dedicated versus shared enterprise APIM | Dedicated AI APIM preferred; evaluate cost, isolation and existing shared-services design | Open |
| Environment isolation | Separate production/non-production; decide dev/test sharing | Open |
| Model selection | Managed aliases plus approved specific model IDs | Open |
| RAG ownership | Hybrid shared and workload-managed services | Open |
| Agent runtime | Foundry plus approved custom runtimes | Open |
| Decision model scope | LLM, traditional ML and deterministic rules | Open |
| RAG namespace | `/knowledge` canonical; `/rag` reserved only for approved compatibility | Proposed reconciliation |
| MCP endpoint shape | `/mcp/{server-id}` canonical; confirm APIM routing and client discovery | Proposed reconciliation |
| Initial production region | One region; South Central US illustrative, confirm actual region/model availability and quota | Single-region direction established; region not verified |
| Secondary Foundry region | Deferred until required; East US 2 illustrative, no initial deployment | Future decision |
| Initial backend inventory | Three entities, seven single-member pools, two user-assigned identities; adjust to actual model inventory | Proposed |
| Backend pool and deployment compatibility | Validate actual SKUs, processing zone, deployment IDs and native endpoint support | Not tested |
| Breaker thresholds and retry behavior | Proposed tuning; assess shared breaker blast radius and safe retry behavior | Not tested |
| Backend token audience and RBAC | Confirm each actual Foundry API contract and least-privilege role | Not tested |
| Actual DNS and network setup | Validate public DNS, private resolution, custom TLS and ingress behavior | Not tested |
| Client and model compatibility | Validate installed versions of Codex, Claude Code, MCP clients and deployed models | Not tested |
| ADR IDs and approval history | Reconcile with authoritative existing ADR records | Not verified |

## 13. Reference documentation and verification

Use current Microsoft, OpenAI, Anthropic and MCP documentation during implementation. The following are documentation entry points, not evidence of tested deployment or current feature availability. Preview capabilities must be reviewed before use in production.

- Azure API Management: https://learn.microsoft.com/azure/api-management/
- Azure APIM AI gateway: https://learn.microsoft.com/azure/api-management/ai-gateway-capabilities
- Azure APIM policies: https://learn.microsoft.com/azure/api-management/api-management-policies
- APIM backend entities, circuit breakers and load-balanced pools: https://learn.microsoft.com/azure/api-management/backends
- APIM set-backend-service policy: https://learn.microsoft.com/azure/api-management/set-backend-service-policy
- APIM managed identity authentication policy: https://learn.microsoft.com/azure/api-management/authentication-managed-identity-policy
- APIM backend ARM/Bicep reference: https://learn.microsoft.com/azure/templates/microsoft.apimanagement/service/backends
- Microsoft Entra identity platform: https://learn.microsoft.com/entra/identity-platform/
- Azure Foundry: https://learn.microsoft.com/azure/ai-foundry/
- Azure API Center: https://learn.microsoft.com/azure/api-center/
- Codex documentation: https://developers.openai.com/codex/
- Claude Code documentation: https://code.claude.com/docs/
- Model Context Protocol specification: https://modelcontextprotocol.io/specification/

## 14. Review and approval

Review this design with enterprise architecture, cybersecurity, AI platform owners, application development, network/DNS owners and the designated AI governance authority. Validate the assumptions and open decisions in Section 12, reconcile ADR identifiers, then record each accepted decision with the approver, approval date, implementation owner and any exceptions.

**End of document.**
