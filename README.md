# Sentinel Forge

Sentinel Forge is connected to [Pavel Hrabec's AI Cybersecurity Academy](https://www.skool.com/ai-cybersecurity-academy/about). It brings scenario telemetry, archived attack evidence, ingestion tools and their associated Microsoft Sentinel detection rules into one maintained project.

Start the PowerShell menu and choose **1. Ingest simulated attacks**. It lists every scenario by name with a short description, including the original Forge scenarios, generated Atomic technique scenarios, and the six archived ARTEX attack cases. All use the same selection flow and workspace configuration.

```text
1. Ingest simulated attacks
2. Detection rules
3. Telemetry utilities
4. Configure workspace
5. Simulate attacks by building infrastructure
0. Back / exit
```

Choose a scenario to prepare its tables and ingest its telemetry. **After a successful upload**, Forge asks **Also create its detection rules?** Each package maps to independent behavior rules, not one combined incident. For example, the Windows package creates separate LSASS-access, service-installation, local-administrator and Security-log-clearing rules. Only missing definitions are created; existing rules are reused. Repeated alerts from the same rule and upload share an incident; different behaviors stay separate. A **Yes** saves this choice for future uploads of that package to the same workspace. A **No** leaves the question available for next time. An unsuccessful upload does not proceed to rule creation.

See the [complete package-to-detection mapping and KQL](docs/scenario-detection-map.md). The catalog has **34 independent behavior rules plus six archive detections**.

Options 1–3 prepare or reuse Azure ingestion resources, generate or replay telemetry, and manage the associated analytics rules.

**Option 5 is separate: Simulate attacks by building infrastructure.** It displays a prominent red billable-resources warning, offers Windows/Linux VM scenarios, asks for a region and whether to create a separate resource group, and shows the exact resource inventory and region-specific estimated cost before requiring a typed deployment confirmation. Host activity has its own confirmation after deployment. Running activity, stopping the VM and removing its resources all stay inside option 5. It does not configure log collection, ingest replay packages or create analytics rules. See the [infrastructure scenario and cost guide](docs/infrastructure-simulations.md).

The original engine retains separate **Deploy only**, **Replay only**, **Deploy and replay**, and **Verify** actions:

~~~powershell
# Open the original deployment and replay action menu:
pwsh -NoProfile -File ./Start-IncidentLab.ps1
# Prepare the three original scenarios without ingesting logs:
pwsh -NoProfile -File ./Start-IncidentLab.ps1 -Action Deploy -Scenario All
~~~

Rule and incident titles describe the observed behavior. Internal scenario keys, telemetry provenance and resource IDs support repeatable replay and verification.

**Detection rules → Create detection rules for a scenario** uses the same named catalog without ingesting telemetry. Generated scenarios require an earlier successful upload to prepare their tables. Their stable behavior rules cover subsequent uploads too. Archive scenarios reuse the latest successful upload recorded for that workspace, preserving its run identifiers. **Reset automatic rule creation for this workspace** clears saved choices. Preview mode never saves a rule choice. Table samples, file import and AI schema generation are under **Telemetry utilities**; these arbitrary samples have no bundled scenario rule to offer.

## Telemetry options

| Option | Data available | Related detection options |
|---|---|---|
| Forge S1 — identity and mailbox | 7 synthetic records covering MFA, sign-in, consent, forwarding and role changes | Five independent rules |
| Forge S2 — server | 4 synthetic records covering credential access, service installation and Security log clearing | Four independent rules |
| Forge S3 — platform | 68 synthetic records covering PAT, app credentials, Azure, Key Vault and AKS activity | Five independent rules |
| Generated attack scenarios | 14 prebuilt scenarios, including ten generated Atomic technique scenarios, with shared identities and timelines | Matching independent behavior rules, including rule-only deployment |
| Supported table samples | Reusable schemas in [schemas/](schemas/) | Use an existing rule that matches the selected schema and activity |
| JSON or CSV sample | Rows generated from a local example file | Review the inferred schema against your detection query |
| AI-assisted product/vendor telemetry | Reusable custom schemas using OpenAI or Azure OpenAI | Use generated fields in a corresponding detection |
| ARTEX selected cases | Original Azure-export records for six verified correlations, with ±5-minute context by default | Offer matching rule creation after upload |
| ARTEX summary attack archive | All six cases in one deduplicated upload, including five minutes before/after each episode | Offer all six ARTEX rules; Yes is remembered for later summary uploads |
| ARTEX full Azure Logs archive | Import the downloaded Azure Logs source files | Optional matching six-case replay and rule creation after import |

Forge S1-S3 creates labeled synthetic copies of sanitized DEV observations. ARTEX preserves fields from the downloaded archive in typed `ArtexSeed_*_CL` tables and retains original event times in `Timestamp`. Generated scenarios and table samples use the existing LogSeeder schema and ingestion engine.

## Detection rule options

| Pack | Rules and severity | Telemetry connection |
|---|---|---|
| Forge S1-S3 | Fourteen independent behavior rules | One custom IncidentLab table per pack |
| ARTEX | IIS executable execution — High | Process and file events |
| ARTEX | Repeated certificate issuance and PFX creation — Medium | CA security events and endpoint file events |
| ARTEX | Privileged Entra grant and successful new-key use — High | Audit and service-principal sign-in logs |
| ARTEX | Azure VM Run Command and directory database export — High | Azure Activity, inventory, process and file events |
| ARTEX | Accepted script upload and IIS worker shell — Medium | Application upload audit, HTTP requests, process and file events |
| ARTEX | Permanent Entra admin grant and app credential addition — Medium | Entra audit logs |
| Generated scenarios | Independent behavior rules shared across matching scenarios | Matching scenario tables and configured identities |
| Graph hunting candidates | Two manual 30-day queries | Exact new-key authentication followed by resource access or use from two addresses |

Choose **Detection rules → Show all rules and their telemetry** for exact names, tables and query paths. Original command-line entry points still support deployment, replay and verification separately. The [Graph hunting candidates](detections/hunting/) require review against the target environment's baseline.

See the [ARTEX investigation fields and KQL](docs/artex-evidence-map.md), [ARTEX replay guide](docs/artex-replay.md), and [Forge S1-S3 reference](docs/incident-lab.md).

## Start here

Install [PowerShell 7](https://aka.ms/powershell-release), then open `pwsh` and run:

```powershell
git clone https://github.com/Pavel-Hrabec/Sentinel-Forge.git
Set-Location Sentinel-Forge
pwsh -NoProfile -File ./Start-SentinelForge.ps1
```

On the first launch, Forge guides you through onboarding:

1. Check dependencies. Missing Azure CLI, Python 3.10+ for ARTEX, or Bicep for Forge S1-S3 deployment is reported with installation instructions.
2. Ask for **Tenant ID**, then **Subscription ID**, then **Workspace ID**, one at a time. Each value is validated as a GUID.
3. Save your selections to local, Git-ignored `config.json`.
4. Ask **Sign in now?**. Accept to use Azure CLI's standard interactive sign-in for the chosen tenant and select the subscription. Forge does not force device-code login.
5. Resolve the workspace name and resource group, display the selected Sentinel target, and open the menu.

Find Tenant ID in Microsoft Entra ID Overview, Subscription ID on the subscription's Overview, and Workspace ID on the **Log Analytics workspace Overview**. Workspace ID is the one GUID students provide for the workspace. Azure calls it `customerId` internally. The former `workspaceCustomerId` setting is accepted for existing installations.

The wizard runs `az login --tenant <tenant-id>`, then selects the subscription you entered. Azure CLI chooses its normal interactive method: Windows account broker where available, or browser sign-in. It can fall back to device code when an interactive broker/browser is unavailable. See [Microsoft's Azure CLI sign-in guide](https://learn.microsoft.com/en-us/cli/azure/authenticate-azure-cli-interactively). If you are already signed in through Azure CLI, answer **No** to **Sign in now?** to reuse that cached session.

On later launches, the menu shows the configured Sentinel workspace name, Workspace ID, Subscription ID and Tenant ID. Azure CLI manages the saved sign-in session. Use **Configure workspace** to change the target or sign in again when required. Reconfiguration keeps the existing IDs as defaults and allows `q` to cancel before saving.

Forge targets an existing workspace with Sentinel enabled. Live work in this Development project uses `DEV-Security-Monitoring`. Use your lab workspace for telemetry generation and replay. Forge scenario identities have example defaults in `config.json`; the generated-sample identity pool lives in `config/entities.json`.

### Preview and advanced setup

```powershell
pwsh -NoProfile -File ./Start-SentinelForge.ps1 -PreviewOnly
pwsh -NoProfile -File ./Start-SentinelForge.ps1 -Action Catalog
pwsh -NoProfile -File ./Start-SentinelForge.ps1 -Action Configure
pwsh -NoProfile -File ./Start-SentinelForge.ps1 -Action Infrastructure -PreviewOnly
```

Preview mode allows local configuration and menu inspection. Sign-in is offered by the regular configuration flow. The `setup.ps1` helper uses the same wizard by default and supports `-StartMenu`.

For preconfigured or noninteractive callers with an existing Azure CLI sign-in, a minimal file can also contain only Workspace ID. The shared resolver discovers the remaining coordinates:

```json
{
  "workspaceId": "00000000-0000-0000-0000-000000000000"
}
```

Replace that example with your actual Workspace ID. Optional explicit tenant/subscription/name settings remain supported and are checked against the resolved target. If both `workspaceId` and legacy `workspaceCustomerId` exist they must agree. Each Azure operation is scoped to the resolved subscription.

Existing `Start-IncidentLab.ps1`, `scripts/Start-LogSeederOpenAI.ps1` and direct ingestion commands remain available. The [LogSeeder reference](docs/logseeder-reference.md) covers schemas, AI settings and command-line options. The regular menu walks configurations with missing tenant or subscription IDs through onboarding before live use.

## Download ARTEX data

Choose **1. Ingest simulated attacks**, then **ARTEX summary attack archive (+/- 5 minutes)** for all six detection cases and surrounding context. Individual cases and **ARTEX full attack archive (large upload)** remain separate selections.

1. The menu asks whether you downloaded the data.
2. **No** displays the [Hugging Face dataset link](https://huggingface.co/datasets/r3nzsec/air-ds-2026-001-artex-mizan-chain), explains the access conditions and returns to the menu.
3. **Yes** asks for the local **Azure Logs directory**. If you downloaded a ZIP, extract it first. Keep its directory structure and the individual `.jsonl.gz` files.
4. The summary uploads all six cases together, with five-minute context and shared records included once. Individual selections upload only that case with context. After the upload, choose whether to create the matching rules (all six for the summary). Yes is remembered for that scenario and workspace. The full archive option includes the six matching evidence sequences so rules can be offered after import.

Forge remembers the latest successful archive upload for each scenario and workspace. Rule-only creation uses that upload automatically and does not upload data again. The replay rule uses the original submission slot for up to one hour, allowing time for the post-upload choice and indexing. An expired or incomplete upload requires a new successful selected upload before rule creation. Advanced CLI callers can use the unique receipt under `.artex-replay/`. The standalone KQL files retain their normal production lookbacks.

The dataset is distributed separately and requires accepting its publisher's access conditions. Its licence is CC BY-NC 4.0. The importer checks the indexed source files before sending data. Its inventory describes the Azure Logs collection used to validate the six bundled rules. Compare the manifest if a later release changes those source files.

### Full import charges

> **FULL AZURE LOGS IMPORT INCURS AZURE LOG ANALYTICS AND SENTINEL CHARGES.**
>
> The indexed files occupy approximately **0.97 GB on disk** and expand to **25.97 GB** of source records. A previous full import measured **15.06 GB billable**. Repeated imports incur charges again. The menu requires typing **UPLOAD FULL** before uploading the full archive.

All six selected cases use **20 distinct evidence events**. Five-minute context produces **8,673 rows**, approximately **45.95 MB of JSON before compression**. A verified development run measured approximately **13.98 MB billable**. Actual billing depends on records and workspace configuration. Preview reports the chosen selection before upload.

## Azure permissions and operation

The Azure CLI identity needs access to manage workspace tables, DCE/DCR ingestion resources and Sentinel analytics rules. Ingestion requires Monitoring Metrics Publisher on the relevant DCR. Forge deployment assigns that role, so its deployment identity also needs role-assignment permission. Review the [Forge prerequisites](docs/incident-lab.md#prerequisites) and [Logs Ingestion API permissions](https://learn.microsoft.com/en-us/azure/azure-monitor/logs/logs-ingestion-api-overview).

ARTEX receipts are stored under `.artex-replay/`; Forge receipts use `.runs/`. The selected replay retains original source times for investigation. Its batch filters, replay deadline and alert deduplication are designed for controlled lab replay. Incident creation remains subject to query matches and Sentinel scheduling. Review the standalone queries and evidence limits before production use.

## Validation and maintenance

```powershell
python -m unittest discover -s tests -p test_artex_replay.py
pwsh -NoProfile -File ./tests/Test-ForgeIntegration.ps1
pwsh -NoProfile -File ./tests/Test-WorkspaceContext.ps1
pwsh -NoProfile -File ./tests/Test-ForgeOnboarding.ps1
pwsh -NoProfile -File ./tests/Test-ScenarioWorkflow.ps1
pwsh -NoProfile -File ./tests/Test-PackTelemetryOnly.ps1
pwsh -NoProfile -File ./tests/Test-ArchiveWorkflow.ps1
pwsh -NoProfile -File ./tests/Test-ConsoleEndOfInput.ps1
pwsh -NoProfile -File ./tests/Test-DetectionPresentation.ps1
pwsh -NoProfile -File ./tests/Test-BehaviorRuleDeployment.ps1
pwsh -NoProfile -File ./tests/Test-InfrastructureWorkflow.ps1
# Optional local archive checks, with no Azure writes:
pwsh -NoProfile -File ./tests/Test-ForgeIntegration.ps1 -ArchivePath 'C:\Datasets\Azure Logs'
```

Before the independent-rule split, live console validation on 23 December 2026 exercised all **23 named attack scenarios** in Development and verified query matches and incidents for each. The runs created **25 incidents**, including two additional incidents from deliberate repeat tests. Table samples and JSON-file import also ingested successfully using existing authorized routes. The six separate ARTEX case uploads included the default five-minute context: **9,661 visible rows**, **50.76 MB JSON before compression**, and **16.57 MB measured billable data**. Separate uploads overlap in their context records.

The independent-rule update was then tested through the normal console on all **17 non-archive telemetry packages**. All **34 behavior rules** returned matching evidence and produced linked incidents. For the fourteen original-package rules, isolated controls also confirmed each rule matches its own stage and returns no match when that stage is removed: **28 KQL checks**. Repeat selections reused existing rule resources. A final four-row Windows replay showed **seven alerts in four separate behavior incidents**: repeat alerts were grouped under the matching rule and upload. Nine PowerShell regression suites and fourteen Python tests passed.

The full archive was excluded from this live validation. ARTEX tests reused pre-authorized DCR routes; ingestion permission on a new DCR remains a prerequisite. An additional new custom-table upload encountered HTTP 403 and is not counted as passed. Actual AI generation was not tested because API credentials were not configured. The missing-configuration guidance was checked.

Sentinel-Forge is the maintained repository for subsequent updates. Reusable LogSeeder ingestion and schema code was consolidated here from [Sentinel LogSeeder OpenAI](https://github.com/Pavel-Hrabec/sentinel-logseeder-openai), based on [Javier Soriano's Sentinel LogSeeder](https://github.com/javiersoriano/sentinel-logseeder). Original MIT attribution is retained in [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md).
