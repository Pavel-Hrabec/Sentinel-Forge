. (Join-Path $PSScriptRoot '_DetectionPreference.ps1')

function Invoke-UnifiedGeneratedScenario {
    param([string]$ScenarioFile, [string]$WorkspaceConfig, [string]$ScenarioId,
          [switch]$DetectionOnly, [switch]$PreviewOnly)
    $scenario = Read-JsonFile -Path $ScenarioFile
    Show-ScenarioDetails -Scenario $scenario
    if ($DetectionOnly -and -not $PreviewOnly) {
        $settings = Get-Content -LiteralPath $WorkspaceConfig -Raw | ConvertFrom-Json -AsHashtable
        $workspaceKey = Get-DetectionPreferenceKey $settings
        $runtime = if ($settings['generatedRuns'] -and $settings.generatedRuns[$workspaceKey]) { $settings.generatedRuns[$workspaceKey][$ScenarioId] } else { $null }
        if (-not $runtime -or -not (Test-Path -LiteralPath $runtime -PathType Leaf)) {
            Write-Host 'Ingest this scenario first. Forge will then create rules for its latest completed upload.' -ForegroundColor Yellow
            return
        }
    } else {
        $map = Get-ScenarioTableMap -Scenario $scenario -UseDefaults
        $runtime = New-RuntimeScenario -Scenario $scenario -TableMap $map -SourcePath $ScenarioFile
    }
    if (-not $DetectionOnly) {
        $arguments = @{
            ScenarioFile = $runtime; WorkspaceConfig = $WorkspaceConfig
            EntitiesFile = (Get-DefaultEntitiesPath); Deploy = $true; Ingest = $true; TimeWindowHours = 4
        }
        Invoke-LogSeederScript -ScriptPath (Join-Path $script:ModuleRoot 'Invoke-AttackScenarioIngestion.ps1') -Arguments $arguments -PreviewOnly:$PreviewOnly
        if (-not $PreviewOnly) {
            $savedRuntime = Join-Path $script:ProjectRoot ".runs/generated/$([guid]::NewGuid()).json"
            $null = New-Item -ItemType Directory -Path (Split-Path -Parent $savedRuntime) -Force
            Copy-Item -LiteralPath $runtime -Destination $savedRuntime
            $runtime = $savedRuntime
            $settings = Get-Content -LiteralPath $WorkspaceConfig -Raw | ConvertFrom-Json -AsHashtable
            $workspaceKey = Get-DetectionPreferenceKey $settings
            if (-not $settings['generatedRuns']) { $settings.generatedRuns = @{} }
            if (-not $settings.generatedRuns[$workspaceKey]) { $settings.generatedRuns[$workspaceKey] = @{} }
            $settings.generatedRuns[$workspaceKey][$ScenarioId] = $runtime
            $settings | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $WorkspaceConfig -Encoding utf8
        }
    }
    $key = "scenario:$([IO.Path]::GetFileNameWithoutExtension($ScenarioFile))"
    if (-not @(Get-ScenarioBehaviorRules $key -AllowUnmapped).Count) {
        Write-Host 'No bundled detection rules are mapped to this scenario. Add reviewed definitions to the behavior catalog.' -ForegroundColor Yellow
        return
    }
    if ($DetectionOnly -or (Request-ScenarioDetection -WorkspaceConfig $WorkspaceConfig -ScenarioId $ScenarioId -PreviewOnly:$PreviewOnly)) {
        Invoke-LogSeederScript -ScriptPath (Join-Path $script:ModuleRoot 'Invoke-ScenarioDetectionRules.ps1') -Arguments @{ ScenarioId=$key; WorkspaceConfig=$WorkspaceConfig; PreviewOnly=[bool]$PreviewOnly } -PreviewOnly:$false
    }
}

function Invoke-UnifiedArchiveScenario {
    param([string[]]$CaseKeys, [string]$WorkspaceConfig, [string]$ScenarioId,
          [switch]$FullArchive, [switch]$DetectionOnly, [switch]$PreviewOnly)
    $python = Get-Command python -ErrorAction SilentlyContinue
    if (-not $python) { throw 'Archive replay requires Python 3.10 or later on PATH.' }
    $runner = Join-Path $script:ModuleRoot 'Invoke-ArtexReplay.py'
    $receipt = Join-Path $script:ProjectRoot ".artex-replay/$([guid]::NewGuid()).json"
    if ($DetectionOnly) {
        $settings = Get-Content -LiteralPath $WorkspaceConfig -Raw | ConvertFrom-Json -AsHashtable
        $workspaceKey = Get-DetectionPreferenceKey $settings
        $receipt = if ($settings['archiveRuns'] -and $settings.archiveRuns[$workspaceKey]) { $settings.archiveRuns[$workspaceKey][$ScenarioId] } else { $null }
        if (-not $receipt -or -not (Test-Path -LiteralPath $receipt -PathType Leaf)) {
            Write-Host 'Ingest this archived scenario first. Forge will then use its completed upload to create matching rules.' -ForegroundColor Yellow
            return
        }
    } else {
        if (-not (Read-YesNo -Prompt 'Have you downloaded the ARTEX Azure Logs data?' -DefaultYes $false)) {
            Write-Host 'Download the Azure Logs folder from this dataset page:' -ForegroundColor Cyan
            Write-Host 'https://huggingface.co/datasets/r3nzsec/air-ds-2026-001-artex-mizan-chain'
            Write-Host 'Accept the dataset access conditions. Extract the download and retain the .jsonl.gz files. Return to the scenario menu after downloading.'
            return
        }
        $archive = (Read-Host 'Path to extracted Azure Logs folder').Trim().Trim('"')
        if (-not $archive -or -not (Test-Path -LiteralPath $archive -PathType Container)) {
            Write-Host 'Choose the downloaded Azure Logs directory. Extract a downloaded ZIP first and retain the .jsonl.gz files.' -ForegroundColor Yellow
            return
        }
        $options = @($(if ($FullArchive) { 'full' } else { 'selected' }), '--archive', $archive,
                     '--cases', ($CaseKeys -join ','), '--state', $receipt)
        if ($FullArchive) {
            Write-Host 'WARNING: FULL ARCHIVE UPLOAD INCURS AZURE LOG ANALYTICS AND SENTINEL CHARGES.' -ForegroundColor Red
            Write-Host 'Approximately 26 GB expanded; a prior upload measured 15.06 GB billable. Repeated uploads are charged again.' -ForegroundColor Yellow
            $options += '--prepare-rules'
            if (-not $PreviewOnly) {
                if ((Read-Host 'Type UPLOAD FULL to confirm') -cne 'UPLOAD FULL') { return }
                $options += '--confirm-full'
            }
        } else {
            Write-Host 'Including five minutes before and after each archive episode.' -ForegroundColor Cyan
            $options += @('--context-minutes', '5')
        }
    }
    if (-not $PreviewOnly) {
        . (Join-Path $script:ModuleRoot '_WorkspaceContext.ps1')
        $context = Resolve-WorkspaceContext -ConfigPath $WorkspaceConfig
        $workspaceOptions = @('--workspace', $context.WorkspaceResourceId)
    } else { $workspaceOptions = @() }
    if (-not $DetectionOnly) {
        $options += $workspaceOptions
        if ($PreviewOnly) { $options += '--preview' }
        $settings = Get-Content -LiteralPath $WorkspaceConfig -Raw | ConvertFrom-Json -AsHashtable
        foreach ($dcr in @($settings['artexDcrs'])) {
            if ($dcr) { $options += @('--existing-dcr', [string]$dcr) }
        }
        & $python.Source $runner @options
        if ($LASTEXITCODE -ne 0) { throw 'Archive upload failed. Review the run receipt before retrying; no detection preference was saved.' }
        if (-not $PreviewOnly) {
            $settings = Get-Content -LiteralPath $WorkspaceConfig -Raw | ConvertFrom-Json -AsHashtable
            $workspaceKey = Get-DetectionPreferenceKey $settings
            if (-not $settings['archiveRuns']) { $settings.archiveRuns = @{} }
            if (-not $settings.archiveRuns[$workspaceKey]) { $settings.archiveRuns[$workspaceKey] = @{} }
            $settings.archiveRuns[$workspaceKey][$ScenarioId] = $receipt
            foreach ($key in $CaseKeys) { $settings.archiveRuns[$workspaceKey]["archive:$key"] = $receipt }
            if ($ScenarioId -eq 'archive:full') { $settings.archiveRuns[$workspaceKey]['archive:summary'] = $receipt }
            $settings | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $WorkspaceConfig -Encoding utf8
        }
    }
    if ($DetectionOnly -or (Request-ScenarioDetection -WorkspaceConfig $WorkspaceConfig -ScenarioId $ScenarioId -PreviewOnly:$PreviewOnly)) {
        $ruleOptions = @('rules', '--state', $receipt, '--cases', ($CaseKeys -join ',')) + $workspaceOptions
        if ($PreviewOnly) { $ruleOptions += '--preview' }
        & $python.Source $runner @ruleOptions
        if ($LASTEXITCODE -ne 0) { throw 'Rule creation failed. The saved receipt can be used to retry without another upload.' }
    }
}
