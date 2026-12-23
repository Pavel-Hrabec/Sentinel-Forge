function ConvertTo-KqlString {
    param([AllowNull()][object]$Value)

    if ($null -eq $Value) { return "@''" }
    $text = [string]$Value
    $text = $text -replace "(`r`n|`n|`r)", " "
    $text = $text -replace "'", "''"
    return "@'$text'"
}

function ConvertTo-KqlColumnNameString {
    param([Parameter(Mandatory = $true)][string]$Value)

    $text = $Value -replace "'", "''"
    return "'$text'"
}

function Test-KqlTemplateField {
    param(
        [string]$Name,
        [AllowNull()][object]$Value
    )

    if ([string]::IsNullOrWhiteSpace($Name)) { return $false }
    if ($Name -in @("EventCount", "EventStartTime", "EventEndTime", "EventProduct", "EventVendor", "EventSchema", "EventSchemaVersion")) { return $false }
    if ($null -eq $Value) { return $false }
    if ($Value -is [string] -and [string]::IsNullOrWhiteSpace($Value)) { return $false }
    if ($Value -is [string] -and $Value -match '\{\{.+?\}\}') { return $false }
    if ($Value -is [System.Management.Automation.PSCustomObject] -or $Value -is [hashtable]) { return $false }
    return $true
}

function ConvertTo-KqlCondition {
    param(
        [string]$Name,
        [AllowNull()][object]$Value
    )

    $stringColumn = "tostring(column_ifexists($(ConvertTo-KqlColumnNameString -Value $Name), ''))"

    if ($Value -is [System.Array]) {
        $items = @($Value | Where-Object {
            $null -ne $_ -and
            -not [string]::IsNullOrWhiteSpace([string]$_) -and
            ([string]$_ -notmatch '\{\{.+?\}\}') -and
            ($_ -is [string] -or $_ -is [int] -or $_ -is [long] -or $_ -is [double] -or $_ -is [decimal] -or $_ -is [bool])
        })
        if ($items.Count -eq 0) { return $null }
        $literals = @($items | ForEach-Object { ConvertTo-KqlString -Value $_ })
        return ("{0} in~ ({1})" -f $stringColumn, ($literals -join ", "))
    }

    if ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal]) {
        return ("toreal(column_ifexists({0}, real(null))) == {1}" -f (ConvertTo-KqlColumnNameString -Value $Name), $Value)
    }

    if ($Value -is [bool]) {
        return ("tobool(column_ifexists({0}, bool(null))) == {1}" -f (ConvertTo-KqlColumnNameString -Value $Name), ([string]$Value).ToLowerInvariant())
    }

    return ("{0} =~ {1}" -f $stringColumn, (ConvertTo-KqlString -Value $Value))
}

function New-ScenarioDetectionQuery {
    param(
        [Parameter(Mandatory = $true)]$Scenario,
        [Parameter(Mandatory = $true)][int]$LookbackHours,
        [Parameter(Mandatory = $true)]$DetectionProfile,
        [int]$RecentIngestionMinutes = 0,
        [switch]$GroupByRun
    )

    $tableNames = @($Scenario.tables.PSObject.Properties.Name | Sort-Object -Unique)
    if ($tableNames.Count -eq 0) {
        throw "Scenario contains no tables."
    }

    $phasePredicates = @()
    foreach ($phase in @($Scenario.timeline)) {
        $conditions = @("LogTable == $(ConvertTo-KqlString -Value $phase.table)")
        if ($phase.PSObject.Properties["eventTemplate"] -and $phase.eventTemplate) {
            foreach ($prop in $phase.eventTemplate.PSObject.Properties) {
                if (-not (Test-KqlTemplateField -Name $prop.Name -Value $prop.Value)) { continue }
                $condition = ConvertTo-KqlCondition -Name $prop.Name -Value $prop.Value
                if ($condition) { $conditions += $condition }
            }
        }

        if ($conditions.Count -gt 1) {
            $phasePredicates += ("(" + ($conditions -join " and ") + ")")
        }
    }

    if ($phasePredicates.Count -eq 0) {
        $phasePredicates += @("LogTable in~ (" + (@($tableNames | ForEach-Object { ConvertTo-KqlString -Value $_ }) -join ", ") + ")")
    }

    $unionLines = @("union isfuzzy=true withsource=LogTable")
    for ($i = 0; $i -lt $tableNames.Count; $i++) {
        $suffix = if ($i -lt ($tableNames.Count - 1)) { "," } else { "" }
        $unionLines += ("    {0}{1}" -f $tableNames[$i], $suffix)
    }

    $query = @()
    $query += "let Lookback = ${LookbackHours}h;"
    $query += $unionLines
    $query += "| where TimeGenerated > ago(Lookback)"
    if ($RecentIngestionMinutes -gt 0) { $query += "| where ingestion_time() > ago($($RecentIngestionMinutes)m)" }
    if ($Scenario.PSObject.Properties['runId'] -and -not [string]::IsNullOrWhiteSpace($Scenario.runId)) {
        $query += "| where tostring(column_ifexists('EventOriginalUid', '')) startswith $(ConvertTo-KqlString -Value $Scenario.runId)"
    }
    $query += "| where " + ($phasePredicates -join " or`n    ")
    $query += "| extend AccountCandidate = tostring(column_ifexists('TargetUsername', ''))"
    $query += "| extend AccountCandidate = iff(isempty(AccountCandidate), tostring(column_ifexists('ActorUsername', '')), AccountCandidate)"
    $query += "| extend AccountCandidate = iff(isempty(AccountCandidate), tostring(column_ifexists('SrcUsername', '')), AccountCandidate)"
    $query += "| extend AccountCandidate = iff(isempty(AccountCandidate), tostring(column_ifexists('DstUsername', '')), AccountCandidate)"
    $query += "| extend HostCandidate = tostring(column_ifexists('DvcHostname', ''))"
    $query += "| extend HostCandidate = iff(isempty(HostCandidate), tostring(column_ifexists('TargetHostname', '')), HostCandidate)"
    $query += "| extend HostCandidate = iff(isempty(HostCandidate), tostring(column_ifexists('SrcHostname', '')), HostCandidate)"
    $query += "| extend HostCandidate = iff(isempty(HostCandidate), tostring(column_ifexists('DstHostname', '')), HostCandidate)"
    $query += "| extend HostCandidate = iff(isempty(HostCandidate), tostring(column_ifexists('DvcFQDN', '')), HostCandidate)"
    $query += "| extend SrcIpCandidate = tostring(column_ifexists('SrcIpAddr', ''))"
    $query += "| extend DstIpCandidate = tostring(column_ifexists('DstIpAddr', ''))"
    $query += "| extend ProcessNameCandidate = tostring(column_ifexists('TargetProcessName', ''))"
    $query += "| extend ProcessNameCandidate = iff(isempty(ProcessNameCandidate), tostring(column_ifexists('ActingProcessName', '')), ProcessNameCandidate)"
    $query += "| extend ProcessCommandLineCandidate = tostring(column_ifexists('TargetProcessCommandLine', ''))"
    $query += "| extend ProcessCommandLineCandidate = iff(isempty(ProcessCommandLineCandidate), tostring(column_ifexists('ActingProcessCommandLine', '')), ProcessCommandLineCandidate)"
    $query += "| extend ProcessIdCandidate = tostring(column_ifexists('TargetProcessId', ''))"
    $query += "| extend ProcessCreationCandidate = todatetime(column_ifexists('TargetProcessCreationTime', datetime(null)))"
    $query += "| extend FilePathCandidate = tostring(column_ifexists('TargetFilePath', ''))"
    $query += "| extend FileNameCandidate = tostring(column_ifexists('TargetFileName', ''))"
    $query += "| extend FileNameCandidate = iff(isempty(FileNameCandidate) and isnotempty(FilePathCandidate), extract(@'([^\\\\/]+)$', 1, FilePathCandidate), FileNameCandidate)"
    $query += "| extend FileDirectoryCandidate = iff(isnotempty(FilePathCandidate), replace_regex(FilePathCandidate, @'[\\\\/][^\\\\/]*$', ''), '')"
    $query += "| extend DnsCandidate = tostring(column_ifexists('DnsQuery', ''))"
    $query += "| extend UrlCandidate = tostring(column_ifexists('TargetUrl', ''))"
    $query += "| extend RegistryKeyCandidate = tostring(column_ifexists('RegistryKey', ''))"
    $query += "| extend RegistryValueNameCandidate = tostring(column_ifexists('RegistryValue', ''))"
    $query += "| extend RegistryValueDataCandidate = tostring(column_ifexists('RegistryValueData', ''))"
    $query += "| extend RegistryHiveShort = extract(@'^(HKLM|HKCU|HKCR|HKU|HKCC)\\\\', 1, RegistryKeyCandidate)"
    $query += "| extend RegistryHiveCandidate = case(RegistryHiveShort == 'HKLM', 'HKEY_LOCAL_MACHINE', RegistryHiveShort == 'HKCU', 'HKEY_CURRENT_USER', RegistryHiveShort == 'HKCR', 'HKEY_CLASSES_ROOT', RegistryHiveShort == 'HKU', 'HKEY_USERS', RegistryHiveShort == 'HKCC', 'HKEY_CURRENT_CONFIG', '')"
    $query += "| extend RegistryPathCandidate = extract(@'^(?:HKLM|HKCU|HKCR|HKU|HKCC)\\\\(.+)$', 1, RegistryKeyCandidate)"
    $query += "| extend RegistryPathCandidate = iff(isempty(RegistryPathCandidate), RegistryKeyCandidate, RegistryPathCandidate)"
    $query += "| extend SrcBytesValue = tolong(column_ifexists('SrcBytes', 0))"
    if ($GroupByRun) {
        $query += "| extend EvidenceRunId = coalesce(tostring(column_ifexists('RunId', '')), extract(@'^(.*-[0-9]{14})-[0-9]{3}-[0-9]{4}$', 1, tostring(column_ifexists('EventOriginalUid', ''))), strcat('window-', tostring(bin(ingestion_time(), 5m))))"
    }
    $query += "| summarize EventCount=count(), FirstSeen=min(TimeGenerated), LastSeen=max(TimeGenerated), HighSeverityEvents=countif(tostring(column_ifexists('EventSeverity', '')) =~ 'High'), MediumSeverityEvents=countif(tostring(column_ifexists('EventSeverity', '')) =~ 'Medium'), FailureEvents=countif(tostring(column_ifexists('EventResult', '')) =~ 'Failure'), SuccessEvents=countif(tostring(column_ifexists('EventResult', '')) =~ 'Success'), TotalBytesOut=sum(SrcBytesValue), Tables=make_set(LogTable, 10), Accounts=make_set_if(AccountCandidate, isnotempty(AccountCandidate), 10), Hosts=make_set_if(HostCandidate, isnotempty(HostCandidate), 10), SrcIPs=make_set_if(SrcIpCandidate, isnotempty(SrcIpCandidate), 10), DstIPs=make_set_if(DstIpCandidate, isnotempty(DstIpCandidate), 10), Processes=make_set_if(ProcessNameCandidate, isnotempty(ProcessNameCandidate), 10), ProcessCommands=make_set_if(ProcessCommandLineCandidate, isnotempty(ProcessCommandLineCandidate), 10), ProcessIds=make_set_if(ProcessIdCandidate, isnotempty(ProcessIdCandidate), 10), ProcessTimes=make_set_if(ProcessCreationCandidate, isnotnull(ProcessCreationCandidate), 10), FileNames=make_set_if(FileNameCandidate, isnotempty(FileNameCandidate), 10), FileDirs=make_set_if(FileDirectoryCandidate, isnotempty(FileDirectoryCandidate), 10), DnsQueries=make_set_if(DnsCandidate, isnotempty(DnsCandidate), 10), Urls=make_set_if(UrlCandidate, isnotempty(UrlCandidate), 10), RegistryHives=make_set_if(RegistryHiveCandidate, isnotempty(RegistryHiveCandidate), 10), RegistryKeys=make_set_if(RegistryPathCandidate, isnotempty(RegistryPathCandidate), 10), RegistryValueNames=make_set_if(RegistryValueNameCandidate, isnotempty(RegistryValueNameCandidate), 10), RegistryValueData=make_set_if(RegistryValueDataCandidate, isnotempty(RegistryValueDataCandidate), 10)"
    if ($GroupByRun) { $query[-1] += " by EvidenceRunId" }
    $query += "| where EventCount > 0"
    $query += "| extend DetectionName = $(ConvertTo-KqlString -Value $DetectionProfile.DisplayName)"
    $query += "| extend RecommendedActions = $(ConvertTo-KqlString -Value $DetectionProfile.RecommendedActions)"
    $query += "| extend AccountCustomEntity = tostring(Accounts[0]), HostCustomEntity = tostring(Hosts[0])"
    $query += "| extend SrcIPCustomEntity = tostring(SrcIPs[0]), DstIPCustomEntity = tostring(DstIPs[0])"
    $query += "| extend IPCustomEntity = iff(isnotempty(SrcIPCustomEntity), SrcIPCustomEntity, DstIPCustomEntity)"
    $query += "| extend DNSCustomEntity = tostring(DnsQueries[0]), UrlCustomEntity = tostring(Urls[0])"
    $query += "| extend FileNameCustomEntity = tostring(FileNames[0]), FileDirCustomEntity = tostring(FileDirs[0])"
    $query += "| extend ProcessCmdCustomEntity = tostring(ProcessCommands[0]), ProcessIdCustomEntity = tostring(ProcessIds[0]), ProcessTimeCustomEntity = todatetime(ProcessTimes[0])"
    $query += "| extend RegistryHiveCustomEntity = tostring(RegistryHives[0]), RegistryKeyCustomEntity = tostring(RegistryKeys[0]), RegistryValueCustomEntity = tostring(RegistryValueNames[0]), RegistryDataCustomEntity = tostring(RegistryValueData[0])"
    $query += "| extend AccountList = iff(array_length(Accounts) == 0, 'n/a', strcat_array(Accounts, ', ')), HostList = iff(array_length(Hosts) == 0, 'n/a', strcat_array(Hosts, ', '))"
    $query += "| extend SrcIPList = iff(array_length(SrcIPs) == 0, 'n/a', strcat_array(SrcIPs, ', ')), DstIPList = iff(array_length(DstIPs) == 0, 'n/a', strcat_array(DstIPs, ', '))"
    $query += "| extend ProcessList = iff(array_length(Processes) == 0, 'n/a', strcat_array(Processes, ', ')), ProcessCommandList = iff(array_length(ProcessCommands) == 0, 'n/a', strcat_array(ProcessCommands, ' | '))"
    $query += "| extend FileList = iff(array_length(FileNames) == 0, 'n/a', strcat_array(FileNames, ', ')), DomainList = iff(array_length(DnsQueries) == 0, 'n/a', strcat_array(DnsQueries, ', '))"
    $query += "| extend RegistryList = iff(array_length(RegistryKeys) == 0, 'n/a', strcat_array(RegistryKeys, ', ')), TableList = strcat_array(Tables, ', ')"
    $query += "| extend AlertSummary = strcat($(ConvertTo-KqlString -Value $DetectionProfile.Summary), ' Count=', tostring(EventCount), '; firstSeen=', format_datetime(FirstSeen, 'yyyy-MM-dd HH:mm:ss'), ' UTC; lastSeen=', format_datetime(LastSeen, 'yyyy-MM-dd HH:mm:ss'), ' UTC.')"
    $query += "| extend AlertEvidence = strcat('Accounts: ', AccountList, '; Hosts: ', HostList, '; Source IPs: ', SrcIPList, '; Destination IPs: ', DstIPList, '; Processes: ', ProcessList, '; Commands: ', ProcessCommandList, '; Files: ', FileList, '; DNS: ', DomainList, '; Registry: ', RegistryList, '; Outbound bytes: ', tostring(TotalBytesOut), '; Tables: ', TableList)"
    $query += "| project TimeGenerated=LastSeen, DetectionName, AlertSummary, AlertEvidence, RecommendedActions, EventCount, FirstSeen, LastSeen, HighSeverityEvents, MediumSeverityEvents, FailureEvents, SuccessEvents, TotalBytesOut, TableList, AccountList, HostList, SrcIPList, DstIPList, ProcessList, ProcessCommandList, FileList, DomainList, RegistryList, AccountCustomEntity, HostCustomEntity, IPCustomEntity, SrcIPCustomEntity, DstIPCustomEntity, DNSCustomEntity, UrlCustomEntity, FileNameCustomEntity, FileDirCustomEntity, ProcessCmdCustomEntity, ProcessIdCustomEntity, ProcessTimeCustomEntity, RegistryHiveCustomEntity, RegistryKeyCustomEntity, RegistryValueCustomEntity, RegistryDataCustomEntity"
    if ($GroupByRun) { $query[-1] += ", EvidenceRunId" }
    return ($query -join "`n")
}
