"""Real TLS handshake with a throwaway self-signed certificate."""

from __future__ import annotations

import http.client
import json
import os
import ssl
import threading
import unittest

from frontier_usage_api.config import ConfigError, load_config, validate_config
from frontier_usage_api.server import (
    UsageApplication,
    UsageHTTPServer,
    build_tls_context,
)
from frontier_usage_api.token import generate_token, hash_token

from .support import (
    NOW,
    generate_test_certificate,
    make_config,
    sample_cache,
    temporary_directory,
    write_cache,
)

TOKEN = generate_token()


class TlsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.directory = temporary_directory()
        cls.cert, cls.key = generate_test_certificate(cls.directory)
        cls.cache_path = os.path.join(cls.directory, "widget-data.json")
        write_cache(cls.cache_path, sample_cache())
        cls.config = make_config(
            cls.directory,
            cache_path=cls.cache_path,
            token_sha256=hash_token(TOKEN),
            tls={"certFile": cls.cert, "keyFile": cls.key},
        )
        application = UsageApplication(cls.config, clock=lambda: NOW)
        cls.server = UsageHTTPServer(
            ("127.0.0.1", 0), application, tls_context=build_tls_context(cls.config.tls)
        )
        cls.port = cls.server.server_address[1]
        cls.thread = threading.Thread(
            target=cls.server.serve_forever, kwargs={"poll_interval": 0.05}
        )
        cls.thread.daemon = True
        cls.thread.start()

    @classmethod
    def tearDownClass(cls) -> None:
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join(timeout=5)

    def connection(self, context):
        return http.client.HTTPSConnection(
            "127.0.0.1", self.port, timeout=5, context=context
        )

    def test_https_request_with_verified_certificate(self) -> None:
        context = ssl.create_default_context(cafile=self.cert)
        self.assertTrue(context.check_hostname)
        self.assertEqual(context.verify_mode, ssl.CERT_REQUIRED)
        connection = self.connection(context)
        connection.request(
            "GET", "/v1/usage", headers={"Authorization": "Bearer " + TOKEN}
        )
        response = connection.getresponse()
        payload = json.loads(response.read())
        connection.close()
        self.assertEqual(response.status, 200)
        self.assertEqual(payload["schemaVersion"], 1)
        self.assertEqual(payload["cache"]["stale"], False)

    def test_https_request_without_trust_is_refused(self) -> None:
        context = ssl.create_default_context()
        connection = self.connection(context)
        with self.assertRaises(ssl.SSLError):
            try:
                connection.request(
                    "GET", "/v1/usage", headers={"Authorization": "Bearer " + TOKEN}
                )
                connection.getresponse().read()
            finally:
                connection.close()

    def test_missing_bearer_token_over_tls_is_401(self) -> None:
        context = ssl.create_default_context(cafile=self.cert)
        connection = self.connection(context)
        connection.request("GET", "/v1/usage")
        response = connection.getresponse()
        body = json.loads(response.read())
        connection.close()
        self.assertEqual(response.status, 401)
        self.assertEqual(body["error"]["code"], "unauthorized")

    def test_tls_context_requires_modern_protocol(self) -> None:
        context = build_tls_context(self.config.tls)
        self.assertEqual(context.minimum_version, ssl.TLSVersion.TLSv1_2)


class TlsConfigFileTests(unittest.TestCase):
    def test_config_file_round_trip_with_tls(self) -> None:
        directory = temporary_directory()
        cert, key = generate_test_certificate(directory)
        import json as json_module

        document = {
            "schemaVersion": 1,
            "bindAddress": "192.168.1.20",
            "port": 8787,
            "allowLan": True,
            "allowedClients": ["192.168.1.50"],
            "tokenSha256": hash_token(generate_token()),
            "cachePath": os.path.join(directory, "widget-data.json"),
            "staleAfterSeconds": 1800,
            "maxCacheBytes": 8 * 1024 * 1024,
            "tls": {"certFile": cert, "keyFile": key},
        }
        path = os.path.join(directory, "config.json")
        with open(path, "w", encoding="utf-8") as handle:
            json_module.dump(document, handle)
        os.chmod(path, 0o600)
        config = load_config(path)
        self.assertEqual(config.bind_address, "192.168.1.20")
        self.assertTrue(config.allow_lan)
        self.assertEqual(config.tls.key_file, os.path.abspath(key))

    def test_lan_tls_requirement_is_enforced_from_file(self) -> None:
        document = {
            "schemaVersion": 1,
            "bindAddress": "192.168.1.20",
            "allowLan": True,
            "allowedClients": ["192.168.1.50"],
            "tokenSha256": hash_token(generate_token()),
        }
        with self.assertRaises(ConfigError):
            validate_config(document)


if __name__ == "__main__":
    unittest.main()
