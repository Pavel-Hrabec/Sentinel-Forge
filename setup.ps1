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
& (Join-Path $PSScriptRoot 'Start-SentinelForge.ps1') -Action Configure -ConfigPath $ConfigPath
$settings = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
$mapping = @{
    WorkspaceName = 'workspaceName'; WorkspaceId = 'workspaceCustomerId'
    SubscriptionId = 'subscriptionId'; ResourceGroup = 'resourceGroup'
    TenantId = 'tenantId'; DceName = 'dceName'
}
foreach ($key in $mapping.Keys) {
    if ($PSBoundParameters.ContainsKey($key)) { $settings.($mapping[$key]) = $PSBoundParameters[$key] }
}
$settings | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $ConfigPath
if ($StartMenu) {
    & (Join-Path $PSScriptRoot 'Start-SentinelForge.ps1') -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly
}
