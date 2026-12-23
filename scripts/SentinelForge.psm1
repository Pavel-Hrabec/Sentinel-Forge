Set-StrictMode -Version Latest
$script:ForgeRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $PSScriptRoot 'LogSeeder.OpenAI.psm1') -Force

function Read-ForgeChoice {
    param([string]$Title, [string[]]$Items)
    Write-Host "`n$Title" -ForegroundColor Cyan
    for ($index = 0; $index -lt $Items.Count; $index++) {
        Write-Host ('{0}. {1}' -f ($index + 1), $Items[$index])
    }
    Write-Host '0. Back / exit'
    $answer = Read-Host 'Choose an option'
    $number = 0
    if (-not [int]::TryParse($answer, [ref]$number) -or $number -lt 0 -or $number -gt $Items.Count) {
        Write-Host 'Choose a number from the menu.' -ForegroundColor Yellow
        return -1
    }
    return $number
}

function Get-SentinelForgeCatalog {
    foreach ($directory in Get-ChildItem -LiteralPath (Join-Path $script:ForgeRoot 'scenarios') -Directory) {
        $path = Join-Path $directory.FullName 'manifest.json'
        if (-not (Test-Path -LiteralPath $path)) { continue }
        $pack = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        [pscustomobject]@{
            Family = "Forge $($pack.id)"
            Name = $pack.name
            Telemetry = $pack.tableName
            Detection = "$($pack.severity) / scenarios/$($directory.Name)/$($pack.queryFile)"
        }
    }
    Get-LogSeederCatalog
    foreach ($path in Get-ChildItem -LiteralPath (Join-Path $script:ForgeRoot 'detections/hunting') -Filter '*.kql') {
        [pscustomobject]@{
            Family = 'Hunting candidate'
            Name = $path.BaseName
            Telemetry = 'AuditLogs, AADServicePrincipalSignInLogs, MicrosoftGraphActivityLogs'
            Detection = "Manual query / detections/hunting/$($path.Name)"
        }
    }
}

function Invoke-ForgeConfiguration {
    param([string]$ConfigPath)
    if (-not (Test-Path -LiteralPath $ConfigPath)) {
        $parent = Split-Path -Parent $ConfigPath
        if ($parent -and -not (Test-Path -LiteralPath $parent)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        Copy-Item -LiteralPath (Join-Path $script:ForgeRoot 'config.example.json') -Destination $ConfigPath
        Write-Host "Created $ConfigPath" -ForegroundColor Green
    }
    Write-Host "Workspace configuration: $ConfigPath"
    Write-Host 'Set the existing workspace, subscription and tenant IDs before deployment or ingestion.'
    Write-Host 'Forge scenario identities are in entities. Generated LogSeeder identities are in config/entities.json.'
    Write-Host 'Sign in using az login and select the configured subscription using az account set.'
}

function Invoke-ForgeLab {
    param([string]$ConfigPath, [switch]$DeployOnly, [switch]$PreviewOnly)
    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
        Invoke-ForgeConfiguration -ConfigPath $ConfigPath
        return
    }
    $arguments = @{ ConfigPath = $ConfigPath }
    if ($PreviewOnly) { $arguments.Action = 'Validate' }
    elseif ($DeployOnly) {
        $selection = Read-Host 'Forge detections to deploy (S1, S2, S3, or All; blank cancels)'
        if (-not $selection) { return }
        $arguments.Action = 'Deploy'
        $arguments.Scenario = $selection
    } else { $arguments.Action = 'Menu' }
    & (Join-Path $script:ForgeRoot 'Start-IncidentLab.ps1') @arguments
}

function Invoke-ForgeTelemetryMenu {
    param([string]$ConfigPath, [switch]$PreviewOnly)
    while ($true) {
        $choice = Read-ForgeChoice -Title 'Telemetry' -Items @(
            'Forge S1-S3 scenario telemetry and matching detections',
            'Generated attack scenarios and optional detection rules',
            'Sample telemetry for a supported table',
            'Ingest a JSON or CSV sample file',
            'Generate a product/vendor schema with AI',
            'ARTEX / Hugging Face archive: selected cases or full Azure Logs'
        )
        if ($choice -eq 0) { return }
        if ($choice -eq -1) { continue }
        if ($choice -eq 1) {
            Invoke-ForgeLab -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly
            continue
        }
        $workflow = @('prebuilt', 'table', 'file', 'ai', 'artex')[$choice - 2]
        if ($workflow -ne 'artex' -and -not (Test-Path -LiteralPath $ConfigPath)) {
            Invoke-ForgeConfiguration -ConfigPath $ConfigPath
            continue
        }
        Invoke-LogSeederWorkflow -Workflow $workflow -WorkspaceConfig $ConfigPath -PreviewOnly:$PreviewOnly
    }
}

function Invoke-ForgeDetectionMenu {
    param([string]$ConfigPath, [switch]$PreviewOnly)
    while ($true) {
        $choice = Read-ForgeChoice -Title 'Detection rules and associated telemetry' -Items @(
            'Show the rule-to-telemetry catalog',
            'Deploy Forge S1-S3 rules',
            'Generated scenario: select its analytics rule and telemetry action',
            'ARTEX: select archived evidence and optional matching rules',
            'Show additional Graph hunting candidate paths'
        )
        switch ($choice) {
            0 { return }
            1 { Get-SentinelForgeCatalog | Format-List Family, Name, Telemetry, Detection | Out-Host }
            2 { Invoke-ForgeLab -ConfigPath $ConfigPath -DeployOnly -PreviewOnly:$PreviewOnly }
            3 {
                if (-not (Test-Path -LiteralPath $ConfigPath)) { Invoke-ForgeConfiguration -ConfigPath $ConfigPath }
                else { Invoke-LogSeederWorkflow -Workflow prebuilt -WorkspaceConfig $ConfigPath -PreviewOnly:$PreviewOnly }
            }
            4 { Invoke-LogSeederWorkflow -Workflow artex -WorkspaceConfig $ConfigPath -PreviewOnly:$PreviewOnly }
            5 { Get-SentinelForgeCatalog | Where-Object Family -eq 'Hunting candidate' | Format-List | Out-Host }
        }
    }
}

function Start-SentinelForgeMenu {
    [CmdletBinding()]
    param(
        [ValidateSet('Menu', 'Telemetry', 'Detections', 'Configure')]
        [string]$Action = 'Menu',
        [string]$ConfigPath = (Join-Path $script:ForgeRoot 'config.json'),
        [switch]$PreviewOnly
    )
    $ConfigPath = [System.IO.Path]::GetFullPath($ConfigPath)
    if ($Action -eq 'Configure') { Invoke-ForgeConfiguration -ConfigPath $ConfigPath; return }
    if ($Action -eq 'Telemetry') { Invoke-ForgeTelemetryMenu -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly; return }
    if ($Action -eq 'Detections') { Invoke-ForgeDetectionMenu -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly; return }
    while ($true) {
        Write-Host "`nSentinel Forge — AI Cybersecurity Academy" -ForegroundColor Cyan
        if ($PreviewOnly) { Write-Host 'Preview mode' -ForegroundColor Yellow }
        $choice = Read-ForgeChoice -Title 'Main menu' -Items @('Telemetry', 'Detection rules', 'Configure workspace')
        try {
            switch ($choice) {
                0 { return }
                1 { Invoke-ForgeTelemetryMenu -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly }
                2 { Invoke-ForgeDetectionMenu -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly }
                3 { Invoke-ForgeConfiguration -ConfigPath $ConfigPath }
            }
        } catch {
            Write-Host $_.Exception.Message -ForegroundColor Red
        }
    }
}

Export-ModuleMember -Function Start-SentinelForgeMenu, Get-SentinelForgeCatalog
