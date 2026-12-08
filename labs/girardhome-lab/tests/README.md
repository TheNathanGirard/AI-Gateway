# APIM endpoint tests

A standalone `pytest` suite for the girardhome lab. **Default runs are offline.**
Live requests, streaming, direct-backend checks, rate-limit checks, Decision
requests, and telemetry queries require explicit flags. Nothing deploys resources
or changes policies, roles, group membership, or quotas.

## Install and run offline checks

From the repository root:

```bash
python3 -m venv /tmp/opencode/girardhome-tests
/tmp/opencode/girardhome-tests/bin/python -m pip install -r labs/girardhome-lab/tests/requirements.txt
/tmp/opencode/girardhome-tests/bin/python -m pytest labs/girardhome-lab/tests
```

Alternatively install these requirements into a working root `.venv` and use
its Python. The isolated test environment avoids changing the lab's existing
dependency pins. Azure CLI must be installed separately and on `PATH` for
CLI-based credentials.

## Configure the deployed gateway

Use deployment outputs and the actual deployment names, not model catalog names.
Do not export all deployment outputs: they can include subscription keys.

```bash
export APIM_GATEWAY_URL="https://<your-apim>.azure-api.net"
export APIM_API_PATH="foundry"
export APIM_AUTH_TYPE="EntraID" # or ApiKey; must match the deployment
export APIM_TENANT_ID="<tenant-uuid>"
export APIM_OPENAI_MODELS="gpt-6.1-terra,gpt-6.1-sol,gpt-6.2-sol,gpt-6.2-astra"
export APIM_CLAUDE_MODELS="claude-opus-5-5,claude-sonnet-5-5,claude-haiku-5-5"
```

Only list models actually deployed. Omit a family to skip its model tests.
Authentication rejection tests still exercise both API surfaces. Empty model
lists produce explicit skips, not proof that model inference works.

**EntraID:** sign in to the correct tenant as an approved user with `az login
--tenant <tenant-uuid>`. The suite uses `AzureCliCredential`, never
`DefaultAzureCredential`, requesting `https://cognitiveservices.azure.com/.default`.
Alternatively supply an unexpired `APIM_ENTRA_TOKEN` securely.

**ApiKey:** supply `APIM_API_KEY` securely from your secret store. Both the
`api-key` header and bearer-key behavior are exercised. Do not put keys in URLs,
shell command arguments, checked-in files, or reports. Entra-only cases skip.

Optional configuration:

| Variable | Purpose |
|---|---|
| `APIM_RESPONSES_MODELS` | Comma-separated deployments confirmed to support the Responses API; empty by default |
| `APIM_OPENAI_MAX_COMPLETION_TOKENS` | Output/reasoning budget, default 512; maximum 4096 |
| `APIM_CLAUDE_MAX_TOKENS` | Output budget, default 64; maximum 1024 |
| `APIM_NONMEMBER_TOKEN` | Valid same-tenant, correct-audience token for a user outside the approved group; expect 403 |
| `APIM_WRONG_AUDIENCE_TOKEN` | Valid wrong-audience token; otherwise obtain a management-audience CLI token |
| `APIM_API_KEY` in Entra mode | Prove a valid subscription key alone cannot authenticate |

Reasoning-heavy models may use the entire output budget without producing text.
An incomplete or textless response fails, rather than silently passing. Adjust
the budget only as necessary. The suite does not request `xhigh` reasoning.

## Recommended order

### 1. Inventory (read-only, management permission required)

```bash
export APIM_SERVICE_ID="/subscriptions/<id>/resourceGroups/<group>/providers/Microsoft.ApiManagement/service/<name>"
/tmp/opencode/girardhome-tests/bin/python -m pytest labs/girardhome-lab/tests --live --inventory -m inventory
```

Requires the Azure CLI identity to read the APIM service. Validates configured
paths, subscription requirements, and POST operations, including wildcard
operations for Anthropic. Inventory does **not** guarantee model support. Run
this before smoke tests; ordinary callers can skip this stage if they have no
management access.

### 2. Authentication and small model requests

```bash
/tmp/opencode/girardhome-tests/bin/python -m pytest labs/girardhome-lab/tests --live --junitxml=labs/girardhome-lab/tests/results/smoke.xml
```

Runs missing/invalid-credential checks on OpenAI and Claude, optional nonmember
and subscription-key rejection tests, wrong-audience tests in Entra mode,
anonymous metadata discovery, and one small completion per configured model.
ApiKey mode also makes one bearer-key request per model. Responses API tests run
only for explicitly configured `APIM_RESPONSES_MODELS`.

No retries or parallel load generation are used. Model wording is not asserted:
tests check status, text presence, protocol structure, and nonnegative integer
usage. Failed connectivity, 429, unsupported operations, or model availability
errors fail the smoke check rather than being hidden by retrying.

### 3. Streaming (additional billable requests)

```bash
/tmp/opencode/girardhome-tests/bin/python -m pytest labs/girardhome-lab/tests --live --streaming -m streaming
```

Checks SSE content type, incremental text, and protocol completion for both model
families. Streams are capped at 1 MiB / 256 events and use explicit read timeouts.

### 4. Bypass (dedicated approved user, Entra only)

Provide `APIM_BYPASS_TOKEN` for an approved user **without effective Foundry
data-plane permissions or backend keys**. Verify inherited roles as well.
Set `APIM_BYPASS_IDENTITY_VERIFIED=1` only after checking this.
Set `APIM_FOUNDRY_ORIGIN=https://<account>.services.ai.azure.com` to the actual
backend origin used by APIM; no trailing API path.

```bash
/tmp/opencode/girardhome-tests/bin/python -m pytest labs/girardhome-lab/tests --live --bypass -m bypass
```

For the first configured deployment of each family, the same token must first
succeed through APIM. A direct call must then return a recognizable 401/403
authorization error. A timeout, wrong payload, or unrelated error is not a pass.
Verify the backend accepts the same token audience: an audience mismatch is not
proof of RBAC enforcement. This test does not prove that every privileged
identity or account-key holder is unable to bypass APIM.

### 5. Rate limiting (isolated deployment only)

In a **separate test deployment**, configure a deliberately low APIM token limit
that permits an initial small request and rejects a later one. Wait for a fresh
limit window before running; this suite does not sleep or poll. Confirm
`APIM_GATEWAY_URL` is the isolated gateway, then set `APIM_TEST_ISOLATED=1`.

```bash
export APIM_RATE_LIMIT_REQUESTS="3" # hard maximum 10
/tmp/opencode/girardhome-tests/bin/python -m pytest labs/girardhome-lab/tests --live --governance -m governance
```

Stops at the first 429 and checks APIM's top-level token-limit response and
`Retry-After`. Backend throttling or a rejection on the first request is
inconclusive and fails. A different APIM error schema also fails: inspect a
gateway trace rather than relaxing the test to accept any 429. This is a bounded
behavior check, not a load/performance test. Do **not** try to exhaust the normal
100,000-token-per-minute production limit.

### 6. Telemetry (read-only; run after ingestion)

Set `APIM_APP_INSIGHTS_APP_ID` to the Application Insights application UUID,
`APIM_TELEMETRY_CALLER_ID` to the approved user's `oid` or API-key subscription ID,
and `APIM_TELEMETRY_START_UTC` to the UTC smoke-run start (for example
`2026-12-08T12:00:00Z`). Use the real start time, not the example timestamp.
The CLI identity needs Application Insights query access.

```bash
/tmp/opencode/girardhome-tests/bin/python -m pytest labs/girardhome-lab/tests --live --telemetry -m telemetry
```

Queries `customMetrics` once and checks positive token metrics attributed to the
configured caller and every configured OpenAI/Claude model since that time.
There is no ingestion polling. Missing metrics fail with guidance to check the
interval, dimensions, caller ID, and ingestion delay. This does not validate
workbook pricing, chargeback math, or requested-versus-served routing joins.

### 7. Decision (experimental, additional permission and payload required)

The Bicep template creates the Decision API with its own 60 requests/minute
caller limit. Terraform currently defines a Decision API but reuses the LLM
policy; prefer the Bicep deployment until that path is aligned. Verify the
deployed Decision policy and backend before sending requests.

Supply `APIM_SERVICE_ID` and `APIM_DECISION_PAYLOAD_FILE` pointing to a **synthetic,
documented valid Decision request** with its `model` field. Keep it outside git
or use an ignored `*.local.json` file. No speculative Decision schema is built in.

```bash
/tmp/opencode/girardhome-tests/bin/python -m pytest labs/girardhome-lab/tests --live --decision -m decision
```

Checks that APIM exposes a root POST operation before sending the payload,
then asserts HTTP 200 and a nonempty JSON object. Scoring semantics and Decision
token telemetry are not validated.

## Safety and troubleshooting

- No endpoint calls run without `--live`, even if credentials are already set.
  Offline tests block HTTP transport.
- HTTP uses TLS verification, no automatic redirects, and 10-second connect /
  120-second read timeouts. Ambient netrc and proxy settings are disabled.
  Configure an appropriate network environment if your organization requires a proxy.
- Diagnostic output is limited to status, safe request IDs, retry guidance,
  and duration. Assertion introspection is disabled to avoid dumping response
  objects. Do not enable `--showlocals`, HTTP wire logging, or secret-bearing
  debug output when sharing reports. Reports should still be treated as internal.
- Existing Azure diagnostics can capture prompts and caller identity even though
  the test runner does not print credentials. Use only synthetic test data.
- Entra group membership is cached for an hour. Use separate stable approved and
  nonmember identities instead of repeatedly changing the same user's membership.
- A 429 can come from APIM **or** Foundry quota. Preserve request IDs and
  `Retry-After`; inspect APIM tracing for uncertain attribution. Model tests do
  not automatically retry.
- A skipped test is not a passed security assertion. Check the skip summary,
  especially model lists and optional identity credentials.
