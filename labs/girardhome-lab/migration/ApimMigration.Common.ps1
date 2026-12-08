#Requires -Version 7.0
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:ArmOrigin = 'https://management.azure.com'
$script:TokenCache = @{}

function Assert-ResourceName([string]$Name) {
    if ($Name -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,255}$') {
        throw 'Resource IDs must be simple names, not paths or revision identifiers.'
    }
    return $Name
}

function Assert-ServiceId([string]$Id) {
    $Id = $Id.TrimEnd('/')
    if ($Id -notmatch '^/subscriptions/([0-9a-fA-F-]{36})/resourceGroups/[^/?#]+/providers/Microsoft\.ApiManagement/service/[A-Za-z0-9-]+$') {
        throw 'Supply a full public-Azure APIM resource ID.'
    }
    $subscription = [Guid]::Empty
    if (-not [Guid]::TryParse($Matches[1], [ref]$subscription)) { throw 'APIM resource ID has an invalid subscription UUID.' }
    return $Id
}

function Get-UrlOrigin([string]$Url) {
    $uri = $null
    if (-not [Uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$uri) -or
        $uri.Scheme -ne 'https' -or $uri.UserInfo -or $uri.Query -or $uri.Fragment -or
        $Url -match '\s|[<>{}\\]') {
        throw 'Expected a concrete HTTPS URL without credentials, query, fragment or placeholders.'
    }
    return $uri.GetLeftPart([UriPartial]::Authority).TrimEnd('/')
}

function Resolve-MigrationPath([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { throw 'A filesystem path is required.' }
    $provider = $null
    $drive = $null
    try {
        $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath(
            $Path, [ref]$provider, [ref]$drive
        )
    }
    catch { throw 'Could not resolve the supplied filesystem path.' }
    if ($provider.Name -ne 'FileSystem') { throw 'Migration files must use the FileSystem provider.' }
    return $resolved
}

function Write-PrivateText([string]$Path, [string]$Text) {
    # .NET relative paths use Environment.CurrentDirectory, which can differ
    # from PowerShell's location after Set-Location. Resolve once through the
    # provider before both directory creation and .NET file writes.
    $Path = Resolve-MigrationPath $Path
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        [void](New-Item -ItemType Directory -Path $parent -Force)
    }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
    if (-not $IsWindows) {
        & chmod 600 -- $Path
        if ($LASTEXITCODE -ne 0) { throw 'Could not restrict output file permissions.' }
    }
}

function Write-Json([string]$Path, $Value) {
    Write-PrivateText $Path (ConvertTo-Json -InputObject $Value -Depth 100)
}

function Read-Json([string]$Path) {
    try { return (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable -Depth 100) }
    catch { throw 'Could not read configuration JSON; path/content details omitted.' }
}

function New-PrivateDirectory([string]$Path) {
    $Path = Resolve-MigrationPath $Path
    if (Test-Path -LiteralPath $Path) {
        throw 'Output directory already exists. Choose a new directory; existing exports/backups are never overwritten.'
    }
    [void](New-Item -ItemType Directory -Path $Path -Force)
    if (-not $IsWindows) {
        & chmod 700 -- $Path
        if ($LASTEXITCODE -ne 0) { throw 'Could not restrict output directory permissions.' }
    }
}

function Get-ArmToken([string]$SubscriptionId) {
    if ($script:TokenCache.ContainsKey($SubscriptionId) -and
        $script:TokenCache[$SubscriptionId].renewAt -gt [DateTime]::UtcNow) {
        return $script:TokenCache[$SubscriptionId].token
    }
    # Capture, never print, the token. Select the subscription explicitly so
    # source/target can be in different subscriptions with cached CLI logins.
    $oldPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $output = & az account get-access-token --subscription $SubscriptionId `
            --resource $script:ArmOrigin --output json --only-show-errors 2>$null
        $code = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $oldPreference }
    if ($code -ne 0) { throw 'Azure CLI authentication failed. Sign in to the required subscription/tenant.' }
    try { $result = ($output -join "`n") | ConvertFrom-Json -AsHashtable }
    catch { throw 'Azure CLI returned an invalid authentication response; details redacted.' }
    if (-not $result.accessToken) { throw 'Azure CLI returned no access token.' }
    $script:TokenCache[$SubscriptionId] = @{
        token = $result.accessToken
        renewAt = [DateTime]::UtcNow.AddMinutes(5)
    }
    if ($result['expires_on']) {
        $expires = [DateTimeOffset]::FromUnixTimeSeconds([long]$result.expires_on).UtcDateTime.AddMinutes(-2)
        if ($expires -lt $script:TokenCache[$SubscriptionId].renewAt) {
            $script:TokenCache[$SubscriptionId].renewAt = $expires
        }
    }
    return $result.accessToken
}

function Invoke-ApimRest {
    param(
        [ValidateSet('GET', 'PUT', 'DELETE')][string]$Method,
        [string]$ResourceId,
        [string]$ApiVersion,
        $Body = $null,
        [string]$Query = '',
        [string]$IfMatch = '',
        [switch]$AllowNotFound
    )
    if ($ResourceId -notmatch '^/subscriptions/([0-9a-fA-F-]{36})/') {
        throw 'ARM calls must use subscription-relative resource IDs.'
    }
    $subscription = $Matches[1]
    if ($ApiVersion -notmatch '^\d{4}-\d{2}-\d{2}(-preview)?$') { throw 'Invalid ARM API version.' }
    $headers = @{ Authorization = "Bearer $(Get-ArmToken $subscription)" }
    if ($IfMatch) { $headers['If-Match'] = $IfMatch }
    $parameters = @{
        Uri = "$script:ArmOrigin${ResourceId}?api-version=$ApiVersion$Query"
        Method = $Method
        Headers = $headers
        MaximumRedirection = 0
        TimeoutSec = 120
        SkipHttpErrorCheck = $true
        ErrorAction = 'Stop'
    }
    if ($null -ne $Body) {
        $parameters.Body = ConvertTo-Json -InputObject $Body -Depth 100 -Compress
        $parameters.ContentType = 'application/json'
    }
    try { $response = Invoke-WebRequest @parameters }
    catch { throw "ARM $Method request failed or timed out; details redacted. Inspect Azure before retrying writes." }
    $status = [int]$response.StatusCode
    if ($status -eq 404 -and $AllowNotFound) { return $null }
    if ($status -lt 200 -or $status -ge 300) {
        throw "ARM $Method returned HTTP $status. Response body omitted; inspect Azure diagnostics."
    }
    $data = @{}
    if ($response.Content) {
        try { $data = $response.Content | ConvertFrom-Json -AsHashtable -Depth 100 }
        catch { throw 'ARM returned invalid JSON; response body omitted.' }
    }
    $etag = ''
    if ($response.Headers.ContainsKey('ETag')) { $etag = [string]($response.Headers['ETag'] | Select-Object -First 1) }
    # Wait only for an ARM operation initiated by this write. Never forward the
    # token to a cross-origin/subscription poll URL. Timeouts remain journaled
    # as uncertain writes and must be reconciled before retry/rollback.
    if ($Method -ne 'GET' -and $status -eq 202) {
        $pollUrl = ''
        $statusEndpoint = $false
        foreach ($name in @('Azure-AsyncOperation', 'Location')) {
            if ($response.Headers.ContainsKey($name)) {
                $pollUrl = [string]($response.Headers[$name] | Select-Object -First 1)
                $statusEndpoint = $name -eq 'Azure-AsyncOperation'
                break
            }
        }
        if (-not $pollUrl) { throw 'ARM accepted an asynchronous write without a polling URL. Inspect Azure; do not immediately retry.' }
        $uri = [Uri]$pollUrl
        if ($uri.GetLeftPart([UriPartial]::Authority) -ne $script:ArmOrigin -or
            -not $uri.AbsolutePath.StartsWith("/subscriptions/$subscription/", [StringComparison]::OrdinalIgnoreCase)) {
            throw 'ARM returned an unsafe asynchronous operation URL.'
        }
        $deadline = [DateTime]::UtcNow.AddMinutes(5)
        while ($true) {
            $pollParameters = @{
                Uri = $pollUrl; Method = 'GET'
                Headers = @{ Authorization = "Bearer $(Get-ArmToken $subscription)" }
                MaximumRedirection = 0; TimeoutSec = 60; SkipHttpErrorCheck = $true
                ErrorAction = 'Stop'
            }
            try { $poll = Invoke-WebRequest @pollParameters }
            catch { throw 'ARM operation polling failed. Inspect Azure; the attempted write remains in the journal.' }
            if ([int]$poll.StatusCode -notin @(200, 201, 202)) { throw 'ARM operation polling failed; response body omitted.' }
            $state = ''
            if ($poll.Content) {
                try {
                    $progress = $poll.Content | ConvertFrom-Json -AsHashtable -Depth 100
                    $state = [string]$progress['status']
                    if (-not $state -and $progress['properties']) { $state = [string]$progress.properties['provisioningState'] }
                }
                catch { throw 'ARM polling returned invalid JSON; details omitted.' }
            }
            if ($state -in @('Failed', 'Canceled', 'Cancelled')) { throw 'ARM provisioning failed or was canceled; inspect Azure.' }
            if ($state -eq 'Succeeded' -or
                (-not $statusEndpoint -and -not $state -and [int]$poll.StatusCode -in @(200, 201))) { break }
            if ($statusEndpoint -and -not $state -and [int]$poll.StatusCode -eq 200) { throw 'ARM status endpoint returned no operation state.' }
            if ([DateTime]::UtcNow -ge $deadline) { throw 'ARM operation exceeded five minutes. Check Azure before retrying; timeout does not cancel provisioning.' }
            Start-Sleep -Seconds 2
        }
    }
    return @{ data = $data; etag = $etag; status = $status }
}

function Get-ApimList([string]$ResourceId, [string]$ApiVersion) {
    $items = [Collections.Generic.List[object]]::new()
    $query = ''
    $collectionId = $ResourceId
    $seen = [Collections.Generic.HashSet[string]]::new()
    do {
        $key = $ResourceId + $query
        if (-not $seen.Add($key) -or $seen.Count -gt 1000) { throw 'Unexpected ARM pagination.' }
        $result = Invoke-ApimRest GET $ResourceId $ApiVersion -Query $query
        if (-not $result.data.ContainsKey('value')) { throw 'ARM collection did not contain value.' }
        foreach ($item in $result.data.value) { $items.Add($item) }
        $next = $result.data['nextLink']
        if ($next) {
            $uri = [Uri]$next
            if ($uri.GetLeftPart([UriPartial]::Authority) -ne $script:ArmOrigin -or
                -not $uri.AbsolutePath.Equals($collectionId, [StringComparison]::OrdinalIgnoreCase)) {
                throw 'Unsafe ARM pagination URL.'
            }
            $ResourceId = $uri.AbsolutePath
            # Invoke-ApimRest supplies api-version; preserve only the remaining
            # paging parameters from the server.
            $parts = @($uri.Query.TrimStart('?').Split('&') | Where-Object { $_ -notmatch '^api-version=' })
            $query = if ($parts.Count) { '&' + ($parts -join '&') } else { '' }
        }
    } while ($next)
    return $items.ToArray()
}

function Get-PolicyXml([string]$ResourceId, [string]$ApiVersion) {
    $result = Invoke-ApimRest GET "$ResourceId/policies/policy" $ApiVersion -Query '&format=rawxml' -AllowNotFound
    if ($null -eq $result) { return $null }
    return [string]$result.data.properties.value
}

function Read-PolicyDocument([string]$Text) {
    # Disable external entities. Policies must be parseable XML for safe static
    # dependency discovery. Fail closed for unsupported raw XML/expression forms.
    $settings = [Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = [Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $reader = [Xml.XmlReader]::Create([IO.StringReader]::new($Text), $settings)
    $document = [Xml.XmlDocument]::new()
    $document.PreserveWhitespace = $true
    $document.XmlResolver = $null
    try { $document.Load($reader) }
    catch { throw 'Policy is not safe, parseable XML. Review it manually; no import was performed.' }
    finally { $reader.Dispose() }
    return ,$document
}

function Get-StaticPolicyReferences([string]$Text) {
    $document = Read-PolicyDocument $Text
    $references = @()
    foreach ($pair in @(
        @('backends', 'backend-id'), @('policyFragments', 'fragment-id'), @('loggers', 'logger-id')
    )) {
        foreach ($node in $document.SelectNodes("//*[@$($pair[1])]")) {
            $value = $node.GetAttribute($pair[1])
            if ($value -match '^@|{{') { throw 'Dynamic policy dependency IDs require manual migration; they cannot be mapped safely.' }
            $references += @{ kind = $pair[0]; id = $value; attribute = $pair[1] }
        }
    }
    foreach ($match in [regex]::Matches($Text, '{{([^{}]+)}}')) {
        $references += @{ kind = 'namedValues'; id = $match.Groups[1].Value; attribute = '' }
    }
    return $references
}

function Get-WritableProperties([string]$Kind, $Resource) {
    $allowed = switch ($Kind) {
        'api' { @('displayName', 'description', 'serviceUrl', 'path', 'protocols', 'apiType', 'type',
            'subscriptionRequired', 'subscriptionKeyParameterNames', 'authenticationSettings',
            'apiVersion', 'apiVersionSetId', 'apiVersionDescription', 'apiRevision', 'apiRevisionDescription',
            'contact', 'license', 'termsOfServiceUrl') }
        'operation' { @('displayName', 'method', 'urlTemplate', 'description', 'templateParameters', 'request', 'responses', 'policies') }
        'schema' { @('contentType', 'document') }
        'diagnostic' { @('alwaysLog', 'httpCorrelationProtocol', 'logClientIp', 'loggerId', 'metrics',
            'verbosity', 'sampling', 'frontend', 'backend', 'largeLanguageModel', 'operationNameFormat') }
        'policy' { @('format', 'value') }
        default { throw 'Unsupported writable resource kind.' }
    }
    $properties = @{}
    foreach ($name in $allowed) {
        if ($Resource.properties.ContainsKey($name)) { $properties[$name] = $Resource.properties[$name] }
    }
    return @{ properties = $properties }
}

function Export-ApiSnapshot([string]$ServiceId, [string]$ApiId, [string]$Directory, [string]$ApiVersion, [switch]$OpenApi) {
    [void](Assert-ResourceName $ApiId)
    $root = "$ServiceId/apis/$ApiId"
    $api = Invoke-ApimRest GET $root $ApiVersion
    $properties = $api.data.properties
    if (($properties['type'] -and $properties.type -ne 'http') -or
        ($properties['apiType'] -and $properties.apiType -ne 'http')) {
        throw 'Only HTTP APIs are supported by this migration tool. Export other API types separately.'
    }
    Write-Json "$Directory/api.json" $api.data
    $policy = Get-PolicyXml $root $ApiVersion
    if ($null -ne $policy) { Write-PrivateText "$Directory/policy.xml" $policy }
    foreach ($schema in @(Get-ApimList "$root/schemas" $ApiVersion)) {
        $name = Assert-ResourceName $schema.name
        $resource = Invoke-ApimRest GET "$root/schemas/$name" $ApiVersion
        Write-Json "$Directory/schemas/$name.json" $resource.data
    }
    foreach ($operation in @(Get-ApimList "$root/operations" $ApiVersion)) {
        $name = Assert-ResourceName $operation.name
        $resource = Invoke-ApimRest GET "$root/operations/$name" $ApiVersion
        Write-Json "$Directory/operations/$name/operation.json" $resource.data
        $policy = Get-PolicyXml "$root/operations/$name" $ApiVersion
        if ($null -ne $policy) { Write-PrivateText "$Directory/operations/$name/policy.xml" $policy }
    }
    foreach ($diagnostic in @(Get-ApimList "$root/diagnostics" $ApiVersion)) {
        $name = Assert-ResourceName $diagnostic.name
        $resource = Invoke-ApimRest GET "$root/diagnostics/$name" $ApiVersion
        Write-Json "$Directory/diagnostics/$name.json" $resource.data
    }
    $products = @(Get-ApimList "$root/products" $ApiVersion)
    Write-Json "$Directory/products.json" $products
    if ($OpenApi) {
        $export = Invoke-ApimRest GET $root $ApiVersion -Query '&format=openapi%2Bjson-link&export=true'
        $link = [string]$export.data.value.link
        $uri = [Uri]$link
        if ($uri.Scheme -ne 'https' -or $uri.Host -notmatch '\.blob\.core\.windows\.net$') {
            throw 'API export returned an unexpected storage host; SAS URL omitted.'
        }
        # Download immediately; the export link expires in five minutes. Do not
        # send an ARM bearer token to storage or persist the SAS URL.
        try { $download = Invoke-WebRequest -Uri $link -MaximumRedirection 0 -TimeoutSec 120 }
        catch { throw 'OpenAPI download failed; SAS URL omitted. Start a fresh export.' }
        try { $definition = $download.Content | ConvertFrom-Json -AsHashtable -Depth 100 }
        catch { throw 'Exported OpenAPI was not JSON.' }
        Write-Json "$Directory/openapi.json" $definition
    }
    return @{ id = $ApiId; directory = "apis/$ApiId"; path = $properties.path }
}

function Export-ServiceInventory([string]$ServiceId, [string]$Directory, [string]$ApiVersion) {
    $inventory = @{}
    foreach ($kind in @('backends', 'loggers', 'namedValues', 'policyFragments', 'apiVersionSets',
        'authorizationServers', 'openidConnectProviders')) {
        $resources = @()
        foreach ($item in @(Get-ApimList "$ServiceId/$kind" $ApiVersion)) {
            $name = Assert-ResourceName $item.name
            $resource = (Invoke-ApimRest GET "$ServiceId/$kind/$name" $ApiVersion).data
            # Inventory is not a secret-transfer mechanism. Policies/API metadata
            # remain private because they can themselves contain inline secrets.
            if ($kind -eq 'backends' -and $resource.properties.ContainsKey('credentials')) {
                $mi = $resource.properties.credentials['managedIdentity']
                $resource.properties.credentials = if ($mi) { @{ managedIdentity = $mi } } else { @{} }
            }
            if ($kind -eq 'loggers') { [void]$resource.properties.Remove('credentials') }
            if ($kind -eq 'namedValues' -and $resource.properties['secret']) { [void]$resource.properties.Remove('value') }
            if ($kind -eq 'authorizationServers') { [void]$resource.properties.Remove('clientSecret') }
            $resources += $resource
        }
        $inventory[$kind] = $resources
    }
    Write-Json "$Directory/dependencies/inventory.json" $inventory
    $policy = Get-PolicyXml $ServiceId $ApiVersion
    if ($null -ne $policy) { Write-PrivateText "$Directory/audit/service-policy.xml" $policy }
    $service = (Invoke-ApimRest GET $ServiceId $ApiVersion).data
    Write-Json "$Directory/audit/service.json" $service
    return $inventory
}

function Get-PackageManifest([string]$PackageDirectory) {
    $manifest = Read-Json "$PackageDirectory/manifest.json"
    if ($manifest['formatVersion'] -ne 1 -or $manifest['complete'] -ne $true) {
        throw 'Package is incomplete or uses an unsupported format.'
    }
    [void](Assert-ServiceId $manifest.sourceServiceId)
    foreach ($entry in $manifest.files) {
        $relative = [string]$entry.path
        if ($relative -match '\\|(^|/)\.\.(/|$)' -or $relative.StartsWith('/')) { throw 'Unsafe package path.' }
        $path = Join-Path $PackageDirectory $relative
        if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or
            (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $entry.sha256) {
            throw 'Package checksum mismatch. Re-export instead of editing package files; use mappings for changes.'
        }
    }
    foreach ($api in $manifest.apis) {
        [void](Assert-ResourceName $api.id)
        if ($api.directory -ne "apis/$($api.id)") { throw 'Unexpected API package directory.' }
    }
    return $manifest
}

function Write-PackageManifest([string]$Directory, [string]$SourceServiceId, [string]$ApiVersion, [array]$Apis) {
    $base = (Resolve-MigrationPath $Directory).TrimEnd([IO.Path]::DirectorySeparatorChar)
    $files = @()
    foreach ($file in Get-ChildItem -LiteralPath $Directory -File -Recurse) {
        $relative = [IO.Path]::GetRelativePath($base, $file.FullName).Replace('\', '/')
        if ($relative -eq 'manifest.json') { continue }
        $files += @{ path = $relative; sha256 = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash }
    }
    Write-Json "$Directory/manifest.json" @{
        formatVersion = 1; complete = $true; createdUtc = [DateTime]::UtcNow.ToString('o')
        sourceServiceId = $SourceServiceId; apiVersion = $ApiVersion; apis = $Apis; files = $files
    }
}
