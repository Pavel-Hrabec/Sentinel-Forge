# Infrastructure attack simulations

Choose **5. Simulate attacks by building infrastructure** from the main menu. This is a separate workflow with its own scenario catalog, deployment approvals and local receipts. It provisions actual Azure VMs and can run bounded host activities. Options 1–3 continue to handle replay ingestion, analytics rules and telemetry utilities independently.

## Scenarios

| Scenario | Infrastructure | Activity |
|---|---|---|
| Windows discovery, account and service activity | One Windows Server 2022 VM | Local discovery, temporary local administrator, harmless scheduled task, never-started service; removes its own test objects afterwards |
| Linux discovery and temporary cron persistence | One Ubuntu 24.04 VM | Local discovery, script execution and a temporary cron entry running `true`; removes its own test files afterwards |
| Linux file collection and archive staging | One Ubuntu 24.04 VM | Creates 50 dummy documents and stages them in a local archive; reads only those files and removes the directory afterwards |

These are infrastructure scenarios, separate from the original S1–S3 replay packages and the ARTEX archive. They do not execute the ARTEX exploit chain, dump credentials or encrypt customer files.

Each scenario provisions:

- One `Standard_B2s` VM: two vCPUs and 4 GiB RAM.
- One 128-GiB `StandardSSD_LRS` OS disk.
- One VNet containing a simulation subnet, one NIC and one NSG.
- One Standard public IPv4 address for explicit outbound Azure VM Agent connectivity. The NSG denies all inbound connections, including RDP and SSH.
- One daily VM shutdown schedule in UTC.

Activity execution additionally creates a managed Run Command child on that VM. Its guest execution limit is 180 seconds. The scripts check the expected VM hostname before executing. [Azure managed Run Command](https://learn.microsoft.com/en-us/azure/virtual-machines/run-command-overview) runs through the VM Agent.

## Deployment flow

1. A prominent red banner states that this option deploys billable resources.
2. Select **Build infrastructure for a scenario**, then choose the scenario.
3. Enter a region, default **`eastus`**, and estimated session duration, default **four hours**.
4. Choose whether to create a separate resource group. **Yes** suggests a unique `rg-forge-sim-...` name, which you can accept or replace. **No** requires the name of an existing group; it is not created or retagged.
5. Review the tenant, subscription, resource group, VM size/OS/disk, networking, shutdown time, activities and estimated costs.
6. Type the exact displayed **`DEPLOY <resource-group> <vm-name>`** phrase. A generic Yes, blank response or mismatched phrase cancels. Approval is required for every deployment and is never remembered.
7. After successful deployment, optionally type **`RUN <vm-name>`** to run the selected activity. Leaving this blank keeps the infrastructure without running activity.

Planned resource names are checked for collisions before deploying into an existing group; existing VM/network/disk resources are never overwritten. An existing group name is rejected when **create new** was selected. A missing group is rejected when **reuse existing** was selected. All operations explicitly target the configured subscription and verify the authenticated tenant/subscription first.

The VM bootstrap password is generated in memory and submitted as an ARM `secureString` parameter. It is not written into local receipts or passed on a command line. Activity management uses your Azure CLI session; there are no inbound login ports to open. Receipts under `.infrastructure-runs/` contain deployment metadata and costs, and are ignored by Git.

Use the main configuration to select your lab tenant/subscription. Infrastructure does not create, discover, modify or connect a Log Analytics workspace. First-run configuration for the overall Forge tool still collects its Sentinel Workspace ID for the other options.

## Cost preview

The live workflow requests the selected region's USD pay-as-you-go prices from the [Azure Retail Prices API](https://learn.microsoft.com/en-us/rest/api/cost-management/retail-prices/azure-retail-prices). It selects the exact VM OS/SKU, E10 LRS disk and Standard IPv4 meters. Spot, Low Priority, reservations and Dev/Test rates are excluded.

East US retail meters checked **23 December 2026**:

| Scenario OS | Compute/hour | Disk/month | Public IP/hour | Four-hour fixed-base estimate | 24-hour estimate | 730-hour estimate |
|---|---:|---:|---:|---:|---:|---:|
| Windows | $0.0496 | $9.60 | $0.0050 | **$0.27** | $1.63 | $49.46 |
| Linux | $0.0416 | $9.60 | $0.0050 | **$0.24** | $1.43 | $43.62 |

The disk is normalized over 730 hours for the session estimate. Deployment time also incurs charges. Estimates exclude disk transactions, network egress, taxes, discounts and any monitoring or Defender services added by subscription policy. VM availability, subscription quota and Azure Policy can affect whether deployment succeeds.

Offline preview uses the explicitly dated East US snapshot in [pricing-eastus.json](../infrastructure/pricing-eastus.json). The same dated fallback is labeled when a live East US lookup fails. If complete prices are unavailable for another region, the workflow stops rather than presenting East US prices under that region's name.

The selected duration schedules the first daily auto-shutdown, rather than automatically deleting resources. This is not a spending cap. After VM deallocation, the retained disk and public IP cost approximately **$13.25 per 730-hour month** at these rates until removed.

## Operating and removing a deployment

Return to option 5 to:

- Run the scenario activity on a previously provisioned, running VM.
- Stop/deallocate a simulation VM, with **`STOP <vm-name>`** confirmation.
- Remove the simulation resources, with **`DELETE <vm-name>`** confirmation.

These actions use the saved receipt and verify it matches the configured tenant/subscription and generated resource names. Run, stop and cleanup verify the resource ownership tags. Cleanup checks every existing resource before deleting anything, removes only the seven known simulation resources in dependency order, and retains the resource group and deployment history. Managed Run Command children are removed with their VM. It never deletes an entire resource group or unrelated resources within a reused group.

If provisioning fails, the receipt is retained as `NeedsReview`; partially created resources may already be billable. Use that receipt for cleanup. If a partial OS disk never received its ownership tags, automatic cleanup refuses it; inspect its relationship to the failed VM in Azure before manually removing it. If the local deployment wait times out, Azure can still be provisioning: inspect the deployment before retrying or cleaning up.

Native logs are generated on the VM. Visibility in Sentinel or Defender depends on collectors, onboarding, audit policy and existing detections. This workflow does not install AMA/MDE, configure DCRs, ingest replay data, create analytics rules or promise an incident. Those remain separate operations.

## Preview and validation

```powershell
pwsh -NoProfile -File ./Start-SentinelForge.ps1
# Choose 5.

pwsh -NoProfile -File ./Start-SentinelForge.ps1 -Action Infrastructure -PreviewOnly
pwsh -NoProfile -File ./tests/Test-InfrastructureWorkflow.ps1
```

The subscription must have the Microsoft.Compute, Microsoft.Network and Microsoft.DevTestLab resource providers registered.

Requires PowerShell 7, Azure CLI with Bicep installed, and permission to deploy/manage the selected VM/network/disk/shutdown resources. Creating a group needs subscription-level resource-group creation permission; reusing one can use appropriately scoped permissions. Azure CLI manages sign-in.

Validation covered the real console preview for Windows/new-group and Linux/existing-group paths, live public price lookups, Bicep compilation, shell/PowerShell syntax, and mocked Azure deployment/activity/deallocation/cleanup failure guards. No billable infrastructure was deployed during this implementation; actual VM provisioning and guest execution still need a separately confirmed live deployment.
