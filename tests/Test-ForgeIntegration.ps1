[CmdletBinding()]
param([string]$ArchivePath)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$launcher = Join-Path $root 'Start-SentinelForge.ps1'
$configPath = [System.IO.Path]::GetTempFileName()
$global:ForgeTestAnswers = [System.Collections.Generic.Queue[string]]::new()

function global:Read-Host {
    param([string]$Prompt)
    if ($global:ForgeTestAnswers.Count -eq 0) { throw "Unexpected prompt: $Prompt" }
    return $global:ForgeTestAnswers.Dequeue()
}

function global:az { throw 'Offline integration test attempted an Azure call.' }

function Invoke-MenuCheck {
    param([string[]]$Answers, [string]$Expected, [string]$Action = 'Telemetry')
    $global:ForgeTestAnswers.Clear()
    foreach ($answer in $Answers) { $global:ForgeTestAnswers.Enqueue($answer) }
    $result = (& $launcher -Action $Action -ConfigPath $configPath -PreviewOnly 6>&1 | Out-String)
    if ($result -notmatch [regex]::Escape($Expected)) { throw "Missing expected result: $Expected`n$result" }
    if ($global:ForgeTestAnswers.Count -ne 0) { throw 'The menu did not consume the expected answers.' }
}

try {
    $config = Get-Content -LiteralPath (Join-Path $root 'config.example.json') -Raw | ConvertFrom-Json
    $config.workspaceId = '00000000-0000-0000-0000-000000000003'
    $config | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $configPath
    $catalog = & $launcher -Action Catalog | ConvertFrom-Json
    if (@($catalog | Where-Object Family -like 'Forge *').Count -ne 3) { throw 'Missing original Forge packs.' }
    if (@($catalog | Where-Object Family -eq 'ARTEX archive').Count -ne 6) { throw 'Missing ARTEX rules.' }
    if (@($catalog | Where-Object Family -eq 'Generated scenario').Count -ne 14) { throw 'Unexpected generated scenario discovery.' }
    if (@($catalog | Where-Object Family -eq 'Hunting candidate').Count -ne 2) { throw 'Missing hunting candidates.' }
    if (@($catalog | Where-Object { $_.Family -eq 'Generated scenario' -and $_.Telemetry -like '*IncidentLab*' }).Count) {
        throw 'Forge pack files were incorrectly discovered as generated scenarios.'
    }
    $module = Get-Module SentinelForge
    $scenarios = @(& $module { Get-ForgeSimulationCatalog | Sort-Object Name })
    if ($scenarios.Count -ne 24 -or @($scenarios | Where-Object { -not $_.Description }).Count) {
        throw 'The combined catalog must describe 23 individual scenarios plus the ARTEX summary selection.'
    }
    $summary = @($scenarios | Where-Object Id -eq 'archive:summary')
    if ($summary.Count -ne 1 -or $summary[0].RuleCount -ne 6 -or $summary[0].SourcePath -ne 'summary') { throw 'Missing all-six-rule summary archive selection.' }
    $summaryIndex = [string](1 + [array]::IndexOf($scenarios.Id, 'archive:summary'))
    $fullIndex = [string]($scenarios.Count + 1)
    $archiveIndex = [string](1 + [array]::IndexOf($scenarios.Id, 'archive:entra-privileged-new-key-use'))
    $packIndex = [string](1 + [array]::IndexOf($scenarios.Id, 'pack:S1'))
    $generatedIndex = [string](1 + [array]::IndexOf($scenarios.Id, 'scenario:brute-force-lateral-movement'))
    Invoke-MenuCheck @($fullIndex, 'no', '0') 'https://huggingface.co/datasets/r3nzsec/air-ds-2026-001-artex-mizan-chain'
    Invoke-MenuCheck @($summaryIndex, 'no', '0') 'https://huggingface.co/datasets/r3nzsec/air-ds-2026-001-artex-mizan-chain'
    Invoke-MenuCheck @($archiveIndex, 'no', '0') 'Return to the scenario menu'
    Invoke-MenuCheck @($fullIndex, 'yes', (Join-Path $root 'missing-dataset'), '0') 'Choose the downloaded Azure Logs directory'
    Invoke-MenuCheck @($packIndex, '0') 'Validation complete. No Azure calls or writes were made.'
    Invoke-MenuCheck @($generatedIndex, '0') 'Preview mode: command was not executed.'
    Invoke-MenuCheck @('1', '0', '0') 'Choose a scenario to create its detection rules' -Action Detections
    & (Join-Path $root 'Start-IncidentLab.ps1') -ConfigPath $configPath -Action Validate | Out-Null
    $global:ForgeTestAnswers.Clear()
    foreach ($answer in @('1', '0', '0')) { $global:ForgeTestAnswers.Enqueue($answer) }
    $preview = (& $launcher -ConfigPath $configPath -PreviewOnly 6>&1 | Out-String)
    if ($preview -notmatch '1\. Ingest simulated attacks' -or
        $preview -notmatch 'Credential access, services and audit changes' -or
        $preview -notmatch 'Suspicious credential dumping and sensitive file access' -or
        $preview -notmatch 'Accepted upload linked to IIS worker shell execution') {
        throw 'Main option 1 must list named scenarios from all engines together.'
    }

    if ($ArchivePath) {
        Invoke-MenuCheck @($archiveIndex, 'yes', $ArchivePath, '0') 'Combined selected upload: 30 rows'
        Invoke-MenuCheck @($fullIndex, 'yes', $ArchivePath, '0') 'FULL ARCHIVE UPLOAD INCURS'
        Invoke-MenuCheck @($summaryIndex, 'yes', $ArchivePath, '0') 'Combined selected upload: 8,673 rows'
    }
    Write-Output 'Forge integration checks passed. Download decisions, source catalogs, previews and original packs were verified offline.'
} finally {
    Remove-Item -LiteralPath $configPath -ErrorAction SilentlyContinue
    Remove-Item Function:\global:Read-Host -ErrorAction SilentlyContinue
    Remove-Item Function:\global:az -ErrorAction SilentlyContinue
    Remove-Variable ForgeTestAnswers -Scope Global -ErrorAction SilentlyContinue
}
