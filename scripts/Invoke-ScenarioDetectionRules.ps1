[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ScenarioId,
    [string]$WorkspaceConfig = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config.json'),
    [switch]$PreviewOnly,
    [switch]$UpdateExisting
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_WorkspaceContext.ps1')
. (Join-Path $PSScriptRoot '_BehaviorRules.ps1')
$rules = @(Get-ScenarioBehaviorRules $ScenarioId)
$bodies = @{}
foreach ($rule in $rules) { $bodies[$rule.id] = New-BehaviorRuleBody $rule }
if ($PreviewOnly) {
    foreach ($rule in $rules) {
        Write-Output "Rule: $($rule.name) | $($rule.id) | $($rule.severity)"
        Write-Output $bodies[$rule.id].properties.query
    }
    Write-Output "Preview: $($rules.Count) independent rules; no Azure changes."
    return
}
$context = Resolve-WorkspaceContext -ConfigPath $WorkspaceConfig
$token = az account get-access-token --subscription $context.SubscriptionId --resource https://management.azure.com/ --query accessToken -o tsv --only-show-errors
if ($LASTEXITCODE -ne 0 -or -not $token) { throw 'Unable to obtain the configured workspace token.' }
$headers = @{ Authorization="Bearer $token" }
$base = "https://management.azure.com$($context.WorkspaceResourceId)/providers/Microsoft.SecurityInsights/alertRules/"

function Invoke-BehaviorArm {
    param([string]$Method,[string]$Id,[object]$Body,[switch]$AllowMissing)
    $args = @{ Method=$Method; Uri=($base+$Id+'?api-version=2025-09-01'); Headers=$headers; SkipHttpErrorCheck=$true }
    if ($Body) { $args.Body = $Body | ConvertTo-Json -Depth 50; $args.ContentType='application/json' }
    $response = Invoke-WebRequest @args
    if ($AllowMissing -and [int]$response.StatusCode -eq 404) { return $null }
    if ([int]$response.StatusCode -notin @(200,201)) { throw "Rule $Method failed (HTTP $($response.StatusCode)): $($response.Content)" }
    return $response.Content | ConvertFrom-Json -Depth 50
}

$ready = $true
foreach ($rule in $rules) {
    $existing = Invoke-BehaviorArm GET $rule.id -AllowMissing
    if ($existing -and -not $UpdateExisting) {
        Write-Output "Existing rule kept: $($rule.name) [$($rule.id)]"
        if (-not $existing.properties.enabled -or -not $existing.properties.incidentConfiguration.createIncident) {
            $ready=$false
            Write-Warning 'The existing rule or its incident creation is disabled; it was not changed automatically.'
        }
        continue
    }
    $null = Invoke-BehaviorArm PUT $rule.id $bodies[$rule.id]
    $actual = Invoke-BehaviorArm GET $rule.id
    if ($actual.properties.query -cne $bodies[$rule.id].properties.query -or -not $actual.properties.enabled -or
        -not $actual.properties.incidentConfiguration.createIncident) { throw "Rule readback failed: $($rule.id)" }
    $verb = if ($existing) { 'Updated' } else { 'Created' }
    Write-Output "${verb} rule: $($rule.name) [$($rule.id)]"
}

# Retire only this project's superseded single-scenario rule after replacements exist.
if ($ready) {
    $source = Get-Content -LiteralPath (Get-BehaviorSourcePath $ScenarioId) -Raw | ConvertFrom-Json
    if ($ScenarioId.StartsWith('pack:')) {
        $legacy = @(Invoke-BehaviorArm GET $source.legacyRuleId -AllowMissing)
    } else {
        . (Join-Path $PSScriptRoot '_ScenarioProfiles.ps1')
        $key = $ScenarioId.Split(':',2)[1]
        $profile = Get-ScenarioDetectionProfile $key $key
        $prefix = ($profile.LegacyDisplayName -replace '[^A-Za-z0-9-]','-' -replace '-{2,}','-').Trim('-')
        $page = Invoke-WebRequest -Method Get -Uri ($base.TrimEnd('/')+'?api-version=2025-09-01') -Headers $headers
        $all = $page.Content | ConvertFrom-Json
        $allRules = @($all.value)
        while ($all.PSObject.Properties['nextLink'] -and $all.nextLink) {
            $page = Invoke-WebRequest -Method Get -Uri $all.nextLink -Headers $headers
            $all = $page.Content | ConvertFrom-Json
            $allRules += @($all.value)
        }
        $legacy = @($allRules | Where-Object {
            $_.name -like "$prefix*" -and $_.properties.displayName -in @($profile.DisplayName,$profile.LegacyDisplayName) -and
            $_.properties.query -match [regex]::Escape($key)
        })
    }
    foreach ($old in $legacy) {
        if ($null -eq $old -or -not $old.properties.enabled) { continue }
        $old.properties.enabled=$false
        $old.properties.PSObject.Properties.Remove('lastModifiedUtc')
        $body=@{ kind=$old.kind; properties=$old.properties; etag=$old.etag }
        $null = Invoke-BehaviorArm PUT $old.name $body
        Write-Output "Disabled superseded combined rule: $($old.properties.displayName)"
    }
}
if ($ready) {
    Write-Output "Rule set ready: $($rules.Count) independent detections. Existing rules were reused."
} else {
    Write-Warning 'Rule set incomplete: an existing rule or its incident creation is disabled. Review it in Sentinel or explicitly update the installed definition.'
}
