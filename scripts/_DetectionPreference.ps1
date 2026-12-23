# Shared by the menu adapters. Only an explicit Yes is remembered, scoped to a workspace.
function Get-DetectionPreferenceKey {
    param([hashtable]$Settings)
    $workspace = if ($Settings['workspaceId']) { $Settings.workspaceId } else { $Settings['workspaceCustomerId'] }
    if (-not $workspace) { throw 'Configure a workspace before saving detection preferences.' }
    return ([string]$workspace).ToLowerInvariant()
}

function Request-ScenarioDetection {
    param([string]$WorkspaceConfig, [string]$ScenarioId, [switch]$PreviewOnly)
    if ($PreviewOnly) {
        Write-Host 'After a successful upload, Forge offers the matching detection rules. Preview does not save a preference.' -ForegroundColor Cyan
        return $false
    }
    $settings = Get-Content -LiteralPath $WorkspaceConfig -Raw | ConvertFrom-Json -AsHashtable
    $key = Get-DetectionPreferenceKey $settings
    if ($settings['detectionPreferences'] -and $settings.detectionPreferences[$key] -and
        $settings.detectionPreferences[$key][$ScenarioId] -eq $true) {
        Write-Host 'Creating matching detection rules using your saved choice for this scenario and workspace.' -ForegroundColor Cyan
        return $true
    }
    Write-Host 'Yes also enables automatic rule creation for future uploads of this scenario to this workspace.' -ForegroundColor Cyan
    do { $answer = Read-Host 'Telemetry ingested. Also create its detection rules? [y/N]' } until (-not $answer -or $answer -match '^(y|yes|n|no)$')
    if ($answer -notmatch '^(y|yes)$') { return $false }
    if (-not $settings['detectionPreferences']) { $settings.detectionPreferences = @{} }
    if (-not $settings.detectionPreferences[$key]) { $settings.detectionPreferences[$key] = @{} }
    $settings.detectionPreferences[$key][$ScenarioId] = $true
    $settings | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $WorkspaceConfig -Encoding utf8
    return $true
}

function Clear-DetectionPreferences {
    param([string]$WorkspaceConfig)
    $settings = Get-Content -LiteralPath $WorkspaceConfig -Raw | ConvertFrom-Json -AsHashtable
    $key = Get-DetectionPreferenceKey $settings
    if ($settings['detectionPreferences']) {
        $settings.detectionPreferences.Remove($key)
        $settings | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $WorkspaceConfig -Encoding utf8
    }
    Write-Host 'Automatic rule choices cleared for this workspace. The next upload will ask again.' -ForegroundColor Green
}
