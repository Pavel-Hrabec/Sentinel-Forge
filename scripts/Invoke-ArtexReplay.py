#!/usr/bin/env python3
"""Replay selected detection inputs or stream the full ARTEX Azure archive."""

import argparse
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import sys
import time
from uuid import uuid4

from artex_azure import Azure, DCR_VERSION, batches, custom_details, preflight_code
from artex_data import (EVIDENCE, FILES, RULES, archive_context_rows, archive_inventory, destination,
                        event_time, iso, logical_table, records_from, select_archive_records,
                        selected_rows, source_shape, parse_time)


def now():
    return datetime.now(timezone.utc)


def save(path, state):
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(".tmp")
    temporary.write_text(json.dumps(state, indent=2) + "\n", encoding="utf-8")
    temporary.replace(path)


def full_warning():
    archive = sum(entry["bytes_on_disk"] for entry in FILES)
    expanded = sum(entry["bytes_expanded"] for entry in FILES)
    return (f"WARNING: FULL ARCHIVE UPLOAD INCURS AZURE LOG ANALYTICS AND SENTINEL INGESTION CHARGES.\n"
            f"{archive/1e9:.2f} GB of input files expand to {expanded/1e9:.2f} GB of source records. "
            "A previous import measured 15.06 GB of billable records. Actual charges depend on the target workspace. "
            "A second upload is charged again.")


def inventory():
    result = []
    for key, rule in RULES.items():
        result.append({"key": key, "title": rule["title"], "archive_rows": len(EVIDENCE[key]),
                       "sources": sorted({logical_table(item["table"]) for item in EVIDENCE[key]})})
    return result


def grouped_evidence(rows):
    """Submit a shared source event once and keep each scenario association."""
    grouped = defaultdict(dict)
    for key, events in rows.items():
        for source, row in events:
            identity = json.dumps({k: v for k, v in row.items() if k != "ReplayCase"}, sort_keys=True)
            existing = grouped[source].get(identity)
            if existing is None:
                grouped[source][identity] = row.copy()
            elif key not in existing["ReplayCase"].split(","):
                existing["ReplayCase"] += "," + key
    return {source: list(records.values()) for source, records in grouped.items()}


def preview(keys, rows, destinations, full, rules, context, context_minutes):
    if full:
        print(f"Full import: {len(FILES)} source files, {len({item['table'] for item in FILES})} native-shaped tables")
    for key in keys:
        events = rows[key]
        print(f"{key}: {len(events)} {events[0][1]['ReplayOrigin'].lower()} events "
              f"from {', '.join(sorted({name for name, _ in events}))}")
    evidence_rows = sum(map(len, destinations.values()))
    print(f"Selected evidence: {evidence_rows} rows across {len(destinations)} tables; "
          f"analytics rules requested: {len(keys) if rules else 0}", flush=True)
    if context_minutes:
        extra_rows = sum(map(len, context.values()))
        evidence_bytes = sum(len(payload) for records in destinations.values() for payload, _ in batches(records))
        extra_bytes = 0
        for source, records in sorted(context.items()):
            size = sum(len(payload) for payload, _ in batches(records))
            extra_bytes += size
            print(f"  {source}: {len(records):,} context rows, {size:,} bytes")
        print(f"Archive context (+/-{context_minutes} minutes): {extra_rows:,} extra rows, "
              f"{extra_bytes:,} extra JSON payload bytes before compression.")
        print(f"Combined selected upload: {evidence_rows + extra_rows:,} rows, "
              f"{evidence_bytes + extra_bytes:,} JSON payload bytes before compression.", flush=True)


def verify_queries(client, rows, batch):
    def run(item):
        key, events = item
        tables = {name for name, _ in events}
        matches = client.query(preflight_code(key, batch, tables, events))
        if len(matches) != 1:
            raise RuntimeError(f"{key}: expected one complete sequence, found {len(matches)}")
        rule = RULES[key]
        required = set(custom_details(rule).values())
        for entity in rule["entityMappings"]:
            required.update(field["columnName"] for field in entity["fieldMappings"])
        missing = required.difference(matches[0])
        if missing:
            raise RuntimeError(f"{key}: missing investigation columns {sorted(missing)}")
        for index in range(len(events)):
            partial = events[:index] + events[index + 1:]
            if client.query(preflight_code(key, batch, tables, partial)):
                raise RuntimeError(f"{key}: matched without source event {index + 1}")
        print(f"Verified {key} with {len(events)} missing-event controls", flush=True)
    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(run, rows.items()))


def make_destinations(client, sources, existing):
    sources = sorted(sources)
    client.token("https://management.azure.com/")
    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(client.table, sources))
    if existing:
        groups = allocate_existing(client, sources, existing)
    else:
        groups = [(None, sources[i:i+12]) for i in range(0, len(sources), 12)]
    routes = {}
    for name, group in groups:
        route = client.dcr(group, name)
        routes.update({source: route for source in group})
    return routes


def allocate_existing(client, sources, names):
    remaining = set(sources)
    slots = {}
    groups = {}
    for name in dict.fromkeys(names):
        if not name or not all(char.isalnum() or char in "_.-" for char in name):
            raise ValueError(f"Invalid DCR name {name}")
        path = f"{client.group}/providers/Microsoft.Insights/dataCollectionRules/{name}{DCR_VERSION}"
        props = client.arm("GET", path)["properties"]
        slots[name] = 20-len(props["dataFlows"])
        groups[name] = sorted(source for source in remaining if "Custom-"+destination(source) in props["streamDeclarations"])
        remaining.difference_update(groups[name])
    for name, capacity in slots.items():
        assigned = sorted(remaining)[:max(0, capacity)]
        groups[name].extend(assigned)
        remaining.difference_update(assigned)
    if remaining:
        raise ValueError(f"The chosen DCRs have too few free routes for {len(remaining)} tables. Supply additional authorized DCRs.")
    return [(name, sources) for name, sources in groups.items() if sources]


def upload_table(client, route, source, records, state, state_path):
    total = 0
    for payload, count in batches(records):
        state["pending"] = {"table": destination(source), "rows": count}
        save(state_path, state)
        client.send(route, source, payload)
        total += count
        table = destination(source)
        state["accepted"][table] = state["accepted"].get(table, 0) + count
        state["uncompressedPayloadBytes"] += len(payload)
        state.pop("pending")
        save(state_path, state)
    return total


def import_archive(client, routes, archive, archive_files, state, state_path):
    for entry in archive_files:
        raw_source, relative = entry["table"], entry["relative_path"]
        source = logical_table(raw_source)
        try:
            data = (source_shape(raw_source, row, event_time(row), now(), None, state["batchId"], "archive", "Archive")
                    for row in records_from(archive, relative))
            accepted = upload_table(client, routes[source], source, data, state, state_path)
        except Exception as error:
            state["failedFile"] = relative
            save(state_path, state)
            raise RuntimeError(f"Full import stopped at {relative}. Consult the accepted counts before replaying.") from error
        state["archiveFilesCompleted"] += 1
        save(state_path, state)
        print(f"Full archive {state['archiveFilesCompleted']}/{len(archive_files)}: {relative} ({accepted:,} rows)", flush=True)


def uploaded_rows(client, state):
    queries = []
    for source in state["selectedTables"]:
        table = destination(source)
        queries.append(f"({table} | where TimeGenerated >= ago(2h) and ReplayBatchId == '{state['batchId']}' "
                       f"and ReplayCase != 'archive' | summarize Rows=count() | extend TableName='{table}')")
    if not queries:
        return {}
    return {entry["TableName"]: entry["Rows"] for entry in client.query("union " + ", ".join(queries))}


def verify_state(client, state, state_path, wait):
    deadline = time.monotonic() + (20*60 if wait else 0)
    while True:
        visible = uploaded_rows(client, state)
        incidents = client.incidents(state["selectedSubmittedAt"], state["rules"], state['batchId']) if state["rules"] else {}
        state["selectedVisible"] = visible
        state["incidents"] = incidents
        save(state_path, state)
        actual = sum(visible.values())
        total = sum(state["selectedExpected"].values())
        matched = len(incidents)
        found = {item["number"]: item for records in incidents.values() for item in records}
        alerts = sum(item["alerts"] for item in found.values())
        print(f"Selected rows: {actual}/{total}; rules with incidents: {matched}/{len(state['rules'])}; "
              f"{alerts} alerts in {len(found)} incidents.", flush=True)
        if visible == state["selectedExpected"] and matched == len(state["rules"]) and alerts >= len(state["rules"]):
            return
        if not wait:
            return
        if time.monotonic() >= deadline:
            raise TimeoutError("Replay still incomplete. Use verify with the saved state. Do not re-upload the batch.")
        time.sleep(40)


def create_saved_rules(args, parser):
    state = json.loads(args.state.read_text(encoding="utf-8"))
    if args.workspace and args.workspace.casefold() != state["workspace"].casefold():
        parser.error("Workspace does not match the saved run")
    if not state.get("selectedUploadComplete"):
        parser.error("The receipt does not confirm a completed selected-evidence upload. No rules were changed.")
    available = state.get("selectedCases", {})
    keys = list(available) if args.cases == "all" else list(dict.fromkeys(item.strip() for item in args.cases.split(",")))
    if not keys or any(key not in available or key not in RULES for key in keys):
        parser.error("The requested scenarios are not present in this upload receipt")
    submitted = parse_time(state.get("selectedSubmittedAt"))
    if submitted is None:
        parser.error("The receipt has no valid selected evidence submission time")
    if args.preview:
        for key in keys:
            print("Would create or update", RULES[key]["title"])
        print("No upload or Azure changes were made.")
        return
    if now() >= submitted + timedelta(hours=1):
        parser.error("This upload is older than the one-hour replay window. Ingest a new selected batch first.")
    client = Azure(state["workspace"])
    for key in keys:
        state["rules"][key] = client.create_rule(key, state["batchId"], set(available[key]),
                                                 submitted_at=state["selectedSubmittedAt"])
        save(args.state, state)
        print("Created or updated", RULES[key]["title"], flush=True)
    if args.wait:
        verify_state(client, state, args.state, True)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("list", "selected", "full", "verify", "rules"))
    parser.add_argument("--cases", default="all", help="Comma-separated detection keys or all")
    parser.add_argument("--archive", type=Path, help="Local Azure Logs data folder")
    parser.add_argument("--context-minutes", type=int, choices=(0, 5),
                        help="Minutes around selected archive episodes (default: 5 for selected mode; use 0 for evidence only)")
    parser.add_argument("--workspace", help="Resource ID of an existing Sentinel workspace")
    parser.add_argument("--existing-dcr", action="append", help="Reuse a DCR in the workspace resource group. Repeat to add capacity.")
    parser.add_argument("--rules", action="store_true", help="Create analytics rules for the selected test cases")
    parser.add_argument("--prepare-rules", action="store_true", help="Include selected evidence after a full import so rules can be created later")
    parser.add_argument("--preview", action="store_true", help="Show the plan with no Azure changes")
    parser.add_argument("--query-check", action="store_true", help="Run selected positive and negative KQL with inline records only")
    parser.add_argument("--confirm-full", action="store_true", help="Explicit acceptance of full archive ingestion charges")
    parser.add_argument("--wait", action="store_true", help="Wait for data and any requested incidents")
    parser.add_argument("--state", type=Path, default=Path(".artex-replay/last-run.json"), help="Local run receipt")
    args = parser.parse_args(argv)
    if args.context_minutes is None:
        args.context_minutes = 5 if args.mode == 'selected' else 0
    if args.context_minutes and (args.mode != "selected" or not args.archive):
        parser.error("--context-minutes requires selected mode with --archive")
    if args.mode == "list":
        print(json.dumps(inventory(), indent=2))
        return
    if args.mode == "rules":
        create_saved_rules(args, parser)
        return
    if args.mode == "verify":
        state = json.loads(args.state.read_text(encoding="utf-8"))
        if args.workspace and args.workspace.casefold() != state["workspace"].casefold():
            parser.error("Workspace does not match the saved run")
        if "selectedSubmittedAt" not in state:
            parser.error("This run has no submitted selected evidence")
        verify_state(Azure(state["workspace"]), state, args.state, args.wait)
        return
    keys = list(RULES) if args.cases == "all" else list(dict.fromkeys(item.strip() for item in args.cases.split(",")))
    if not keys or any(key not in RULES for key in keys):
        parser.error("Unknown detection key. Run list to see the available keys.")
    if args.rules:
        for key in keys:
            custom_details(RULES[key])
    archive = args.archive.resolve() if args.archive else None
    full = args.mode == "full"
    if not archive:
        parser.error("Provide --archive with the local Azure Logs folder")
    if full:
        print(full_warning(), flush=True)
        if not args.preview and not args.confirm_full:
            parser.error("No Azure changes were made. Full upload requires --confirm-full.")
        if args.query_check:
            parser.error("--query-check is a selected mode operation")
        files = archive_inventory(archive)
        if not (args.rules or args.prepare_rules):
            keys = []
    else:
        files = []
    batch = str(uuid4())
    planned_at = now()
    archived = select_archive_records(archive, keys) if archive and keys else {}
    rows = selected_rows(keys, archive, batch, planned_at, archived=archived)
    context = archive_context_rows(archive, archived, batch, planned_at, args.context_minutes) if args.context_minutes else {}
    evidence = grouped_evidence(rows)
    preview(keys, rows, evidence, full, args.rules, context, args.context_minutes)
    if args.preview:
        return
    if not args.workspace:
        parser.error("An existing Sentinel workspace resource ID is required")
    client = Azure(args.workspace)
    if args.query_check:
        verify_queries(client, rows, batch)
        return
    archive_sources = {logical_table(entry["table"]) for entry in files}
    sources = {source for values in rows.values() for source, _ in values} | set(context)
    routes = make_destinations(client, sources | archive_sources, args.existing_dcr)
    state = {"batchId": batch, "workspace": client.resource_id, "archiveFilesCompleted": 0,
             "accepted": {}, "uncompressedPayloadBytes": 0, "rules": {}, "selectedTables": sorted(sources),
             "selectedCases": {key: sorted({source for source, _ in rows[key]}) for key in keys}}
    save(args.state, state)
    print(f"Replay batch {batch}. Run receipt: {args.state}", flush=True)
    if full:
        import_archive(client, routes, archive, files, state, args.state)
    if not keys:
        print(f"Full import complete: {sum(state['accepted'].values()):,} records.", flush=True)
        return
    if args.rules:
        for key in keys:
            rule = client.create_rule(key, batch, {source for source, _ in rows[key]})
            state["rules"][key] = rule
            save(args.state, state)
            print("Created or updated", RULES[key]["title"], flush=True)
    submitted = now()
    for records in evidence.values():
        for row in records:
            row["TimeGenerated"] = iso(submitted)
    state["selectedSubmittedAt"] = iso(submitted)
    state["selectedExpected"] = {destination(source): len(evidence.get(source, ())) + len(context.get(source, ()))
                                 for source in sorted(sources)}
    if args.context_minutes:
        state["contextMinutes"] = args.context_minutes
        state["contextExpected"] = {destination(source): len(records) for source, records in context.items()}
    save(args.state, state)
    for source, records in evidence.items():
        accepted = upload_table(client, routes[source], source, records, state, args.state)
        print(f"Accepted {accepted} exact records into {destination(source)}", flush=True)
    for source, records in context.items():
        accepted = upload_table(client, routes[source], source,
                                (row | {"TimeGenerated": state["selectedSubmittedAt"]} for row in records),
                                state, args.state)
        print(f"Accepted {accepted:,} context records into {destination(source)}", flush=True)
    state["selectedUploadComplete"] = True
    save(args.state, state)
    if args.wait:
        verify_state(client, state, args.state, True)


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, ValueError, TimeoutError, OSError) as error:
        print(f"ARTEX replay stopped: {error}", file=sys.stderr)
        raise SystemExit(1) from None
