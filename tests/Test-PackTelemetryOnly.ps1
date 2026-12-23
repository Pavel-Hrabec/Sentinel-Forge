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
    $script:IdentityLookupCalls = 0
    function az {
        if ($args[0] -eq 'rest' -and $args -contains 'https://graph.microsoft.com/v1.0/me?$select=id' -and
            $args -contains '--subscription' -and $args -contains '00000000-0000-0000-0000-000000000002') {
            $script:IdentityLookupCalls++
            $global:LASTEXITCODE = 0
            return '{"id":"test-principal"}'
        }
        throw "Unexpected Azure command in pack test: $args"
    }
    # Validate loads the real pack functions and exits before any Azure operation.
    . (Join-Path $repo 'Start-IncidentLab.ps1') -Action Validate -Scenario S1 -ConfigPath $configPath -SkipDetectionRules -PrincipalId 'test-principal' | Out-Null
    $script:TableReady = $false
    $script:DeploymentFlags = [Collections.Generic.List[bool]]::new()
    $script:RuleReads = 0
    $script:CurrentRule = $null
    function Get-Resource {
        param($Id, $ApiVersion, [switch]$AllowMissing)
        if ($Id -eq $script:dceId) { return @{ id = $Id } }
        if ($Id -like '*/alertRules/*') { $script:RuleReads++; return $script:CurrentRule }
        if ($script:TableReady) { return @{ id = $Id } }
        return $null
    }
    function Invoke-BicepDeployment {
        param($Template, $Name, $Values)
        $script:DeploymentFlags.Add([bool]$Values.deployRule)
        $script:TableReady = $true
        if ($Values.deployRule) {
            $script:CurrentRule = @{ properties = @{ query = $Values.query; enabled = $true; severity = $Values.severity; displayName = $Values.ruleDisplayName; description = $Values.ruleDescription; alertDetailsOverride = @{ alertDisplayNameFormat = $Values.ruleDisplayName }; incidentConfiguration = @{ createIncident = $true } } }
        }
    }
    function Wait-ForTable { param($Pack) }
    $pack = @(Get-Packs | Where-Object Id -eq S1)
    $script:PrincipalId = $null
    Deploy-Packs $pack @{ location = 'westeurope' } | Out-Null
    if ($script:IdentityLookupCalls -ne 1) { throw 'The uploader lookup must use a subscription-scoped Graph REST request.' }
    if ($script:DeploymentFlags.Count -ne 1 -or $script:DeploymentFlags[0] -or $script:RuleReads) {
        throw 'Telemetry-only deployment attempted to create or require a detection rule.'
    }
    if (-not (Test-PackDeployment $pack[0])) { throw 'Ingestion must accept deployed telemetry resources without a rule.' }
    $script:SkipDetectionRules = $false
    if (Test-PackDeployment $pack[0]) { throw 'Legacy deployment validation must still require the rule.' }
    $script:DeploymentFlags.Clear()
    Deploy-Packs $pack @{ location = 'westeurope' } | Out-Null
    if (($script:DeploymentFlags -join ',') -ne 'False,True') { throw 'Rule deployment was not restored after explicit approval.' }
    if (-not (Test-PackDeployment $pack[0])) { throw 'The deployed matching rule was not recognized.' }
    $script:CurrentRule.properties.query = 'SomeOtherTable | count'
    if (Test-PackDeployment $pack[0]) { throw 'An existing rule with the wrong telemetry query must be reconciled.' }
    function Invoke-AzJson {
        param($Arguments)
        return @([pscustomobject]@{ SystemAlertId='current-alert'; RuleId='f20dd571-9114-44b5-8cca-202611150001' })
    }
    function Get-AzureToken { param($Resource) return 'offline-test-token' }
    function Invoke-RestMethod {
        param($Method, $Uri, $Headers)
        if ($Method -eq 'Get') {
            return @{ value=@(
                [pscustomobject]@{ name='current'; properties=@{ title='Suspicious sign-in followed by application consent and mailbox forwarding'; relatedAnalyticRuleIds=@('/rules/f20dd571-9114-44b5-8cca-202611150001') } },
                [pscustomobject]@{ name='older'; properties=@{ title='Same rule from an earlier run'; relatedAnalyticRuleIds=@('/rules/f20dd571-9114-44b5-8cca-202611150001') } }
            ) }
        }
        $alert = if ($Uri -like '*/current/alerts*') { 'current-alert' } else { 'old-alert' }
        return @{ value=@([pscustomobject]@{ properties=@{ systemAlertId=$alert } }) }
    }
    $found = @(Get-Incidents '00000000-0000-0000-0000-000000000005')
    if ($found.Count -ne 1 -or $found[0].name -ne 'current' -or $pack[0].Manifest.ruleId -notin $found[0].MatchedRuleIds) {
        throw 'Incident verification must use the current alert and rule IDs independently of the visible title.'
    }
    Write-Output 'Original pack telemetry can deploy without analytics rules; explicit rule deployment retains the existing behavior.'
} finally {
    Remove-Item -LiteralPath $configPath -ErrorAction SilentlyContinue
}
