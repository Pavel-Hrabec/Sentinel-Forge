[CmdletBinding()]
param(
    [ValidateSet('Menu', 'Telemetry', 'Detections', 'Catalog', 'Configure')]
    [string]$Action = 'Menu',
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'config.json'),
    [switch]$PreviewOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'PowerShell 7 or newer is required.' }
Import-Module (Join-Path $PSScriptRoot 'scripts/SentinelForge.psm1') -Force
if ($Action -eq 'Catalog') {
    @(Get-SentinelForgeCatalog) | ConvertTo-Json -Depth 10
    return
}
Start-SentinelForgeMenu -Action $Action -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly
