[CmdletBinding()]
param(
    [string]$WorkspaceName,
    [string]$WorkspaceId,
    [string]$SubscriptionId,
    [string]$ResourceGroup,
    [string]$TenantId,
    [string]$DceName,
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'config.json'),
    [switch]$StartMenu,
    [switch]$PreviewOnly
)

$ErrorActionPreference = 'Stop'
$mapping = @{
    WorkspaceName = 'workspaceName'; WorkspaceId = 'workspaceId'
    SubscriptionId = 'subscriptionId'; ResourceGroup = 'resourceGroup'
    TenantId = 'tenantId'; DceName = 'dceName'
}
$provided = @($mapping.Keys | Where-Object { $PSBoundParameters.ContainsKey($_) })
if ($provided.Count -eq 0) {
    & (Join-Path $PSScriptRoot 'Start-SentinelForge.ps1') -Action Configure -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly
} else {
    $settings = if ((Test-Path -LiteralPath $ConfigPath -PathType Leaf) -and
        -not [string]::IsNullOrWhiteSpace((Get-Content -LiteralPath $ConfigPath -Raw))) {
        Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json -AsHashtable
    } else {
        Get-Content -LiteralPath (Join-Path $PSScriptRoot 'config.example.json') -Raw | ConvertFrom-Json -AsHashtable
    }
    foreach ($key in $provided) { $settings[$mapping[$key]] = $PSBoundParameters[$key] }
    if ($PSBoundParameters.ContainsKey('WorkspaceId')) { $settings.Remove('workspaceCustomerId') }
    $parent = Split-Path -Parent ([System.IO.Path]::GetFullPath($ConfigPath))
    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $settings | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $ConfigPath
    Write-Host "Saved workspace configuration to $ConfigPath"
}
if ($StartMenu -and (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
    & (Join-Path $PSScriptRoot 'Start-SentinelForge.ps1') -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly
}
