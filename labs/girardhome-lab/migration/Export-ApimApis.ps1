#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SourceServiceId,
    [Parameter(Mandatory)][string]$OutputDirectory,
    [string[]]$ApiIds = @(),
    [string]$ApiVersion = '2025-03-01-preview'
)
. "$PSScriptRoot/ApimMigration.Common.ps1"
$SourceServiceId = Assert-ServiceId $SourceServiceId
$OutputDirectory = Resolve-MigrationPath $OutputDirectory
if (-not (Get-Command az -ErrorAction SilentlyContinue)) { throw 'Install Azure CLI and sign in first.' }
$allApis = @(Get-ApimList "$SourceServiceId/apis" $ApiVersion)
$current = @($allApis | Where-Object {
    $_.name -notmatch ';rev=' -and
    (-not $_.properties.ContainsKey('isCurrent') -or $_.properties.isCurrent)
})
if ($ApiIds.Count) {
    foreach ($id in $ApiIds) {
        [void](Assert-ResourceName $id)
        if ($id -notin $current.name) { throw 'A selected API ID is missing or not a current HTTP API.' }
    }
    $current = @($current | Where-Object { $_.name -in $ApiIds })
}
if (-not $current.Count) { throw 'No current APIs selected.' }
New-PrivateDirectory $OutputDirectory
Write-Warning 'Export is private, unencrypted configuration. Policy/XML/API metadata may contain inline secrets. Never commit it.'
$entries = @()
foreach ($api in $current) {
    Write-Host "Exporting API: $($api.name)"
    $entries += Export-ApiSnapshot $SourceServiceId $api.name "$OutputDirectory/apis/$($api.name)" $ApiVersion -OpenApi
}
[void](Export-ServiceInventory $SourceServiceId $OutputDirectory $ApiVersion)
Write-PackageManifest $OutputDirectory $SourceServiceId $ApiVersion $entries
Write-Host "Export completed: $($entries.Count) API(s). Revision history, subscriptions, keys, and model deployments were not exported."
