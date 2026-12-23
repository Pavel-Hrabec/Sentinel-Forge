Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$testDirectory = Join-Path ([IO.Path]::GetTempPath()) "forge-archive-$([guid]::NewGuid())"
$null = New-Item -ItemType Directory -Path $testDirectory
$configPath = Join-Path $testDirectory 'config.json'
$global:ArchiveInterpreter = Join-Path $testDirectory 'python.ps1'
$global:ArchiveCalls = [Collections.Generic.List[string]]::new()
$global:ArchiveReceipts = [Collections.Generic.List[string]]::new()
$global:ArchiveAnswers = [Collections.Generic.Queue[string]]::new()
$global:ArchiveFail = $false
function global:Read-Host {
    param([string]$Prompt)
    if ($Prompt -like 'Telemetry ingested*') { $global:ArchiveCalls.Add('question') }
    if (-not $global:ArchiveAnswers.Count) { throw "Unexpected archive prompt: $Prompt" }
    return $global:ArchiveAnswers.Dequeue()
}
function global:az {
    $global:LASTEXITCODE = 0
    if (($args -join ' ') -like 'account show*') { return '{"tenantId":"00000000-0000-0000-0000-000000000001"}' }
    if (($args -join ' ') -like 'monitor log-analytics workspace show*') {
        return '{"id":"/subscriptions/00000000-0000-0000-0000-000000000002/resourceGroups/student-lab/providers/Microsoft.OperationalInsights/workspaces/student-sentinel","name":"student-sentinel","customerId":"00000000-0000-0000-0000-000000000003","location":"westeurope"}'
    }
    throw "Unexpected Azure command: $args"
}
try {
    @{
        workspaceId = '00000000-0000-0000-0000-000000000003'
        tenantId = '00000000-0000-0000-0000-000000000001'
        subscriptionId = '00000000-0000-0000-0000-000000000002'
        workspaceName = 'student-sentinel'; resourceGroup = 'student-lab'
    } | ConvertTo-Json | Set-Content -LiteralPath $configPath
    @'
$mode = $args[1]
$global:ArchiveCalls.Add($mode)
$global:LASTEXITCODE = 0
if ($mode -eq 'selected') {
    if ($global:ArchiveFail) { $global:LASTEXITCODE = 1; return }
    $receipt = $args[1 + [array]::IndexOf($args, '--state')]
    $global:ArchiveReceipts.Add($receipt)
    $null = New-Item -ItemType Directory -Path (Split-Path -Parent $receipt) -Force
    '{"selectedUploadComplete":true}' | Set-Content -LiteralPath $receipt
}
'@ | Set-Content -LiteralPath $global:ArchiveInterpreter
    Import-Module (Join-Path $root 'scripts/LogSeeder.OpenAI.psm1') -Force
    $module = Get-Module LogSeeder.OpenAI
    & $module {
        function script:Get-Command {
            param($Name, $ErrorAction)
            if ($Name -eq 'python') { return [pscustomobject]@{ Source = $global:ArchiveInterpreter } }
            return Microsoft.PowerShell.Core\Get-Command $Name -ErrorAction $ErrorAction
        }
    }
    $arguments = @{ CaseKeys = @('iis-drop-execute'); ScenarioId = 'archive:iis-drop-execute'; WorkspaceConfig = $configPath }
    foreach ($answer in @('yes', $testDirectory, 'yes')) { $global:ArchiveAnswers.Enqueue($answer) }
    Invoke-UnifiedArchiveScenario @arguments
    if (($global:ArchiveCalls -join ',') -ne 'selected,question,rules') { throw 'Archive rules must follow successful upload and approval.' }
    $saved = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json -AsHashtable
    if (-not (Test-Path -LiteralPath $saved.archiveRuns[$saved.workspaceId]['archive:iis-drop-execute'])) { throw 'The latest completed upload was not remembered.' }
    $global:ArchiveCalls.Clear()
    foreach ($answer in @('yes', $testDirectory)) { $global:ArchiveAnswers.Enqueue($answer) }
    Invoke-UnifiedArchiveScenario @arguments
    if (($global:ArchiveCalls -join ',') -ne 'selected,rules') { throw 'Archive replay repeated a saved rule question.' }
    $global:ArchiveCalls.Clear()
    Invoke-UnifiedArchiveScenario @arguments -DetectionOnly
    if (($global:ArchiveCalls -join ',') -ne 'rules') { throw 'Rule-only creation must reuse the latest upload without another ingestion.' }
    $global:ArchiveCalls.Clear()
    $global:ArchiveFail = $true
    $before = Get-Content -LiteralPath $configPath -Raw
    foreach ($answer in @('yes', $testDirectory)) { $global:ArchiveAnswers.Enqueue($answer) }
    $failed = $false
    try { Invoke-UnifiedArchiveScenario @arguments } catch { $failed = $true }
    if (-not $failed -or ($global:ArchiveCalls -join ',') -ne 'selected' -or
        (Get-Content -LiteralPath $configPath -Raw) -ne $before) { throw 'Failed archive ingestion changed saved state or proceeded to rules.' }
    if ($global:ArchiveAnswers.Count) { throw 'Unused archive answers remain.' }
    Write-Output 'Archive post-upload question, saved preference, automatic receipt reuse, rule-only mode and upload failure handling passed with mocked Azure and Python.'
} finally {
    foreach ($receipt in $global:ArchiveReceipts) { Remove-Item -LiteralPath $receipt -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $configPath, $global:ArchiveInterpreter -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $testDirectory -ErrorAction SilentlyContinue
    Remove-Item Function:\global:Read-Host, Function:\global:az -ErrorAction SilentlyContinue
    Remove-Variable ArchiveInterpreter, ArchiveCalls, ArchiveReceipts, ArchiveAnswers, ArchiveFail -Scope Global -ErrorAction SilentlyContinue
}
