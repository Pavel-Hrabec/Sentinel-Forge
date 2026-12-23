"""Typed archive records and per-detection evidence for the ARTEX replay."""

import base64
import csv
from datetime import datetime, timedelta, timezone
import gzip
import hashlib
import json
import os
from pathlib import Path
import re


PACK = Path(__file__).resolve().parents[1] / "detections" / "artex"


def load(name):
    return json.loads((PACK / name).read_text(encoding="utf-8-sig"))


RULES = {row["file"].removesuffix(".kql"): row for row in load("rules.json")}
EVIDENCE = load("archive-evidence.json")
FILES = load("archive-index.json")
SOURCE_SCHEMAS = {row["table"]: row for row in load("schemas.json")}
TABLE_ALIASES = {"MizanUpload": "ApplicationUploadAudit", "MizanIIS": "ApplicationHttpRequests"}
CUSTOM_PROPERTIES = {
    "ReplayBatchId": "string", "ReplayCase": "string", "ReplayOrigin": "string",
    "ReplayTimestamp": "datetime", "TimeGenerated": "datetime", "Timestamp": "datetime",
}
AZURE_COLUMNS = {"_ResourceId": "SourceResourceId", "_SubscriptionId": "SourceSubscriptionId"}
OVERFLOW = {"BehaviorInfo": {"Description"}, "EntraState": {"appRoles", "publishedPermissionScopes"}}
TIME_FIELDS = ("Timestamp", "TimeGenerated", "OriginalTimeGenerated", "time", "eventTimestamp",
               "ActivityDateTime", "activityDateTime", "createdDateTime", "CreationTime",
               "CreationDate", "Received", "WindowStart", "DateTime")


def logical_table(source):
    name = source.removesuffix("_CL")
    return TABLE_ALIASES.get(name, name)


def destination(name):
    base = "ArtexSeed_" + logical_table(name)
    if len(base) > 60:
        base = base[:50] + "_" + hashlib.sha256(base.encode()).hexdigest()[:9]
    return base + "_CL"


def columns(source):
    name = source.removesuffix("_CL")
    name = next((old for old, new in TABLE_ALIASES.items() if new == name), name)
    result = {col["name"]: col["type"].lower() for col in SOURCE_SCHEMAS[name]["columns"]}
    if name in TABLE_ALIASES:
        result["TrustedClientIP"] = "string"
    return result | CUSTOM_PROPERTIES


def parse_time(value):
    if not isinstance(value, str) or not value:
        return None
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        try:
            parsed = datetime.strptime(value, "%m/%d/%Y %I:%M:%S %p")
        except ValueError:
            return None
    return parsed.replace(tzinfo=timezone.utc) if parsed.tzinfo is None else parsed.astimezone(timezone.utc)


def event_time(record, preferred=None):
    if preferred:
        parsed = parse_time(record.get(preferred))
        if parsed is not None:
            return parsed
    return next((parsed for name in TIME_FIELDS if (parsed := parse_time(record.get(name))) is not None), None)


def iso(value):
    return value.isoformat().replace("+00:00", "Z")


def source_datetime(value, parsed):
    if isinstance(value, str) and re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,7})?(?:Z|\+00:00)", value):
        return value.replace("+00:00", "Z")
    return iso(parsed)


def archive_path(root, relative):
    candidate = (root / relative).resolve()
    if not candidate.is_relative_to(root):
        raise ValueError(f"Archive entry points outside the selected folder: {relative}")
    if os.name == "nt":
        name = str(candidate)
        if name.startswith("\\\\?\\"):
            return candidate
        if name.startswith("\\\\"):
            return Path("\\\\?\\UNC\\" + name[2:])
        return Path("\\\\?\\" + name)
    return candidate


def archive_inventory(root, selected=None):
    files = [entry for entry in FILES if selected is None or entry["table"] in selected]
    invalid = []
    for metadata in files:
        path = archive_path(root, metadata["relative_path"])
        if not path.is_file() or path.stat().st_size != metadata["bytes_on_disk"]:
            invalid.append(metadata["relative_path"])
    if invalid:
        raise ValueError(f"The archive is missing {len(invalid)} expected files or has different sizes. First: {invalid[0]}")
    return files


def records_from(root, relative, needles=None):
    path = archive_path(root, relative)
    if path.stat().st_size == 0:
        return
    opener = gzip.open if relative.endswith(".gz") else open
    with opener(path, "rt", encoding="utf-8-sig", newline="") as stream:
        if ".jsonl" in relative or relative.startswith("blobs/"):
            pattern = re.compile("|".join(map(re.escape, sorted(needles)))) if needles else None
            for line in stream:
                if (pattern is None or pattern.search(line)) and line.strip():
                    yield json.loads(line)
        elif relative.endswith(".tsv"):
            if relative == "m365-ual/ual-windows.tsv":
                for values in csv.reader(stream, delimiter="\t"):
                    if values:
                        yield dict(zip(("WindowStart", "WindowEnd", "Value3", "Value4"), values, strict=True))
            else:
                yield from csv.DictReader(stream, delimiter="\t")
        elif relative.endswith(".log"):
            yield from ({"text": line.rstrip("\r\n")} for line in stream if line.strip())
        else:
            content = json.load(stream)
            yield from content if isinstance(content, list) else [content]


def select_archive_records(root, keys):
    relevant = {key: EVIDENCE[key] for key in keys if key in EVIDENCE}
    targets = {}
    for key, selectors in relevant.items():
        for index, selector in enumerate(selectors):
            targets.setdefault(selector["table"], []).append((key, index, selector))
    result = {}
    for entry in archive_inventory(root, targets):
        source = entry["table"]
        filters = targets[source]
        # Exact source times are in the JSON line. Skip unrelated SecurityEvent rows before parsing.
        needles = None if any("before" in s for _, _, s in filters) else {s["at"][:19] for _, _, s in filters}
        for row in records_from(root, entry["relative_path"], needles):
            for key, index, selector in filters:
                if any(str(row.get(field, "")).casefold() != str(value).casefold()
                       for field, value in selector.get("match", {}).items()):
                    continue
                timestamp = event_time(row, selector.get("clock"))
                if timestamp is None:
                    continue
                identity = key, index
                previous = result.get(identity)
                if "at" in selector and timestamp == parse_time(selector["at"]):
                    if previous and previous[2] != row:
                        raise ValueError(f"Archive witness is ambiguous for {key} evidence {index+1}")
                    result[identity] = source, timestamp, row
                elif "before" in selector and timestamp <= parse_time(selector["before"]):
                    if not previous or timestamp > previous[1]:
                        result[identity] = source, timestamp, row
    for key, selectors in relevant.items():
        missing = [i+1 for i in range(len(selectors)) if (key, i) not in result]
        if missing:
            raise ValueError(f"The archive does not contain the expected witness rows for {key}: {missing}")
    return {key: [result[key, index] for index in range(len(selectors))] for key, selectors in relevant.items()}


def convert(value, kind):
    if value is None or (value == "" and kind != "string"):
        return None
    if kind == "string":
        return value if isinstance(value, str) else json.dumps(value, separators=(",", ":"), ensure_ascii=False)
    if kind == "dynamic":
        if isinstance(value, str):
            try:
                return json.loads(value)
            except json.JSONDecodeError:
                return value
        return value
    if value in ({}, []):
        return None
    if kind == "datetime":
        parsed = parse_time(value)
        if not parsed:
            raise ValueError("Invalid source datetime")
        return source_datetime(value, parsed)
    if kind in {"long", "int"}:
        return int(value)
    if kind == "real":
        return float(value)
    if kind in {"boolean", "bool"}:
        if isinstance(value, str):
            if value.lower() not in {"0", "1", "true", "false"}:
                raise ValueError("Invalid source boolean")
            return value.lower() in {"1", "true"}
        return bool(value)
    raise ValueError(f"Unsupported field type: {kind}")


def source_shape(source, record, original, ingested, replay, batch, case, origin):
    canonical = source.removesuffix("_CL")
    lookup = next((old for old, new in TABLE_ALIASES.items() if new == canonical), canonical)
    mapping = SOURCE_SCHEMAS[lookup]["source_to_column"]
    schema = columns(source)
    typed = {}
    for field, value in record.items():
        target = AZURE_COLUMNS.get(field, mapping.get(field, field))
        if target == "RawData" and lookup in TABLE_ALIASES:
            continue
        if target in CUSTOM_PROPERTIES or target not in schema:
            continue
        data = convert(value, schema[target])
        if data is None:
            continue
        encoded = data if isinstance(data, str) else json.dumps(data, separators=(",", ":"), ensure_ascii=False)
        raw = encoded.encode("utf-8")
        if len(raw) > 60_000:
            if field not in OVERFLOW.get(lookup, ()):
                raise ValueError(f"Unsupported large source field {source}.{field}")
            packed = base64.b64encode(gzip.compress(raw, mtime=0)).decode("ascii")
            for index in range(0, len(packed), 55_000):
                overflow = f"{target}FullGzip{index//55_000+1}"
                if overflow not in schema:
                    raise ValueError(f"Overflow exceeds schema for {source}.{field}")
                typed[overflow] = packed[index:index+55_000]
            data = raw[:60_000].decode("utf-8", "ignore") if schema[target] == "string" else None
        if data is not None:
            typed[target] = data
    if lookup == "MizanUpload" and record.get("Xff"):
        typed["TrustedClientIP"] = record["Xff"]
    if lookup == "MizanIIS" and record.get("ClientRealIp"):
        typed["TrustedClientIP"] = record["ClientRealIp"]
    if original:
        source_value = record.get("Timestamp")
        source_time = parse_time(source_value)
        if source_time is None:
            source_time = original
            source_value = next((record[field] for field in TIME_FIELDS if parse_time(record.get(field)) == original), None)
        typed["Timestamp"] = source_datetime(source_value, source_time)
    typed.update(TimeGenerated=iso(ingested), ReplayBatchId=batch, ReplayCase=case, ReplayOrigin=origin)
    if replay:
        typed["ReplayTimestamp"] = iso(replay)
    return typed


def selected_rows(keys, root, batch, ingested, archived=None):
    if archived is None:
        if not root:
            raise ValueError("Selected detections require the Azure Logs archive")
        archived = select_archive_records(root, keys)
    actual = {}
    for key in keys:
        observed = archived[key]
        actual[key] = [
            (logical_table(source), source_shape(source, row, timestamp, ingested,
                                                 None, batch, key, "Archive"))
            for source, timestamp, row in observed
        ]
    return actual


def context_windows(archived, minutes):
    windows = {}
    padding = timedelta(minutes=minutes)
    for key, evidence in archived.items():
        # A lookup snapshot can be hours older than the events that define the episode.
        activity = [(source, timestamp) for selector, (source, timestamp, _) in zip(EVIDENCE[key], evidence, strict=True)
                    if "before" not in selector]
        start = min(timestamp for _, timestamp in activity) - padding
        end = max(timestamp for _, timestamp in activity) + padding
        for source in {name for name, _ in activity}:
            windows.setdefault(source, []).append((start, end, key))
    return windows


def minute_needles(windows):
    needles = set()
    for start, end, _ in windows:
        minute = start.replace(second=0, microsecond=0)
        while minute <= end:
            # The archive has both ISO and Windows date text. These are prefilters only.
            iso_minute = minute.strftime("%Y-%m-%dT%H:%M")
            needles.update((iso_minute, iso_minute.replace("T", " "),
                            minute.strftime("%m/%d/%Y %I:%M"),
                            f"{minute.month}/{minute.day}/{minute.year} {minute.hour % 12 or 12}:{minute.minute:02}"))
            minute += timedelta(minutes=1)
    return needles


def archive_context_rows(root, archived, batch, ingested, minutes):
    """Scan only evidence tables, keeping each qualifying archive record once."""
    windows = context_windows(archived, minutes)
    witnesses = {}
    for events in archived.values():
        for source, _, row in events:
            witnesses.setdefault(source, []).append(row)
    clocks = {selector["table"]: selector["clock"] for key in archived for selector in EVIDENCE[key]
              if "clock" in selector}
    results = {}
    for entry in archive_inventory(root, windows):
        source = entry["table"]
        logical = logical_table(source)
        ranges = windows[source]
        needles = minute_needles(ranges)
        for row in records_from(root, entry["relative_path"], needles):
            event = event_time(row, clocks.get(source))
            if event is None:
                continue
            cases = sorted({case for start, end, case in ranges if start <= event <= end})
            if not cases or row in witnesses.get(source, ()):
                continue
            item = source_shape(source, row, event, ingested, None, batch, ",".join(cases), "ArchiveContext")
            results.setdefault(logical, []).append(item)
    return results
