#Requires -Version 7.0
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)][string]$PackageDirectory,
    [Parameter(Mandatory)][string]$TargetServiceId,
    [Parameter(Mandatory)][string]$MappingFile,
    [string[]]$ApiIds = @(),
    [switch]$AllowOverwrite,
    [switch]$ConfirmPrerequisites,
    [switch]$Apply,
    [string]$PlanOutput,
    [string]$BackupDirectory
)
. "$PSScriptRoot/ApimMigration.Common.ps1"
. "$PSScriptRoot/ApimMigration.Plan.ps1"
$PackageDirectory = Resolve-MigrationPath $PackageDirectory
$MappingFile = Resolve-MigrationPath $MappingFile
if ($PlanOutput) { $PlanOutput = Resolve-MigrationPath $PlanOutput }
if ($BackupDirectory) { $BackupDirectory = Resolve-MigrationPath $BackupDirectory }
$plan = New-ApimMigrationPlan -PackageDirectory $PackageDirectory -MappingFile $MappingFile `
    -TargetServiceId $TargetServiceId -ApiIds $ApiIds -AllowOverwrite:$AllowOverwrite
foreach ($warning in $plan.warnings) { Write-Warning $warning }
Write-Host "Approved EXISTING Foundry origins: $($plan.approvedExistingFoundryOrigins -join ', ')"
$plan.backendBindings | Select-Object targetId, url, type | Format-Table -AutoSize -Wrap | Out-Host
$plan.steps | Select-Object kind, @{ n = 'targetPath'; e = {
    $_.resourceId.Substring($plan.targetServiceId.Length)
}}, exists, changed | Format-Table -AutoSize -Wrap | Out-Host
if ($PlanOutput) {
    if (Test-Path -LiteralPath $PlanOutput) { throw 'PlanOutput already exists; choose a new file.' }
    Write-Json $PlanOutput $plan
}
$changes = @($plan.steps | Where-Object changed)
if (-not $Apply) {
    Write-Host "PREVIEW ONLY: $($changes.Count) resource change(s). No ARM writes were made."
    return
}
if (-not $changes.Count) { Write-Host 'Target already matches the mapped package.'; return }
if (-not $ConfirmPrerequisites) {
    throw 'Apply requires -ConfirmPrerequisites after reviewing identity/Graph/network/tier/inherited-policy requirements.'
}
if (-not $BackupDirectory) { throw 'Apply requires a new -BackupDirectory.' }
if (-not $PSCmdlet.ShouldProcess($plan.targetServiceId, "Apply $($changes.Count) mapped resource changes")) { return }

New-PrivateDirectory $BackupDirectory
Write-Warning 'Backup/journal files can contain inline policy secrets. Keep this private directory secured.'
$backupApis = @()
foreach ($binding in $plan.bindings) {
    $root = "$($plan.targetServiceId)/apis/$($binding.targetId)"
    $existing = Invoke-ApimRest GET $root $plan.apiVersion -AllowNotFound
    if ($null -ne $existing) {
        $backupApis += Export-ApiSnapshot $plan.targetServiceId $binding.targetId `
            "$BackupDirectory/apis/$($binding.targetId)" $plan.apiVersion
    }
}
[void](Export-ServiceInventory $plan.targetServiceId $BackupDirectory $plan.apiVersion)
Write-PackageManifest $BackupDirectory $plan.targetServiceId $plan.apiVersion $backupApis
$journal = @{
    formatVersion = 1; targetServiceId = $plan.targetServiceId; apiVersion = $plan.apiVersion
    createdUtc = [DateTime]::UtcNow.ToString('o'); status = 'applying'; entries = @()
}
$journalPath = "$BackupDirectory/journal.json"
Write-Json $journalPath $journal
$recorded = @{}
$guarded = [Collections.Generic.HashSet[string]]::new()
$denyBody = @{ properties = @{ format = 'rawxml'; value = @'
<policies><inbound><return-response><set-status code="503" reason="Migration in progress" /></return-response></inbound><backend /><outbound /><on-error /></policies>
'@ }}
$deferred = @($changes | Where-Object { $_.kind -eq 'policy' })

function Invoke-RecordedPut($step) {
        $query = if ($step.kind -eq 'policy') { '&format=rawxml' } else { '' }
        $fresh = Invoke-ApimRest GET $step.resourceId $plan.apiVersion -Query $query -AllowNotFound
        $known = $recorded[$step.resourceId]
        $expected = if ($known) { $known.after } else { $step.before }
        if ($null -ne $expected) {
            if ($null -eq $fresh -or (Get-ValueHash $fresh.data) -ne (Get-ValueHash $expected)) {
                throw 'Target changed since preflight. Stop and generate a fresh preview; earlier writes are journaled.'
            }
            if (-not $fresh.etag) { throw 'Target returned no ETag for an update. Refusing an unconditional overwrite.' }
        }
        elseif ($null -ne $fresh) { throw 'A resource appeared after preflight. Refusing to overwrite it.' }
        $entry = $known
        if (-not $entry) {
            $entry = @{
                kind = $step.kind; resourceId = $step.resourceId
                before = $step.before; desired = $step.body
                completed = $false; after = $null; restored = $false; netNoChange = $false
            }
            $journal.entries += $entry
            $recorded[$step.resourceId] = $entry
        }
        $entry.desired = $step.body
        $entry.completed = $false
        # Persist intent before the PUT: a timeout can occur after Azure accepted it.
        Write-Json $journalPath $journal
        $etag = if ($null -ne $fresh) { $fresh.etag } else { '' }
        Write-Host "Applying $($step.kind): $($step.resourceId)"
        [void](Invoke-ApimRest PUT $step.resourceId $plan.apiVersion -Body $step.body -IfMatch $etag)
        $after = Invoke-ApimRest GET $step.resourceId $plan.apiVersion -Query $query
        if ($after.data.properties['provisioningState'] -and $after.data.properties.provisioningState -ne 'Succeeded') {
            throw 'Resource provisioning is not succeeded. Check Azure status; journal records the attempted write.'
        }
        if (-not (Test-DesiredResource $step.kind $step.body $after.data)) {
            throw 'ARM read-back differs from the requested configuration. Stop and inspect the journal.'
        }
        $entry.after = $after.data
        $entry.completed = $true
        Write-Json $journalPath $journal
}

function Install-PolicyGuard([string]$ResourceRoot) {
    if (-not $guarded.Add($ResourceRoot)) { return }
    $policyId = "$ResourceRoot/policies/policy"
    $original = @($plan.steps | Where-Object { $_.resourceId -eq $policyId })
    $before = if ($original.Count) { $original[0].before } else { $null }
    Invoke-RecordedPut @{
        kind = 'policy'; resourceId = $policyId; before = $before; body = $denyBody
    }
}

function Install-ApiGuard([string]$ApiRoot) {
    if ($guarded.Contains($ApiRoot)) { return }
    Install-PolicyGuard $ApiRoot
    # Operation policies can omit <base/> and bypass an API-level guard. Guard
    # every existing operation before changing API metadata or operation routes.
    foreach ($operation in @($plan.steps | Where-Object {
        $_.kind -eq 'operation' -and $_.exists -and $_.resourceId.StartsWith("$ApiRoot/operations/")
    })) { Install-PolicyGuard $operation.resourceId }
}

try {
    foreach ($step in $changes) {
        if ($step.kind -eq 'policy') { continue }
        $apiRoot = ''
        foreach ($binding in $plan.bindings) {
            $candidate = "$($plan.targetServiceId)/apis/$($binding.targetId)"
            if ($step.resourceId -eq $candidate -or $step.resourceId.StartsWith("$candidate/")) {
                $apiRoot = $candidate
                break
            }
        }
        if ($apiRoot -and -not $guarded.Contains($apiRoot)) {
            $apiStep = @($plan.steps | Where-Object { $_.resourceId -eq $apiRoot })[0]
            if ($apiStep.exists) { Install-ApiGuard $apiRoot }
            # A new metadata-only API has no operations until its guard is installed.
        }
        Invoke-RecordedPut $step
        if ($step.kind -eq 'api' -and -not $step.exists) { Install-ApiGuard $step.resourceId }
        if ($step.kind -eq 'operation' -and -not $step.exists) { Install-PolicyGuard $step.resourceId }
    }
    # A policy-only change also needs a guard, even if no metadata/operation changed.
    foreach ($step in $deferred) {
        foreach ($binding in $plan.bindings) {
            $candidate = "$($plan.targetServiceId)/apis/$($binding.targetId)"
            if ($step.resourceId.StartsWith("$candidate/")) { Install-ApiGuard $candidate; break }
        }
    }
    # Finish parent API policies first while operation guards remain installed;
    # then finish operation policies. This protects operations that omit <base/>.
    foreach ($apiRoot in @($guarded | Sort-Object Length)) {
        $policyId = "$apiRoot/policies/policy"
        $final = @($plan.steps | Where-Object { $_.resourceId -eq $policyId })
        if ($final.Count) { Invoke-RecordedPut $final[0] }
        else {
            # Source has no API policy (e.g. metadata is served by an operation
            # return-response). Original target policy was also absent by preflight.
            $entry = $recorded[$policyId]
            if ($null -ne $entry.before) { throw 'Unexpected original policy while removing migration guard.' }
            $current = Invoke-ApimRest GET $policyId $plan.apiVersion -Query '&format=rawxml'
            if ((Get-ValueHash $current.data) -ne (Get-ValueHash $entry.after) -or -not $current.etag) {
                throw 'Migration guard changed unexpectedly; refusing to remove it.'
            }
            $entry.completed = $false
            Write-Json $journalPath $journal
            [void](Invoke-ApimRest DELETE $policyId $plan.apiVersion -IfMatch $current.etag)
            if ($null -ne (Invoke-ApimRest GET $policyId $plan.apiVersion -AllowNotFound)) {
                throw 'Migration guard removal has not completed; inspect Azure before continuing.'
            }
            $entry.completed = $true
            $entry.after = $null
            $entry.netNoChange = $true
            Write-Json $journalPath $journal
        }
    }
    # Child updates can change an API's revision metadata. Record final observed
    # state for safe rollback conflict detection.
    foreach ($entry in $journal.entries) {
        if ($entry.netNoChange) { continue }
        $query = if ($entry.kind -eq 'policy') { '&format=rawxml' } else { '' }
        $entry.after = (Invoke-ApimRest GET $entry.resourceId $plan.apiVersion -Query $query).data
        if (-not (Test-DesiredResource $entry.kind $entry.desired $entry.after)) {
            throw 'Final read-back verification failed; journal retained.'
        }
    }
    $journal.status = 'completed'
    Write-Json $journalPath $journal
    Write-Host "Import complete. Backup and rollback journal: $BackupDirectory"
}
catch {
    $journal.status = 'stopped'
    Write-Json $journalPath $journal
    throw
}
