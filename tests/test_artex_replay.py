import importlib.util
import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import Mock, patch
from uuid import UUID


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from artex_azure import Azure, batches, custom_details, rule_code
from artex_data import (EVIDENCE, RULES, archive_context_rows, columns, context_windows,
                        iso, parse_time, selected_rows, source_shape)

SPEC = importlib.util.spec_from_file_location("artex_replay_entry", ROOT / "scripts" / "Invoke-ArtexReplay.py")
CLI = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CLI)
NOW = datetime(2026, 12, 16, 10, tzinfo=timezone.utc)
BATCH = str(UUID(int=4))


class ReplayTests(unittest.TestCase):
    def test_post_upload_rule_creation_reuses_receipt_without_ingesting(self):
        key = next(iter(RULES))
        state = {"workspace": "/test-workspace", "batchId": BATCH, "selectedUploadComplete": True,
                 "selectedSubmittedAt": iso(NOW), "selectedCases": {key: ["DeviceProcessEvents"]}, "rules": {}}
        with tempfile.TemporaryDirectory() as folder:
            receipt = Path(folder) / "run.json"
            receipt.write_text(json.dumps(state), encoding="utf-8")
            client = Mock()
            client.create_rule.return_value = "rule-id"
            with patch.object(CLI, 'Azure', return_value=client), patch.object(CLI, 'now', return_value=NOW + timedelta(minutes=12)), \
                 patch.object(CLI, 'upload_table') as upload, redirect_stdout(io.StringIO()):
                CLI.main(['rules', '--state', str(receipt), '--workspace', '/test-workspace', '--cases', key])
                upload.assert_not_called()
                client.create_rule.assert_called_once_with(key, BATCH, {"DeviceProcessEvents"}, submitted_at=iso(NOW))
            self.assertEqual(json.loads(receipt.read_text(encoding="utf-8"))["rules"], {key: "rule-id"})

    def test_post_upload_rules_reject_incomplete_wrong_target_and_expired_receipts(self):
        key = next(iter(RULES))
        base = {"workspace": "/test-workspace", "batchId": BATCH, "selectedUploadComplete": True,
                "selectedSubmittedAt": iso(NOW), "selectedCases": {key: ["DeviceProcessEvents"]}, "rules": {}}
        for update, options in [({"selectedUploadComplete": False}, []), ({}, ['--workspace', '/different-workspace']),
                                ({"selectedSubmittedAt": iso(NOW - timedelta(hours=2))}, []),
                                ({}, ['--cases', 'missing-case'])]:
            with self.subTest(update=update, options=options), tempfile.TemporaryDirectory() as folder:
                receipt = Path(folder) / "run.json"
                receipt.write_text(json.dumps(base | update), encoding="utf-8")
                with patch.object(CLI, 'Azure') as azure, patch.object(CLI, 'now', return_value=NOW), \
                     redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                    CLI.main(['rules', '--state', str(receipt)] + options)
                azure.assert_not_called()

    def test_post_upload_rule_window_is_anchored_and_expires_before_dedup(self):
        key = next(iter(RULES))
        sources = {row['table'] for row in EVIDENCE[key]}
        code = rule_code(key, BATCH, sources, submitted_at=iso(NOW))
        self.assertIn(f"let slotEnd = bin(datetime({iso(NOW)}), 5m) + 5m;", code)
        self.assertIn(f"| where now() < datetime({iso(NOW)}) + 1h", code)
        self.assertIn("TimeGenerated >= ago(2h)", code)

    def test_selected_context_is_default_and_full_import_remains_valid(self):
        for mode, extra, expected in [('selected', [], 5), ('selected', ['--context-minutes', '0'], 0), ('full', [], 0)]:
            with self.subTest(mode=mode, extra=extra), redirect_stdout(io.StringIO()), \
                 patch.object(CLI, 'archive_inventory', return_value=[]), \
                 patch.object(CLI, 'select_archive_records', return_value={}), \
                 patch.object(CLI, 'selected_rows', return_value={}), \
                 patch.object(CLI, 'archive_context_rows', return_value={}) as context, \
                 patch.object(CLI, 'preview') as preview:
                CLI.main([mode, '--archive', 'example', '--preview'] + extra)
                self.assertEqual(preview.call_args.args[-1], expected)
                self.assertEqual(context.call_count, bool(expected))

    def test_existing_incident_requires_a_new_alert_from_the_current_batch(self):
        client = Azure.__new__(Azure)
        client.sentinel = '/test'
        rule = str(UUID(int=5))
        client.query = Mock(return_value=[{'SystemAlertId': 'new-alert', 'RuleIds': json.dumps([rule])}])
        def incident(name, number):
            return {'name': name, 'properties': {
                'incidentNumber': number, 'incidentUrl': f'https://example.test/{number}',
                'createdTimeUtc': '2026-01-01T00:00:00Z', 'lastModifiedTimeUtc': iso(NOW),
                'relatedAnalyticRuleIds': ['/rules/' + rule], 'additionalData': {'alertsCount': 99},
            }}
        def arm(method, path):
            if method == 'GET':
                self.assertIn('lastModifiedTimeUtc', path)
                return {'value': [incident('matching', 43), incident('unrelated', 42)]}
            alert = 'new-alert' if '/matching/' in path else 'old-alert'
            return {'value': [{'properties': {'systemAlertId': alert}}]}
        client.arm = Mock(side_effect=arm)
        result = client.incidents(iso(NOW), {'test-rule': rule}, BATCH)
        self.assertEqual(result, {'test-rule': [{'number': 43, 'url': 'https://example.test/43', 'alerts': 1}]})
        self.assertIn(BATCH, client.query.call_args.args[0])

    def test_all_scenarios_have_typed_top_level_evidence(self):
        self.assertEqual(set(RULES), set(EVIDENCE))
        archive = {key: [(event["table"], parse_time(event.get("at", event.get("before"))), {})
                         for event in events] for key, events in EVIDENCE.items()}
        test = selected_rows(list(RULES), None, BATCH, NOW, archived=archive)
        self.assertEqual(sum(map(len, test.values())), 22)
        shared = CLI.grouped_evidence(test)
        self.assertEqual(sum(map(len, shared.values())), 20)
        self.assertEqual(len(shared["AuditLogs"]), 2)
        for key, events in test.items():
            sources = {source for source, _ in events}
            code = rule_code(key, BATCH, sources)
            self.assertIn(f"ReplayBatchId == '{BATCH}'", code)
            self.assertIn(f"split(ReplayCase, ','), '{key}'", code)
            self.assertIn("ReplayOrigin in ('Archive', 'ArchiveContext')", code)
            self.assertIn("TimeGenerated >= slotEnd - 5m and TimeGenerated < slotEnd", code)
            self.assertNotIn("EvidenceSource", code)
            self.assertNotIn("ReplayTimestamp", code)
            self.assertNotIn("Replay", code.rsplit("| project ", 1)[-1])
            self.assertTrue(RULES[key]["entityMappings"])
            self.assertEqual(set(custom_details(RULES[key]).values()), set(RULES[key]["details"]))
            for source, row in events:
                self.assertEqual(row["ReplayOrigin"], "Archive")
                self.assertIn("Timestamp", row)
                self.assertNotIn("RawData", row)
                self.assertLessEqual(set(row), set(columns(source)))

    def test_original_time_is_preserved_when_replay_is_rebased(self):
        original = datetime(2026, 12, 6, 19, 39, tzinfo=timezone.utc)
        raw = {"TimeGenerated": original.isoformat(), "OperationNameValue": "Synthetic test"}
        row = source_shape("AzureActivity", raw, original, NOW, NOW, BATCH, "vm-resource-export", "Archive")
        self.assertEqual(parse_time(row["OriginalTimeGenerated"]), original)
        self.assertEqual(parse_time(row["Timestamp"]), original)
        self.assertEqual(parse_time(row["TimeGenerated"]), NOW)
        self.assertEqual(parse_time(row["ReplayTimestamp"]), NOW)

    def test_preserves_seven_digit_archive_precision(self):
        stamp = "2026-12-06T19:39:29.8194748Z"
        row = source_shape("DeviceProcessEvents", {"Timestamp": stamp}, parse_time(stamp), NOW, NOW,
                           BATCH, "iis-upload-execution", "Archive")
        self.assertEqual(row["Timestamp"], stamp)

    def test_replay_requires_archive_and_rejects_unverified_cases(self):
        with self.assertRaises(ValueError):
            selected_rows(["iis-drop-execute"], None, BATCH, NOW)
        for args in (["selected", "--preview"], ["selected", "--cases", "18-storage-grant-read", "--archive", "sample"]):
            with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as ex:
                CLI.main(args)
            self.assertEqual(ex.exception.code, 2)

    def test_inventory_snapshot_does_not_expand_context_window(self):
        key = "vm-resource-export"
        evidence = [(selector["table"], parse_time(selector.get("at")) or NOW - timedelta(days=14), {})
                    for selector in EVIDENCE[key]]
        windows = context_windows({key: evidence}, 5)
        self.assertNotIn("DeviceInfo", windows)
        expected = (evidence[1][1] - timedelta(minutes=5), evidence[-1][1] + timedelta(minutes=5), key)
        self.assertEqual(windows["AzureActivity"], [expected])

    def test_context_retains_source_clock_and_deduplicates_overlapping_windows(self):
        archived = {}
        for key in ("entra-privileged-new-key-use", "entra-privilege-credential"):
            archived[key] = [(selector["table"], parse_time(selector["at"]), {selector["clock"]: selector["at"]})
                             for selector in EVIDENCE[key]]
        first = archived["entra-privilege-credential"][0]
        boundary = first[1] - timedelta(minutes=5)
        matching = {"ActivityDateTime": iso(boundary), "TimeGenerated": iso(NOW)}
        outside = {"ActivityDateTime": iso(boundary - timedelta(seconds=1))}
        archive_files = [{"table": "AuditLogs", "relative_path": "audit.jsonl.gz"}]
        with patch("artex_data.archive_inventory", return_value=archive_files), \
             patch("artex_data.records_from", return_value=iter((first[2], outside, matching))):
            result = archive_context_rows(ROOT, archived, BATCH, NOW, 5)
        row, = result["AuditLogs"]
        self.assertEqual(row["ReplayCase"], "entra-privilege-credential,entra-privileged-new-key-use")
        self.assertEqual(row["ReplayOrigin"], "ArchiveContext")
        self.assertEqual(row["Timestamp"], iso(boundary))
        self.assertEqual(row["ActivityDateTime"], iso(boundary))
        self.assertNotIn("ReplayTimestamp", row)

    def test_context_requires_selected_archive(self):
        for arguments in (["selected"], ["full", "--archive", "sample"]):
            with self.subTest(arguments=arguments), redirect_stderr(io.StringIO()) as err:
                with self.assertRaises(SystemExit) as ex:
                    CLI.main(arguments + ["--context-minutes", "5", "--preview"])
                self.assertEqual(ex.exception.code, 2)
                self.assertIn("--context-minutes requires selected mode with --archive", err.getvalue())

    def test_batch_size_and_counts_match_transport(self):
        rows = [{"FileName": "č" * 10} for _ in range(10)]
        sent = list(batches(rows, limit=120))
        self.assertEqual(sum(count for _, count in sent), len(rows))
        self.assertTrue(all(len(body) <= 120 and len(json.loads(body)) == count for body, count in sent))

    def test_full_upload_requires_confirmation_before_azure(self):
        with redirect_stdout(io.StringIO()) as out, redirect_stderr(io.StringIO()) as err:
            with self.assertRaises(SystemExit) as ex:
                CLI.main(["full", "--archive", "an-unavailable-folder"])
        self.assertEqual(ex.exception.code, 2)
        self.assertIn("25.97 GB", out.getvalue())
        self.assertIn("requires --confirm-full", err.getvalue())


if __name__ == "__main__":
    unittest.main()
