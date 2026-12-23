[CmdletBinding()]
param(
    [ValidateSet('Menu', 'Telemetry', 'Detections', 'Catalog', 'Configure', 'Infrastructure')]
    [string]$Action = 'Menu',
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'config.json'),
    [switch]$PreviewOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'Install PowerShell 7 from https://aka.ms/powershell-release and run this script with pwsh.' }
Import-Module (Join-Path $PSScriptRoot 'scripts/SentinelForge.psm1') -Force
if ($Action -eq 'Catalog') {
    @(Get-SentinelForgeCatalog) | ConvertTo-Json -Depth 10
    return
}
Start-SentinelForgeMenu -Action $Action -ConfigPath $ConfigPath -PreviewOnly:$PreviewOnly
