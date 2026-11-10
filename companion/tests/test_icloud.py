"""Hourly iCloud snapshot exporter tests."""

from __future__ import annotations

import io
import json
import os
import stat
import unittest
from contextlib import redirect_stderr, redirect_stdout
from datetime import timedelta

from frontier_usage_api.icloud import export_snapshot, write_atomically
from frontier_usage_api.projection import CacheInvalid, CacheUnavailable

from .support import NOW, SECRET_MARKER, iso, sample_cache, temporary_directory, write_cache


class ExportTests(unittest.TestCase):
    def setUp(self) -> None:
        self.directory = temporary_directory()
        self.cache_path = os.path.join(self.directory, "widget-data.json")
        self.snapshot_path = os.path.join(self.directory, "FrontierUsage-usage.json")

    def export(self):
        return export_snapshot(
            self.cache_path,
            self.snapshot_path,
            stale_after_seconds=1800,
            max_cache_bytes=8 * 1024 * 1024,
            now=NOW,
        )

    def test_writes_a_sanitized_snapshot(self) -> None:
        write_cache(self.cache_path, sample_cache())
        payload = self.export()
        self.assertEqual(payload["schemaVersion"], 1)
        self.assertTrue(os.path.exists(self.snapshot_path))
        raw = open(self.snapshot_path, encoding="utf-8").read()
        self.assertNotIn(SECRET_MARKER, raw)
        self.assertNotIn("someone@example.com", raw)
        self.assertNotIn("/Users/someone", raw)
        self.assertNotIn("apiKey", raw)
        self.assertEqual(stat.S_IMODE(os.stat(self.snapshot_path).st_mode), 0o600)
        parsed = json.loads(raw)
        self.assertEqual(parsed["providers"]["minimax"]["creditUsd"], 4.25)
        self.assertEqual(parsed["providers"]["openai"]["fiveHour"]["remainingPercent"], 88.0)

    def test_missing_cache_leaves_the_previous_snapshot_untouched(self) -> None:
        with open(self.snapshot_path, "w", encoding="utf-8") as handle:
            handle.write('{"previous":true}')
        with self.assertRaises(CacheUnavailable):
            self.export()
        self.assertEqual(
            open(self.snapshot_path, encoding="utf-8").read(), '{"previous":true}'
        )

    def test_future_dated_cache_is_rejected(self) -> None:
        document = sample_cache()
        document["lastUpdated"] = iso(NOW + timedelta(hours=2))
        write_cache(self.cache_path, document)
        with self.assertRaises(CacheInvalid):
            self.export()
        self.assertFalse(os.path.exists(self.snapshot_path))

    def test_snapshot_replaces_atomically(self) -> None:
        write_cache(self.cache_path, sample_cache())
        self.export()
        first = open(self.snapshot_path, "rb").read()
        write_cache(self.cache_path, sample_cache(minimax_credit=9.75))
        self.export()
        second = open(self.snapshot_path, "rb").read()
        self.assertNotEqual(first, second)
        self.assertFalse(os.path.exists(self.snapshot_path + ".tmp"))
        self.assertEqual(json.loads(second)["providers"]["minimax"]["creditUsd"], 9.75)


class SnapshotCliTests(unittest.TestCase):
    def test_snapshot_once_writes_the_configured_path(self) -> None:
        directory = temporary_directory()
        cache_path = os.path.join(directory, "widget-data.json")
        snapshot_path = os.path.join(directory, "snapshot.json")
        config_path = os.path.join(directory, "config.json")
        write_cache(cache_path, sample_cache())

        from frontier_usage_api.config import write_private_json
        from frontier_usage_api.token import generate_token, hash_token

        write_private_json(
            {
                "schemaVersion": 1,
                "bindAddress": "127.0.0.1",
                "port": 8787,
                "allowLan": False,
                "allowedClients": [],
                "tokenSha256": hash_token(generate_token()),
                "cachePath": cache_path,
                "icloudSnapshotPath": snapshot_path,
                "staleAfterSeconds": 1800,
                "maxCacheBytes": 8 * 1024 * 1024,
            },
            config_path,
        )

        from frontier_usage_api.__main__ import main

        with redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
            code = main(["snapshot", "--once", "--config", config_path])
        self.assertEqual(code, 0)
        payload = json.load(open(snapshot_path, encoding="utf-8"))
        self.assertEqual(payload["schemaVersion"], 1)
        self.assertEqual(payload["providers"]["minimax"]["creditUsd"], 4.25)
        self.assertEqual(stat.S_IMODE(os.stat(snapshot_path).st_mode), 0o600)


class AtomicWriteTests(unittest.TestCase):
    def test_creates_owner_only_file_and_parent(self) -> None:
        directory = temporary_directory()
        target = os.path.join(directory, "nested", "snapshot.json")
        write_atomically(target, b'{"ok":true}')
        self.assertEqual(stat.S_IMODE(os.stat(target).st_mode), 0o600)
        self.assertEqual(open(target, "rb").read(), b'{"ok":true}')


if __name__ == "__main__":
    unittest.main()
