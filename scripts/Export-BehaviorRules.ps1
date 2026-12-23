[CmdletBinding()]
param([string]$OutputDirectory = (Join-Path (Split-Path -Parent $PSScriptRoot) 'detections/behaviors'))
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '_BehaviorRules.ps1')
$null = New-Item -ItemType Directory -Path $OutputDirectory -Force
$catalog = Get-BehaviorCatalog
foreach ($property in $catalog.rules.PSObject.Properties) {
    $rule = $property.Value
    New-BehaviorQuery $rule | Set-Content -LiteralPath (Join-Path $OutputDirectory "$($rule.id).kql") -Encoding utf8
}
Write-Output "Exported $($catalog.rules.PSObject.Properties.Name.Count) independent KQL queries."
