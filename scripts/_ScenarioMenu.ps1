function Get-ForgeSimulationCatalog {
    $packNames = @{
        S1 = 'Identity compromise, app consent and mailbox forwarding'
        S2 = 'Credential access and audit tampering'
        S3 = 'Pipeline compromise, Key Vault access and AKS execution'
    }
    $scenarioNames = @{
        'brute-force-lateral-movement' = 'Password attack followed by lateral movement'
        'credential-theft-privesc' = 'Credential theft, privilege escalation and persistence'
        'data-exfiltration' = 'Sensitive data collection and exfiltration'
        'ransomware-deployment' = 'Ransomware execution, encryption and persistence'
    }
    $techniques = @{
        T1003 = 'Credential dumping telemetry across process, file and authentication activity.'
        T1005 = 'Collection of local files and data before potential exfiltration.'
        T1021 = 'Remote service access and lateral movement between systems.'
        T1053 = 'Scheduled tasks or jobs used for execution and persistence.'
        T1059 = 'Command shells and scripting interpreters used to execute attacker commands.'
        T1078 = 'Use of valid local or domain credentials across authentication and process events.'
        T1110 = 'Password guessing and spraying activity with related authentication events.'
        T1136 = 'Creation of local or domain accounts and subsequent account activity.'
        T1486 = 'File encryption activity associated with ransomware impact.'
        T1547 = 'Boot and logon autostart changes used to maintain persistence.'
    }
    foreach ($item in Get-SentinelForgeCatalog | Where-Object { $_.Family -ne 'Hunting candidate' }) {
        if ($item.Engine -eq 'pack' -and $packNames.ContainsKey($item.SourcePath)) { $item.Name = $packNames[$item.SourcePath] }
        elseif ($item.Name -match '^atomic-(t[0-9]+)-(.+)$') {
            $technique = $Matches[1].ToUpperInvariant()
            $title = (Get-Culture).TextInfo.ToTitleCase(($Matches[2] -replace '-', ' '))
            if ($item.Description -match 'Technique T[0-9]+ - ([^.]+)\.') { $title = $Matches[1] }
            $item.Name = "$title ($technique)"
            if ($techniques.ContainsKey($technique)) { $item.Description = $techniques[$technique] }
        } elseif ($item.Engine -eq 'generated') {
            $item.Name = $scenarioNames[$item.Name]
            if (-not $item.Name) { $item.Name = [IO.Path]::GetFileNameWithoutExtension($item.SourcePath) -replace '-', ' ' }
        }
        $item
    }
}

function Invoke-ForgeScenario {
    param($Scenario, [string]$ConfigPath, [switch]$DetectionOnly, [switch]$PreviewOnly)
    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf) -or
        [string]::IsNullOrWhiteSpace((Get-Content -LiteralPath $ConfigPath -Raw))) {
        if (-not (Invoke-ForgeConfiguration -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly)) { return }
    }
    Write-Host "`n$($Scenario.Name)" -ForegroundColor Cyan
    Write-Host $Scenario.Description
    if (-not $DetectionOnly -and -not $PreviewOnly -and $Scenario.Engine -ne 'archive') {
        $answer = Read-Host 'This uploads billable simulated telemetry to the workspace shown above. Continue? [y/N]'
        if ($answer -notmatch '^(y|yes)$') { return }
    }
    switch ($Scenario.Engine) {
        'pack' {
            $entry = Join-Path $script:ForgeRoot 'Start-IncidentLab.ps1'
            if ($PreviewOnly) {
                & $entry -Action Validate -Scenario $Scenario.SourcePath -ConfigPath $ConfigPath
                if (-not $DetectionOnly) { $null = Request-ScenarioDetection -WorkspaceConfig $ConfigPath -ScenarioId $Scenario.Id -PreviewOnly }
                return
            }
            if (-not $DetectionOnly) {
                & $entry -Action All -Scenario $Scenario.SourcePath -ConfigPath $ConfigPath -SkipDetectionRules -WaitMinutes 0
            }
            if ($DetectionOnly -or (Request-ScenarioDetection -WorkspaceConfig $ConfigPath -ScenarioId $Scenario.Id)) {
                & $entry -Action Deploy -Scenario $Scenario.SourcePath -ConfigPath $ConfigPath
            }
        }
        'generated' {
            Invoke-UnifiedGeneratedScenario -ScenarioFile $Scenario.SourcePath -WorkspaceConfig $ConfigPath -ScenarioId $Scenario.Id -DetectionOnly:$DetectionOnly -PreviewOnly:$PreviewOnly
        }
        'archive' {
            $keys = if ($Scenario.SourcePath -eq 'all') { @((Get-LogSeederCatalog | Where-Object Family -eq 'ARTEX archive').SourcePath) } else { @($Scenario.SourcePath) }
            Invoke-UnifiedArchiveScenario -CaseKeys $keys -WorkspaceConfig $ConfigPath -ScenarioId $Scenario.Id -FullArchive:($Scenario.SourcePath -eq 'all') -DetectionOnly:$DetectionOnly -PreviewOnly:$PreviewOnly
        }
    }
}

function Invoke-ForgeTelemetryMenu {
    param([string]$ConfigPath, [switch]$DetectionOnly, [switch]$PreviewOnly)
    while ($true) {
        $scenarios = @(Get-ForgeSimulationCatalog | Sort-Object Name)
        if (-not $DetectionOnly) {
            $scenarios += [pscustomobject]@{
                Id = 'archive:full'; Name = 'ARTEX full attack archive (large upload)'; Engine = 'archive'; SourcePath = 'all'
                Description = 'All Azure Logs plus the six matching evidence sequences. About 26 GB expanded; Azure ingestion charges apply.'
            }
        }
        $title = if ($DetectionOnly) { 'Choose a scenario to create its detection rules' } else { 'Ingest simulated attacks' }
        Write-Host "`n$title" -ForegroundColor Cyan
        for ($i = 0; $i -lt $scenarios.Count; $i++) {
            Write-Host ('{0}. {1}' -f ($i + 1), $scenarios[$i].Name)
            $description = $scenarios[$i].Description -replace '\s+', ' '
            if ($description.Length -gt 240) { $description = $description.Substring(0, 237) + '...' }
            Write-Host "   $description" -ForegroundColor DarkGray
        }
        Write-Host '0. Back / exit'
        $answer = Read-Host 'Choose a scenario'
        if ($null -eq $answer -or $answer -eq '0' -or ([Console]::IsInputRedirected -and [string]::IsNullOrWhiteSpace($answer))) { return }
        $number = 0
        if (-not [int]::TryParse($answer, [ref]$number) -or $number -lt 1 -or $number -gt $scenarios.Count) {
            Write-Host 'Choose a number from the scenario catalog.' -ForegroundColor Yellow
            continue
        }
        try {
            Show-ForgeTarget -ConfigPath $ConfigPath
            Invoke-ForgeScenario -Scenario $scenarios[$number - 1] -ConfigPath $ConfigPath -DetectionOnly:$DetectionOnly -PreviewOnly:$PreviewOnly
        } catch { Write-Host $_.Exception.Message -ForegroundColor Red }
    }
}

function Invoke-ForgeUtilityMenu {
    param([string]$ConfigPath, [switch]$PreviewOnly)
    while ($true) {
        $choice = Read-ForgeChoice -Title 'Telemetry utilities' -Items @(
            'Sample telemetry for a supported table',
            'Ingest a JSON or CSV sample file',
            'Generate a product/vendor schema with AI'
        )
        if ($choice -eq 0) { return }
        if ($choice -eq -1) { continue }
        if (-not (Test-Path -LiteralPath $ConfigPath)) {
            Invoke-ForgeConfiguration -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly | Out-Null
            continue
        }
        $workflow = @('table', 'file', 'ai')[$choice - 1]
        Invoke-LogSeederWorkflow -Workflow $workflow -WorkspaceConfig $ConfigPath -PreviewOnly:$PreviewOnly
    }
}

function Invoke-ForgeDetectionMenu {
    param([string]$ConfigPath, [switch]$PreviewOnly)
    while ($true) {
        $choice = Read-ForgeChoice -Title 'Detection rules' -Items @(
            'Create detection rules for a scenario',
            'Show all rules and their telemetry',
            'Reset automatic rule creation for this workspace',
            'Show additional hunting queries'
        )
        switch ($choice) {
            0 { return }
            1 { Invoke-ForgeTelemetryMenu -ConfigPath $ConfigPath -DetectionOnly -PreviewOnly:$PreviewOnly }
            2 { Get-SentinelForgeCatalog | Format-List Name, Description, Telemetry, Detection | Out-Host }
            3 {
                if ($PreviewOnly) { Write-Host 'Preview mode: saved preferences were not changed.' }
                elseif (Test-Path -LiteralPath $ConfigPath -PathType Leaf) { Clear-DetectionPreferences -WorkspaceConfig $ConfigPath }
            }
            4 { Get-SentinelForgeCatalog | Where-Object Family -eq 'Hunting candidate' | Format-List | Out-Host }
        }
    }
}
