Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$configPath=[IO.Path]::GetTempFileName()
$global:InfraAnswers=[Collections.Generic.Queue[string]]::new()
$global:InfraReply=''
$global:InfraAzCalls=[Collections.Generic.List[object]]::new()
$global:InfraArmCalls=[Collections.Generic.List[object]]::new()
$global:InfraResources=@{}
$global:InfraGroupExists=$false
$global:InfraForeign=$false
$global:InfraFailure=$false
$global:InfraReceipt=''
$global:InfraSecureParameterSeen=$false
$global:InfraWrongTenant=$false
function global:Read-Host {
    param([string]$Prompt)
    if ($global:InfraAnswers.Count) { return $global:InfraAnswers.Dequeue() }
    return $global:InfraReply
}
function global:az { throw 'Infrastructure tests must not call Azure.' }
try {
    @{
        tenantId='00000000-0000-0000-0000-000000000001'
        subscriptionId='00000000-0000-0000-0000-000000000002'
        workspaceId='00000000-0000-0000-0000-000000000003'
        workspaceName='offline-sentinel'
    }|ConvertTo-Json|Set-Content -LiteralPath $configPath
    Import-Module (Join-Path $root 'scripts/SentinelForge.psm1') -Force
    $module=Get-Module SentinelForge
    foreach ($answer in @('1','1','','','yes','rg-infra-test','0')) { $global:InfraAnswers.Enqueue($answer) }
    $preview=(& (Join-Path $root 'Start-SentinelForge.ps1') -Action Infrastructure -ConfigPath $configPath -PreviewOnly 6>&1|Out-String)
    foreach ($expected in @('BILLABLE AZURE RESOURCES','CREATE NEW','eastus','4h session','128 GiB','Preview only: no deployment','log collection or create analytics rules')) {
        if ($preview -notmatch [regex]::Escape($expected)) { throw "Missing infrastructure preview information: $expected" }
    }
    if ($global:InfraAnswers.Count) { throw 'Unexpected infrastructure preview prompts.' }
    foreach ($answer in @('1','2','eastus','2','no','existing-lab','0')) { $global:InfraAnswers.Enqueue($answer) }
    $reuse=(& (Join-Path $root 'Start-SentinelForge.ps1') -Action Infrastructure -ConfigPath $configPath -PreviewOnly 6>&1|Out-String)
    if ($reuse -notmatch 'existing-lab \[REUSE EXISTING\]' -or $reuse -notmatch '2h session') { throw 'Existing-group preview lost the selected group or duration.' }
    foreach ($answer in @('5','0','0')) { $global:InfraAnswers.Enqueue($answer) }
    $main=(& (Join-Path $root 'Start-SentinelForge.ps1') -ConfigPath $configPath -PreviewOnly 6>&1|Out-String)
    if ($main -notmatch '5. Simulate attacks by building infrastructure') { throw 'Infrastructure must be main option 5.' }
    $catalog=@(&$module { Get-ForgeInfrastructureCatalog })
    if ($catalog.Count -ne 3 -or @(Get-SentinelForgeCatalog).Count -ne 25) { throw 'Infrastructure must have a separate catalog.' }
    $settings=Get-Content -LiteralPath $configPath -Raw|ConvertFrom-Json -AsHashtable
    $plan=&$module {
        param($scenario,$settings)
        $cost=Get-ForgeInfrastructureCost $scenario eastus 4 -Offline
        if ([math]::Abs($cost.Monthly-49.458) -gt 0.0001 -or [math]::Abs($cost.DeallocatedMonthly-13.25) -gt 0.0001) { throw 'Incorrect Windows compute/disk/IP estimate.' }
        New-ForgeInfrastructurePlan $scenario $settings eastus 4 'rg-infra-test' $true $cost
    } $catalog[0] $settings
    $badPrice=$false
    try { &$module { param($scenario) Get-ForgeInfrastructureCost $scenario westus2 4 -Offline } $catalog[0] } catch { $badPrice=$true }
    if (-not $badPrice) { throw 'An East US fallback must not be relabeled as another region.' }

    &$module {
        function script:Invoke-ForgeInfrastructureAz {
            param([string[]]$Arguments)
            $global:InfraAzCalls.Add(@($Arguments))
            switch ($Arguments[0]+' '+$Arguments[1]) {
                'account show' { return [pscustomobject]@{id='00000000-0000-0000-0000-000000000002';tenantId=$(if($global:InfraWrongTenant){'wrong-tenant'}else{'00000000-0000-0000-0000-000000000001'})} }
                'bicep build' { return @{parameters=@{adminPassword=@{type='secureString'}}} }
                'group exists' { return $global:InfraGroupExists }
                'group create' { return @{name='rg-infra-test'} }
                'vm deallocate' { return $null }
                default { throw "Unexpected infrastructure Azure call: $Arguments" }
            }
        }
        function script:Save-ForgeInfrastructureRun {
            param($Plan)
            $global:InfraReceipt=$Plan|ConvertTo-Json -Depth 20
            return 'offline-infrastructure-receipt.json'
        }
        function script:Invoke-ForgeInfrastructureArm {
            param($Plan,$Method,$Id,$Api,$Body,[switch]$AllowMissing)
            $global:InfraArmCalls.Add([pscustomobject]@{Method=$Method;Id=$Id})
            if ($Id -like '*/deployments/*') {
                if ($Method -eq 'PUT') {
                    if ($Body.properties.parameters.adminPassword.value.Length -lt 20 -or $Body.properties.template.parameters.adminPassword.type -ne 'secureString') { throw 'VM password must be a secure parameter.' }
                    $global:InfraSecureParameterSeen=$true
                    foreach ($resource in Get-ForgeInfrastructureResources $Plan) {
                        $global:InfraResources[$resource.Id]=[pscustomobject]@{id=$resource.Id;tags=[pscustomobject](Get-ForgeInfrastructureTags $Plan)}
                    }
                }
                return [pscustomobject]@{properties=[pscustomobject]@{provisioningState=$(if($global:InfraFailure){'Failed'}else{'Succeeded'})}}
            }
            if ($Id -like '*/runCommands/*') {
                if ($Method -eq 'PUT' -and ($Body.properties.timeoutInSeconds -ne 180 -or $Body.properties.source.script -match '__FORGE_')) { throw 'Activity timeout or VM-specific substitution missing.' }
                return [pscustomobject]@{properties=[pscustomobject]@{provisioningState='Succeeded'}}
            }
            if ($Method -eq 'DELETE') { $global:InfraResources.Remove($Id);return $null }
            if ($global:InfraResources.ContainsKey($Id)) {
                $resource=$global:InfraResources[$Id]
                if ($global:InfraForeign -and $Id -like '*/disks/*') { return [pscustomobject]@{id=$Id;tags=[pscustomobject]@{ManagedBy='Other';ForgeRunId='different'}} }
                return $resource
            }
            if ($AllowMissing) { return $null }
            throw "Unknown test resource $Id"
        }
    }
    # A generic Yes cannot authorize a billable deployment.
    $global:InfraReply='yes'
    $null=&$module {param($p) Invoke-ForgeInfrastructureDeployment $p} $plan
    if ($global:InfraAzCalls.Count -or $global:InfraArmCalls.Count -or $global:InfraReceipt) { throw 'Cancellation must precede all Azure calls and receipt creation.' }
    $previousProfile=$env:AZURE_CONFIG_DIR
    try {
        $env:AZURE_CONFIG_DIR='offline-production-readonly'
        $blocked=$false
        try { &$module {param($p) Assert-ForgeInfrastructureContext $p} $plan } catch { $blocked=$true }
        if (-not $blocked -or $global:InfraAzCalls.Count) { throw 'The Production read-only profile must be blocked before Azure access.' }
    } finally { $env:AZURE_CONFIG_DIR=$previousProfile }
    $global:InfraWrongTenant=$true
    $blocked=$false
    try { &$module {param($p) Assert-ForgeInfrastructureContext $p} $plan } catch { $blocked=$true }
    if (-not $blocked -or $global:InfraArmCalls.Count) { throw 'An authenticated tenant mismatch must stop deployment.' }
    $global:InfraWrongTenant=$false
    $global:InfraReply="DEPLOY $($plan.ResourceGroup) $($plan.Prefix)"
    $ready=&$module {param($p) Invoke-ForgeInfrastructureDeployment $p} $plan
    if ($ready.Status -ne 'Ready' -or -not $global:InfraSecureParameterSeen -or $global:InfraReceipt -match 'adminPassword|accessToken') { throw 'Deployment or credential-free receipt validation failed.' }
    if (@($global:InfraAzCalls|Where-Object {$_[0] -eq 'group' -and $_[1] -eq 'create'}).Count -ne 1) { throw 'New group must be created exactly once.' }
    # Running host activity needs an independent confirmation.
    $before=$global:InfraArmCalls.Count
    $global:InfraReply='yes'
    &$module {param($p) Invoke-ForgeInfrastructureActivity $p} $plan
    if ($global:InfraArmCalls.Count -ne $before) { throw 'Generic Yes authorized host activity.' }
    $global:InfraReply="RUN $($plan.Prefix)"
    &$module {param($p) Invoke-ForgeInfrastructureActivity $p} $plan
    $global:InfraReply="STOP $($plan.Prefix)"
    &$module {param($p) Stop-ForgeInfrastructureVm $p} $plan
    if ($plan.Status -ne 'Deallocated' -or @($global:InfraAzCalls|Where-Object {$_[0] -eq 'vm' -and $_[1] -eq 'deallocate'}).Count -ne 1) { throw 'Deallocation did not target the selected simulation VM.' }
    # Ownership failure must stop cleanup before any delete.
    $global:InfraForeign=$true
    $global:InfraReply="DELETE $($plan.Prefix)"
    $blocked=$false
    try { &$module {param($p) Remove-ForgeInfrastructureResources $p} $plan } catch { $blocked=$true }
    if (-not $blocked -or @($global:InfraArmCalls|Where-Object Method -eq DELETE).Count) { throw 'Cleanup deleted an unowned resource.' }
    $global:InfraForeign=$false
    &$module {param($p) Remove-ForgeInfrastructureResources $p} $plan
    if ($plan.Status -ne 'Removed' -or @($global:InfraArmCalls|Where-Object Method -eq DELETE).Count -ne 7) { throw 'Cleanup must remove exactly the seven owned resource IDs.' }
    if (@($global:InfraAzCalls|Where-Object {$_ -contains 'delete'}).Count) { throw 'Whole-group deletion must never be used.' }
    # Reusing a group must not create or retag it.
    $global:InfraGroupExists=$true
    $plan.CreateGroup=$false
    $global:InfraAzCalls.Clear()
    $global:InfraReply="DEPLOY $($plan.ResourceGroup) $($plan.Prefix)"
    $null=&$module {param($p) Invoke-ForgeInfrastructureDeployment $p} $plan
    if (@($global:InfraAzCalls|Where-Object {$_[0] -eq 'group' -and $_[1] -eq 'create'}).Count) { throw 'An existing group was changed.' }
    $writes=@($global:InfraArmCalls|Where-Object Method -eq PUT).Count
    $blocked=$false
    try { &$module {param($p) Invoke-ForgeInfrastructureDeployment $p} $plan|Out-Null } catch { $blocked=$true }
    if (-not $blocked -or @($global:InfraArmCalls|Where-Object Method -eq PUT).Count -ne $writes) { throw 'Existing resource names must never be overwritten in a reused group.' }
    # Failure leaves a receipt for review and cleanup.
    $global:InfraResources.Clear()
    $global:InfraFailure=$true
    try { &$module {param($p) Invoke-ForgeInfrastructureDeployment $p} $plan|Out-Null } catch {}
    if (($global:InfraReceipt|ConvertFrom-Json).Status -ne 'NeedsReview') { throw 'A failed deployment must retain its cleanup receipt.' }
    if (@($global:InfraArmCalls|Where-Object Id -Match 'SecurityInsights|OperationalInsights|dataCollection').Count) { throw 'Infrastructure touched ingestion or analytics resources.' }
    Write-Output 'Infrastructure menu separation, pricing, approvals, group choices, secure parameters, bounded activity, ownership cleanup and failure receipts passed offline.'
} finally {
    Remove-Item -LiteralPath $configPath -ErrorAction SilentlyContinue
    Remove-Item Function:\global:Read-Host,Function:\global:az -ErrorAction SilentlyContinue
    Remove-Variable InfraAnswers,InfraReply,InfraAzCalls,InfraArmCalls,InfraResources,InfraGroupExists,InfraForeign,InfraFailure,InfraReceipt,InfraSecureParameterSeen,InfraWrongTenant -Scope Global -ErrorAction SilentlyContinue
}
