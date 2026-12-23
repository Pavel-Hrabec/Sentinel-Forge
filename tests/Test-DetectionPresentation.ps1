Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$configPath = [IO.Path]::GetTempFileName()
$global:PresentationDeletes = [Collections.Generic.List[string]]::new()
$global:PresentationBody = $null
function global:az {
    $global:LASTEXITCODE = 0
    if ($args[0] -ne 'rest') { throw "Unexpected Azure command: $args" }
    $method = $args[1 + [array]::IndexOf($args, '--method')]
    switch ($method) {
        get {
            return '{"value":[{"name":"Atomic-T1136-Create-Account-old-run","id":"/rules/old-owned","properties":{"displayName":"Atomic T1136 Create Account"}},{"name":"Atomic-T1136-Create-Account-other","id":"/rules/unrelated","properties":{"displayName":"Unrelated detection"}}]}'
        }
        delete { $global:PresentationDeletes.Add($args[1 + [array]::IndexOf($args, '--uri')]) }
        put {
            $bodyPath = $args[1 + [array]::IndexOf($args, '--body')]
            $global:PresentationBody = Get-Content -LiteralPath $bodyPath.TrimStart('@') -Raw | ConvertFrom-Json
        }
        default { throw "Unexpected REST method: $method" }
    }
}
try {
    @{ subscriptionId='00000000-0000-0000-0000-000000000002'; tenantId='00000000-0000-0000-0000-000000000001'; workspaceId='00000000-0000-0000-0000-000000000003'; resourceGroup='student-lab'; workspaceName='student-sentinel' } |
        ConvertTo-Json | Set-Content -LiteralPath $configPath
    Import-Module (Join-Path $root 'scripts/SentinelForge.psm1') -Force
    $items = @(Get-SentinelForgeCatalog | Where-Object Family -ne 'Hunting candidate')
    if ($items.Count -ne 23 -or @($items | Where-Object Name -Match '(?i)\b(synthetic|atomic|forge|incident.lab|artex review)\b').Count) {
        throw 'Detection titles must describe the behavior without project or generation labels.'
    }
    & (Join-Path $root 'scripts/Invoke-ScenarioDetectionRule.ps1') -ScenarioFile (Join-Path $root 'scenarios/generated/atomic-t1136-create-account.json') -WorkspaceConfig $configPath -FreshDemoRun *> $null
    if ($global:PresentationBody.properties.displayName -ne 'Suspicious user account creation' -or
        $global:PresentationBody.properties.query -notmatch "DetectionName = @'Suspicious user account creation'") {
        throw 'Rule and alert presentation did not use the behavioral title.'
    }
    if ($global:PresentationDeletes.Count -ne 1 -or $global:PresentationDeletes[0] -notlike '/rules/old-owned*') {
        throw 'Renaming must clean up only the owned legacy rule without leaving a duplicate.'
    }
    $module = Get-Module SentinelForge
    $catalog = @(& $module { Get-ForgeSimulationCatalog })
    if (@($catalog | Where-Object Name -Match '(?i)\b(synthetic|atomic|forge|incident.lab|artex review)\b').Count) {
        throw 'The scenario picker must use the same behavioral names.'
    }
    Write-Output 'Behavioral names, stable legacy identity, alert presentation and scoped legacy cleanup passed with mocked Azure.'
} finally {
    Remove-Item -LiteralPath $configPath -ErrorAction SilentlyContinue
    Remove-Item Function:\global:az -ErrorAction SilentlyContinue
    Remove-Variable PresentationDeletes, PresentationBody -Scope Global -ErrorAction SilentlyContinue
}
