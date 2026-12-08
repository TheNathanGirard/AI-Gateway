#Requires -Version 7.0
# Dot-source ApimMigration.Common.ps1 before this file.

function ConvertTo-CanonicalValue($Value) {
    if ($Value -is [Collections.IDictionary]) {
        $ordered = [ordered]@{}
        foreach ($key in @($Value.Keys | Sort-Object)) { $ordered[$key] = ConvertTo-CanonicalValue $Value[$key] }
        return $ordered
    }
    if ($Value -is [Collections.IEnumerable] -and $Value -isnot [string]) {
        $array = @()
        foreach ($item in $Value) { $array += ,(ConvertTo-CanonicalValue $item) }
        return ,$array
    }
    return $Value
}

function Get-ValueHash($Value) {
    $text = ConvertTo-Json -InputObject (ConvertTo-CanonicalValue $Value) -Depth 100 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($text)
    $algorithm = [Security.Cryptography.SHA256]::Create()
    try { $hash = $algorithm.ComputeHash($bytes) }
    finally { $algorithm.Dispose() }
    return [BitConverter]::ToString($hash).Replace('-', '')
}

function Test-DesiredSubset($Expected, $Actual) {
    if ($Expected -is [Collections.IDictionary]) {
        if ($Actual -isnot [Collections.IDictionary]) { return $false }
        foreach ($key in $Expected.Keys) {
            if (-not $Actual.Contains($key) -or -not (Test-DesiredSubset $Expected[$key] $Actual[$key])) { return $false }
        }
        return $true
    }
    if ($Expected -is [array]) {
        if ($Actual -isnot [array] -or $Expected.Count -ne $Actual.Count) { return $false }
        for ($i = 0; $i -lt $Expected.Count; $i++) {
            if (-not (Test-DesiredSubset $Expected[$i] $Actual[$i])) { return $false }
        }
        return $true
    }
    return (Get-ValueHash $Expected) -eq (Get-ValueHash $Actual)
}

function Get-XmlShape($Node) {
    $attributes = @{}
    if ($Node.Attributes) {
        foreach ($attribute in $Node.Attributes) { $attributes[$attribute.Name] = $attribute.Value }
    }
    $children = @()
    foreach ($child in $Node.ChildNodes) {
        if ($child.NodeType -in @([Xml.XmlNodeType]::Comment, [Xml.XmlNodeType]::Whitespace)) { continue }
        $children += ,(Get-XmlShape $child)
    }
    return @{ name = $Node.Name; attributes = $attributes; children = $children; value = $Node.Value }
}

function Test-DesiredResource([string]$Kind, $Expected, $Actual) {
    if ($Kind -eq 'policy') {
        $left = Read-PolicyDocument $Expected.properties.value
        $right = Read-PolicyDocument $Actual.properties.value
        return (Get-ValueHash (Get-XmlShape $left.DocumentElement)) -eq
            (Get-ValueHash (Get-XmlShape $right.DocumentElement))
    }
    return Test-DesiredSubset $Expected.properties $Actual.properties
}

function Assert-NoSourceEndpoints([string]$Text, $Context) {
    foreach ($origin in $Context.forbiddenOrigins) {
        if ($origin -and $Text.IndexOf($origin, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
            throw 'An imported payload still references a source endpoint. Add an explicit mapping to existing infrastructure.'
        }
    }
    if ($Context.source -ne $Context.target -and $Text.Contains($Context.source)) {
        throw 'Unmapped source APIM resource ID remains in the payload.'
    }
}

function Convert-MappedText([string]$Text, $Context) {
    $Text = $Text.Replace($Context.source, $Context.target)
    $replacements = $Context.mapping['stringReplacements']
    if ($replacements) {
        foreach ($key in @($replacements.Keys | Sort-Object Length -Descending)) {
            if (-not $key) { throw 'Empty string replacement is not allowed.' }
            $Text = $Text.Replace([string]$key, [string]$replacements[$key])
        }
    }
    Assert-NoSourceEndpoints $Text $Context
    return $Text
}

function Convert-MappedBody($Body, $Context) {
    $text = Convert-MappedText (ConvertTo-Json -InputObject $Body -Depth 100 -Compress) $Context
    return ($text | ConvertFrom-Json -AsHashtable -Depth 100)
}

function Get-SourceReferenceName([string]$Id) {
    return Assert-ResourceName (($Id.TrimEnd('/') -split '/')[-1])
}

function Get-TargetResource([string]$Kind, [string]$Id, $Context) {
    [void](Assert-ResourceName $Id)
    $key = "$Kind/$Id"
    if (-not $Context.cache.ContainsKey($key)) {
        $Context.cache[$key] = Invoke-ApimRest GET "$($Context.target)/$key" $Context.version -AllowNotFound
    }
    return $Context.cache[$key]
}

function Assert-ExistingFoundryBackend([string]$Id, $Resource, $Context, [string]$ExpectedUrl = '', $Visited = $null) {
    if ($null -eq $Visited) { $Visited = [Collections.Generic.HashSet[string]]::new() }
    if (-not $Visited.Add($Id)) { throw 'Backend pool has a cycle.' }
    $properties = $Resource.properties
    if ($properties['type'] -eq 'Pool') {
        if (-not $properties['pool'] -or -not $properties.pool.services.Count) { throw 'Empty target backend pool.' }
        foreach ($member in $properties.pool.services) {
            $memberId = Get-SourceReferenceName $member.id
            $target = Get-TargetResource backends $memberId $Context
            if ($null -eq $target) { throw 'A target backend pool member does not exist.' }
            Assert-ExistingFoundryBackend $memberId $target.data $Context '' $Visited
        }
    }
    else {
        $url = [string]$properties['url']
        $origin = Get-UrlOrigin $url
        if ($origin -notin $Context.allowedOrigins) { throw 'Backend does not point to an explicitly approved EXISTING Foundry origin.' }
        if ($ExpectedUrl -and $url.TrimEnd('/') -ne $ExpectedUrl.TrimEnd('/')) { throw 'Target backend URL differs from its expectedUrl mapping.' }
        if (-not $properties['credentials'] -or -not $properties.credentials['managedIdentity'] -or
            $properties.credentials.managedIdentity.resource.TrimEnd('/') -ne 'https://cognitiveservices.azure.com') {
            throw 'Target Foundry backend must use managed identity with the Cognitive Services audience.'
        }
    }
    [void]$Visited.Remove($Id)
}

function Resolve-MigrationReference([string]$Kind, [string]$SourceId, $Context) {
    $name = if ($Kind -eq 'namedValues') { $SourceId } else { Get-SourceReferenceName $SourceId }
    $map = $Context.mapping[$Kind]
    if (-not $map -or -not $map.ContainsKey($name)) { throw "Missing explicit $Kind mapping for '$name'." }
    $entry = $map[$name]
    $id = if ($entry -is [string]) { $entry } else { $entry['targetId'] }
    [void](Assert-ResourceName $id)
    $target = Get-TargetResource $Kind $id $Context
    if ($Kind -eq 'backends') {
        if ($entry -is [string] -or -not $entry['expectedUrl']) {
            # Pools have no URL: their approved origins are checked recursively.
            if ($null -eq $target -or $target.data.properties['type'] -ne 'Pool') {
                throw 'Concrete backend mappings require targetId and expectedUrl.'
            }
        }
        if ($null -eq $target) {
            if ($entry -is [string] -or $entry['createIfMissing'] -ne $true) { throw 'Mapped target backend does not exist.' }
            $origin = Get-UrlOrigin $entry.expectedUrl
            if ($origin -notin $Context.allowedOrigins) { throw 'New backend URL is not an approved existing Foundry origin.' }
            $mi = @{ resource = 'https://cognitiveservices.azure.com' }
            if ($entry['managedIdentityClientId']) { $mi.clientId = $entry.managedIdentityClientId }
            $body = @{ properties = @{
                url = $entry.expectedUrl; protocol = 'http'
                description = 'Existing Foundry backend for imported APIs'
                credentials = @{ managedIdentity = $mi }
            }}
            $target = @{ data = $body; etag = ''; status = 0 }
            $Context.cache["backends/$id"] = $target
            Add-MigrationStep $Context backend "$($Context.target)/backends/$id" $body $null
        }
        $expectedUrl = if ($entry -is [string]) { '' } else { [string]$entry['expectedUrl'] }
        Assert-ExistingFoundryBackend $id $target.data $Context $expectedUrl
    }
    elseif ($null -eq $target) { throw "Mapped target $Kind resource does not exist: '$id'." }
    if ($Kind -eq 'namedValues') {
        if ($target.data.properties['secret']) {
            if ($id -notin @($Context.mapping['reviewedSecretNamedValues'])) {
                throw 'Secret named value cannot be inspected. Review it separately and list its target ID in reviewedSecretNamedValues.'
            }
        }
        elseif ($target.data.properties['value']) {
            Assert-NoSourceEndpoints ([string]$target.data.properties.value) $Context
        }
        return [string]$target.data.properties.displayName
    }
    if ($Kind -eq 'policyFragments' -and $Context.fragmentChecks.Add($id)) {
        # Reuse, do not overwrite, target fragments. Validate their own references
        # recursively against existing target infrastructure.
        Test-TargetFragment $target.data.properties.value $Context
    }
    return $id
}

function Test-TargetFragment([string]$Text, $Context) {
    # Target fragments are reused unchanged. Never "validate" a rewritten copy
    # and then leave the real dependency pointing at a source endpoint.
    Assert-NoSourceEndpoints $Text $Context
    foreach ($reference in @(Get-StaticPolicyReferences $Text)) {
        $id = Get-SourceReferenceName $reference.id
        if ($reference.kind -eq 'namedValues') {
            $found = @(Get-ApimList "$($Context.target)/namedValues" $Context.version |
                Where-Object { $_.properties.displayName -eq $reference.id })
            if ($found.Count -ne 1) { throw 'Target fragment has an unresolved named value.' }
            $value = (Get-TargetResource namedValues $found[0].name $Context).data.properties
            if ($value['secret']) {
                if ($found[0].name -notin @($Context.mapping['reviewedSecretNamedValues'])) {
                    throw 'Target fragment uses an unreviewed secret named value.'
                }
            }
            elseif ($value['value']) { Assert-NoSourceEndpoints ([string]$value.value) $Context }
            continue
        }
        $target = Get-TargetResource $reference.kind $id $Context
        if ($null -eq $target) { throw 'Target fragment has an unresolved resource reference.' }
        if ($reference.kind -eq 'backends') { Assert-ExistingFoundryBackend $id $target.data $Context }
        if ($reference.kind -eq 'policyFragments' -and $Context.fragmentChecks.Add($id)) {
            Test-TargetFragment $target.data.properties.value $Context
        }
    }
    Test-PolicyRouting $Text $Context
}

function Test-PolicyRouting([string]$Text, $Context) {
    $document = Read-PolicyDocument $Text
    foreach ($node in $document.SelectNodes('//set-backend-service[@base-url]')) {
        $url = $node.GetAttribute('base-url')
        if ($url -match '^@|{{' -or (Get-UrlOrigin $url) -notin $Context.allowedOrigins) {
            throw 'Policy base-url must be a concrete approved existing Foundry URL.'
        }
    }
}

function Convert-MappedPolicy([string]$Text, $Context) {
    # Map resource identifiers structurally, not by substring replacement.
    $document = Read-PolicyDocument $Text
    foreach ($pair in @(@('backends', 'backend-id'), @('policyFragments', 'fragment-id'), @('loggers', 'logger-id'))) {
        foreach ($node in $document.SelectNodes("//*[@$($pair[1])]")) {
            $sourceId = $node.GetAttribute($pair[1])
            if ($sourceId -match '^@|{{') { throw 'Dynamic dependency IDs are unsupported; review policy manually.' }
            $targetId = Resolve-MigrationReference $pair[0] $sourceId $Context
            $node.SetAttribute($pair[1], $targetId)
        }
    }
    $text = $document.OuterXml
    foreach ($match in [regex]::Matches($text, '{{([^{}]+)}}')) {
        $name = $match.Groups[1].Value
        $displayName = Resolve-MigrationReference namedValues $name $Context
        $text = $text.Replace("{{$name}}", "{{$displayName}}")
    }
    $text = Convert-MappedText $text $Context
    Test-PolicyRouting $text $Context
    return @{ properties = @{ format = 'rawxml'; value = $text } }
}

function Add-MigrationStep($Context, [string]$Kind, [string]$ResourceId, $Body, $Existing = $null) {
    if ($Context.stepIds.Contains($ResourceId)) { return }
    if ($Kind -eq 'backend') { $existing = $Existing }
    else {
        $query = if ($Kind -eq 'policy') { '&format=rawxml' } else { '' }
        $existing = Invoke-ApimRest GET $ResourceId $Context.version -Query $query -AllowNotFound
    }
    if ($Kind -eq 'api') {
        # Preserve the target's current revision rather than transferring the
        # source revision number or creating/releasing a new revision.
        $Body.properties.apiRevision = if ($null -ne $existing -and $existing.data.properties['apiRevision']) {
            $existing.data.properties.apiRevision
        } else { '1' }
        [void]$Body.properties.Remove('apiRevisionDescription')
        if ($null -ne $existing -and $existing.data.properties.ContainsKey('apiRevisionDescription')) {
            $Body.properties.apiRevisionDescription = $existing.data.properties.apiRevisionDescription
        }
    }
    $changed = $null -eq $existing -or -not (Test-DesiredResource $Kind $Body $existing.data)
    if ($changed -and $null -ne $existing -and -not $Context.allowOverwrite) {
        throw 'An existing target resource would change. Preview with -AllowOverwrite after reviewing the target backup strategy.'
    }
    [void]$Context.stepIds.Add($ResourceId)
    $Context.steps.Add(@{
        kind = $Kind; resourceId = $ResourceId; body = $Body; changed = $changed
        exists = $null -ne $existing
        before = if ($null -ne $existing) { $existing.data } else { $null }
        beforeEtag = if ($null -ne $existing) { $existing.etag } else { '' }
    })
}

function New-ApimMigrationPlan {
    param(
        [string]$PackageDirectory, [string]$MappingFile, [string]$TargetServiceId,
        [string[]]$ApiIds = @(), [switch]$AllowOverwrite
    )
    $manifest = Get-PackageManifest $PackageDirectory
    $mapping = Read-Json $MappingFile
    $target = Assert-ServiceId $TargetServiceId
    if ($manifest.sourceServiceId -eq $target) { throw 'Source and target services must differ. Use the rollback script for target backups.' }
    if ($mapping['formatVersion'] -ne 1 -or -not $mapping['existingFoundryOrigins']) { throw 'Mapping requires formatVersion=1 and existingFoundryOrigins.' }
    if ($mapping['diagnosticsMode'] -and $mapping.diagnosticsMode -notin @('map', 'skip')) {
        throw 'diagnosticsMode must be map or skip.'
    }
    $allowedOrigins = @()
    foreach ($origin in $mapping.existingFoundryOrigins) {
        $normalized = Get-UrlOrigin $origin
        if ([string]$origin -ne $normalized) { throw 'existingFoundryOrigins must be HTTPS origins without paths or trailing slashes.' }
        $allowedOrigins += $normalized
    }
    $inventory = Read-Json "$PackageDirectory/dependencies/inventory.json"
    $sourceService = Read-Json "$PackageDirectory/audit/service.json"
    $forbiddenOrigins = @()
    if ($sourceService.properties['gatewayUrl']) { $forbiddenOrigins += Get-UrlOrigin $sourceService.properties.gatewayUrl }
    foreach ($backend in $inventory.backends) {
        $url = $backend.properties['url']
        if ($url -and $url -match '^https://') {
            $origin = Get-UrlOrigin $url
            if ($origin -in $allowedOrigins) {
                throw 'Mapping approves a SOURCE backend origin. This workflow requires a distinct EXISTING Foundry backend, not the newly deployed one.'
            }
            if ($origin -notin $allowedOrigins) { $forbiddenOrigins += $origin }
        }
    }
    $context = @{
        source = $manifest.sourceServiceId; target = $target; mapping = $mapping
        version = $manifest.apiVersion; allowedOrigins = $allowedOrigins
        forbiddenOrigins = @($forbiddenOrigins | Select-Object -Unique)
        cache = @{}; steps = [Collections.Generic.List[object]]::new()
        stepIds = [Collections.Generic.HashSet[string]]::new()
        fragmentChecks = [Collections.Generic.HashSet[string]]::new()
        allowOverwrite = [bool]$AllowOverwrite
    }
    $targetService = (Invoke-ApimRest GET $target $context.version).data
    $targetApis = @(Get-ApimList "$target/apis" $context.version)
    $selected = @($manifest.apis)
    if ($ApiIds.Count) {
        foreach ($id in $ApiIds) {
            if ($id -notin $manifest.apis.id) { throw 'Selected API is not in the package.' }
        }
        $selected = @($selected | Where-Object { $_.id -in $ApiIds })
    }
    $bindings = @()
    foreach ($api in $selected) {
        $directory = Join-Path $PackageDirectory $api.directory
        $id = $api.id
        if ($mapping['apiIds'] -and $mapping.apiIds.ContainsKey($id)) { $id = $mapping.apiIds[$id] }
        [void](Assert-ResourceName $id)
        if ($id -in @($bindings | ForEach-Object { $_.targetId })) { throw 'Multiple source APIs map to the same target API ID.' }
        $root = "$target/apis/$id"
        $body = Get-WritableProperties api (Read-Json "$directory/api.json")
        if ($mapping['apiOverrides'] -and $mapping.apiOverrides.ContainsKey($api.id)) {
            $overrides = $mapping.apiOverrides[$api.id]
            $supported = (Get-WritableProperties api @{ properties = $overrides }).properties
            if ($supported.Count -ne $overrides.Count -or
                $overrides.ContainsKey('apiRevision') -or $overrides.ContainsKey('apiRevisionDescription')) {
                throw 'API override contains unsupported fields. Target revision numbers/descriptions are always preserved.'
            }
            foreach ($key in $mapping.apiOverrides[$api.id].Keys) { $body.properties[$key] = $mapping.apiOverrides[$api.id][$key] }
            $body = Get-WritableProperties api $body
        }
        if ($body.properties['apiVersionSetId']) {
            $versionId = Resolve-MigrationReference apiVersionSets $body.properties.apiVersionSetId $context
            $body.properties.apiVersionSetId = "$target/apiVersionSets/$versionId"
        }
        $auth = $body.properties['authenticationSettings']
        if ($auth) {
            foreach ($setting in @($auth['oAuth2']) + @($auth['oAuth2AuthenticationSettings'])) {
                if ($setting -and $setting['authorizationServerId']) {
                    $setting.authorizationServerId = Resolve-MigrationReference authorizationServers $setting.authorizationServerId $context
                }
            }
            foreach ($setting in @($auth['openid']) + @($auth['openidAuthenticationSettings'])) {
                if ($setting -and $setting['openidProviderId']) {
                    $setting.openidProviderId = Resolve-MigrationReference openidConnectProviders $setting.openidProviderId $context
                }
            }
        }
        if ($body.properties['subscriptionKeyParameterNames'] -and
            -not $body.properties.subscriptionKeyParameterNames.ContainsKey('bearer')) {
            throw 'Bearer-key recognition was not returned by ARM. Supply it explicitly in apiOverrides; it must not silently change.'
        }
        $body = Convert-MappedBody $body $context
        if ($body.properties['serviceUrl'] -and
            (Get-UrlOrigin $body.properties.serviceUrl) -notin $context.allowedOrigins) {
            throw 'API serviceUrl is not an approved existing Foundry URL. Add a mapping or explicit apiOverride.'
        }
        $collisions = @($targetApis | Where-Object {
            $_.name -ne $id -and $_.name -notmatch ';rev=' -and
            $_.properties.path.Trim('/') -eq $body.properties.path.Trim('/') -and
            $_.properties['apiVersion'] -eq $body.properties['apiVersion']
        })
        if ($collisions.Count) { throw 'Target API path/version collides with another API. Map API ID/path explicitly.' }
        Add-MigrationStep $context api $root $body
        $operationFiles = @(Get-ChildItem -LiteralPath "$directory/operations" -Filter operation.json -Recurse -File -ErrorAction SilentlyContinue)
        $operationIds = @($operationFiles | ForEach-Object { Split-Path -Leaf (Split-Path -Parent $_.FullName) })
        $existingApi = Invoke-ApimRest GET $root $context.version -AllowNotFound
        if ($null -ne $existingApi) {
            $extra = @(Get-ApimList "$root/operations" $context.version | Where-Object { $_.name -notin $operationIds })
            if ($extra.Count) { throw 'Target API contains operations absent from the source package. Use a fresh API ID/path or back up and remove obsolete operations explicitly.' }
        }
        if (Test-Path -LiteralPath "$directory/schemas") {
            foreach ($file in Get-ChildItem -LiteralPath "$directory/schemas" -Filter '*.json' -File) {
                $schemaId = Assert-ResourceName $file.BaseName
                $schema = Convert-MappedBody (Get-WritableProperties schema (Read-Json $file.FullName)) $context
                Add-MigrationStep $context schema "$root/schemas/$schemaId" $schema
            }
        }
        foreach ($file in $operationFiles) {
            $operationId = Assert-ResourceName (Split-Path -Leaf (Split-Path -Parent $file.FullName))
            $operation = Get-WritableProperties operation (Read-Json $file.FullName)
            [void]$operation.properties.Remove('policies')
            $operation = Convert-MappedBody $operation $context
            Add-MigrationStep $context operation "$root/operations/$operationId" $operation
        }
        $policyLocations = @(@{ file = "$directory/policy.xml"; root = $root })
        foreach ($file in $operationFiles) {
            $operationId = Split-Path -Leaf (Split-Path -Parent $file.FullName)
            $policyLocations += @{ file = Join-Path $file.DirectoryName 'policy.xml'; root = "$root/operations/$operationId" }
        }
        foreach ($location in $policyLocations) {
            if (Test-Path -LiteralPath $location.file) {
                $policy = Convert-MappedPolicy (Get-Content -LiteralPath $location.file -Raw) $context
                Add-MigrationStep $context policy "$($location.root)/policies/policy" $policy
            }
            elseif ($null -ne (Get-PolicyXml $location.root $context.version)) {
                throw 'Target has a policy absent in the source. Back it up and remove it explicitly, or choose a fresh API ID/path.'
            }
        }
        if ($mapping['diagnosticsMode'] -ne 'skip' -and (Test-Path -LiteralPath "$directory/diagnostics")) {
            foreach ($file in Get-ChildItem -LiteralPath "$directory/diagnostics" -Filter '*.json' -File) {
                $diagnosticId = Assert-ResourceName $file.BaseName
                $diagnostic = Get-WritableProperties diagnostic (Read-Json $file.FullName)
                $logger = Resolve-MigrationReference loggers $diagnostic.properties.loggerId $context
                $diagnostic.properties.loggerId = "$target/loggers/$logger"
                $diagnostic = Convert-MappedBody $diagnostic $context
                Add-MigrationStep $context diagnostic "$root/diagnostics/$diagnosticId" $diagnostic
            }
        }
        $bindings += @{ sourceId = $api.id; targetId = $id; path = $body.properties.path }
    }
    # Backend creations precede APIs and their policies, even when discovered
    # while rewriting an operation-level policy.
    $steps = @($context.steps | Sort-Object { if ($_.kind -eq 'backend') { 0 } else { 1 } } -Stable)
    $backendSteps = @($steps | Where-Object { $_.kind -eq 'backend' })
    $backendReferences = @($context.cache.Keys | Where-Object { $_ -like 'backends/*' })
    if (($backendSteps.Count -or $backendReferences.Count) -and
        (-not $targetService['identity'] -or $targetService.identity['type'] -notmatch 'SystemAssigned|UserAssigned')) {
        throw 'Target APIM has no managed identity. Configure its identity and permissions before import.'
    }
    return @{
        formatVersion = 1; createdUtc = [DateTime]::UtcNow.ToString('o')
        sourceServiceId = $context.source; targetServiceId = $target; apiVersion = $context.version
        bindings = $bindings; steps = $steps; diagnosticsMode = $mapping['diagnosticsMode']
        approvedExistingFoundryOrigins = $allowedOrigins
        backendBindings = @($context.cache.Keys | Where-Object { $_ -like 'backends/*' } | ForEach-Object {
            $resource = $context.cache[$_].data
            @{
                targetId = $_.Substring('backends/'.Length)
                url = $resource.properties['url']
                type = $resource.properties['type']
            }
        })
        warnings = @(
            'Apply temporarily guards changed APIs with a 503 deny policy until their operations and final policies are ready. Plan a maintenance window or staged API IDs/paths.',
            'Existing service/product policies, product associations, and subscriptions are NOT overwritten.',
            'Review inherited <base/> policies, APIM tier/features, target identity RBAC, Graph consent, and network connectivity.',
            'Revision history, releases, model deployments, secrets and Azure Monitor diagnostic settings are not migrated.',
            'Existing extra schemas and diagnostics are preserved; inspect them for compatibility and logging/privacy.'
        )
    }
}
