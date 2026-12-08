#Requires -Version 7.0
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)][string]$JournalFile,
    [Parameter(Mandatory)][string]$TargetServiceId,
    [switch]$Apply,
    [switch]$RemoveCreatedResources
)
. "$PSScriptRoot/ApimMigration.Common.ps1"
. "$PSScriptRoot/ApimMigration.Plan.ps1"
$JournalFile = Resolve-MigrationPath $JournalFile
$journal = Read-Json $JournalFile
$TargetServiceId = Assert-ServiceId $TargetServiceId
if ($journal['formatVersion'] -ne 1 -or $journal.targetServiceId -ne $TargetServiceId) {
    throw 'Journal target/version does not match the explicitly supplied APIM service.'
}
$pending = @($journal.entries | Where-Object { -not $_.restored -and -not $_['netNoChange'] })
foreach ($entry in $pending) {
    if (-not $entry.completed -or $null -eq $entry.after) {
        throw 'Journal contains an uncertain/asynchronous write. Inspect Azure and reconcile it manually before rollback.'
    }
    if (-not $entry.resourceId.StartsWith("$TargetServiceId/", [StringComparison]::OrdinalIgnoreCase) -or
        $entry.kind -notin @('api', 'operation', 'schema', 'diagnostic', 'policy', 'backend')) {
        throw 'Journal contains an out-of-scope or unsupported resource.'
    }
}
$pending | Select-Object kind, @{ n = 'targetPath'; e = {
    $_.resourceId.Substring($TargetServiceId.Length)
}}, @{ n = 'action'; e = {
    if ($null -eq $_.before) { 'Delete resource created by import' } else { 'Restore previous properties' }
}} | Format-Table -AutoSize | Out-Host
if (-not $Apply) { Write-Host 'ROLLBACK PREVIEW ONLY. No ARM writes were made.'; return }
if (@($pending | Where-Object { $null -eq $_.before }).Count -and -not $RemoveCreatedResources) {
    throw 'Full rollback includes deletions. Review the journal and explicitly pass -RemoveCreatedResources.'
}
if (-not $PSCmdlet.ShouldProcess($TargetServiceId, "Rollback $($pending.Count) journaled resources")) { return }

# Reverse dependency order: diagnostics/policies/operations before APIs/backends.
[array]::Reverse($pending)
foreach ($entry in $pending) {
    $query = if ($entry.kind -eq 'policy') { '&format=rawxml' } else { '' }
    $current = Invoke-ApimRest GET $entry.resourceId $journal.apiVersion -Query $query -AllowNotFound
    if ($null -eq $current -or (Get-ValueHash $current.data) -ne (Get-ValueHash $entry.after)) {
        throw 'Target changed after import or an earlier rollback attempt. Refusing to discard subsequent work; reconcile manually.'
    }
    if (-not $current.etag) { throw 'Target returned no ETag; rollback refuses unconditional writes.' }
    if ($null -eq $entry.before) {
        [void](Invoke-ApimRest DELETE $entry.resourceId $journal.apiVersion -IfMatch $current.etag)
        if ($null -ne (Invoke-ApimRest GET $entry.resourceId $journal.apiVersion -Query $query -AllowNotFound)) {
            throw 'Created resource still exists after deletion. Check Azure before continuing.'
        }
    }
    else {
        $body = Get-WritableProperties $entry.kind $entry.before
        [void](Invoke-ApimRest PUT $entry.resourceId $journal.apiVersion -Body $body -IfMatch $current.etag)
        $restored = Invoke-ApimRest GET $entry.resourceId $journal.apiVersion -Query $query
        if (-not (Test-DesiredResource $entry.kind $body $restored.data)) { throw 'Rollback read-back verification failed.' }
    }
    $entry.restored = $true
    Write-Json $JournalFile $journal
}
$journal.status = 'restored'
Write-Json $JournalFile $journal
Write-Host 'Journaled resources restored. Validate inference and inherited policies before returning traffic.'
