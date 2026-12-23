function Get-ScenarioDetectionProfile {
    param([string]$ScenarioKey, [string]$FallbackName)
    $path = Join-Path (Split-Path -Parent $PSScriptRoot) 'detections/scenario-profiles.json'
    $profiles = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    if ($profiles.PSObject.Properties[$ScenarioKey]) { return $profiles.$ScenarioKey }
    return [pscustomobject]@{
        DisplayName = $FallbackName
        LegacyDisplayName = $FallbackName
        Description = 'Correlated security events may indicate unauthorized activity. Review the accounts, hosts, commands, files and destinations.'
        Summary = 'A correlated sequence of security events was observed.'
        RecommendedActions = 'Validate the activity owner and inspect the supporting telemetry before taking containment action.'
    }
}
