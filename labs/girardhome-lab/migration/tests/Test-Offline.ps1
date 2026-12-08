#Requires -Version 7.0
[CmdletBinding()]
param([string]$TemporaryDirectory = '/tmp/opencode')

$ErrorActionPreference = 'Stop'
$migration = Split-Path -Parent $PSScriptRoot
. "$migration/ApimMigration.Common.ps1"
. "$migration/ApimMigration.Plan.ps1"
$script:Source = '/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/source/providers/Microsoft.ApiManagement/service/new-apim'
$script:Target = '/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/target/providers/Microsoft.ApiManagement/service/old-apim'
$script:NewOrigin = 'https://new-foundry.services.ai.azure.com'
$script:OldOrigin = 'https://old-foundry.services.ai.azure.com'
$script:Passed = 0
$root = Join-Path $TemporaryDirectory ("apim-migration-tests-" + [Guid]::NewGuid().ToString('N'))
New-PrivateDirectory $root

function Assert($Condition, [string]$Message) {
    if (-not $Condition) { throw "OFFLINE TEST FAILED: $Message" }
}

function Expect-Failure([scriptblock]$Action, [string]$Pattern) {
    $failed = $false
    try { & $Action | Out-Null }
    catch {
        $failed = $true
        if ($Pattern) { Assert ($_.Exception.Message -match $Pattern) 'Expected a different failure category.' }
    }
    Assert $failed 'Action should have failed.'
}

# These functions shadow the ONLY network/authentication commands used by the
# scripts, including scripts invoked in child scopes. No real az or HTTP runs.
function az {
    $global:LASTEXITCODE = 0
    return '{"accessToken":"offline-fixture-token"}'
}

function Out-Host {
    [CmdletBinding()]
    param([Parameter(ValueFromPipeline)]$InputObject)
    process { }
}

function Invoke-WebRequest {
    param($Uri, $Method = 'GET', $Headers, $Body, $MaximumRedirection,
        $TimeoutSec, $SkipHttpErrorCheck, $ContentType, $ErrorAction)
    $uriObject = [Uri]$Uri
    if ($uriObject.Host -eq 'fixture.blob.core.windows.net') {
        Assert (-not $Headers) 'ARM credential must not be forwarded to export storage.'
        return [pscustomobject]@{
            StatusCode = 200; Headers = @{}
            Content = '{"openapi":"3.0.3","info":{"title":"Fixture","version":"1"},"paths":{}}'
        }
    }
    Assert ($uriObject.Host -eq 'management.azure.com') 'Unexpected network destination.'
    $path = $uriObject.AbsolutePath
    $status = 200
    $data = @{}
    if ($path -match '/operationStatuses/offline$') {
        Assert (-not $Headers.ContainsKey('If-Match')) 'LRO polling must not use the resource ETag.'
        $data = @{ status = 'Succeeded' }
    }
    elseif ($uriObject.Query -match 'export=true') {
        $data = @{ value = @{ link = 'https://fixture.blob.core.windows.net/export/file.json?sig=fixture-only' } }
    }
    elseif ($Method -eq 'GET') {
        if ($global:ApimTestResources.ContainsKey($path)) { $data = $global:ApimTestResources[$path] }
        elseif ($path -match '/(apis|schemas|operations|diagnostics|products|backends|loggers|namedValues|policyFragments|apiVersionSets|authorizationServers|openidConnectProviders)$') {
            $pattern = '^' + [regex]::Escape($path) + '/[^/]+$'
            $items = @()
            foreach ($key in $global:ApimTestResources.Keys) { if ($key -match $pattern) { $items += $global:ApimTestResources[$key] } }
            $data = @{ value = $items }
        }
        else { $status = 404; $data = @{ error = @{ code = 'NotFound' } } }
    }
    elseif ($Method -in @('PUT', 'DELETE')) {
        $global:ApimTestWrites.Add("$Method $path")
        if ($global:ApimTestResources.ContainsKey($path) -and
            $Headers['If-Match'] -ne $global:ApimTestEtags[$path]) {
            $status = 412
        }
        elseif ($Method -eq 'DELETE') {
            [void]$global:ApimTestResources.Remove($path)
            [void]$global:ApimTestEtags.Remove($path)
        }
        else {
            $incoming = $Body | ConvertFrom-Json -AsHashtable -Depth 100
            if ($global:ApimAssertGuards -and $path -match '/apis/[^/]+$' -and
                $global:ApimTestResources.ContainsKey($path)) {
                foreach ($operation in @($global:ApimTestResources.Keys | Where-Object {
                    $_ -match ('^' + [regex]::Escape($path) + '/operations/[^/]+$')
                })) {
                    Assert ($global:ApimTestResources["$operation/policies/policy"].properties.value.Contains('Migration in progress')) `
                        'Existing operation must be independently guarded before API metadata changes.'
                }
            }
            $isNew = -not $global:ApimTestResources.ContainsKey($path)
            if ($isNew) {
                $global:ApimTestResources[$path] = @{ id = $path; name = ($path -split '/')[-1]; properties = @{} }
            }
            foreach ($key in $incoming.properties.Keys) { $global:ApimTestResources[$path].properties[$key] = $incoming.properties[$key] }
            $global:ApimTestEtags[$path] = [Guid]::NewGuid().ToString()
            $data = $global:ApimTestResources[$path]
            $status = if ($isNew) { 201 } else { 200 }
        }
    }
    else { throw 'Unexpected HTTP method in offline fixture.' }
    $headersOut = @{}
    if ($global:ApimTestEtags.ContainsKey($path)) { $headersOut.ETag = @($global:ApimTestEtags[$path]) }
    if ($Method -eq 'PUT' -and $global:ApimNextAsyncUrl) {
        $headersOut['Azure-AsyncOperation'] = @($global:ApimNextAsyncUrl)
        $global:ApimNextAsyncUrl = ''
        $status = 202
    }
    return [pscustomobject]@{
        StatusCode = $status; Headers = $headersOut
        Content = ConvertTo-Json -InputObject $data -Depth 100 -Compress
    }
}

function Add-FixtureResource([string]$Id, $Properties, $Identity = $null) {
    $script:Resources[$Id] = @{ id = $Id; name = ($Id -split '/')[-1]; properties = $Properties }
    if ($Identity) { $script:Resources[$Id].identity = $Identity }
    $script:Etags[$Id] = [Guid]::NewGuid().ToString()
}

function New-Fixture([switch]$ExistingApi, [switch]$MissingBackend, [switch]$WithoutBearer) {
    $script:Resources = @{}
    $script:Etags = @{}
    $script:Writes = [Collections.Generic.List[string]]::new()
    $global:ApimTestResources = $script:Resources
    $global:ApimTestEtags = $script:Etags
    $global:ApimTestWrites = $script:Writes
    $global:ApimAssertGuards = $false
    $global:ApimNextAsyncUrl = ''
    Add-FixtureResource $script:Source @{ gatewayUrl = 'https://new-apim.azure-api.net' } @{ type = 'SystemAssigned' }
    Add-FixtureResource $script:Target @{ gatewayUrl = 'https://old-apim.azure-api.net' } @{ type = 'SystemAssigned' }
    $mi = @{ managedIdentity = @{ resource = 'https://cognitiveservices.azure.com' } }
    Add-FixtureResource "$script:Source/backends/source-foundry" @{
        url = "$script:NewOrigin/openai/v1"; protocol = 'http'; credentials = $mi
    }
    if (-not $MissingBackend) {
        Add-FixtureResource "$script:Target/backends/existing-foundry" @{
            url = "$script:OldOrigin/openai/v1"; protocol = 'http'; credentials = $mi
        }
    }
    $properties = @{
        displayName = 'Responses'; path = 'foundry/openai/v1'; type = 'http'; apiType = 'http'
        protocols = @('https'); serviceUrl = "$script:NewOrigin/openai/v1"
        subscriptionRequired = $false; apiRevision = '7'; isCurrent = $true
        subscriptionKeyParameterNames = @{ header = 'api-key'; query = 'api-key'; bearer = 'disabled' }
    }
    if ($WithoutBearer) { [void]$properties.subscriptionKeyParameterNames.Remove('bearer') }
    Add-FixtureResource "$script:Source/apis/inference-api" $properties
    Add-FixtureResource "$script:Source/apis/inference-api/operations/createResponse" @{
        displayName = 'Create response'; method = 'POST'; urlTemplate = '/responses'
        request = @{ queryParameters = @(); headers = @() }; responses = @(@{ statusCode = 200 })
    }
    Add-FixtureResource "$script:Source/apis/inference-api/policies/policy" @{
        format = 'rawxml'
        value = '<policies><inbound><base /><set-backend-service backend-id="source-foundry" /></inbound><backend><base /></backend></policies>'
    }
    Add-FixtureResource "$script:Source/apis/inference-api/operations/createResponse/policies/policy" @{
        format = 'rawxml'; value = '<policies><inbound><base /></inbound></policies>'
    }
    Add-FixtureResource "$script:Source/apis/metadata" @{
        displayName = 'Metadata'; path = '.well-known/oauth-protected-resource'
        type = 'http'; protocols = @('https'); subscriptionRequired = $false
    }
    Add-FixtureResource "$script:Source/apis/metadata/operations/getMetadata" @{
        displayName = 'Metadata'; method = 'GET'; urlTemplate = '/'
    }
    Add-FixtureResource "$script:Source/apis/metadata/operations/getMetadata/policies/policy" @{
        format = 'rawxml'
        value = '<policies><inbound><return-response><set-status code="200" reason="OK" /></return-response></inbound></policies>'
    }
    if ($ExistingApi) {
        Add-FixtureResource "$script:Target/apis/inference-api" @{
            displayName = 'Old responses'; path = 'foundry/openai/v1'; type = 'http'
            protocols = @('https'); apiRevision = '3'; apiRevisionDescription = 'Keep target revision'
        }
    }
    $directory = Join-Path $root ([Guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Path $directory)
    $package = "$directory/export"
    & "$migration/Export-ApimApis.ps1" -SourceServiceId $script:Source -OutputDirectory $package | Out-Null
    $mapping = @{
        formatVersion = 1; existingFoundryOrigins = @($script:OldOrigin)
        backends = @{ 'source-foundry' = @{
            targetId = 'existing-foundry'; expectedUrl = "$script:OldOrigin/openai/v1"; createIfMissing = $true
        }}
        stringReplacements = @{ $script:NewOrigin = $script:OldOrigin }
        diagnosticsMode = 'map'; apiIds = @{}; apiOverrides = @{}
        namedValues = @{}; policyFragments = @{}; loggers = @{}
    }
    $mappingPath = "$directory/mapping.local.json"
    Write-Json $mappingPath $mapping
    return @{ directory = $directory; package = $package; mapping = $mapping; mappingPath = $mappingPath }
}

function Run-Test([string]$Name, [scriptblock]$Test) {
    try { & $Test *> $null }
    catch { throw "Offline test '$Name' failed: $($_.Exception.Message)" }
    $script:Passed++
    Write-Host "PASS: $Name"
}

Run-Test 'Export preserves individual API/operation policies and operation IDs' {
    $fixture = New-Fixture
    $manifest = Get-PackageManifest $fixture.package
    Assert ($manifest.apis.Count -eq 2) 'Two APIs should be exported individually.'
    Assert (Test-Path "$($fixture.package)/apis/metadata/operations/getMetadata/policy.xml") 'Metadata operation policy must be exported.'
    Assert (Test-Path "$($fixture.package)/apis/inference-api/openapi.json") 'OpenAPI download must be materialized.'
    Assert ($script:Writes.Count -eq 0) 'Export must never write to ARM.'
}
Run-Test 'Relative paths follow PowerShell location, not the .NET working directory' {
    $fixture = New-Fixture
    $working = "$($fixture.directory)/powershell-location"
    New-PrivateDirectory $working
    $originalLocation = Get-Location
    $originalDotNetDirectory = [Environment]::CurrentDirectory
    try {
        Set-Location -LiteralPath $working
        [Environment]::CurrentDirectory = $root
        & "$migration/Export-ApimApis.ps1" -SourceServiceId $script:Source `
            -OutputDirectory ./exports/relative-001 | Out-Null
        $expected = "$working/exports/relative-001"
        Assert ([IO.File]::Exists("$expected/apis/inference-api/api.json")) 'Relative export must be written beneath PowerShell location.'
        Assert (-not [IO.File]::Exists("$root/exports/relative-001/apis/inference-api/api.json")) 'No files should be written beneath the unrelated .NET location.'
        $manifest = Get-PackageManifest ./exports/relative-001
        Assert ($manifest.apis.Count -eq 2) 'Relative export manifest must validate.'
        foreach ($file in $manifest.files) {
            Assert (-not $file.path.StartsWith('../')) 'Manifest paths must remain package-relative.'
        }
        Write-Json ./mapping.local.json $fixture.mapping
        & "$migration/Import-ApimApis.ps1" -PackageDirectory ./exports/relative-001 `
            -MappingFile ./mapping.local.json -TargetServiceId $script:Target `
            -PlanOutput ./plans/preview.json | Out-Null
        Assert ([IO.File]::Exists("$working/plans/preview.json")) 'Relative plan output must use the same filesystem location.'
        Assert ($script:Writes.Count -eq 0) 'Relative-path regression must not write to ARM.'
    }
    finally {
        Set-Location -LiteralPath $originalLocation.Path
        [Environment]::CurrentDirectory = $originalDotNetDirectory
    }
}
Run-Test 'Preview maps to existing Foundry and preserves operation policies' {
    $fixture = New-Fixture
    $plan = New-ApimMigrationPlan $fixture.package $fixture.mappingPath $script:Target
    Assert ($plan.steps.Count -eq 7) 'Expected both API definitions, operations and all policies.'
    $text = ConvertTo-Json $plan.steps -Depth 100
    Assert (-not $text.Contains($script:NewOrigin)) 'New Foundry must not appear in planned payloads.'
    Assert ($text.Contains('existing-foundry')) 'Backend references must be mapped.'
    Assert ($script:Writes.Count -eq 0) 'Planning must not write to ARM.'
    $api = @($plan.steps | Where-Object { $_.kind -eq 'api' -and $_.resourceId.EndsWith('/inference-api') })[0]
    Assert ($api.body.properties.apiRevision -eq '1') 'Source revision 7 must not be imported.'
}
Run-Test 'Backend creation is opt-in and ordered before APIs' {
    $fixture = New-Fixture -MissingBackend
    $plan = New-ApimMigrationPlan $fixture.package $fixture.mappingPath $script:Target
    Assert ($plan.steps[0].kind -eq 'backend') 'Backend must be created before referencing policies.'
    Assert ($plan.steps[0].body.properties.url.StartsWith($script:OldOrigin)) 'Created backend must use existing Foundry.'
    $fixture.mapping.backends.'source-foundry'.createIfMissing = $false
    Write-Json $fixture.mappingPath $fixture.mapping
    Expect-Failure { New-ApimMigrationPlan $fixture.package $fixture.mappingPath $script:Target } 'does not exist'
}
Run-Test 'Missing backend mapping fails closed' {
    $fixture = New-Fixture
    $fixture.mapping.backends = @{}
    Write-Json $fixture.mappingPath $fixture.mapping
    Expect-Failure { New-ApimMigrationPlan $fixture.package $fixture.mappingPath $script:Target } 'Missing explicit'
}
Run-Test 'Mapping cannot approve the new source Foundry origin' {
    $fixture = New-Fixture
    $fixture.mapping.existingFoundryOrigins = @($script:NewOrigin)
    Write-Json $fixture.mappingPath $fixture.mapping
    Expect-Failure { New-ApimMigrationPlan $fixture.package $fixture.mappingPath $script:Target } 'SOURCE backend origin'
}
Run-Test 'Existing API overwrite requires approval and preserves target revision' {
    $fixture = New-Fixture -ExistingApi
    Expect-Failure { New-ApimMigrationPlan $fixture.package $fixture.mappingPath $script:Target } 'AllowOverwrite'
    $plan = New-ApimMigrationPlan $fixture.package $fixture.mappingPath $script:Target -AllowOverwrite
    $api = @($plan.steps | Where-Object { $_.resourceId -eq "$script:Target/apis/inference-api" })[0]
    Assert ($api.body.properties.apiRevision -eq '3') 'Target revision must be preserved.'
    Assert ($api.body.properties.apiRevisionDescription -eq 'Keep target revision') 'Target revision description must be preserved.'
}
Run-Test 'Unknown bearer recognition requires explicit override' {
    $fixture = New-Fixture -WithoutBearer
    Expect-Failure { New-ApimMigrationPlan $fixture.package $fixture.mappingPath $script:Target } 'Bearer-key recognition'
    $fixture.mapping.apiOverrides.'inference-api' = @{
        subscriptionKeyParameterNames = @{ header = 'api-key'; query = 'api-key'; bearer = 'disabled' }
    }
    Write-Json $fixture.mappingPath $fixture.mapping
    [void](New-ApimMigrationPlan $fixture.package $fixture.mappingPath $script:Target)
}
Run-Test 'Package tampering is detected' {
    $fixture = New-Fixture
    Add-Content "$($fixture.package)/apis/inference-api/policy.xml" '<!--changed-->'
    Expect-Failure { Get-PackageManifest $fixture.package } 'checksum'
}
Run-Test 'XML external entities and dynamic backend IDs are refused' {
    Expect-Failure { Read-PolicyDocument '<!DOCTYPE p [<!ENTITY x SYSTEM "file:///etc/passwd">]><p>&x;</p>' } 'parseable XML'
    Expect-Failure { Get-StaticPolicyReferences '<policies><inbound><set-backend-service backend-id="@(&quot;dynamic&quot;)" /></inbound></policies>' } 'Dynamic'
}
Run-Test 'Public preview and WhatIf do not create backups or write ARM' {
    $fixture = New-Fixture
    & "$migration/Import-ApimApis.ps1" -PackageDirectory $fixture.package -TargetServiceId $script:Target -MappingFile $fixture.mappingPath | Out-Null
    $backup = "$($fixture.directory)/unused-backup"
    & "$migration/Import-ApimApis.ps1" -PackageDirectory $fixture.package -TargetServiceId $script:Target `
        -MappingFile $fixture.mappingPath -Apply -ConfirmPrerequisites -BackupDirectory $backup -WhatIf | Out-Null
    Assert ($script:Writes.Count -eq 0) 'Preview/WhatIf must not write ARM.'
    Assert (-not (Test-Path $backup)) 'WhatIf must not create backup directories.'
}
Run-Test 'Apply, read-back verification, and guarded rollback work offline' {
    $fixture = New-Fixture -ExistingApi -MissingBackend
    $backup = "$($fixture.directory)/backup"
    & "$migration/Import-ApimApis.ps1" -PackageDirectory $fixture.package -TargetServiceId $script:Target `
        -MappingFile $fixture.mappingPath -AllowOverwrite -Apply -ConfirmPrerequisites `
        -BackupDirectory $backup -Confirm:$false | Out-Null
    $journal = Read-Json "$backup/journal.json"
    Assert ($journal.status -eq 'completed') 'Apply must complete a journal.'
    Assert ((Get-PackageManifest $backup).apis.Count -eq 1) 'Existing API must be backed up before update.'
    Assert ($script:Resources["$script:Target/backends/existing-foundry"].properties.url.StartsWith($script:OldOrigin)) 'Target backend must be existing Foundry.'
    & "$migration/Test-ApimMigration.ps1" -PackageDirectory $fixture.package -TargetServiceId $script:Target -MappingFile $fixture.mappingPath | Out-Null
    $writesBefore = $script:Writes.Count
    Expect-Failure {
        & "$migration/Restore-ApimMigration.ps1" -JournalFile "$backup/journal.json" `
            -TargetServiceId $script:Target -Apply -Confirm:$false
    } 'RemoveCreatedResources'
    Assert ($script:Writes.Count -eq $writesBefore) 'Rollback deletion gate must prevent all writes.'
    & "$migration/Restore-ApimMigration.ps1" -JournalFile "$backup/journal.json" `
        -TargetServiceId $script:Target -Apply -RemoveCreatedResources -Confirm:$false | Out-Null
    Assert ($script:Resources["$script:Target/apis/inference-api"].properties.displayName -eq 'Old responses') 'Old API metadata must be restored.'
    Assert (-not $script:Resources.ContainsKey("$script:Target/apis/metadata")) 'Only import-created API should be removed.'
    Assert (-not $script:Resources.ContainsKey("$script:Target/backends/existing-foundry")) 'Only import-created backend should be removed.'
}
Run-Test 'Policy comparisons ignore formatting but not backend changes' {
    $left = @{ properties = @{ value = '<policies><inbound><set-backend-service backend-id="one" /></inbound></policies>' } }
    $right = @{ properties = @{ value = "<policies>`n  <inbound><set-backend-service backend-id=`"one`"/></inbound>`n</policies>" } }
    Assert (Test-DesiredResource policy $left $right) 'Formatting alone should not fail policy verification.'
    $right.properties.value = $right.properties.value.Replace('one', 'two')
    Assert (-not (Test-DesiredResource policy $left $right)) 'Changed backend must fail verification.'
}
Run-Test 'Reused target fragments cannot hide source endpoints behind replacements' {
    $fixture = New-Fixture
    $script:Resources["$script:Source/apis/inference-api/policies/policy"].properties.value = `
        '<policies><inbound><include-fragment fragment-id="source-fragment" /><set-backend-service backend-id="source-foundry" /></inbound></policies>'
    Add-FixtureResource "$script:Target/policyFragments/target-fragment" @{
        format = 'rawxml'; value = "<fragment><set-backend-service base-url=`"$script:NewOrigin/openai/v1`" /></fragment>"
    }
    $fixture.package = "$($fixture.directory)/fragment-export"
    & "$migration/Export-ApimApis.ps1" -SourceServiceId $script:Source -OutputDirectory $fixture.package | Out-Null
    $fixture.mapping.policyFragments.'source-fragment' = 'target-fragment'
    Write-Json $fixture.mappingPath $fixture.mapping
    Expect-Failure { New-ApimMigrationPlan $fixture.package $fixture.mappingPath $script:Target } 'source endpoint'
    Assert ($script:Writes.Count -eq 0) 'Bad fragment must be rejected before ARM writes.'
}
Run-Test 'Named-value secrets are omitted and reuse requires review' {
    $fixture = New-Fixture
    $script:Resources["$script:Source/apis/inference-api/policies/policy"].properties.value = `
        '<policies><inbound><set-header name="X-Test" exists-action="override"><value>{{source-secret}}</value></set-header><set-backend-service backend-id="source-foundry" /></inbound></policies>'
    Add-FixtureResource "$script:Source/namedValues/source-secret-id" @{
        displayName = 'source-secret'; secret = $true; value = 'synthetic-secret-not-for-export'
    }
    Add-FixtureResource "$script:Target/namedValues/target-secret-id" @{
        displayName = 'existing-secret'; secret = $true
    }
    $fixture.package = "$($fixture.directory)/named-value-export"
    & "$migration/Export-ApimApis.ps1" -SourceServiceId $script:Source -OutputDirectory $fixture.package | Out-Null
    Assert (-not (Get-Content "$($fixture.package)/dependencies/inventory.json" -Raw).Contains('synthetic-secret-not-for-export')) 'Inventory must omit secret values.'
    $fixture.mapping.namedValues.'source-secret' = 'target-secret-id'
    Write-Json $fixture.mappingPath $fixture.mapping
    Expect-Failure { New-ApimMigrationPlan $fixture.package $fixture.mappingPath $script:Target } 'review'
    $fixture.mapping.reviewedSecretNamedValues = @('target-secret-id')
    Write-Json $fixture.mappingPath $fixture.mapping
    $plan = New-ApimMigrationPlan $fixture.package $fixture.mappingPath $script:Target
    Assert ((ConvertTo-Json $plan.steps -Depth 100).Contains('{{existing-secret}}')) 'Policy placeholder must use target display name.'
}
Run-Test 'Existing backend pools validate every member and reject cycles' {
    $fixture = New-Fixture
    Add-FixtureResource "$script:Target/backends/existing-pool" @{
        type = 'Pool'; pool = @{ services = @(@{ id = '/backends/existing-foundry' }) }
    }
    $fixture.mapping.backends.'source-foundry' = 'existing-pool'
    Write-Json $fixture.mappingPath $fixture.mapping
    [void](New-ApimMigrationPlan $fixture.package $fixture.mappingPath $script:Target)
    $script:Resources["$script:Target/backends/existing-pool"].properties.pool.services = @(@{ id = '/backends/existing-pool' })
    Expect-Failure { New-ApimMigrationPlan $fixture.package $fixture.mappingPath $script:Target } 'cycle'
}
Run-Test 'Diagnostics reference target loggers, never source resource IDs' {
    $fixture = New-Fixture
    Add-FixtureResource "$script:Source/loggers/source-logger" @{ loggerType = 'azureMonitor' }
    Add-FixtureResource "$script:Target/loggers/target-logger" @{ loggerType = 'azureMonitor' }
    Add-FixtureResource "$script:Source/apis/inference-api/diagnostics/azuremonitor" @{
        loggerId = "$script:Source/loggers/source-logger"; verbosity = 'verbose'; metrics = $true
    }
    $fixture.package = "$($fixture.directory)/diagnostic-export"
    & "$migration/Export-ApimApis.ps1" -SourceServiceId $script:Source -OutputDirectory $fixture.package | Out-Null
    Expect-Failure { New-ApimMigrationPlan $fixture.package $fixture.mappingPath $script:Target } 'loggers mapping'
    $fixture.mapping.loggers.'source-logger' = 'target-logger'
    Write-Json $fixture.mappingPath $fixture.mapping
    $plan = New-ApimMigrationPlan $fixture.package $fixture.mappingPath $script:Target
    $diagnostic = @($plan.steps | Where-Object kind -eq 'diagnostic')[0]
    Assert ($diagnostic.body.properties.loggerId -eq "$script:Target/loggers/target-logger") 'Diagnostic must bind to destination logger.'
}
Run-Test 'Operation guards protect existing policies that omit base inheritance' {
    $fixture = New-Fixture -ExistingApi
    Add-FixtureResource "$script:Target/apis/inference-api/operations/createResponse" @{
        displayName = 'Old operation'; method = 'POST'; urlTemplate = '/old-responses'
    }
    Add-FixtureResource "$script:Target/apis/inference-api/operations/createResponse/policies/policy" @{
        format = 'rawxml'
        value = '<policies><inbound><return-response><set-status code="200" reason="Old response" /></return-response></inbound></policies>'
    }
    $global:ApimAssertGuards = $true
    & "$migration/Import-ApimApis.ps1" -PackageDirectory $fixture.package -TargetServiceId $script:Target `
        -MappingFile $fixture.mappingPath -AllowOverwrite -Apply -ConfirmPrerequisites `
        -BackupDirectory "$($fixture.directory)/guard-backup" -Confirm:$false | Out-Null
    Assert ($script:Resources["$script:Target/apis/inference-api/operations/createResponse"].properties.urlTemplate -eq '/responses') 'Operation must be updated after guard check.'
}
Run-Test 'ARM asynchronous writes use safe same-subscription status polling' {
    $fixture = New-Fixture
    $global:ApimNextAsyncUrl = 'https://management.azure.com/subscriptions/22222222-2222-2222-2222-222222222222/operationStatuses/offline'
    & "$migration/Import-ApimApis.ps1" -PackageDirectory $fixture.package -TargetServiceId $script:Target `
        -MappingFile $fixture.mappingPath -Apply -ConfirmPrerequisites `
        -BackupDirectory "$($fixture.directory)/async-backup" -Confirm:$false | Out-Null
    Assert ((Read-Json "$($fixture.directory)/async-backup/journal.json").status -eq 'completed') 'Async apply must complete without a real wait/network request.'
    $global:ApimNextAsyncUrl = 'https://untrusted.example/operation'
    Expect-Failure {
        Invoke-ApimRest PUT "$script:Target/backends/another" '2025-03-01-preview' -Body @{ properties = @{ url = "$script:OldOrigin/openai/v1" } }
    } 'unsafe'
}
Run-Test 'Rollback refuses post-import edits' {
    $fixture = New-Fixture
    $backup = "$($fixture.directory)/conflict-backup"
    & "$migration/Import-ApimApis.ps1" -PackageDirectory $fixture.package -TargetServiceId $script:Target `
        -MappingFile $fixture.mappingPath -Apply -ConfirmPrerequisites -BackupDirectory $backup -Confirm:$false | Out-Null
    $journal = Read-Json "$backup/journal.json"
    $pending = @($journal.entries | Where-Object { -not $_.netNoChange })
    $last = $pending[-1]
    $script:Resources[$last.resourceId].properties.value = '<policies><inbound><base /></inbound><outbound><base /></outbound></policies>'
    $before = $script:Writes.Count
    Expect-Failure {
        & "$migration/Restore-ApimMigration.ps1" -JournalFile "$backup/journal.json" `
            -TargetServiceId $script:Target -Apply -RemoveCreatedResources -Confirm:$false
    } 'Target changed'
    Assert ($script:Writes.Count -eq $before) 'Post-import edits must not be discarded.'
}
Write-Host "$script:Passed offline migration tests passed. No Azure or model requests were made."
Write-Host "Synthetic test artifacts retained at: $root"
