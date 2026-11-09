"""Configuration validation, token handling and CLI file hygiene."""

from __future__ import annotations

import io
import json
import os
import stat
import unittest
from contextlib import redirect_stdout
from typing import Any, Dict

from frontier_usage_api.config import (
    ConfigError,
    DEFAULT_CACHE_PATH,
    base_document,
    load_config,
    validate_config,
    write_private_json,
)
from frontier_usage_api.token import (
    generate_token,
    hash_token,
    is_well_formed_token,
    token_matches,
)

from .support import generate_test_certificate, temporary_directory


class TokenTests(unittest.TestCase):
    def test_generated_token_has_256_bits(self) -> None:
        token = generate_token()
        self.assertEqual(len(token), 64)
        self.assertTrue(is_well_formed_token(token))
        self.assertNotEqual(token, generate_token())

    def test_hash_and_compare(self) -> None:
        token = generate_token()
        digest = hash_token(token)
        self.assertEqual(len(digest), 64)
        self.assertEqual(digest, digest.lower())
        self.assertTrue(token_matches(token, digest))
        self.assertFalse(token_matches(token + "x", digest))
        self.assertFalse(token_matches("", digest))
        self.assertFalse(token_matches(token, "not-a-digest"))
        self.assertFalse(token_matches(token, digest.upper()))

    def test_short_tokens_are_not_accepted_as_configuration(self) -> None:
        self.assertFalse(is_well_formed_token("short"))
        self.assertFalse(is_well_formed_token(""))


class DefaultConfigTests(unittest.TestCase):
    def test_secure_defaults(self) -> None:
        document = base_document()
        document["tokenSha256"] = hash_token(generate_token())
        config = validate_config(document)
        self.assertEqual(config.bind_address, "127.0.0.1")
        self.assertFalse(config.allow_lan)
        self.assertEqual(config.allowed_clients, ())
        self.assertIsNone(config.tls)
        self.assertEqual(config.cache_path, os.path.abspath(os.path.expanduser(DEFAULT_CACHE_PATH)))
        self.assertEqual(config.stale_after_seconds, 1800)

    def test_icloud_snapshot_path_defaults_and_accepts_an_override(self) -> None:
        document = base_document()
        document["tokenSha256"] = hash_token(generate_token())
        default = validate_config(document)
        self.assertTrue(
            default.icloud_snapshot_path.endswith("FrontierUsage-usage.json")
        )
        document["icloudSnapshotPath"] = "~/custom-snapshot.json"
        override = validate_config(document)
        self.assertEqual(
            override.icloud_snapshot_path,
            os.path.abspath(os.path.expanduser("~/custom-snapshot.json")),
        )

    def test_unspecified_bind_is_rejected(self) -> None:
        document = base_document(bind_address="0.0.0.0")
        document["tokenSha256"] = hash_token(generate_token())
        with self.assertRaises(ConfigError):
            validate_config(document)

    def test_bind_must_be_an_ip_literal(self) -> None:
        document = base_document(bind_address="macbook.local")
        document["tokenSha256"] = hash_token(generate_token())
        with self.assertRaises(ConfigError):
            validate_config(document)


class LanConfigTests(unittest.TestCase):
    def setUp(self) -> None:
        self.directory = temporary_directory()
        self.cert, self.key = generate_test_certificate(self.directory)
        self.token = hash_token(generate_token())

    def document(self, **overrides: Any) -> Dict[str, Any]:
        document = base_document(bind_address="192.168.1.20")
        document["tokenSha256"] = self.token
        document.update(
            {
                "allowLan": True,
                "allowedClients": ["192.168.1.50"],
                "tls": {"certFile": self.cert, "keyFile": self.key},
            }
        )
        document.update(overrides)
        return document

    def test_valid_lan_configuration_is_accepted(self) -> None:
        config = validate_config(self.document())
        self.assertEqual(config.bind_address, "192.168.1.20")
        self.assertEqual(config.allowed_clients, ("192.168.1.50",))
        self.assertIsNotNone(config.tls)

    def test_lan_requires_explicit_opt_in(self) -> None:
        document = self.document()
        document["allowLan"] = False
        with self.assertRaises(ConfigError):
            validate_config(document)

    def test_lan_requires_pinned_clients(self) -> None:
        document = self.document()
        document["allowedClients"] = []
        with self.assertRaises(ConfigError):
            validate_config(document)

    def test_lan_requires_tls(self) -> None:
        document = self.document()
        document.pop("tls")
        with self.assertRaises(ConfigError):
            validate_config(document)

    def test_public_bind_address_is_rejected(self) -> None:
        document = self.document()
        document["bindAddress"] = "8.8.8.8"
        with self.assertRaises(ConfigError):
            validate_config(document)

    def test_tls_private_key_must_be_owner_only(self) -> None:
        os.chmod(self.key, 0o644)
        with self.assertRaises(ConfigError):
            validate_config(self.document())

    def test_missing_certificate_is_rejected(self) -> None:
        document = self.document()
        document["tls"]["certFile"] = os.path.join(self.directory, "absent.pem")
        with self.assertRaises(ConfigError):
            validate_config(document)

    def test_unknown_keys_are_rejected(self) -> None:
        document = self.document()
        document["bindAdress"] = "192.168.1.21"
        with self.assertRaises(ConfigError):
            validate_config(document)

    def test_port_and_staleness_bounds(self) -> None:
        for overrides in (
            {"port": 80},
            {"port": 70000},
            {"port": True},
            {"staleAfterSeconds": 10},
            {"staleAfterSeconds": 90000},
            {"maxCacheBytes": 10},
        ):
            with self.subTest(overrides=overrides):
                with self.assertRaises(ConfigError):
                    validate_config(self.document(**overrides))


class ConfigFileTests(unittest.TestCase):
    def setUp(self) -> None:
        self.directory = temporary_directory()
        self.path = os.path.join(self.directory, "config.json")

    def write(self, mode: int = 0o600, **updates: Any) -> None:
        document = base_document()
        document["tokenSha256"] = hash_token(generate_token())
        document.update(updates)
        with open(self.path, "w", encoding="utf-8") as handle:
            json.dump(document, handle)
        os.chmod(self.path, mode)

    def test_owner_only_config_loads(self) -> None:
        self.write()
        config = load_config(self.path)
        self.assertEqual(config.source_path, os.path.abspath(self.path))

    def test_world_readable_config_is_rejected(self) -> None:
        self.write(mode=0o644)
        with self.assertRaises(ConfigError):
            load_config(self.path)

    def test_group_readable_config_is_rejected(self) -> None:
        self.write(mode=0o640)
        with self.assertRaises(ConfigError):
            load_config(self.path)

    def test_malformed_json_error_does_not_echo_content(self) -> None:
        with open(self.path, "w", encoding="utf-8") as handle:
            handle.write('{"secret": "sk-do-not-echo"')
        os.chmod(self.path, 0o600)
        with self.assertRaises(ConfigError) as caught:
            load_config(self.path)
        self.assertNotIn("sk-do-not-echo", str(caught.exception))

    def test_write_private_json_creates_owner_only_file(self) -> None:
        write_private_json({"schemaVersion": 1}, self.path)
        mode = stat.S_IMODE(os.stat(self.path).st_mode)
        self.assertEqual(mode, 0o600)


class CliLifecycleTests(unittest.TestCase):
    def setUp(self) -> None:
        self.directory = temporary_directory()
        self.path = os.path.join(self.directory, "nested", "config.json")

    def run_cli(self, argv: list) -> str:
        from frontier_usage_api.__main__ import main

        buffer = io.StringIO()
        with redirect_stdout(buffer):
            code = main(argv)
        self.assertEqual(code, 0)
        return buffer.getvalue()

    def test_init_stores_only_the_hash_and_never_the_token(self) -> None:
        output = self.run_cli(["init", "--config", self.path])
        self.assertEqual(stat.S_IMODE(os.stat(self.path).st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(os.stat(os.path.dirname(self.path)).st_mode), 0o700)
        with open(self.path, encoding="utf-8") as handle:
            document = json.load(handle)
        token_line = output.splitlines()
        token = None
        for index, line in enumerate(token_line):
            if line.startswith("Widget token"):
                token = token_line[index + 1].strip()
                break
        self.assertIsNotNone(token)
        self.assertEqual(len(token), 64)
        self.assertEqual(document["tokenSha256"], hash_token(token))
        with open(self.path, encoding="utf-8") as handle:
            raw = handle.read()
        self.assertNotIn(token, raw)
        self.assertEqual(load_config(self.path).bind_address, "127.0.0.1")

    def test_init_refuses_to_overwrite(self) -> None:
        self.run_cli(["init", "--config", self.path])
        from frontier_usage_api.__main__ import main

        import io as io_module
        from contextlib import redirect_stderr

        with redirect_stderr(io_module.StringIO()):
            self.assertEqual(main(["init", "--config", self.path]), 2)

    def test_rotate_token_invalidates_the_old_one(self) -> None:
        first = self.run_cli(["init", "--config", self.path])
        old_token = None
        lines = first.splitlines()
        for index, line in enumerate(lines):
            if line.startswith("Widget token"):
                old_token = lines[index + 1].strip()
        rotated = self.run_cli(["rotate-token", "--config", self.path])
        new_token = None
        lines = rotated.splitlines()
        for index, line in enumerate(lines):
            if line.startswith("Widget token"):
                new_token = lines[index + 1].strip()
        config = load_config(self.path)
        self.assertFalse(token_matches(old_token, config.token_sha256))
        self.assertTrue(token_matches(new_token, config.token_sha256))
        with open(self.path, encoding="utf-8") as handle:
            self.assertNotIn(new_token, handle.read())


if __name__ == "__main__":
    unittest.main()
