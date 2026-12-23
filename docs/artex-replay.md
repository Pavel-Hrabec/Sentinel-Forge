# ARTEX attack chain replay

Choose **ARTEX attack chain** from the PowerShell menu. This option uses Python 3.10 or later and the existing Azure CLI session and workspace configuration. It creates custom tables in the selected workspace. The destination tables expose typed fields such as `DeviceId`, `ProcessUniqueId`, `ActivityDisplayName`, and `EventID` as columns.

In Sentinel Forge, open **Telemetry → ARTEX / Hugging Face archive**. Choose selected cases or full import, then answer whether you downloaded the data. **No** displays the [Hugging Face dataset page](https://huggingface.co/datasets/r3nzsec/air-ds-2026-001-artex-mizan-chain) and returns to the menu. **Yes** asks for the local Azure Logs directory. Sign in to Hugging Face and accept the publisher's access conditions when downloading. Extract an outer ZIP if present and preserve the original directories and individual `.jsonl.gz` files.

## Selected evidence

Choose the extracted **Azure Logs** directory and enter the detection numbers separated by commas or choose **all**. The selector checks the source files and stops if required events are absent or ambiguous.

- The six rules use 22 event references across nine tables. The two Entra correlations share the same grant and credential events, leaving 20 distinct records.
- Azure stores submission time in <code>TimeGenerated</code> and the original source clock in <code>Timestamp</code>. Rule results report the original event timeline. Source identifiers, entity mappings and selected alert details support investigation.
- The scheduled queries scope input to the current batch and the relevant scenario windows. Each rule evaluates its correlation over the matching source records, including selected context. The standalone KQL files use the normal scheduled lookback and contain no batch filter.
- Select rule creation to create or update only the rules for the chosen cases. The queries run every five minutes. Each submission is eligible in the first evaluation after its five-minute UTC time slot closes. This prevents a second evaluation from alerting while the first alert is still being indexed.

See the [event and table map](artex-evidence-map.md) and [exact archived selectors](../detections/artex/archive-evidence.json).

### Five-minute archive context

Selected mode includes five minutes of context automatically in both the menu and CLI. The window starts five minutes before the first activity event and ends five minutes after the last activity event. It includes all timestamped rows in that episode's evidence tables, across hosts and accounts. Historical inventory lookups such as `DeviceInfo` keep their role as evidence and do not expand the window. Overlapping windows upload a shared context row once.

Use `--context-minutes 0` on the CLI for an evidence-only replay.

The complete selection adds **8,653 surrounding rows** for **8,673 rows total**. Preview the chosen selection to see its uncompressed payload size. Azure measures billable volume separately.

Use the saved batch ID and <code>Timestamp</code> to investigate the timeline. Shared context rows list the associated case keys in <code>ReplayCase</code>. Use the [investigation guide](artex-evidence-map.md) for individual fields, evidence limits and query links.

## Full Azure Logs archive

> **Warning. This upload incurs Azure Log Analytics and Sentinel ingestion charges.**
>
> The 467 ingestible sources are about **0.97 GB** on disk and expand to **25.97 GB** of source data. A prior full import measured **15.06 GB** of Azure billable records. Prices and billable volume depend on the target workspace. Repeated uploads are billed again.

Point the menu at the extracted **Azure Logs** folder and type **UPLOAD FULL** to proceed. The file inventory and sizes are checked before Azure writes begin. Records are streamed in bounded batches. If the import stops, check the receipt for accepted rows before uploading again.

Full mode can also run any selected detection tests. When rule creation is selected, the full import finishes first, then the small scoped evidence batch is uploaded and verified independently. It can therefore create the selected incidents using the verified source sequences.

The archive is distributed separately by Renzon Cruz and Agentic Incident Response. Obtain access and follow the dataset's CC BY-NC 4.0 terms. The repository bundles source selectors, schema metadata and queries. [Dataset and license](https://huggingface.co/datasets/r3nzsec/air-ds-2026-001-artex-mizan-chain)

## Command line

Run the examples from the repository root.

```powershell
python scripts/Invoke-ArtexReplay.py list
python scripts/Invoke-ArtexReplay.py selected --cases iis-drop-execute,vm-resource-export --archive 'C:\Datasets\Azure Logs' --preview
python scripts/Invoke-ArtexReplay.py selected --cases all --archive 'C:\Datasets\Azure Logs' --context-minutes 5 --preview
python scripts/Invoke-ArtexReplay.py selected --cases all --archive 'C:\Datasets\Azure Logs' --context-minutes 5 --workspace $workspaceResourceId --rules --wait
python scripts/Invoke-ArtexReplay.py verify --wait
python scripts/Invoke-ArtexReplay.py full --archive 'C:\Datasets\Azure Logs' --preview
```

Use <code>--query-check</code> in selected mode with the archive and workspace to check each complete source sequence, its projected entity and detail columns, and the result of removing each required record in turn. This operation uses inline queries and skips ingestion.

In full mode, the command line requires `--confirm-full` before it makes Azure changes. The CLI writes a run receipt to `.artex-replay/last-run.json` unless `--state` is supplied. The receipt contains per-table accepted counts, the rule IDs, and any incident links.

Verification matches the current batch's new alert IDs against attached incident alerts. It recognizes new alerts grouped into older incidents and counts only alerts belonging to the batch. The same incident number can therefore appear in more than one replay receipt.

An uploader must have Monitoring Metrics Publisher on the deployment's DCR. The script prints the DCR scope when Azure rejects ingestion. To reuse authorized DCRs in the workspace resource group, set an optional `artexDcrs` array of their names in `config/workspace.json` or repeat `--existing-dcr` on the command line. The script checks destinations, retains existing routes, and assigns new streams within Azure's 20-route limit per DCR.

[Azure Monitor ingestion API and required DCR permission](https://learn.microsoft.com/en-us/azure/azure-monitor/logs/logs-ingestion-api-overview)
