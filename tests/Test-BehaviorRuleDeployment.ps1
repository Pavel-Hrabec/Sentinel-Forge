Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$configPath=[IO.Path]::GetTempFileName()
$global:BehaviorState=@{}
$global:BehaviorWrites=[Collections.Generic.List[string]]::new()
$legacy='f20dd571-9114-44b5-8cca-202611150002'
$global:BehaviorState[$legacy]=[pscustomobject]@{name=$legacy;kind='Scheduled';etag='test';properties=[pscustomobject]@{enabled=$true;query='old combined query';displayName='Old combined Windows rule';lastModifiedUtc='2026-01-01'}}
function global:az {
    $global:LASTEXITCODE=0
    switch -Wildcard ($args -join ' ') {
        'account get-access-token*' { return 'offline-test-token' }
        'account show*' { return '{"tenantId":"00000000-0000-0000-0000-000000000001"}' }
        'monitor log-analytics workspace show*' {
            return '{"id":"/subscriptions/00000000-0000-0000-0000-000000000002/resourceGroups/student-lab/providers/Microsoft.OperationalInsights/workspaces/student-sentinel","name":"student-sentinel","customerId":"00000000-0000-0000-0000-000000000003","location":"westeurope"}'
        }
        default { throw "Unexpected Azure command: $args" }
    }
}
function global:Invoke-WebRequest {
    param($Method,$Uri,$Headers,$Body,$ContentType,[switch]$SkipHttpErrorCheck)
    if ($Uri -notmatch '/alertRules/([^?]+)') {
        if($Method -ne 'Get'){throw 'Only a rule listing is allowed at this route.'}
        return [pscustomobject]@{StatusCode=200;Content=(@{value=@($global:BehaviorState.Values)}|ConvertTo-Json -Depth 50)}
    }
    $id=$Matches[1]
    if($Method -eq 'GET') {
        if(-not $global:BehaviorState.ContainsKey($id)){return [pscustomobject]@{StatusCode=404;Content='{}'}}
    } elseif($Method -eq 'PUT') {
        $global:BehaviorWrites.Add($id)
        $data=$Body|ConvertFrom-Json
        $global:BehaviorState[$id]=[pscustomobject]@{name=$id;kind=$data.kind;etag='test';properties=$data.properties}
    } else {throw "Unexpected method: $Method"}
    return [pscustomobject]@{StatusCode=200;Content=($global:BehaviorState[$id]|ConvertTo-Json -Depth 50)}
}
try {
    @{tenantId='00000000-0000-0000-0000-000000000001';subscriptionId='00000000-0000-0000-0000-000000000002';workspaceId='00000000-0000-0000-0000-000000000003';workspaceName='student-sentinel';resourceGroup='student-lab'}|ConvertTo-Json|Set-Content -LiteralPath $configPath
    $entry=Join-Path $root 'scripts/Invoke-ScenarioDetectionRules.ps1'
    & $entry -ScenarioId pack:S2 -WorkspaceConfig $configPath *> $null
    if($global:BehaviorState.Count -ne 5 -or $global:BehaviorWrites.Count -ne 5 -or $global:BehaviorState[$legacy].properties.enabled){throw 'Create four independent rules and retire the single combined rule only after success.'}
    $global:BehaviorState['sf-lsass-process-access'].properties.severity='Low'
    $before=$global:BehaviorState['sf-lsass-process-access']|ConvertTo-Json -Depth 50
    $global:BehaviorWrites.Clear()
    & $entry -ScenarioId pack:S2 -WorkspaceConfig $configPath *> $null
    if($global:BehaviorWrites.Count -ne 0 -or ($global:BehaviorState['sf-lsass-process-access']|ConvertTo-Json -Depth 50) -ne $before){throw 'A repeat selection must not recreate or overwrite existing rules.'}
    & $entry -ScenarioId scenario:atomic-t1003-os-credential-dumping -WorkspaceConfig $configPath *> $null
    $global:BehaviorWrites.Clear()
    & $entry -ScenarioId scenario:credential-theft-privesc -WorkspaceConfig $configPath *> $null
    if($global:BehaviorWrites.Count -ne 2 -or 'sf-credential-dumping-process' -in $global:BehaviorWrites){throw 'Shared behavior rules must be reused across different scenario packages.'}
    $global:BehaviorState[$legacy].properties.enabled=$true
    $global:BehaviorState['sf-lsass-process-access'].properties.enabled=$false
    $global:BehaviorWrites.Clear()
    & $entry -ScenarioId pack:S2 -WorkspaceConfig $configPath *> $null
    if($global:BehaviorWrites.Count -ne 0 -or -not $global:BehaviorState[$legacy].properties.enabled){throw 'Keep the old rule when a replacement is disabled, without overriding the analyst choice.'}
    Write-Output 'Missing-only creation, legacy retirement, existing-rule preservation, disabled-rule handling and cross-scenario reuse passed.'
} finally {
    Remove-Item -LiteralPath $configPath -ErrorAction SilentlyContinue
    Remove-Item Function:\global:az,Function:\global:Invoke-WebRequest -ErrorAction SilentlyContinue
    Remove-Variable BehaviorState,BehaviorWrites -Scope Global -ErrorAction SilentlyContinue
}
