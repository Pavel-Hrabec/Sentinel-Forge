Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'scripts/SentinelForge.psm1') -Force
$scenarios=@(Get-SentinelForgeCatalog | Where-Object Family -ne 'Hunting candidate')
if($scenarios.Count -ne 23){throw 'Missing scenario packages.'}
. (Join-Path $root 'scripts/_BehaviorRules.ps1')
$catalog=Get-BehaviorCatalog
$rules=@($catalog.rules.PSObject.Properties.Value)
if($rules.Count -ne 34){throw 'Unexpected independent behavior count.'}
if(@($rules | Where-Object name -Match '(?i)\b(synthetic|atomic|forge|incident.lab|artex review)\b').Count){throw 'Project labels leaked into rule names.'}
$server=@(Get-ScenarioBehaviorRules 'pack:S2')
if($server.Count -ne 4 -or 'sf-lsass-process-access' -notin $server.id -or 'sf-security-log-cleared' -notin $server.id){throw 'Windows behaviors must be separate.'}
foreach($rule in $rules){
 $body=New-BehaviorRuleBody $rule
 $group=$body.properties.incidentConfiguration.groupingConfiguration
 if(-not $group.enabled -or $group.matchingMethod -ne 'Selected' -or 'RunId' -notin $group.groupByCustomDetails -or 'DisplayName' -notin $group.groupByAlertDetails){throw 'Only repeated alerts for the same behavior and run should share an incident.'}
 $query=$body.properties.query
 $exported=Get-Content -LiteralPath (Join-Path $root "detections/behaviors/$($rule.id).kql") -Raw
 if($exported.Replace("`r`n","`n").Trim() -cne $query.Replace("`r`n","`n").Trim()){throw "Exported KQL is stale: $($rule.id). Run scripts/Export-BehaviorRules.ps1."}
 if(-not $query.Contains('EvidenceRunId')){throw 'Missing independent replay identity.'}
 if($rule.bindings[0].scenario.StartsWith('pack:')){
  $stages=@([regex]::Matches($query,"Stage == '([^']+)'") | ForEach-Object {$_.Groups[1].Value})
  if($stages.Count -ne 1 -or $stages[0] -ne $rule.bindings[0].stage){throw 'Unrelated native behaviors were combined.'}
 }
}
$one=@(Get-ScenarioBehaviorRules 'scenario:credential-theft-privesc').id
$two=@(Get-ScenarioBehaviorRules 'scenario:atomic-t1003-os-credential-dumping').id
if('sf-credential-dumping-process' -notin $one -or 'sf-credential-dumping-process' -notin $two){throw 'Shared behaviors must use one stable resource ID.'}
Write-Output 'All 34 independent rules have behavioral names, explicit bindings and stable shared identities.'

foreach ($dictionary in @($true,$false)) {
 $dns=[ordered]@{DnsQueryType='TXT';DnsResponseCodeName='NOERROR'}
 $registry=[ordered]@{RegistryValueName='DisableAntiSpyware'}
 if(-not $dictionary){$dns=[pscustomobject]$dns;$registry=[pscustomobject]$registry}
 $dns=Convert-BehaviorTemplate $dns 'ASimDnsActivityLogs'
 $registry=Convert-BehaviorTemplate $registry 'ASimRegistryEventLogs'
 if($dns.DnsQueryType -ne 16 -or $dns.DnsQueryTypeName -ne 'TXT' -or $dns.DnsResponseCode -ne 0 -or $dns.EventResultDetails -ne 'NOERROR'){throw 'DNS aliases must normalize to the actual numeric and named ASIM fields.'}
 if($registry.RegistryValue -ne 'DisableAntiSpyware'){throw 'Registry aliases must normalize before ingestion and matching.'}
}
$dnsRule=Get-ScenarioBehaviorRules 'scenario:data-exfiltration' | Where-Object id -eq 'sf-repeated-txt-dns'
$dnsQuery=New-BehaviorQuery $dnsRule
if($dnsQuery.Contains('DnsResponseCodeName') -or -not $dnsQuery.Contains("'DnsQueryType', real(null))) == 16")){throw 'DNS rule must use the real typed columns.'}
Write-Output 'Registry and DNS aliases normalize consistently for ingestion and query construction.'
