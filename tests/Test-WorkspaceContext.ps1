Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'scripts/_WorkspaceContext.ps1')
$configPath = [System.IO.Path]::GetTempFileName()
$workspaceGuid = '00000000-0000-0000-0000-000000000003'
$subscription = '00000000-0000-0000-0000-000000000002'
$tenant = '00000000-0000-0000-0000-000000000004'
$resourceId = "/subscriptions/$subscription/resourceGroups/student-lab/providers/Microsoft.OperationalInsights/workspaces/student-sentinel"
$workspace = [pscustomobject]@{
    id = $resourceId; name = 'student-sentinel'; customerId = $workspaceGuid
    location = 'westeurope'
}
$script:calls = [System.Collections.Generic.List[object]]::new()
$script:graphMode = 'empty'

function az { throw 'A resolver test attempted a real Azure call.' }
function Find-WorkspaceViaResourceGraph {
    if ($script:graphMode -eq 'unavailable') { throw 'EXT_NOT_INSTALLED' }
    return @()
}
function Invoke-AzCommandJson {
    param([string[]]$Arguments)
    $script:calls.Add($Arguments)
    $command = $Arguments -join ' '
    $data = switch -Wildcard ($command) {
        'account list*' { @('00000000-0000-0000-0000-000000000001', $subscription) }
        'account show*' {
            if ($Arguments -notcontains $subscription) { throw 'Tenant lookup used the default subscription.' }
            [pscustomobject]@{ id = $subscription; tenantId = $tenant }
        }
        'monitor log-analytics workspace list*' {
            if ($Arguments -contains $subscription) { $workspace } else { @() }
        }
        'monitor log-analytics workspace show*' { $workspace }
        default { throw "Unexpected command $command" }
    }
    return @{ Success = $true; Data = $data }
}
function Save-Settings {
    param([hashtable]$Settings)
    $Settings | ConvertTo-Json | Set-Content -LiteralPath $configPath
}
function Assert-Rejected {
    param([hashtable]$Settings, [string]$Expected)
    Save-Settings $Settings
    try { Resolve-WorkspaceContext -ConfigPath $configPath | Out-Null }
    catch {
        if ($_.Exception.Message -like "*$Expected*") { return }
        throw
    }
    throw "Expected configuration rejection: $Expected"
}

try {
    Save-Settings @{ workspaceId = $workspaceGuid }
    $offline = Resolve-WorkspaceContext -ConfigPath $configPath -Offline
    if ($script:calls.Count -ne 0 -or $offline.WorkspaceId -ne $workspaceGuid -or $offline.WorkspaceResourceId) {
        throw 'Single-ID offline validation should keep unresolved coordinates empty.'
    }
    foreach ($mode in @('empty', 'unavailable')) {
        $script:graphMode = $mode
        $resolved = Resolve-WorkspaceContext -ConfigPath $configPath
        if ($resolved.WorkspaceResourceId -ne $resourceId -or $resolved.TenantId -ne $tenant) {
            throw 'Single-ID discovery returned the wrong workspace or tenant.'
        }
    }
    Save-Settings @{ workspaceCustomerId = $workspaceGuid }
    if ((Resolve-WorkspaceContext -ConfigPath $configPath).WorkspaceId -ne $workspaceGuid) {
        throw 'Legacy configuration compatibility failed.'
    }
    Save-Settings @{ workspaceName = 'student-sentinel'; subscriptionId = $subscription; resourceGroup = 'student-lab' }
    if ((Resolve-WorkspaceContext -ConfigPath $configPath).WorkspaceId -ne $workspaceGuid) {
        throw 'Existing name-based configuration compatibility failed.'
    }
    Assert-Rejected @{ workspaceId = $workspaceGuid; workspaceCustomerId = $subscription } 'different workspaces'
    Assert-Rejected @{ workspaceId = 'incorrect' } 'must be GUIDs'
    Assert-Rejected @{ workspaceId = $subscription; workspaceName = 'student-sentinel'; subscriptionId = $subscription; resourceGroup = 'student-lab' } 'conflict'
    Assert-Rejected @{ workspaceId = $workspaceGuid; tenantId = $subscription } 'tenant differs'
    $minimal = @{ workspaceId = $workspaceGuid } | ConvertTo-Json
    Set-Content -LiteralPath $configPath -Value $minimal
    & (Join-Path $root 'Start-IncidentLab.ps1') -ConfigPath $configPath -Action Validate | Out-Null
    [System.IO.File]::WriteAllText($configPath, '')
    & (Join-Path $root 'setup.ps1') -ConfigPath $configPath -WorkspaceId $workspaceGuid | Out-Null
    $settings = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
    if ($settings.workspaceId -ne $workspaceGuid -or $settings.PSObject.Properties['workspaceCustomerId']) {
        throw 'Setup did not produce the single student-facing workspaceId.'
    }
    Write-Output 'Workspace onboarding checks passed with one ID, legacy settings, no extension, cross-subscription discovery and mismatch rejection.'
} finally {
    Remove-Item -LiteralPath $configPath -ErrorAction SilentlyContinue
}
