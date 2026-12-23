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

function Get-ForgeSettings {
    param([string]$ConfigPath)
    if ((Test-Path -LiteralPath $ConfigPath -PathType Leaf) -and
        -not [string]::IsNullOrWhiteSpace((Get-Content -LiteralPath $ConfigPath -Raw))) {
        $settings = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json -AsHashtable
    } else {
        $settings = Get-Content -LiteralPath (Join-Path $script:ForgeRoot 'config.example.json') -Raw | ConvertFrom-Json -AsHashtable
    }
    if (-not $settings['workspaceId'] -and $settings['workspaceCustomerId']) {
        $settings.workspaceId = $settings.workspaceCustomerId
    }
    return $settings
}

function Test-ForgeOnboarding {
    param([hashtable]$Settings)
    foreach ($key in @('tenantId', 'subscriptionId', 'workspaceId')) {
        $id = [guid]::Empty
        if (-not [guid]::TryParse([string]$Settings[$key], [ref]$id)) { return $false }
    }
    return $true
}

function Show-ForgeTarget {
    param([string]$ConfigPath)
    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) { return }
    $settings = Get-ForgeSettings -ConfigPath $ConfigPath
    if ($settings['workspaceName']) { Write-Host "Sentinel workspace: $($settings.workspaceName)" -ForegroundColor Green }
    if ($settings['workspaceId']) { Write-Host "Workspace ID: $($settings.workspaceId)" }
    if ($settings['subscriptionId']) { Write-Host "Subscription ID: $($settings.subscriptionId)" }
    if ($settings['tenantId']) { Write-Host "Tenant ID: $($settings.tenantId)" }
}

function Show-ForgeDependencies {
    param([switch]$PreviewOnly)
    $azReady = $null -ne (Get-Command az -ErrorAction SilentlyContinue)
    if (-not $azReady) {
        Write-Host 'Missing Azure CLI. Install https://aka.ms/installazurecli before sign-in, deployment or ingestion.' -ForegroundColor Yellow
    }
    $python = Get-Command python -ErrorAction SilentlyContinue
    $pythonReady = $false
    if ($python) {
        try {
            $versionText = (& $python.Source --version 2>&1 | Out-String)
            $pythonReady = $LASTEXITCODE -eq 0 -and $versionText -match 'Python (\d+\.\d+\.\d+)' -and [version]$Matches[1] -ge [version]'3.10'
        } catch { $pythonReady = $false }
    }
    if (-not $pythonReady) {
        Write-Host 'Python 3.10 or later is required for ARTEX replay. Install https://www.python.org/downloads/ and add python to PATH.' -ForegroundColor Yellow
    }
    if ($azReady -and -not $PreviewOnly) {
        try {
            & az bicep version --only-show-errors 2>$null | Out-Null
            if ($LASTEXITCODE -ne 0) { throw 'Bicep is unavailable' }
        } catch {
            Write-Host 'Bicep is needed for Forge S1-S3 deployment. Install it with az bicep install.' -ForegroundColor Yellow
        }
    }
    return $azReady
}

function Read-ForgeGuid {
    param([string]$Label, [string]$Current)
    $existing = [guid]::Empty
    $hasDefault = [guid]::TryParse($Current, [ref]$existing)
    $prompt = if ($hasDefault) { "$Label [$Current] (q to cancel)" } else { "$Label (q to cancel)" }
    while ($true) {
        $answer = Read-Host $prompt
        if ($answer -ieq 'q') { return $null }
        if (-not $answer -and $hasDefault) { return $existing.ToString() }
        $value = [guid]::Empty
        if ([guid]::TryParse($answer, [ref]$value)) { return $value.ToString() }
        Write-Host 'Enter the GUID shown in the Azure portal.' -ForegroundColor Yellow
    }
}

function Invoke-ForgeConfiguration {
    param([string]$ConfigPath, [switch]$PreviewOnly)
    $azReady = Show-ForgeDependencies -PreviewOnly:$PreviewOnly
    $settings = Get-ForgeSettings -ConfigPath $ConfigPath
    Write-Host 'Workspace setup. Enter the three IDs for your Sentinel lab.' -ForegroundColor Cyan
    $tenantId = Read-ForgeGuid -Label 'Tenant ID' -Current $settings['tenantId']
    if (-not $tenantId) { return $false }
    $subscriptionId = Read-ForgeGuid -Label 'Subscription ID' -Current $settings['subscriptionId']
    if (-not $subscriptionId) { return $false }
    $workspaceId = Read-ForgeGuid -Label 'Workspace ID from Log Analytics > Overview' -Current $settings['workspaceId']
    if (-not $workspaceId) { return $false }
    $settings.tenantId = $tenantId
    $settings.subscriptionId = $subscriptionId
    $settings.workspaceId = $workspaceId
    foreach ($key in @('workspaceCustomerId', 'workspaceName', 'resourceGroup')) { $settings.Remove($key) }
    $parent = Split-Path -Parent $ConfigPath
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $settings | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $ConfigPath
    Write-Host "Saved workspace configuration to $ConfigPath" -ForegroundColor Green
    if ($PreviewOnly) { Write-Host 'Open Configure workspace without PreviewOnly to sign in.'; return $true }
    if (-not $azReady) { Write-Host 'After installing Azure CLI, open Configure workspace to sign in.'; return $true }
    do { $answer = Read-Host 'Sign in now? [Y/n]' } until (-not $answer -or $answer -match '^(y|yes|n|no)$')
    if ($answer -match '^(n|no)$') { return $true }
    $previousSelector = [Environment]::GetEnvironmentVariable('AZURE_CORE_LOGIN_EXPERIENCE_V2')
    try {
        $env:AZURE_CORE_LOGIN_EXPERIENCE_V2 = 'off'
        & az login --tenant $tenantId --use-device-code --output none
        $loginExitCode = $LASTEXITCODE
    } finally {
        [Environment]::SetEnvironmentVariable('AZURE_CORE_LOGIN_EXPERIENCE_V2', $previousSelector, 'Process')
    }
    if ($loginExitCode -ne 0) { Write-Host 'Sign-in did not complete. Retry from Configure workspace.' -ForegroundColor Yellow; return $true }
    & az account set --subscription $subscriptionId
    if ($LASTEXITCODE -ne 0) { Write-Host 'The subscription could not be selected. Check access and Configure workspace.' -ForegroundColor Yellow; return $true }
    try {
        . (Join-Path $script:ForgeRoot 'scripts/_WorkspaceContext.ps1')
        $context = Resolve-WorkspaceContext -ConfigPath $ConfigPath
        $settings.workspaceName = $context.WorkspaceName
        $settings.resourceGroup = $context.ResourceGroup
        $settings | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $ConfigPath
    } catch { Write-Host "Workspace name lookup: $($_.Exception.Message)" -ForegroundColor Yellow }
    Show-ForgeTarget -ConfigPath $ConfigPath
    return $true
}

function Invoke-ForgeLab {
    param([string]$ConfigPath, [switch]$DeployOnly, [switch]$PreviewOnly)
    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
        Invoke-ForgeConfiguration -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly | Out-Null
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
            Invoke-ForgeConfiguration -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly | Out-Null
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
                if (-not (Test-Path -LiteralPath $ConfigPath)) { Invoke-ForgeConfiguration -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly | Out-Null }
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
    if ($Action -eq 'Configure') { Invoke-ForgeConfiguration -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly | Out-Null; return }
    if ($Action -eq 'Telemetry') { Invoke-ForgeTelemetryMenu -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly; return }
    if ($Action -eq 'Detections') { Invoke-ForgeDetectionMenu -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly; return }
    $settings = Get-ForgeSettings -ConfigPath $ConfigPath
    if (-not $PreviewOnly -and -not (Test-ForgeOnboarding -Settings $settings)) {
        if (-not (Invoke-ForgeConfiguration -ConfigPath $ConfigPath)) { return }
    } else { $null = Show-ForgeDependencies -PreviewOnly:$PreviewOnly }
    while ($true) {
        Write-Host "`nSentinel Forge — AI Cybersecurity Academy" -ForegroundColor Cyan
        Show-ForgeTarget -ConfigPath $ConfigPath
        if ($PreviewOnly) { Write-Host 'Preview mode' -ForegroundColor Yellow }
        $choice = Read-ForgeChoice -Title 'Main menu' -Items @('Telemetry', 'Detection rules', 'Configure workspace')
        try {
            switch ($choice) {
                0 { return }
                1 { Invoke-ForgeTelemetryMenu -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly }
                2 { Invoke-ForgeDetectionMenu -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly }
                3 { Invoke-ForgeConfiguration -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly | Out-Null }
            }
        } catch {
            Write-Host $_.Exception.Message -ForegroundColor Red
        }
    }
}

Export-ModuleMember -Function Start-SentinelForgeMenu, Get-SentinelForgeCatalog
