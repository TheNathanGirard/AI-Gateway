#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PackageDirectory,
    [Parameter(Mandatory)][string]$TargetServiceId,
    [Parameter(Mandatory)][string]$MappingFile,
    [string[]]$ApiIds = @()
)
. "$PSScriptRoot/ApimMigration.Common.ps1"
. "$PSScriptRoot/ApimMigration.Plan.ps1"
$PackageDirectory = Resolve-MigrationPath $PackageDirectory
$MappingFile = Resolve-MigrationPath $MappingFile
# Rebuild from the package and mapping, rather than trusting an editable plan.
# This also revalidates existing Foundry URLs, backend pools and dependencies.
$plan = New-ApimMigrationPlan -PackageDirectory $PackageDirectory -MappingFile $MappingFile `
    -TargetServiceId $TargetServiceId -ApiIds $ApiIds -AllowOverwrite
$differences = @($plan.steps | Where-Object changed)
if ($differences.Count) {
    $differences | Select-Object kind, @{ n = 'targetPath'; e = {
        $_.resourceId.Substring($plan.targetServiceId.Length)
    }}, exists | Format-Table -AutoSize -Wrap | Out-Host
    throw "Verification failed: $($differences.Count) resource(s) do not match the mapped source."
}
Write-Host 'Configuration verification passed. Imported resources and mapped backend URLs match.'
Write-Warning 'This is management-plane validation only. Run authorized inference, streaming, and negative-auth tests separately.'
