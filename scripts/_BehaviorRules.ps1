. (Join-Path $PSScriptRoot '_ScenarioDetectionKql.ps1')

function Get-BehaviorCatalog {
    Get-Content -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) 'detections/behavior-rules.json') -Raw | ConvertFrom-Json
}

function Get-ScenarioBehaviorRules {
    param([string]$ScenarioId,[switch]$AllowUnmapped)
    $catalog = Get-BehaviorCatalog
    if (-not $catalog.scenarios.PSObject.Properties[$ScenarioId]) {
        if ($AllowUnmapped) { return @() }
        throw "No behavior-rule mapping for $ScenarioId"
    }
    foreach ($key in $catalog.scenarios.$ScenarioId) {
        $catalog.rules.$key | Add-Member -NotePropertyName Key -NotePropertyValue $key -PassThru
    }
}

function Get-BehaviorSourcePath {
    param([string]$ScenarioId)
    $root = Split-Path -Parent $PSScriptRoot
    $key = $ScenarioId.Split(':',2)[1]
    if ($ScenarioId.StartsWith('pack:')) {
        foreach ($path in Get-ChildItem (Join-Path $root 'scenarios') -Filter manifest.json -Recurse) {
            $manifest = Get-Content -LiteralPath $path.FullName -Raw | ConvertFrom-Json
            if ($manifest.id -eq $key) { return $path.FullName }
        }
    } else {
        foreach ($path in Get-ChildItem (Join-Path $root 'scenarios') -Filter "$key.json" -Recurse) { return $path.FullName }
    }
    throw "No telemetry source for $ScenarioId"
}

function Get-BehaviorTableName {
    param([string]$Name)
    $map = @{
        Authentication='ASimAuthenticationEventLogs'; ProcessEvent='ASimProcessEventLogs'
        NetworkSession='ASimNetworkSessionLogs'; FileEvent='ASimFileEventLogs'
        RegistryEvent='ASimRegistryEventLogs'; Dns='ASimDnsActivityLogs'
        AuditEvent='ASimAuditEventLogs'; UserManagement='ASimUserManagementActivityLogs'
    }
    if ($map.ContainsKey($Name)) { return $map[$Name] }
    if ($Name -match '^ASim[A-Za-z]+Logs$') { return $Name }
    throw "Unsupported behavior source table: $Name"
}

function Convert-BehaviorTemplate {
    param($Template,[string]$TableName)
    # Normalize aliases before both record generation and query construction.
    $isDictionary = $Template -is [Collections.IDictionary]
    $values = if ($isDictionary) { $Template } else {
        $copy = [ordered]@{}
        foreach ($property in $Template.PSObject.Properties) { $copy[$property.Name]=$property.Value }
        $copy
    }
    if ($TableName -eq 'ASimRegistryEventLogs' -and $values.Contains('RegistryValueName')) {
        $values['RegistryValue']=$values['RegistryValueName']
        $values.Remove('RegistryValueName')
    }
    if ($TableName -eq 'ASimDnsActivityLogs') {
        $types = @{ A=1; NS=2; CNAME=5; SOA=6; PTR=12; MX=15; TXT=16; AAAA=28; SRV=33; HTTPS=65; ANY=255 }
        if ($values.Contains('DnsQueryType') -and $values['DnsQueryType'] -is [string] -and $values['DnsQueryType'] -notmatch '^\d+$') {
            $typeName = $values['DnsQueryType'].ToUpperInvariant()
            if (-not $types.ContainsKey($typeName)) { throw "Unsupported DNS record type: $typeName" }
            $values['DnsQueryType'] = $types[$typeName]
            $values['DnsQueryTypeName'] = $typeName
        }
        if ($values.Contains('DnsResponseCodeName')) {
            $codes = @{ NOERROR=0; FORMERR=1; SERVFAIL=2; NXDOMAIN=3; NOTIMP=4; REFUSED=5 }
            $codeName = $values['DnsResponseCodeName'].ToUpperInvariant()
            if (-not $codes.ContainsKey($codeName)) { throw "Unsupported DNS response code: $codeName" }
            $values['DnsResponseCode'] = $codes[$codeName]
            $values['EventResultDetails'] = $codeName
            $values.Remove('DnsResponseCodeName')
        }
    }
    if ($isDictionary) { return $values }
    return [pscustomobject]$values
}

function New-BehaviorQuery {
    param($Rule)
    $native = @($Rule.bindings | Where-Object { $_.scenario.StartsWith('pack:') })
    if ($native.Count) {
        if ($native.Count -ne 1 -or $Rule.bindings.Count -ne 1) { throw 'Native behavior rules require one explicit stage binding.' }
        $binding = $native[0]
        $manifest = Get-Content -LiteralPath (Get-BehaviorSourcePath $binding.scenario) -Raw | ConvertFrom-Json
        $minimum = if ($Rule.PSObject.Properties['minimumEvents']) { [int]$Rule.minimumEvents } else { 1 }
        $table = $manifest.tableName
        $stage = $binding.stage
        $name = ConvertTo-KqlString $Rule.name
        $response = ConvertTo-KqlString $Rule.response
        $query = @"
$table
| where TimeGenerated > ago(6h) and ingestion_time() > ago(15m)
| where IsSynthetic == true and Stage == '$stage'
| summarize EventCount=count(), FirstSeen=min(TimeGenerated), LastSeen=max(TimeGenerated), Actor=take_any(Actor), Host=take_any(Host), SourceIp=take_any(SourceIp), Targets=make_set(Target, 25), Operations=make_set(Operation, 25), Signals=make_set(tostring(parse_json(Details).ObservedSignal), 25), Outcomes=make_set(tostring(parse_json(Details).ObservedOutcome), 25) by EvidenceRunId=RunId
| where EventCount >= $minimum
| extend DetectionName=$name, RecommendedActions=$response
| extend AccountCustomEntity=Actor, HostCustomEntity=Host, IPCustomEntity=SourceIp
| extend AccountList=Actor, HostList=Host, SrcIPList=SourceIp, TableList='$table'
| extend AlertEvidence=strcat('Actor: ', Actor, '; Host: ', Host, '; Source IP: ', SourceIp, '; Targets: ', strcat_array(Targets, ', '), '; Operations: ', strcat_array(Operations, ', '), '; Signals: ', strcat_array(Signals, ', '))
| project TimeGenerated=LastSeen, FirstSeen, LastSeen, EvidenceRunId, DetectionName, EventCount, Actor, Host, SourceIp, Targets, Operations, Signals, Outcomes, AccountCustomEntity, HostCustomEntity, IPCustomEntity, AccountList, HostList, SrcIPList, TableList, AlertEvidence, RecommendedActions
"@
    } else {
        $tables = [ordered]@{}
        $timeline = @()
        foreach ($binding in $Rule.bindings) {
            $source = Get-Content -LiteralPath (Get-BehaviorSourcePath $binding.scenario) -Raw | ConvertFrom-Json
            foreach ($index in $binding.phases) {
                if ($index -lt 0 -or $index -ge $source.timeline.Count) { throw "Invalid phase index for $($binding.scenario)" }
                $phase = $source.timeline[$index] | ConvertTo-Json -Depth 40 | ConvertFrom-Json
                $phase.table = Get-BehaviorTableName $phase.table
                $phase.eventTemplate = Convert-BehaviorTemplate $phase.eventTemplate $phase.table
                $tables[$phase.table] = @{}
                $timeline += $phase
            }
        }
        $scenario = [pscustomobject]@{ tables=[pscustomobject]$tables; timeline=$timeline }
        $profile = [pscustomobject]@{ DisplayName=$Rule.name; Summary=$Rule.description; RecommendedActions=$Rule.response }
        $query = New-ScenarioDetectionQuery -Scenario $scenario -LookbackHours 6 -DetectionProfile $profile -RecentIngestionMinutes 15 -GroupByRun
        if ($Rule.PSObject.Properties['minimumEvents']) { $query += [Environment]::NewLine + "| where EventCount >= $($Rule.minimumEvents)" }
        if ($Rule.PSObject.Properties['minimumTables']) { $query += [Environment]::NewLine + "| where array_length(split(TableList, ', ')) >= $($Rule.minimumTables)" }
        if ($Rule.PSObject.Properties['minimumBytes']) { $query += [Environment]::NewLine + "| where TotalBytesOut >= $($Rule.minimumBytes)" }
    }
    $identifier = ConvertTo-KqlString $Rule.id
    $dedup = @"
let priorRuns = SecurityAlert
| where TimeGenerated > ago(1d) and tostring(ExtendedProperties) contains $identifier
| extend Metadata=parse_json(ExtendedProperties)
| extend Custom=parse_json(tostring(coalesce(Metadata['Custom Details'], Metadata['CustomDetails'])))
| extend RawRun=Custom['RunId']
| extend EvidenceRunId=iff(gettype(RawRun) == 'array', tostring(RawRun[0]), tostring(RawRun))
| where isnotempty(EvidenceRunId) | distinct EvidenceRunId;
"@
    return $dedup + [Environment]::NewLine + $query + [Environment]::NewLine + "| where EvidenceRunId !in (priorRuns)"
}

function New-BehaviorRuleBody {
    param($Rule)
    return @{
        kind='Scheduled'
        properties=@{
            displayName=$Rule.name; description=$Rule.description; severity=$Rule.severity
            enabled=$true; query=(New-BehaviorQuery $Rule); queryFrequency='PT5M'; queryPeriod='PT6H'
            triggerOperator='GreaterThan'; triggerThreshold=0
            suppressionEnabled=$false; suppressionDuration='PT15M'
            eventGroupingSettings=@{ aggregationKind='AlertPerResult' }
            alertDetailsOverride=@{ alertDisplayNameFormat=$Rule.name }
            customDetails=@{
                RunId='EvidenceRunId'; Events='EventCount'; Accounts='AccountList'; Hosts='HostList'
                SourceIPs='SrcIPList'; FirstSeen='FirstSeen'; LastSeen='LastSeen'
                Tables='TableList'; Evidence='AlertEvidence'; Response='RecommendedActions'
            }
            entityMappings=@(
                @{ entityType='Account'; fieldMappings=@(@{identifier='Name';columnName='AccountCustomEntity'}) },
                @{ entityType='Host'; fieldMappings=@(@{identifier='HostName';columnName='HostCustomEntity'}) },
                @{ entityType='IP'; fieldMappings=@(@{identifier='Address';columnName='IPCustomEntity'}) }
            )
            incidentConfiguration=@{
                createIncident=$true
                groupingConfiguration=@{
                    enabled=$true; reopenClosedIncident=$false; lookbackDuration='PT1H'; matchingMethod='Selected'
                    groupByEntities=@(); groupByAlertDetails=@('DisplayName'); groupByCustomDetails=@('RunId')
                }
            }
        }
    }
}
