Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$testDirectory = Join-Path ([IO.Path]::GetTempPath()) "forge-archive-$([guid]::NewGuid())"
$null = New-Item -ItemType Directory -Path $testDirectory
$configPath = Join-Path $testDirectory 'config.json'
$global:ArchiveInterpreter = Join-Path $testDirectory 'python.ps1'
$global:ArchiveCalls = [Collections.Generic.List[string]]::new()
$global:ArchiveReceipts = [Collections.Generic.List[string]]::new()
$global:ArchiveOptions = [Collections.Generic.List[object]]::new()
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
$global:ArchiveOptions.Add(@($args))
$global:LASTEXITCODE = 0
if ($mode -in @('selected','full')) {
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
    # Summary is one selected upload for all six cases, never a full import.
    $global:ArchiveCalls.Clear()
    $global:ArchiveOptions.Clear()
    $keys=@((Get-LogSeederCatalog | Where-Object Family -eq 'ARTEX archive').SourcePath)
    $summary=@{CaseKeys=$keys;ScenarioId='archive:summary';WorkspaceConfig=$configPath}
    foreach ($answer in @('yes',$testDirectory,'yes')) { $global:ArchiveAnswers.Enqueue($answer) }
    Invoke-UnifiedArchiveScenario @summary
    if (($global:ArchiveCalls -join ',') -ne 'selected,question,rules') { throw 'Summary must upload first and then offer all matching rules.' }
    $upload=$global:ArchiveOptions[0]
    if ($upload -contains '--confirm-full' -or $upload -contains '--prepare-rules' -or
        $upload[1+[array]::IndexOf($upload,'--context-minutes')] -ne '5') { throw 'Summary must use selected mode with five-minute context.' }
    foreach ($options in $global:ArchiveOptions) {
        $passed=$options[1+[array]::IndexOf($options,'--cases')].Split(',')
        if (@(Compare-Object @($keys|Sort-Object) @($passed|Sort-Object)).Count) { throw 'Summary upload and rule creation must include all six ARTEX cases.' }
    }
    $saved=Get-Content -LiteralPath $configPath -Raw|ConvertFrom-Json -AsHashtable
    $summaryReceipt=$saved.archiveRuns[$saved.workspaceId]['archive:summary']
    if (-not (Test-Path -LiteralPath $summaryReceipt)) { throw 'Missing completed summary receipt.' }
    foreach ($key in $keys) {
        if ($saved.archiveRuns[$saved.workspaceId]["archive:$key"] -ne $summaryReceipt) { throw 'Individual ARTEX rules must reuse the combined summary receipt.' }
    }
    $global:ArchiveCalls.Clear()
    foreach ($answer in @('yes',$testDirectory)) { $global:ArchiveAnswers.Enqueue($answer) }
    Invoke-UnifiedArchiveScenario @summary
    if (($global:ArchiveCalls -join ',') -ne 'selected,rules') { throw 'Summary did not reuse the saved Yes preference.' }
    $global:ArchiveCalls.Clear()
    Invoke-UnifiedArchiveScenario @summary -DetectionOnly
    if (($global:ArchiveCalls -join ',') -ne 'rules') { throw 'Summary rule-only mode must not upload again.' }
    # A full import also supplies a completed all-case receipt for summary rule-only use.
    $global:ArchiveCalls.Clear()
    $full=@{CaseKeys=$keys;ScenarioId='archive:full';WorkspaceConfig=$configPath;FullArchive=$true}
    foreach ($answer in @('yes',$testDirectory,'UPLOAD FULL','no')) { $global:ArchiveAnswers.Enqueue($answer) }
    Invoke-UnifiedArchiveScenario @full
    if (($global:ArchiveCalls -join ',') -ne 'full,question') { throw 'Full import must retain its separate explicit confirmation and optional rule choice.' }
    $saved=Get-Content -LiteralPath $configPath -Raw|ConvertFrom-Json -AsHashtable
    if ($saved.archiveRuns[$saved.workspaceId]['archive:summary'] -ne $saved.archiveRuns[$saved.workspaceId]['archive:full']) { throw 'Full import did not expose its all-case receipt for summary rule-only creation.' }
    $global:ArchiveCalls.Clear()
    $global:ArchiveFail = $true
    $before = Get-Content -LiteralPath $configPath -Raw
    foreach ($answer in @('yes', $testDirectory)) { $global:ArchiveAnswers.Enqueue($answer) }
    $failed = $false
    try { Invoke-UnifiedArchiveScenario @arguments } catch { $failed = $true }
    if (-not $failed -or ($global:ArchiveCalls -join ',') -ne 'selected' -or
        (Get-Content -LiteralPath $configPath -Raw) -ne $before) { throw 'Failed archive ingestion changed saved state or proceeded to rules.' }
    if ($global:ArchiveAnswers.Count) { throw 'Unused archive answers remain.' }
    Write-Output 'Individual and all-six-case summary replay, five-minute context, saved rule choices, receipt reuse and upload failure handling passed with mocked Azure and Python.'
} finally {
    foreach ($receipt in $global:ArchiveReceipts) { Remove-Item -LiteralPath $receipt -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $configPath, $global:ArchiveInterpreter -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $testDirectory -ErrorAction SilentlyContinue
    Remove-Item Function:\global:Read-Host, Function:\global:az -ErrorAction SilentlyContinue
    Remove-Variable ArchiveInterpreter, ArchiveCalls, ArchiveReceipts, ArchiveAnswers, ArchiveFail, ArchiveOptions -Scope Global -ErrorAction SilentlyContinue
}
