Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$configPath = [IO.Path]::GetTempFileName()
try {
    $settings = Get-Content -LiteralPath (Join-Path $repo 'config.example.json') -Raw | ConvertFrom-Json -AsHashtable
    $settings.workspaceId = '00000000-0000-0000-0000-000000000003'
    $settings.subscriptionId = '00000000-0000-0000-0000-000000000002'
    $settings.resourceGroup = 'student-lab'
    $settings.workspaceName = 'student-sentinel'
    $settings | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $configPath
    function az { throw 'Pack tests must not call Azure.' }
    # Validate loads the real pack functions and exits before any Azure operation.
    . (Join-Path $repo 'Start-IncidentLab.ps1') -Action Validate -Scenario S1 -ConfigPath $configPath -SkipDetectionRules -PrincipalId 'test-principal' | Out-Null
    $script:TableReady = $false
    $script:DeploymentFlags = [Collections.Generic.List[bool]]::new()
    $script:RuleReads = 0
    function Get-Resource {
        param($Id, $ApiVersion, [switch]$AllowMissing)
        if ($Id -eq $script:dceId) { return @{ id = $Id } }
        if ($Id -like '*/alertRules/*') { $script:RuleReads++; return $null }
        if ($script:TableReady) { return @{ id = $Id } }
        return $null
    }
    function Invoke-BicepDeployment {
        param($Template, $Name, $Values)
        $script:DeploymentFlags.Add([bool]$Values.deployRule)
        $script:TableReady = $true
    }
    function Wait-ForTable { param($Pack) }
    $pack = @(Get-Packs | Where-Object Id -eq S1)
    Deploy-Packs $pack @{ location = 'westeurope' } | Out-Null
    if ($script:DeploymentFlags.Count -ne 1 -or $script:DeploymentFlags[0] -or $script:RuleReads) {
        throw 'Telemetry-only deployment attempted to create or require a detection rule.'
    }
    if (-not (Test-PackDeployment $pack[0])) { throw 'Ingestion must accept deployed telemetry resources without a rule.' }
    $script:SkipDetectionRules = $false
    if (Test-PackDeployment $pack[0]) { throw 'Legacy deployment validation must still require the rule.' }
    $script:DeploymentFlags.Clear()
    Deploy-Packs $pack @{ location = 'westeurope' } | Out-Null
    if (($script:DeploymentFlags -join ',') -ne 'False,True') { throw 'Rule deployment was not restored after explicit approval.' }
    Write-Output 'Original pack telemetry can deploy without analytics rules; explicit rule deployment retains the existing behavior.'
} finally {
    Remove-Item -LiteralPath $configPath -ErrorAction SilentlyContinue
}
