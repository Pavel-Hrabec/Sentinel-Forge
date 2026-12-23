Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$configPath = [System.IO.Path]::GetTempFileName()
$global:ScenarioAnswers = [System.Collections.Generic.Queue[string]]::new()
$global:ScenarioCalls = [System.Collections.Generic.List[string]]::new()
$global:ScenarioFailUpload = $false
function global:Read-Host {
    param([string]$Prompt)
    $global:ScenarioCalls.Add('prompt')
    if (-not $global:ScenarioAnswers.Count) { throw "Unexpected prompt: $Prompt" }
    return $global:ScenarioAnswers.Dequeue()
}
function global:az { throw 'Workflow tests must not call Azure.' }
try {
    @{ workspaceId = '00000000-0000-0000-0000-000000000003'; customSetting = 'preserve' } |
        ConvertTo-Json | Set-Content -LiteralPath $configPath
    Import-Module (Join-Path $root 'scripts/LogSeeder.OpenAI.psm1') -Force
    $module = Get-Module LogSeeder.OpenAI
    & $module {
        function script:Invoke-LogSeederScript {
            param($ScriptPath, $Arguments, [switch]$PreviewOnly)
            $kind = if ($ScriptPath -like '*DetectionRule*') { 'rule' } else { 'upload' }
            $global:ScenarioCalls.Add($kind)
            if ($kind -eq 'upload' -and $global:ScenarioFailUpload) { throw 'Test upload failed' }
        }
    }
    $scenario = Join-Path $root 'scenarios/brute-force-lateral-movement.json'
    $arguments = @{ ScenarioFile = $scenario; WorkspaceConfig = $configPath; ScenarioId = 'scenario:test' }
    $global:ScenarioAnswers.Enqueue('yes')
    Invoke-UnifiedGeneratedScenario @arguments | Out-Null
    if (($global:ScenarioCalls -join ',') -ne 'upload,prompt,rule') { throw 'The rule question must follow successful ingestion.' }
    $settings = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json -AsHashtable
    if ($settings.customSetting -ne 'preserve' -or -not $settings.detectionPreferences[$settings.workspaceId]['scenario:test']) {
        throw 'Yes was not saved alongside the existing configuration.'
    }
    # A new module session must reuse the persisted choice without another question.
    $global:ScenarioCalls.Clear()
    Remove-Module LogSeeder.OpenAI
    Import-Module (Join-Path $root 'scripts/LogSeeder.OpenAI.psm1') -Force
    $module = Get-Module LogSeeder.OpenAI
    & $module {
        function script:Invoke-LogSeederScript {
            param($ScriptPath, $Arguments, [switch]$PreviewOnly)
            $kind = if ($ScriptPath -like '*DetectionRule*') { 'rule' } else { 'upload' }
            $global:ScenarioCalls.Add($kind)
            if ($kind -eq 'upload' -and $global:ScenarioFailUpload) { throw 'Test upload failed' }
        }
    }
    Invoke-UnifiedGeneratedScenario @arguments | Out-Null
    if (($global:ScenarioCalls -join ',') -ne 'upload,rule') { throw 'The saved Yes should bypass the rule question.' }
    $latest = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json -AsHashtable
    $runtimePath = $latest.generatedRuns[$latest.workspaceId]['scenario:test']
    $runtimeBefore = Get-Content -LiteralPath $runtimePath -Raw
    $global:ScenarioCalls.Clear()
    Invoke-UnifiedGeneratedScenario @arguments -DetectionOnly | Out-Null
    if (($global:ScenarioCalls -join ',') -ne 'rule' -or
        (Get-Content -LiteralPath $runtimePath -Raw) -ne $runtimeBefore) {
        throw 'Rule-only creation must preserve the completed upload and its run identifiers.'
    }
    # Failed ingestion must neither ask nor attempt rule creation.
    $global:ScenarioCalls.Clear()
    $global:ScenarioFailUpload = $true
    $failed = $false
    try { Invoke-UnifiedGeneratedScenario @arguments | Out-Null } catch { $failed = $true }
    if (-not $failed -or ($global:ScenarioCalls -join ',') -ne 'upload') { throw 'Failed ingestion proceeded to rule creation.' }
    $global:ScenarioFailUpload = $false
    # No is not remembered; changing workspace cannot inherit another workspace's Yes.
    . (Join-Path $root 'scripts/_DetectionPreference.ps1')
    $settings.workspaceId = '00000000-0000-0000-0000-000000000004'
    $settings | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $configPath
    $global:ScenarioCalls.Clear()
    $global:ScenarioAnswers.Enqueue('no')
    if (Request-ScenarioDetection -WorkspaceConfig $configPath -ScenarioId 'scenario:test') { throw 'A different workspace inherited consent.' }
    $global:ScenarioAnswers.Enqueue('yes')
    if (-not (Request-ScenarioDetection -WorkspaceConfig $configPath -ScenarioId 'scenario:test')) { throw 'Yes was ignored.' }
    Clear-DetectionPreferences -WorkspaceConfig $configPath
    $global:ScenarioAnswers.Enqueue('no')
    if (Request-ScenarioDetection -WorkspaceConfig $configPath -ScenarioId 'scenario:test') { throw 'Reset did not clear the preference.' }
    $before = Get-Content -LiteralPath $configPath -Raw
    $null = Request-ScenarioDetection -WorkspaceConfig $configPath -ScenarioId 'scenario:preview' -PreviewOnly
    if ((Get-Content -LiteralPath $configPath -Raw) -ne $before) { throw 'Preview changed saved preferences.' }
    Write-Output 'Post-ingestion ordering, saved Yes across sessions, failure handling, workspace separation, reset and preview checks passed.'
} finally {
    Remove-Item -LiteralPath $configPath -ErrorAction SilentlyContinue
    Remove-Item Function:\global:Read-Host, Function:\global:az -ErrorAction SilentlyContinue
    Remove-Variable ScenarioAnswers, ScenarioCalls, ScenarioFailUpload -Scope Global -ErrorAction SilentlyContinue
}
