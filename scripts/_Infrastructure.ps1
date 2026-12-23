# Infrastructure has its own catalog, approvals and receipts.
# Never call ingestion, workspace deployment or analytics-rule helpers here.
. (Join-Path $PSScriptRoot '_WorkspaceContext.ps1')

function Get-ForgeInfrastructureCatalog {
    @(Get-Content -LiteralPath (Join-Path $script:ForgeRoot 'infrastructure/scenarios.json') -Raw | ConvertFrom-Json)
}

function Get-ForgeRetailRate {
    param([string]$Filter,[string]$Unit)
    $uri='https://prices.azure.com/api/retail/prices?currencyCode=USD&$filter='+[uri]::EscapeDataString($Filter)
    $items=@()
    do {
        $page=Invoke-RestMethod -Uri $uri -TimeoutSec 15
        $items+=@($page.Items)
        $uri=$page.NextPageLink
    } while ($uri)
    $eligible=@($items | Where-Object {
        $_.type -eq 'Consumption' -and $_.unitOfMeasure -eq $Unit -and $_.currencyCode -eq 'USD' -and
        [double]$_.retailPrice -gt 0 -and [double]$_.tierMinimumUnits -eq 0 -and
        [datetime]$_.effectiveStartDate -le [datetime]::UtcNow
    } | Sort-Object { [datetime]$_.effectiveStartDate } -Descending)
    if (-not $eligible.Count) { throw 'No matching public retail meter was returned.' }
    return [double]$eligible[0].retailPrice
}

function Get-ForgeInfrastructureCost {
    param($Scenario,[string]$Region,[int]$Hours,[switch]$Offline)
    $snapshot=Get-Content -LiteralPath (Join-Path $script:ForgeRoot 'infrastructure/pricing-eastus.json') -Raw | ConvertFrom-Json
    $source='Live Azure Retail Prices API'
    $asOf=[datetime]::UtcNow.ToString('yyyy-MM-dd')
    try {
        if ($Offline) { throw 'Offline preview' }
        $product=if ($Scenario.os -eq 'Windows') { 'Virtual Machines BS Series Windows' } else { 'Virtual Machines BS Series' }
        $common="armRegionName eq '$Region' and priceType eq 'Consumption'"
        $compute=Get-ForgeRetailRate "$common and serviceName eq 'Virtual Machines' and productName eq '$product' and skuName eq 'B2s' and meterName eq 'B2s'" '1 Hour'
        $disk=Get-ForgeRetailRate "$common and serviceName eq 'Storage' and productName eq 'Standard SSD Managed Disks' and skuName eq 'E10 LRS' and meterName eq 'E10 LRS Disk'" '1/Month'
        $ip=Get-ForgeRetailRate "$common and serviceName eq 'Virtual Network' and productName eq 'IP Addresses' and skuName eq 'Standard' and meterName eq 'Standard IPv4 Static Public IP'" '1 Hour'
    } catch {
        if ($Region -ne $snapshot.region) {
            throw "Could not obtain complete prices for $Region. No deployment will proceed. Use eastus for the bundled example or retry the live price lookup."
        }
        $source=if ($Offline) { 'Bundled East US example' } else { 'Fallback: dated East US retail snapshot; live price lookup failed' }
        $asOf=$snapshot.verifiedAt
        $compute=if ($Scenario.os -eq 'Windows') { $snapshot.windowsHourly } else { $snapshot.linuxHourly }
        $disk=$snapshot.diskMonthly; $ip=$snapshot.publicIpHourly
    }
    $retainedHourly=$disk/730+$ip
    $hourly=$compute+$retainedHourly
    [pscustomobject]@{
        Currency='USD';Region=$Region;Source=$source;AsOf=$asOf
        ComputeHourly=$compute;DiskMonthly=$disk;PublicIpHourly=$ip
        Hourly=$hourly;SessionHours=$Hours;Session=$hourly*$Hours
        Daily=$hourly*24;Monthly=$hourly*730;DeallocatedMonthly=$retainedHourly*730
    }
}

function Get-ForgeInfrastructureResources {
    param($Plan)
    $group="/subscriptions/$($Plan.SubscriptionId)/resourceGroups/$($Plan.ResourceGroup)/providers"
    @(
        @{Type='Microsoft.DevTestLab/schedules';Name="shutdown-computevm-$($Plan.Prefix)";Api='2018-09-15'},
        @{Type='Microsoft.Compute/virtualMachines';Name=$Plan.Prefix;Api='2024-11-01'},
        @{Type='Microsoft.Compute/disks';Name="$($Plan.Prefix)-os";Api='2024-03-02'},
        @{Type='Microsoft.Network/networkInterfaces';Name="$($Plan.Prefix)-nic";Api='2024-05-01'},
        @{Type='Microsoft.Network/publicIPAddresses';Name="$($Plan.Prefix)-pip";Api='2024-05-01'},
        @{Type='Microsoft.Network/virtualNetworks';Name="$($Plan.Prefix)-vnet";Api='2024-05-01'},
        @{Type='Microsoft.Network/networkSecurityGroups';Name="$($Plan.Prefix)-nsg";Api='2024-05-01'}
    ) | ForEach-Object {
        [pscustomobject]@{Type=$_.Type;Name=$_.Name;Api=$_.Api;Id="$group/$($_.Type)/$($_.Name)"}
    }
}

function New-ForgeInfrastructurePlan {
    param($Scenario,[hashtable]$Settings,[string]$Region,[int]$Hours,[string]$ResourceGroup,[bool]$CreateGroup,$Cost)
    foreach ($key in @('tenantId','subscriptionId')) {
        $identifier=[guid]::Empty
        if (-not [guid]::TryParse([string]$Settings[$key],[ref]$identifier)) { throw "Configure a valid $key first." }
    }
    if ($Region -cnotmatch '^[a-z][a-z0-9]{2,30}$') { throw 'Enter an Azure region name such as eastus.' }
    if ($Hours -lt 1 -or $Hours -gt 24) { throw 'Choose a session length from 1 to 24 hours.' }
    if ($ResourceGroup -notmatch '^[a-zA-Z0-9_-][a-zA-Z0-9_.-]{0,89}$' -or $ResourceGroup.EndsWith('.')) {
        throw 'Use up to 90 letters, digits, hyphens, underscores or periods for the resource-group name; do not end with a period.'
    }
    $runId=[guid]::NewGuid().ToString()
    $stop=[datetime]::UtcNow.AddHours($Hours)
    [pscustomobject]@{
        Version=1;RunId=$runId;Prefix=('sf'+$runId.Replace('-','').Substring(0,8))
        ScenarioId=$Scenario.id;Os=$Scenario.os
        TenantId=$Settings.tenantId;SubscriptionId=$Settings.subscriptionId
        Region=$Region;ResourceGroup=$ResourceGroup;CreateGroup=$CreateGroup
        CreatedAt=[datetime]::UtcNow.ToString('o');ExpiresAt=$stop.ToString('o')
        ShutdownTimeUtc=$stop.ToString('HHmm');Status='Planned';Cost=$Cost
    }
}

function Show-ForgeInfrastructurePlan {
    param($Plan,$Scenario)
    Write-Host ('='*76) -ForegroundColor Red
    Write-Host 'BILLABLE AZURE INFRASTRUCTURE — EXPLICIT DEPLOYMENT APPROVAL REQUIRED' -ForegroundColor Red
    Write-Host ('='*76) -ForegroundColor Red
    Write-Host "Scenario: $($Scenario.name)" -ForegroundColor Cyan
    Write-Host "Tenant: $($Plan.TenantId) | Subscription: $($Plan.SubscriptionId)"
    $groupMode=if ($Plan.CreateGroup) { 'CREATE NEW' } else { 'REUSE EXISTING' }
    Write-Host "Resource group: $($Plan.ResourceGroup) [$groupMode] | Region: $($Plan.Region)"
    Write-Host "Resources: 1 $($Plan.Os) VM (Standard_B2s, 2 vCPU/4 GiB), 1 Standard SSD OS disk (128 GiB)."
    Write-Host 'Also: 1 VNet/subnet, 1 NIC, 1 NSG, 1 Standard public IPv4 address, 1 shutdown schedule.'
    Write-Host "Name prefix: $($Plan.Prefix). Inbound connections, including RDP/SSH, are denied."
    Write-Host 'The public IP supplies outbound Azure VM Agent connectivity. Activities use managed Run Command.'
    Write-Host "Daily auto-shutdown: $($Plan.ShutdownTimeUtc) UTC; first planned stop: $($Plan.ExpiresAt)."
    Write-Host 'Activity available after deployment:' -ForegroundColor Cyan
    foreach ($activity in $Scenario.activities) { Write-Host "  - $activity" }
    $cost=$Plan.Cost
    Write-Host "Cost estimate: USD, $($cost.Region), $($cost.Source), checked $($cost.AsOf)" -ForegroundColor Yellow
    Write-Host ('  VM: USD {0:N4}/hour | OS disk: USD {1:N2}/month | public IP: USD {2:N4}/hour' -f $cost.ComputeHourly,$cost.DiskMonthly,$cost.PublicIpHourly)
    Write-Host ('  Fixed base: USD {0:N4}/hour | {1}h session: ~USD {2:N2} | 24h: ~USD {3:N2} | 730h: ~USD {4:N2}' -f $cost.Hourly,$cost.SessionHours,$cost.Session,$cost.Daily,$cost.Monthly)
    Write-Host ('  After deallocation, retained disk + IP: ~USD {0:N2}/month until removed.' -f $cost.DeallocatedMonthly) -ForegroundColor Yellow
    Write-Host 'Estimate excludes disk transactions, network egress, taxes, discounts and any policy-added monitoring/Defender services.'
    Write-Host 'Shutdown is not a spending cap. Deployment time also incurs charges. Delete resources to end their ongoing charges.'
    Write-Host 'This workflow creates infrastructure and runs host activity only. Log collection and detection-rule setup are separate.'
}

function Save-ForgeInfrastructureRun {
    param($Plan)
    $folder=Join-Path $script:ForgeRoot '.infrastructure-runs'
    $null=New-Item -ItemType Directory -Path $folder -Force
    $path=Join-Path $folder "$($Plan.RunId).json"
    $Plan|ConvertTo-Json -Depth 20|Set-Content -LiteralPath $path -Encoding utf8
    return $path
}

function Invoke-ForgeInfrastructureAz {
    param([string[]]$Arguments)
    $result=Invoke-AzCommandJson -Arguments ($Arguments+@('--only-show-errors'))
    if (-not $result.Success) { throw "Azure CLI operation failed: $($Arguments[0]) $($Arguments[1]). Review Azure permissions or the deployment in the portal." }
    return $result.Data
}

function Assert-ForgeInfrastructureContext {
    param($Plan)
    if ($env:AZURE_CONFIG_DIR -match '(?i)production[-_]readonly') { throw 'Infrastructure deployment is blocked in the Production read-only authentication profile.' }
    $account=Invoke-ForgeInfrastructureAz @('account','show','--subscription',$Plan.SubscriptionId)
    if ($account.tenantId -ine $Plan.TenantId -or $account.id -ine $Plan.SubscriptionId) {
        throw 'The authenticated tenant/subscription does not match the reviewed infrastructure target.'
    }
}

function Invoke-ForgeInfrastructureArm {
    param($Plan,[string]$Method,[string]$Id,[string]$Api,$Body,[switch]$AllowMissing)
    $token=& az account get-access-token --subscription $Plan.SubscriptionId --resource https://management.azure.com/ --query accessToken -o tsv --only-show-errors
    if ($LASTEXITCODE -ne 0 -or -not $token) { throw 'Unable to obtain an ARM token for the selected infrastructure subscription.' }
    $request=@{
        Method=$Method;Uri=("https://management.azure.com"+$Id+'?api-version='+$Api)
        Headers=@{Authorization="Bearer $token"};SkipHttpErrorCheck=$true;TimeoutSec=60
    }
    if ($null -ne $Body) { $request.Body=$Body|ConvertTo-Json -Depth 100 -Compress; $request.ContentType='application/json' }
    $response=Invoke-WebRequest @request
    if ($AllowMissing -and [int]$response.StatusCode -eq 404) { return $null }
    if ([int]$response.StatusCode -notin @(200,201,202,204)) { throw "ARM $Method failed with HTTP $($response.StatusCode). Check the selected deployment in Azure." }
    if ([string]::IsNullOrWhiteSpace($response.Content)) { return $null }
    return $response.Content|ConvertFrom-Json -Depth 100
}

function Wait-ForgeInfrastructureDeployment {
    param($Plan,[string]$Id)
    $deadline=[datetime]::UtcNow.AddMinutes(40)
    do {
        $deployment=Invoke-ForgeInfrastructureArm $Plan GET $Id '2022-09-01'
        $state=$deployment.properties.provisioningState
        if ($state -eq 'Succeeded') { return }
        if ($state -in @('Failed','Canceled')) { throw "Deployment $state. Partially created resources can still incur charges; use option 5 cleanup and the saved receipt." }
        if ([datetime]::UtcNow -ge $deadline) { throw 'Local deployment wait timed out. Azure may continue deploying; inspect the saved deployment before retrying or cleaning up.' }
        Write-Host "Provisioning VM infrastructure: $state. Waiting 30 seconds..."
        Start-Sleep -Seconds 30
    } while ($true)
}

function Get-ForgeInfrastructureTags {
    param($Plan)
    @{ManagedBy='SentinelForgeInfrastructure';ForgeRunId=$Plan.RunId;ForgeScenario=$Plan.ScenarioId;ExpiresAt=$Plan.ExpiresAt}
}

function Assert-ForgeInfrastructureOwned {
    param($Resource,$Plan)
    if (-not $Resource.tags -or $Resource.tags.ManagedBy -ne 'SentinelForgeInfrastructure' -or $Resource.tags.ForgeRunId -ne $Plan.RunId) {
        throw "Ownership tags do not match this infrastructure run: $($Resource.id). No operation is allowed on that resource."
    }
}

function Invoke-ForgeInfrastructureDeployment {
    param($Plan)
    $phrase="DEPLOY $($Plan.ResourceGroup) $($Plan.Prefix)"
    if ((Read-Host "To accept these billable resources, type exactly: $phrase") -cne $phrase) {
        Write-Host 'Deployment cancelled. No resources were created.';return $null
    }
    Assert-ForgeInfrastructureContext $Plan
    $template=Invoke-ForgeInfrastructureAz @('bicep','build','--file',(Join-Path $script:ForgeRoot 'infrastructure/vm-lab.bicep'),'--stdout')
    $groupExists=Invoke-ForgeInfrastructureAz @('group','exists','--subscription',$Plan.SubscriptionId,'--name',$Plan.ResourceGroup)
    if ($Plan.CreateGroup -and $groupExists) { throw 'That resource group already exists. Choose another name or explicitly select reuse.' }
    if (-not $Plan.CreateGroup -and -not $groupExists) { throw 'The selected existing resource group was not found. Nothing was deployed.' }
    if ($groupExists) {
        foreach ($resource in Get-ForgeInfrastructureResources $Plan) {
            if (Invoke-ForgeInfrastructureArm $Plan GET $resource.Id $resource.Api -AllowMissing) {
                throw "A planned resource name already exists: $($resource.Name). Nothing was deployed. Start a new plan to generate fresh names."
            }
        }
    }
    $Plan.Status='Provisioning'
    $receipt=Save-ForgeInfrastructureRun $Plan
    Write-Host "Infrastructure receipt: $receipt"
    try {
        if ($Plan.CreateGroup) {
            $null=Invoke-ForgeInfrastructureAz @('group','create','--subscription',$Plan.SubscriptionId,'--name',$Plan.ResourceGroup,'--location',$Plan.Region,'--tags','ManagedBy=SentinelForgeInfrastructure',"ForgeRunId=$($Plan.RunId)")
        }
        $parameters=@{
            location=@{value=$Plan.Region};prefix=@{value=$Plan.Prefix};osType=@{value=$Plan.Os}
            runId=@{value=$Plan.RunId};scenarioId=@{value=$Plan.ScenarioId};expiresAt=@{value=$Plan.ExpiresAt}
            shutdownTimeUtc=@{value=$Plan.ShutdownTimeUtc}
            adminPassword=@{value=('Aa1!'+[Convert]::ToBase64String([Security.Cryptography.RandomNumberGenerator]::GetBytes(24)))}
        }
        $deploymentId="/subscriptions/$($Plan.SubscriptionId)/resourceGroups/$($Plan.ResourceGroup)/providers/Microsoft.Resources/deployments/$($Plan.Prefix)"
        $body=@{properties=@{mode='Incremental';template=$template;parameters=$parameters}}
        $null=Invoke-ForgeInfrastructureArm $Plan PUT $deploymentId '2022-09-01' $body
        $parameters.adminPassword.value=$null
        $body=$null
        Wait-ForgeInfrastructureDeployment $Plan $deploymentId
        $disk=@(Get-ForgeInfrastructureResources $Plan|Where-Object Type -eq 'Microsoft.Compute/disks')[0]
        # OS disks created by a VM do not automatically inherit VM tags.
        $null=Invoke-ForgeInfrastructureArm $Plan PATCH $disk.Id $disk.Api @{tags=(Get-ForgeInfrastructureTags $Plan)}
        $Plan.Status='Ready'
        $null=Save-ForgeInfrastructureRun $Plan
        Write-Host "Infrastructure ready: $($Plan.Prefix). Activity has not run yet." -ForegroundColor Green
        return $Plan
    } catch {
        $Plan.Status='NeedsReview'
        $null=Save-ForgeInfrastructureRun $Plan
        Write-Host "Deployment did not finish cleanly. Resources may be billable. Receipt: $receipt" -ForegroundColor Red
        throw
    }
}

function Read-ForgeInfrastructureRun {
    param([string]$ConfigPath)
    $folder=Join-Path $script:ForgeRoot '.infrastructure-runs'
    $files=@(Get-ChildItem -LiteralPath $folder -Filter '*.json' -ErrorAction SilentlyContinue|Sort-Object LastWriteTime -Descending)
    if (-not $files.Count) { Write-Host 'No infrastructure receipts are saved on this computer.';return $null }
    $runs=@($files|ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw|ConvertFrom-Json })
    $choice=Read-ForgeChoice -Title 'Select an infrastructure deployment' -Items @($runs|ForEach-Object { "$($_.Prefix) — $($_.ScenarioId) — $($_.ResourceGroup) — $($_.Status)" })
    if ($choice -le 0) { return $null }
    $plan=$runs[$choice-1]
    $settings=Get-ForgeSettings $ConfigPath
    $id=[guid]::Empty
    if (-not [guid]::TryParse($plan.RunId,[ref]$id) -or $plan.Prefix -cne ('sf'+$id.ToString('N').Substring(0,8)) -or
        $plan.TenantId -ine $settings.tenantId -or $plan.SubscriptionId -ine $settings.subscriptionId) { throw 'The infrastructure receipt does not match the configured target or expected resource names.' }
    $null=New-ForgeInfrastructurePlan -Scenario ([pscustomobject]@{id=$plan.ScenarioId;os=$plan.Os}) -Settings $settings -Region $plan.Region -Hours 1 -ResourceGroup $plan.ResourceGroup -CreateGroup $false -Cost $null
    return $plan
}

function Invoke-ForgeInfrastructureActivity {
    param($Plan)
    $scenario=@(Get-ForgeInfrastructureCatalog|Where-Object id -eq $Plan.ScenarioId)
    if ($scenario.Count -ne 1) { throw 'Unknown infrastructure scenario in this receipt.' }
    Write-Host "Activity target: $($Plan.Prefix), $($Plan.ResourceGroup), $($Plan.SubscriptionId)" -ForegroundColor Yellow
    foreach ($activity in $scenario[0].activities) { Write-Host "  - $activity" }
    if ((Read-Host "To run this activity on the provisioned VM, type: RUN $($Plan.Prefix)") -cne "RUN $($Plan.Prefix)") { return }
    Assert-ForgeInfrastructureContext $Plan
    $vm=@(Get-ForgeInfrastructureResources $Plan|Where-Object Type -eq 'Microsoft.Compute/virtualMachines')[0]
    $actual=Invoke-ForgeInfrastructureArm $Plan GET $vm.Id $vm.Api
    Assert-ForgeInfrastructureOwned $actual $Plan
    $scriptText=Get-Content -LiteralPath (Join-Path $script:ForgeRoot "infrastructure/activities/$($scenario[0].activityFile)") -Raw
    $scriptText=$scriptText.Replace([string][char]13,'')
    $scriptText=$scriptText.Replace('__FORGE_MACHINE__',$Plan.Prefix).Replace('__FORGE_RUN__',$Plan.RunId)
    $commandId="$($vm.Id)/runCommands/forge-$([guid]::NewGuid().ToString('N').Substring(0,8))"
    $body=@{location=$Plan.Region;tags=(Get-ForgeInfrastructureTags $Plan);properties=@{source=@{script=$scriptText};timeoutInSeconds=180;asyncExecution=$false;treatFailureAsDeploymentFailure=$true}}
    $null=Invoke-ForgeInfrastructureArm $Plan PUT $commandId $vm.Api $body
    $deadline=[datetime]::UtcNow.AddMinutes(8)
    do {
        $command=Invoke-ForgeInfrastructureArm $Plan GET $commandId $vm.Api
        if ($command.properties.provisioningState -eq 'Succeeded') { break }
        if ($command.properties.provisioningState -in @('Failed','Canceled') -or [datetime]::UtcNow -ge $deadline) {
            throw 'The activity failed or the local wait expired. The guest command has a 180-second execution limit. Inspect Run Command in the VM portal.'
        }
        Write-Host 'Waiting for the managed VM activity...'
        Start-Sleep -Seconds 15
    } while ($true)
    Write-Host 'Activity completed. Native event visibility depends on the collectors configured for this VM.' -ForegroundColor Green
}

function Stop-ForgeInfrastructureVm {
    param($Plan)
    Write-Host 'Deallocation stops VM compute charges after completion. The OS disk and public IP remain billable.' -ForegroundColor Yellow
    if ((Read-Host "Type STOP $($Plan.Prefix) to deallocate this VM") -cne "STOP $($Plan.Prefix)") { return }
    Assert-ForgeInfrastructureContext $Plan
    $vm=@(Get-ForgeInfrastructureResources $Plan|Where-Object Type -eq 'Microsoft.Compute/virtualMachines')[0]
    Assert-ForgeInfrastructureOwned (Invoke-ForgeInfrastructureArm $Plan GET $vm.Id $vm.Api) $Plan
    $null=Invoke-ForgeInfrastructureAz @('vm','deallocate','--subscription',$Plan.SubscriptionId,'--resource-group',$Plan.ResourceGroup,'--name',$Plan.Prefix)
    $Plan.Status='Deallocated'
    $null=Save-ForgeInfrastructureRun $Plan
    Write-Host 'VM deallocated. Use infrastructure cleanup to remove the disk and public IP.'
}

function Remove-ForgeInfrastructureResources {
    param($Plan)
    $resources=@(Get-ForgeInfrastructureResources $Plan)
    Write-Host 'Only the following simulation resources will be removed. The resource group will be retained.' -ForegroundColor Red
    foreach ($resource in $resources) { Write-Host "  $($resource.Id)" }
    if ((Read-Host "Type DELETE $($Plan.Prefix) to remove these resources") -cne "DELETE $($Plan.Prefix)") { return }
    Assert-ForgeInfrastructureContext $Plan
    $existing=@()
    foreach ($resource in $resources) {
        $actual=Invoke-ForgeInfrastructureArm $Plan GET $resource.Id $resource.Api -AllowMissing
        if ($actual) { Assert-ForgeInfrastructureOwned $actual $Plan;$existing+=$resource }
    }
    foreach ($resource in $existing) {
        Write-Host "Removing $($resource.Name)..."
        $null=Invoke-ForgeInfrastructureArm $Plan DELETE $resource.Id $resource.Api
        $deadline=[datetime]::UtcNow.AddMinutes(10)
        while (Invoke-ForgeInfrastructureArm $Plan GET $resource.Id $resource.Api -AllowMissing) {
            if ([datetime]::UtcNow -ge $deadline) { throw 'A resource deletion is still in progress. Retry cleanup with the same receipt.' }
            Start-Sleep -Seconds 15
        }
    }
    $Plan.Status='Removed'
    $null=Save-ForgeInfrastructureRun $Plan
    Write-Host 'Simulation resources removed. The resource group and deployment history were retained; no whole-group deletion was performed.' -ForegroundColor Green
}

function Invoke-ForgeInfrastructureDeployMenu {
    param([string]$ConfigPath,[switch]$PreviewOnly)
    $catalog=@(Get-ForgeInfrastructureCatalog)
    $choice=Read-ForgeChoice -Title 'Choose infrastructure and host activity' -Items @($catalog|ForEach-Object { "$($_.name) — $($_.description)" })
    if ($choice -le 0) { return }
    $scenario=$catalog[$choice-1]
    $settings=Get-ForgeSettings $ConfigPath
    $region=Read-Host 'Azure region [eastus] (q to cancel)'
    if ($region -eq 'q') { return };if (-not $region) { $region='eastus' }
    if ($region -cnotmatch '^[a-z][a-z0-9]{2,30}$') { throw 'Enter an Azure region name such as eastus.' }
    $answer=Read-Host 'Estimated session hours, 1-24 [4] (q to cancel)'
    if ($answer -eq 'q') { return };if (-not $answer) { $answer='4' }
    $hours=0
    if (-not [int]::TryParse($answer,[ref]$hours) -or $hours -lt 1 -or $hours -gt 24) { throw 'Choose 1 to 24 hours.' }
    $answer=Read-Host 'Create a separate resource group for this simulation? [Y/n] (q to cancel)'
    if ($answer -eq 'q') { return }
    if ($answer -and $answer -notmatch '^(y|yes|n|no)$') { throw 'Choose yes, no or q.' }
    $newGroup=$answer -notmatch '^(n|no)$'
    if ($newGroup) {
        $suggested="rg-forge-sim-$($scenario.id)-$([guid]::NewGuid().ToString('N').Substring(0,6))"
        $group=Read-Host "New resource-group name [$suggested] (q to cancel)"
        if (-not $group) { $group=$suggested }
    } else { $group=Read-Host 'Existing resource-group name (q to cancel)' }
    if ($group -eq 'q') { return }
    Write-Host 'Preparing region-specific cost estimates...'
    $cost=Get-ForgeInfrastructureCost $scenario $region $hours -Offline:$PreviewOnly
    $plan=New-ForgeInfrastructurePlan $scenario $settings $region $hours $group $newGroup $cost
    Show-ForgeInfrastructurePlan $plan $scenario
    if ($PreviewOnly) { Write-Host 'Preview only: no deployment, activity, receipt or Azure write.';return }
    $ready=Invoke-ForgeInfrastructureDeployment $plan
    if ($ready) { Invoke-ForgeInfrastructureActivity $ready }
}

function Invoke-ForgeInfrastructureMenu {
    param([string]$ConfigPath,[switch]$PreviewOnly)
    Write-Host ('!'*76) -ForegroundColor Red
    Write-Host 'WARNING: THIS OPTION DEPLOYS BILLABLE AZURE RESOURCES' -ForegroundColor Red
    Write-Host ('!'*76) -ForegroundColor Red
    Write-Host 'Infrastructure simulations have separate deployments, approvals and cleanup.'
    Write-Host 'They do not ingest replay packages, configure log collection or create analytics rules.'
    while ($true) {
        $choice=Read-ForgeChoice -Title 'Infrastructure attack simulations' -Items @(
            'Build infrastructure for a scenario',
            'Run activity on a previously provisioned simulation VM',
            'Stop/deallocate a simulation VM',
            'Remove resources from an infrastructure simulation'
        )
        if ($choice -eq 0) { return }
        if ($choice -lt 0) { continue }
        try {
            if ($choice -eq 1) { Invoke-ForgeInfrastructureDeployMenu $ConfigPath -PreviewOnly:$PreviewOnly;continue }
            if ($PreviewOnly) { Write-Host 'Preview only: existing infrastructure is not operated on.';continue }
            $plan=Read-ForgeInfrastructureRun $ConfigPath
            if (-not $plan) { continue }
            switch ($choice) {
                2 { Invoke-ForgeInfrastructureActivity $plan }
                3 { Stop-ForgeInfrastructureVm $plan }
                4 { Remove-ForgeInfrastructureResources $plan }
            }
        } catch { Write-Host $_.Exception.Message -ForegroundColor Red }
    }
}
