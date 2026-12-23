"""Azure resources and exact record ingestion for the ARTEX replay."""

import gzip
import json
import re
import shutil
import subprocess
import time
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode
from urllib.request import Request, urlopen
from uuid import NAMESPACE_URL, uuid5

from artex_data import PACK, RULES, columns, destination, logical_table, iso, parse_time


MANAGEMENT = "https://management.azure.com"
WORKSPACE_ID = r"/subscriptions/[0-9a-fA-F-]{36}/resourceGroups/[^/]+/providers/Microsoft\.OperationalInsights/workspaces/[^/]+"
DCR_VERSION = "?api-version=2024-03-11"
TABLE_VERSION = "?api-version=2025-07-01"
RULE_VERSION = "?api-version=2025-09-01"
MAX_BYTES = 700_000
DECLARATION = re.compile(r"let evaluationEnd = .*?;\nlet evaluationStart = .*?;\nlet eventProof = .*?;\n")
PREFIX_ALIASES = {"_ResourceId": "SourceResourceId", "_SubscriptionId": "SourceSubscriptionId"}


class AzureError(RuntimeError):
    def __init__(self, status, message):
        self.status = status
        super().__init__(f"Azure HTTP {status}: {message}")


def compact(value):
    return json.dumps(value, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def batches(records, limit=MAX_BYTES):
    batch = []
    size = 2
    for row in records:
        encoded = compact(row)
        if len(encoded) + 2 > limit:
            raise ValueError(f"One {row.get('ReplayCase', 'archive')} record exceeds the ingestion request limit")
        increment = len(encoded) + bool(batch)
        if size + increment > limit:
            yield b"[" + b",".join(batch) + b"]", len(batch)
            batch, size = [], 2
        size += len(encoded) + bool(batch)
        batch.append(encoded)
    if batch:
        yield b"[" + b",".join(batch) + b"]", len(batch)


def custom_details(rule):
    aliases = {"CredentialCorrelation": "CredentialAuditId"}
    fields = {aliases.get(field, field): field for field in rule["details"]}
    if len(fields) > 20 or any(len(name) > 20 for name in fields):
        raise ValueError(f"Invalid alert detail count or name length in {rule['file']}")
    return fields


class Azure:
    def __init__(self, workspace_id):
        if not re.fullmatch(WORKSPACE_ID, workspace_id, re.I):
            raise ValueError("An existing Log Analytics workspace resource ID is required")
        self.resource_id = workspace_id.rstrip("/")
        self.subscription = workspace_id.split("/")[2]
        self.group = workspace_id.split("/providers/")[0]
        self.sentinel = self.resource_id + "/providers/Microsoft.SecurityInsights"
        self.az = shutil.which("az.cmd") or shutil.which("az")
        if not self.az:
            raise RuntimeError("Azure CLI is required")
        self.tokens = {}
        self.workspace = self.arm("GET", self.resource_id + "?api-version=2025-07-01")
        self.location = self.workspace["location"]

    def token(self, audience):
        cached = self.tokens.get(audience)
        if cached and time.monotonic() - cached[0] < 900:
            return cached[1]
        result = subprocess.run([self.az, "account", "get-access-token", "--subscription", self.subscription,
                                 "--resource", audience, "--query", "accessToken", "-o", "tsv"],
                                check=True, capture_output=True, text=True)
        self.tokens[audience] = time.monotonic(), result.stdout.strip()
        return self.tokens[audience][1]

    def request(self, method, url, resource, data=None, compressed=False):
        headers = {"Authorization": "Bearer " + self.token(resource), "Content-Type": "application/json"}
        if compressed:
            headers["Content-Encoding"] = "gzip"
        request = Request(url, method=method, headers=headers, data=data)
        try:
            with urlopen(request, timeout=60) as response:
                body = response.read()
                return json.loads(body) if body else {}
        except HTTPError as error:
            body = error.read().decode("utf-8", "replace")
            try:
                detail = json.loads(body).get("error", {})
                extras = detail.get("details") or detail.get("innererror") or detail.get("innerError")
                body = f"{detail.get('code', '')} {detail.get('message', '')}".strip() or body
                if extras:
                    body += " " + json.dumps(extras, separators=(",", ":"), ensure_ascii=False)
            except json.JSONDecodeError:
                pass
            raise AzureError(error.code, body[:1000]) from None

    def arm(self, method, path, body=None, optional=False):
        for attempt in range(5):
            try:
                return self.request(method, MANAGEMENT + path, MANAGEMENT + "/", None if body is None else compact(body))
            except AzureError as error:
                if optional and error.status == 404:
                    return None
                if error.status not in {408, 429, 500, 502, 503, 504} or attempt == 4:
                    raise
            except (TimeoutError, URLError):
                if attempt == 4:
                    raise
            time.sleep(2 ** attempt)

    def wait(self, path):
        for _ in range(36):
            state = self.arm("GET", path, optional=True)
            if state:
                phase = state["properties"].get("provisioningState", "Succeeded")
                if phase == "Succeeded":
                    return state
                if phase in {"Failed", "Canceled"}:
                    raise RuntimeError(f"Provisioning failed for {path.split('?')[0]}")
            time.sleep(5)
        raise TimeoutError(f"Provisioning pending for {path.split('?')[0]}")

    def table(self, source):
        table = destination(source)
        path = self.resource_id + "/tables/" + table + TABLE_VERSION
        expected = columns(source)
        if not self.arm("GET", path, optional=True):
            api_columns = [{"name": field, "type": "dateTime" if kind == "datetime" else kind}
                           for field, kind in expected.items()]
            self.arm("PUT", path, {"properties": {
                "schema": {"name": table, "columns": api_columns}, "plan": "Analytics",
                "retentionInDays": 30, "totalRetentionInDays": 30,
            }})
        actual = self.wait(path)["properties"]["schema"]["columns"]
        kinds = {col["name"]: col["type"].lower() for col in actual}
        missing = [field for field, kind in expected.items() if kinds.get(field) != kind]
        if missing:
            raise RuntimeError(f"{table} has incompatible columns: {', '.join(missing)}")
        return table

    def dcr(self, sources, existing=None):
        names = {source: "Custom-" + destination(source) for source in sources}
        declarations = {stream: {"columns": [{"name": field, "type": kind} for field, kind in columns(source).items()]}
                        for source, stream in names.items()}
        key = self.resource_id if not existing else existing
        generated = "dcr-artex-seed-" + uuid5(NAMESPACE_URL, key+"|"+",".join(names)).hex[:14]
        if existing and not re.fullmatch(r"[a-zA-Z0-9_.-]+", existing):
            raise ValueError("Existing DCR must be a name in the configured workspace resource group")
        resource = f"{self.group}/providers/Microsoft.Insights/dataCollectionRules/{existing or generated}"
        path = resource + DCR_VERSION
        previous = self.arm("GET", path, optional=True)
        if existing and not previous:
            raise RuntimeError(f"Existing DCR {existing} was not found")
        if previous:
            self.wait(path)
            props = previous["properties"]
            primary = next((entry["name"] for entry in props["destinations"]["logAnalytics"]
                            if entry["workspaceResourceId"].casefold() == self.resource_id.casefold()), None)
            if not primary:
                raise ValueError("The chosen DCR does not route logs to the configured workspace")
            writable = ("description", "dataCollectionEndpointId", "dataSources", "streamDeclarations",
                        "destinations", "dataFlows", "references", "directDataSources")
            settings = {field: props[field] for field in writable if field in props}
            config = {field: previous[field] for field in ("kind", "location", "tags", "identity") if field in previous}
        else:
            primary = "workspace"
            settings = {"streamDeclarations": {}, "destinations": {
                "logAnalytics": [{"name": primary, "workspaceResourceId": self.resource_id}]},
                "dataFlows": []}
            config = {"location": self.location, "kind": "Direct"}
        flows = [{"streams": [name], "destinations": [primary], "transformKql": "source", "outputStream": name}
                 for name in names.values()]
        original_streams = settings.get("streamDeclarations", {}).copy()
        original_flows = list(settings.get("dataFlows", []))
        for name, declaration in declarations.items():
            if name in original_streams:
                current = {c["name"]: c["type"] for c in original_streams[name]["columns"]}
                desired = {c["name"]: c["type"] for c in declaration["columns"]}
                if current != desired:
                    raise RuntimeError(f"Existing stream has a different schema: {name}")
        for route in flows:
            for other in original_flows:
                if route["outputStream"] in other["streams"] and route != other:
                    raise RuntimeError(f"Existing stream {route['outputStream']} has a different destination or transform")
        settings["streamDeclarations"] = original_streams | declarations
        settings["dataFlows"] = original_flows + [flow for flow in flows if flow not in original_flows]
        if not previous or settings["streamDeclarations"] != original_streams or settings["dataFlows"] != original_flows:
            self.arm("PUT", path, config | {"properties": settings})
        dcr = self.wait(path)["properties"]
        if (not set(declarations).issubset(dcr["streamDeclarations"])
                or any(flow not in dcr["dataFlows"] for flow in flows)):
            raise RuntimeError("DCR readback did not include the expected stream routes")
        endpoint = dcr.get("endpoints", {}).get("logsIngestion")
        if not endpoint and dcr.get("dataCollectionEndpointId"):
            endpoint = self.arm("GET", dcr["dataCollectionEndpointId"] + DCR_VERSION)["properties"]["logsIngestion"]["endpoint"]
        if not endpoint or not re.fullmatch(r"https://[A-Za-z0-9.-]+\.monitor\.azure\.com/?", endpoint):
            raise RuntimeError("The DCR did not return an Azure commercial cloud ingestion endpoint")
        return resource, dcr["immutableId"], endpoint.rstrip("/"), names

    def send(self, dcr, source, payload):
        resource, immutable, endpoint, names = dcr
        url = f"{endpoint}/dataCollectionRules/{immutable}/streams/{names[source]}?api-version=2023-01-01"
        body = gzip.compress(payload)
        for attempt in range(21):
            try:
                self.request("POST", url, "https://monitor.azure.com/", body, compressed=True)
                return
            except AzureError as error:
                if error.status == 403:
                    raise RuntimeError(f"The signed-in uploader requires Monitoring Metrics Publisher on {resource}.") from None
                if (error.status == 429 or (error.status == 400 and "InvalidStream" in str(error))) and attempt < 20:
                    if attempt in (0, 4, 8, 12, 16):
                        print(f"Waiting for Azure ingestion route {names[source]} (attempt {attempt+1}/21)", flush=True)
                    time.sleep(30)
                    continue
                raise

    def query(self, code):
        workspace = self.workspace["properties"]["customerId"]
        url = f"https://api.loganalytics.io/v1/workspaces/{workspace}/query"
        data = self.request("POST", url, "https://api.loganalytics.io/", compact({"query": code, "timespan": "P30D"}))
        return [dict(zip((col["name"] for col in table["columns"]), row, strict=True))
                for table in data["tables"] for row in table["rows"]]

    def create_rule(self, key, batch, sources, submitted_at=None):
        identifier = str(uuid5(NAMESPACE_URL, self.resource_id.lower() + "/artex-logseeder/" + key))
        row = RULES[key]
        name = row["title"]
        path = self.sentinel + "/alertRules/" + identifier + RULE_VERSION
        code = rule_code(key, batch, sources, submitted_at=submitted_at)
        current = self.arm("GET", path, optional=True)
        if current and current["properties"].get("query") != code:
            time_pattern = re.search(r"ReplayBatchId == '[0-9a-f-]+'", current["properties"].get("query", ""))
            if not time_pattern:
                raise RuntimeError(f"Refusing to overwrite an unrelated rule with ID {identifier}")
        config = {
            "displayName": name, "description": row["description"], "severity": row["severity"],
            "query": code, "enabled": True, "queryFrequency": "PT5M", "queryPeriod": row["lookback"],
            "triggerOperator": "GreaterThan", "triggerThreshold": 0,
            "suppressionEnabled": False, "suppressionDuration": "PT30M",
            "incidentConfiguration": {"createIncident": True, "groupingConfiguration": {
                "enabled": True, "matchingMethod": "AllEntities", "lookbackDuration": "PT15M",
                "reopenClosedIncident": False,
            }},
            "customDetails": custom_details(row),
            "entityMappings": row["entityMappings"],
            "eventGroupingSettings": {"aggregationKind": "SingleAlert"},
        }
        self.arm("PUT", path, {"kind": "Scheduled", "properties": config})
        current = self.arm("GET", path)["properties"]
        if current["query"] != code or not (current["enabled"] and current["incidentConfiguration"]["createIncident"]):
            raise RuntimeError(f"Analytics rule {name} did not verify")
        return identifier

    def incidents(self, after, ids, batch):
        if not re.fullmatch(r"[0-9a-f-]{36}", batch) or parse_time(after) is None:
            raise ValueError("Invalid replay batch or submission time")
        after = iso(parse_time(after))
        alerts = self.query(
            f"SecurityAlert | where TimeGenerated >= datetime({after})"
            f" and tostring(ExtendedProperties) contains_cs '{batch}'"
            " | project SystemAlertId, RuleIds=tostring(parse_json(ExtendedProperties)['Analytic Rule Ids'])")
        by_rule = {}
        for alert in alerts:
            for identifier in json.loads(alert["RuleIds"] or "[]"):
                by_rule.setdefault(identifier.rsplit('/', 1)[-1].lower(), set()).add(alert["SystemAlertId"])
        ids = {identifier.lower(): key for key, identifier in ids.items() if identifier.lower() in by_rule}
        if not ids:
            return {}
        params = urlencode({"api-version": "2025-09-01", "$orderby": "properties/lastModifiedTimeUtc desc", "$top": "100"})
        found = {}
        path = self.sentinel + "/incidents?" + params
        while path:
            listing = self.arm("GET", path)
            for incident in listing["value"]:
                p = incident["properties"]
                if p.get("lastModifiedTimeUtc", p["createdTimeUtc"])[:19] < after[:19]:
                    return found
                selected = {related.rsplit('/', 1)[-1].lower() for related in p.get('relatedAnalyticRuleIds', [])} & ids.keys()
                if not selected:
                    continue
                listing_path = self.sentinel + '/incidents/' + incident['name'] + '/alerts' + RULE_VERSION
                attached = {alert['properties']['systemAlertId'] for alert in self.arm('POST', listing_path)['value']}
                for identifier in selected:
                    matched = attached & by_rule[identifier]
                    if matched:
                        found.setdefault(ids[identifier], []).append({
                            "number": p["incidentNumber"], "url": p["incidentUrl"],
                            "alerts": len(matched),
                        })
            next_page = listing.get("nextLink")
            path = next_page.removeprefix(MANAGEMENT).replace(" ", "%20") if next_page else None
        return found


def rule_code(key, batch, sources, submitted_at=None):
    if not re.fullmatch(r"[0-9a-f-]{36}", batch):
        raise ValueError("Validation batch must be a UUID")
    if not re.fullmatch(r"[a-z0-9-]+", key):
        raise ValueError("Invalid detection key")
    original = (PACK / RULES[key]["file"]).read_text(encoding="utf-8")
    if len(DECLARATION.findall(original)) != 1:
        raise ValueError(f"Expected scheduled window declaration in {key}")
    body = DECLARATION.sub("", original, count=1)
    # Keep the source timeline intact. Bound input by submission time in the aliases below.
    body = re.sub(r"TimeGenerated >= ago\((?:1h|1d)\)", "isnotnull(TimeGenerated)", body)
    title = json.dumps(RULES[key]["title"], ensure_ascii=False)
    let_statements = [
        # Sentinel can evaluate the next interval before the previous alert is searchable.
        # All rows in a selected submission share one timestamp and one closed five-minute slot.
        "let slotEnd = bin(now(), 5m);",
        "let eventProof = (t:datetime) { isnotnull(t) };",
        f"let priorAlert = toscalar(SecurityAlert | where TimeGenerated >= ago(2h) and AlertName == {title}"
        f" and tostring(ExtendedProperties) contains_cs '{batch}' | count);",
    ]
    # Each alias exposes native names while storage retains original event timestamps.
    for table in sorted(sources):
        source = logical_table(table)
        native = source
        if source in {"ApplicationUploadAudit", "ApplicationHttpRequests"}:
            native += "_CL"
        if not re.search(rf"\b{re.escape(native)}\b", body):
            raise ValueError(f"Evidence table {native} is absent from {key}")
        projection = ["TimeGenerated=Timestamp"]
        for logical, stored in PREFIX_ALIASES.items():
            if stored in columns(table):
                projection.append(f"{logical}={stored}")
        let_statements.append(
            f"let {native} = {destination(table)}"
            " | where TimeGenerated >= slotEnd - 5m and TimeGenerated < slotEnd"
            f" and ReplayBatchId == '{batch}' and array_index_of(split(ReplayCase, ','), '{key}') >= 0"
            " and ReplayOrigin in ('Archive', 'ArchiveContext')"
            f" | extend {', '.join(projection)};")
    code = "\n".join(let_statements) + "\n" + body.rstrip() + "\n| where priorAlert == 0\n"
    if submitted_at is not None:
        submitted = parse_time(submitted_at)
        if submitted is None:
            raise ValueError("Invalid selected evidence submission time")
        # A rule created after the post-upload prompt must still inspect that upload's slot.
        # The one-hour deadline prevents this fixed batch from alerting again after dedup expires.
        stamp = iso(submitted)
        code = code.replace("bin(now(), 5m)", f"bin(datetime({stamp}), 5m) + 5m", 1)
        code += f"| where now() < datetime({stamp}) + 1h\n"
    return code


def preflight_code(key, batch, sources, events):
    """Run the scheduled query against inline source records."""
    code = rule_code(key, batch, sources)
    # Anchor the inline check to the submitted records even if the scan crosses a clock boundary.
    if events:
        submitted = events[0][1]["TimeGenerated"]
        code = code.replace("bin(now(), 5m)", f"bin(datetime({submitted}), 5m) + 5m", 1)
    for source in sorted(sources):
        schema = columns(source)
        sample = [record for table, record in events if table == source]
        used = set(re.findall(r"\b\w+\b", code))
        names = sorted(used.intersection(schema) | {"ReplayBatchId", "ReplayCase", "TimeGenerated"})
        declaration = ", ".join(f"{name}:{'bool' if schema[name]=='boolean' else schema[name]}" for name in names)
        def literal(value, kind):
            if kind == "string":
                return json.dumps(value if value is not None else "", ensure_ascii=False)
            if kind == "dynamic":
                return f"dynamic({json.dumps(value, ensure_ascii=False)})"
            if value is None:
                return f"{'bool' if kind=='boolean' else kind}(null)"
            if kind == "datetime":
                return f"datetime({value})"
            return json.dumps(value)
        values = ",\n".join(", ".join(literal(row.get(name), schema[name]) for name in names) for row in sample)
        code = code.replace(f"= {destination(source)} | where", f"= datatable({declaration})[{values}] | where", 1)
    return code
