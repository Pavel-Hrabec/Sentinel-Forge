<#
.SYNOPSIS
Compatibility entry point for a scenario's independent detection rule set.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ScenarioFile,
    [string]$WorkspaceConfig = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config.json'),
    [string]$RuleName,
    [int]$LookbackHours=6,
    [int]$QueryFrequencyMinutes=5,
    [string]$Severity='Medium',
    [switch]$FreshDemoRun,
    [switch]$PreviewOnly
)
$ErrorActionPreference='Stop'
if ($RuleName) { throw 'A scenario maps to independent named rules. Edit its behavior-rule definitions instead of specifying one scenario RuleName.' }
if (-not (Test-Path -LiteralPath $ScenarioFile -PathType Leaf)) { throw "Scenario file not found: $ScenarioFile" }
$scenario=Get-Content -LiteralPath $ScenarioFile -Raw | ConvertFrom-Json
$key=$scenario.name -replace '-openai-runtime$','' -replace '-runtime$',''
& (Join-Path $PSScriptRoot 'Invoke-ScenarioDetectionRules.ps1') -ScenarioId "scenario:$key" -WorkspaceConfig $WorkspaceConfig -PreviewOnly:$PreviewOnly
