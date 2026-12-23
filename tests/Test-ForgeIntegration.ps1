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
    param([string[]]$Answers, [string]$Expected)
    $global:ForgeTestAnswers.Clear()
    foreach ($answer in $Answers) { $global:ForgeTestAnswers.Enqueue($answer) }
    $result = (& $launcher -Action Telemetry -ConfigPath $configPath -PreviewOnly 6>&1 | Out-String)
    if ($result -notmatch [regex]::Escape($Expected)) { throw "Missing expected result: $Expected`n$result" }
    if ($global:ForgeTestAnswers.Count -ne 0) { throw 'The menu did not consume the expected answers.' }
}

try {
    $catalog = & $launcher -Action Catalog | ConvertFrom-Json
    if (@($catalog | Where-Object Family -like 'Forge *').Count -ne 3) { throw 'Missing original Forge packs.' }
    if (@($catalog | Where-Object Family -eq 'ARTEX archive').Count -ne 6) { throw 'Missing ARTEX rules.' }
    if (@($catalog | Where-Object Family -eq 'Generated scenario').Count -ne 14) { throw 'Unexpected generated scenario discovery.' }
    if (@($catalog | Where-Object Family -eq 'Hunting candidate').Count -ne 2) { throw 'Missing hunting candidates.' }
    if (@($catalog | Where-Object { $_.Family -eq 'Generated scenario' -and $_.Telemetry -like '*IncidentLab*' }).Count) {
        throw 'Forge pack files were incorrectly discovered as generated scenarios.'
    }
    Invoke-MenuCheck @('6', '2', 'no', '0') 'https://huggingface.co/datasets/r3nzsec/air-ds-2026-001-artex-mizan-chain'
    Invoke-MenuCheck @('6', '1', 'no', '0') 'Return to the ARTEX menu'
    Invoke-MenuCheck @('6', '2', 'yes', (Join-Path $root 'missing-dataset'), '0') 'Choose the downloaded Azure Logs directory'

    $config = Get-Content -LiteralPath (Join-Path $root 'config.example.json') -Raw | ConvertFrom-Json
    $config.subscriptionId = '00000000-0000-0000-0000-000000000001'
    $config.tenantId = '00000000-0000-0000-0000-000000000002'
    $config.workspaceCustomerId = '00000000-0000-0000-0000-000000000003'
    $config | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $configPath
    & (Join-Path $root 'Start-IncidentLab.ps1') -ConfigPath $configPath -Action Validate | Out-Null
    $global:ForgeTestAnswers.Clear()
    foreach ($answer in @('1', '0', '0')) { $global:ForgeTestAnswers.Enqueue($answer) }
    $preview = (& $launcher -ConfigPath $configPath -PreviewOnly 6>&1 | Out-String)
    if ($preview -notmatch 'Main menu') { throw 'Unified main menu failed.' }

    if ($ArchivePath) {
        Invoke-MenuCheck @('6', '1', 'yes', $ArchivePath, 'no', '3', '0') 'Combined selected upload: 30 rows'
        Invoke-MenuCheck @('6', '2', 'yes', $ArchivePath, 'no', '0') 'FULL ARCHIVE UPLOAD INCURS'
    }
    Write-Output 'Forge integration checks passed. Download decisions, source catalogs, previews and original packs were verified offline.'
} finally {
    Remove-Item -LiteralPath $configPath -ErrorAction SilentlyContinue
    Remove-Item Function:\global:Read-Host -ErrorAction SilentlyContinue
    Remove-Item Function:\global:az -ErrorAction SilentlyContinue
    Remove-Variable ForgeTestAnswers -Scope Global -ErrorAction SilentlyContinue
}
