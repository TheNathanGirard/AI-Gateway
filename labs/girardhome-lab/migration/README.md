# Export APIs from new APIM; import into existing APIM and existing Foundry

This workflow copies **API definitions and policies from the new APIM instance**
into your **existing APIM instance**, while explicitly mapping inference to your
**existing Foundry account**. It never deploys or copies models.

| Component | Source / destination |
|---|---|
| API definitions and API/operation policies | New APIM → existing APIM |
| OpenAI, Claude, Decision inference | Existing Foundry backend only |
| Caller keys/subscriptions and product memberships | Existing APIM; preserved |
| Loggers, named values, fragments, version sets, auth-provider definitions | Explicit existing-target mappings |
| Foundry model deployments | Prepared separately by you |

**Default import is preview only.** Apply requires explicit approval, a fresh
backup directory, and acknowledgment of prerequisites. Existing APIs are
temporarily guarded with `503` during changes; use a maintenance window or staged
API IDs/paths. This is not an atomic or zero-downtime deployment.

## Scripts and requirements

- `Export-ApimApis.ps1`: individual API packages, including OpenAPI, metadata,
  schemas, operations, and both policy levels.
- `Import-ApimApis.ps1`: validate mappings, preview, back up, apply, and read back.
- `Test-ApimMigration.ps1`: compare the target against the mapped package.
- `Restore-ApimMigration.ps1`: preview/restore journaled changes with concurrency
  and deletion safeguards.
- `tests/Test-Offline.ps1`: synthetic end-to-end tests; no Azure/network access.

Requires **PowerShell 7**, Azure CLI on `PATH`, and a CLI login authorized to
read source APIM and modify the selected destination resources. Run on Windows,
Linux, or macOS with `pwsh`; PowerShell commands below also work from Bash by
invoking the scripts with `pwsh -File`.

The transport uses Azure CLI to obtain management tokens, then PowerShell HTTP
requests to ARM. Tokens stay in memory, not command-line arguments or bundle
files. No Az PowerShell modules are required. This version targets **public
Azure**, not sovereign clouds or APIM workspaces.

The default management API version is `2025-03-01-preview`, matching the lab's
inference API templates and preview bearer-key setting. Export can take a
different `-ApiVersion`; the package records it and imports use that version.
An unsupported version fails rather than silently dropping configuration.

## 1. Prepare source, destination, and existing Foundry

From the repository root in PowerShell:

```powershell
Set-Location labs/girardhome-lab/migration

$source = "/subscriptions/<new-subscription>/resourceGroups/<new-rg>/providers/Microsoft.ApiManagement/service/<new-apim>"
$target = "/subscriptions/<existing-subscription>/resourceGroups/<existing-rg>/providers/Microsoft.ApiManagement/service/<existing-apim>"

az login --tenant "<tenant-id>"
```

For different tenants, establish the required CLI logins and subscription access
for both. Each request selects the subscription from its resource ID rather
than relying on the last `az account set` selection.

Before applying:

1. Deploy the needed models in your **existing Foundry account/project**.
   Verify exact deployment names and support for Responses, Messages, and
   Decision as applicable.
2. Confirm the existing APIM's SKU/release channel supports the copied LLM
   policies, backend credentials, and diagnostic settings. This tool does not
   upgrade APIM or change its service configuration.
3. Confirm existing APIM can reach existing Foundry, Graph, and Entra endpoints,
   including private-network/DNS rules where applicable.
4. Enable/configure the **existing APIM's** managed identity. Its permissions
   are independent of the new APIM's identity.
5. Grant that identity the appropriate Foundry data-plane access. For the lab's
   account-level model routes, an administrator can grant:

```powershell
# Explicit administrator action; the import script does NOT execute this.
az role assignment create `
  --assignee-object-id "<existing-apim-managed-identity-object-id>" `
  --assignee-principal-type ServicePrincipal `
  --role "Cognitive Services User" `
  --scope "<existing-foundry-account-resource-id>"
```

6. In Entra mode, grant the existing APIM identity the Microsoft Graph
   `GroupMember.Read.All` application permission with admin consent, as in the
   notebook. Use the **destination identity**, not the source principal ID.
7. Review existing service/product policies and product associations. Copied
   `<base />` elements inherit **destination** policies, which can alter
   authentication, routing, caching, or logging. They are not overwritten.
8. Confirm source policy tenant/group IDs apply to your existing callers, or
   map those literals explicitly. Do not grant callers direct Foundry access
   just to bypass an authorization failure.

`-ConfirmPrerequisites` acknowledges this review; it is not an automated RBAC,
Graph consent, model-availability, network, or policy-semantics test.

## 2. Export each API

Export all current HTTP APIs:

```powershell
.\Export-ApimApis.ps1 -SourceServiceId $source -OutputDirectory ./exports/new-apim-001
```

Or select individual IDs:

```powershell
.\Export-ApimApis.ps1 `
  -SourceServiceId $source `
  -ApiIds inference-api,anthropic-inference-api,decision-inference-api,oauth-protected-resource-metadata `
  -OutputDirectory ./exports/new-apim-selected-001
```

Use actual IDs from Azure, not display names. The Bicep lab uses
`decision-inference-api`; other deployments can use a different ID. The metadata
API exists only in Entra mode. Omit absent IDs.

For example, list current API IDs:

```powershell
az rest --method get `
  --url "https://management.azure.com${source}/apis?api-version=2025-03-01-preview" `
  --query "value[].{Id:name,Path:properties.path}" --output table
```

The script handles ARM pagination even when a one-off CLI listing above does not.
Non-current `;rev=n` revisions and revision/release history are not exported.
SOAP, GraphQL, WebSocket, MCP-specific API types and other non-HTTP API types
fail explicitly; use their appropriate migration mechanism separately.

Relative file paths resolve against PowerShell's current filesystem location,
including after `Set-Location`; they do not use .NET's separate process working
directory. If an export fails partway through, retain the partial folder for
inspection and retry with a **new** output directory (for example
`./exports/new-apim-002`). Existing output directories are never overwritten.

### Package layout

```text
exports/new-apim-001/
├── manifest.json                # Selection, API version, SHA-256 checksums
├── dependencies/inventory.json  # Dependency inventory; credentials omitted
├── audit/service.json
├── audit/service-policy.xml     # If present; reference only, never applied
└── apis/
    └── <api-id>/
        ├── api.json
        ├── openapi.json
        ├── policy.xml           # If explicitly set
        ├── products.json        # Associations for review
        ├── schemas/<schema-id>.json
        ├── diagnostics/<diagnostic-id>.json
        └── operations/
            └── <operation-id>/
                ├── operation.json
                └── policy.xml  # If explicitly set
```

OpenAPI is downloaded immediately from APIM's five-minute SAS export link.
The SAS URL is not saved, logged, or sent an ARM credential.

**Do not edit package files.** Checksums catch accidental changes; use mappings
and overrides instead, or make source changes and re-export. Checksums are not
a digital signature: use only trusted, securely stored bundles.

OpenAPI alone does not preserve every APIM setting or operation ID. Import uses
the ARM definitions and child resources as the authoritative data, preserving
operation IDs so operation policies are attached to the correct operation.

## 3. Map to existing Foundry and destination dependencies

Copy `mapping.example.json` to an ignored `mapping.local.json` and edit it.
Do not overwrite an existing mapping accidentally.

```powershell
if (Test-Path ./mapping.local.json) { throw "Edit the existing mapping instead." }
Copy-Item ./mapping.example.json ./mapping.local.json
```

Find source backend names in `dependencies/inventory.json`. Set mappings to
concrete **existing Foundry** URLs:

```json
{
  "formatVersion": 1,
  "existingFoundryOrigins": [
    "https://existing-foundry.services.ai.azure.com"
  ],
  "backends": {
    "source-openai-backend": {
      "targetId": "existing-foundry-openai",
      "expectedUrl": "https://existing-foundry.services.ai.azure.com/openai/v1",
      "createIfMissing": true
    },
    "source-claude-backend": {
      "targetId": "existing-foundry-anthropic",
      "expectedUrl": "https://existing-foundry.services.ai.azure.com/anthropic",
      "createIfMissing": true
    }
  },
  "stringReplacements": {
    "https://new-foundry.services.ai.azure.com": "https://existing-foundry.services.ai.azure.com"
  },
  "diagnosticsMode": "map"
}
```

Merge this with the other mapping sections in the example.

### Backend behavior

- Every concrete backend requires `targetId` and `expectedUrl`.
- If it exists, its URL must match and use Cognitive Services managed-identity
  credentials. Existing backend configuration is **never overwritten**.
- If it is absent and `createIfMissing: true`, the importer creates a
  managed-identity backend with the **mapped existing URL**, not the source
  resource's configuration.
- For a user-assigned target identity, optionally set
  `managedIdentityClientId` in the mapping; verify that identity is assigned to
  the destination APIM and authorized on existing Foundry.
- Pools must already exist. Map the source pool ID to the target pool ID
  (a string mapping is allowed); each target member is validated recursively.
  Pools are not cloned or modified automatically.
- Backend URLs must be concrete HTTPS values. Dynamic or secret-derived
  routing URLs are not automatically resolved.
- A configured existing origin that matches a source backend origin is
  rejected: this tool implements your **distinct new → existing** Foundry
  migration, not a shared-backend scenario.

Verify the actual account endpoint. Existing Azure OpenAI deployments may use
`https://<account>.openai.azure.com` instead of the Foundry Services hostname;
allow and map that origin only if it exposes the API surface you need.

Decision, when present, uses its own backend path:
`/providers/microsoft/v1/systemone`.

### Other mappings

| Section | Key → value |
|---|---|
| `loggers` | Source logger ID/name → existing target logger ID |
| `namedValues` | Source `{{display-name}}` placeholder → target named-value resource ID |
| `policyFragments` | Source fragment ID → existing target fragment ID |
| `apiVersionSets` | Source version-set ID → existing target version-set ID |
| `authorizationServers` | Source authorization-server ID → existing target ID |
| `openidConnectProviders` | Source OpenID provider ID → existing target ID |
| `apiIds` | Source API ID → chosen destination API ID |
| `apiOverrides` | Source API ID → explicit writable API-property overrides |
| `stringReplacements` | Exact source literal → target literal |

Missing dependencies fail preflight. Named values, fragments, loggers, auth
providers, and version sets must be prepared separately; this avoids importing
secrets or overwriting shared destination infrastructure.

Reused fragments and their static dependencies are inspected without rewriting
them. If a fragment still points to the new backend, update it separately or map
to another prepared fragment. Secret named values cannot be inspected: review
their values privately, then list their target resource IDs in
`reviewedSecretNamedValues`.

Use exact literal replacements for tenant IDs, group IDs, and old/new endpoint
origins. Backend IDs are mapped structurally, not by broad text replacement.
Known source endpoint references remaining in imported payloads fail validation.
This is static validation, not execution/analysis of arbitrary C# policy code;
review indirect routing, named values, and inherited policies yourself.

### Authentication settings

The example overrides assume **EntraID**:

```json
{
  "subscriptionRequired": false,
  "subscriptionKeyParameterNames": {
    "header": "api-key",
    "query": "api-key",
    "bearer": "disabled"
  }
}
```

For **ApiKey**, use `subscriptionRequired: true` and `bearer: "enabled"`, matching
the source policy. Do not change API settings to another mode while retaining
the source's incompatible policy. Metadata generally remains anonymous.

If ARM does not return the preview bearer setting, an explicit override is
mandatory rather than guessing its value.

Existing subscription keys are not exported or copied. If you retain the
destination API ID, existing API-scoped subscriptions and product memberships
stay associated with it. New API IDs may need explicit product association or
new API-scoped subscriptions. All-API keys still follow their existing scope.

### Telemetry

With `diagnosticsMode: "map"`, prepare destination loggers and map their IDs.
The copied API diagnostics then use those target loggers. Azure Monitor
resource-level diagnostic settings, workspaces and workbooks are not created
by this tool; configure them on the existing APIM separately.

With `diagnosticsMode: "skip"`, source API diagnostics are not applied. Existing
target diagnostics remain; configure compatible metrics/logging yourself.
LLM token metrics can depend on logging setup. Review body capture and privacy
before copying source diagnostics.

## 4. Preview a whole package or one API

```powershell
$package = "./exports/new-apim-001"
$mapping = "./mapping.local.json"

.\Import-ApimApis.ps1 `
  -PackageDirectory $package -TargetServiceId $target -MappingFile $mapping
```

For approved existing-resource updates:

```powershell
.\Import-ApimApis.ps1 `
  -PackageDirectory $package -TargetServiceId $target -MappingFile $mapping `
  -ApiIds inference-api -AllowOverwrite -PlanOutput ./plans/inference-preview-001.json
```

`-AllowOverwrite` permits planning changes, **not applying** them. A plan file
can contain original policies and should be protected like a backup.

Preflight blocks:

- Unmapped/new Foundry endpoints and missing dependencies.
- API ID/path/version conflicts.
- Unexpected existing operations absent from the package.
- Existing API/operation policies where the source explicitly has none.
- Unsupported dynamic dependency IDs or non-parseable policy XML.
- Unapproved existing-resource updates.

For a conflict, choose a fresh target API ID/path through `apiIds` and
`apiOverrides`, or separately back up/reconcile obsolete operations and policies.
The importer never silently deletes unrelated target children.

## 5. Apply in a maintenance window

After reviewing the preview and prerequisites:

```powershell
.\Import-ApimApis.ps1 `
  -PackageDirectory $package -TargetServiceId $target -MappingFile $mapping `
  -AllowOverwrite -Apply -ConfirmPrerequisites `
  -BackupDirectory ./backups/existing-apim-before-001
```

PowerShell asks for confirmation. Add `-Confirm:$false` only in an explicitly
approved noninteractive deployment. `-WhatIf` keeps ARM read-only and does not
create the backup directory.

Before the first write, the script exports affected existing APIs and a
dependency/service audit, and creates `journal.json`. It uses ETags for updates
and checks for preflight drift. Creates have a read-before-write check; ARM does
not provide a transaction across resources, so avoid concurrent provisioning.

During apply:

1. Create only explicitly approved missing backends pointing to existing Foundry.
2. Install temporary deny policies at API and operation levels. Operation guards
   protect even operations whose old policies do not inherit `<base/>`.
3. Apply API metadata, schemas, operations, and mapped diagnostics.
4. Install final parent policies, then final operation policies; remove guards
   where the source had no explicit policy.
5. Read back configuration and finalize the journal.

Changed APIs return `503` during this sequence. Newly created metadata-only APIs
are guarded before any operations are added. This avoids exposing imported
routes before their authentication policies are ready.

If a write returns ARM `202`, the script follows its same-subscription ARM
operation URL, with a five-minute bounded provisioning wait. A timeout does not
cancel the operation. No inference requests are retried or polled.

On failure, the script stops and retains the journal; APIs can remain guarded.
**Do not blindly rerun the importer** against partially changed or still-
provisioning resources. Inspect Azure and the journal, then roll back confirmed
changes or reconcile uncertain writes manually.

## 6. Verify before allowing normal traffic

```powershell
.\Test-ApimMigration.ps1 `
  -PackageDirectory $package -TargetServiceId $target -MappingFile $mapping
```

This verifies mapped metadata, operations, policies and diagnostics, and
revalidates backend references/URLs. It does not prove identity authorization,
model availability, backend feature support, or inherited-policy correctness.

Run the [endpoint tests](../tests/README.md) separately against the **existing
APIM** using deployment names from **existing Foundry**. Cover:

- Responses and Claude Messages, including streaming/tool use.
- Missing/invalid credentials and nonmember rejection.
- OAuth metadata, if deployed.
- Decision requests with a valid synthetic fixture, if deployed.
- Token metrics in the existing logging destination.

Preserve the existing APIM hostname in client configuration during this
transition. These scripts do not change DNS, custom domains, client URLs, or
traffic routing.

## 7. Roll back only journaled changes

Preview:

```powershell
.\Restore-ApimMigration.ps1 `
  -JournalFile ./backups/existing-apim-before-001/journal.json `
  -TargetServiceId $target
```

Apply after review:

```powershell
.\Restore-ApimMigration.ps1 `
  -JournalFile ./backups/existing-apim-before-001/journal.json `
  -TargetServiceId $target -Apply -RemoveCreatedResources
```

`-RemoveCreatedResources` explicitly allows deletion of resources created by
this import, including new APIs, operations, policies, and backends. Check that
no later deployment depends on them before approving.

Rollback refuses changed post-import state and uncertain/asynchronous writes.
It restores prior properties with fresh ETags, in reverse dependency order.
Temporary guards with no net configuration change are omitted from rollback.
Rollback itself is not atomic; interrupted or uncertain rollback requires
manual reconciliation.

Do not feed a destination backup into the normal new→existing importer with
source=target: use the journal-based restore script. Backups and journals
cannot recover a subscription key or secret that was never captured.

## Security and limitations

- Export/backup directories are private on Unix (`0700`, files `0600`).
  On Windows, restrict their ACLs to authorized operators; files inherit the
  containing directory's ACL.
- Policy XML and API metadata can contain **inline secrets**, even though
  logger/backend credential fields and secret named-value values are omitted
  from dependency inventories. Bundles are **not encrypted**. Do not commit,
  share, transcript, or upload them to unsecured locations.
- The ignored `exports/`, `backups/`, `plans/`, and `*.local.json` locations help
  prevent accidental commits, not unauthorized filesystem access.
- Source revisions/history, releases, products/subscriptions, secrets,
  certificates, credentials, model deployments, APIM service configuration,
  and global/product policies are not automatically migrated.
- Existing extra schemas and diagnostics are preserved. Review them separately.
- Static policy validation does not evaluate arbitrary expressions or inherited
  policies, or prove equivalent authorization behavior across APIM instances.
- Creating target loggers/fragments/named values/version sets and assigning
  identity permissions are deliberate operator tasks, not hidden script actions.
- No live Azure or inference calls are made by the offline tests.

Run offline tests from the repository root:

```powershell
pwsh -NoProfile -File labs/girardhome-lab/migration/tests/Test-Offline.ps1
```

On Windows, supply a private writable `-TemporaryDirectory` instead of
`/tmp/opencode`. Tests shadow Azure CLI and HTTP commands with synthetic fixtures.

References: [APIM API export](https://learn.microsoft.com/en-us/rest/api/apimanagement/api-export/get),
[API policies](https://learn.microsoft.com/en-us/rest/api/apimanagement/api-policy/get),
and [API Management managed identities](https://learn.microsoft.com/en-us/azure/api-management/api-management-howto-use-managed-service-identity).
