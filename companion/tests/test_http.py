"""Live HTTP policy tests over loopback (no provider access, no dashboard)."""

from __future__ import annotations

import http.client
import json
import os
import threading
import unittest
from datetime import datetime, timedelta, timezone

from frontier_usage_api.config import Config
from frontier_usage_api.server import ClientPolicy, UsageApplication, UsageHTTPServer
from frontier_usage_api.token import generate_token, hash_token

from .support import NOW, iso, make_config, sample_cache, temporary_directory, write_cache

TOKEN = generate_token()
AUTH = {"Authorization": "Bearer " + TOKEN}


class ServerFixture(unittest.TestCase):
    allow_loopback_clients = True

    def setUp(self) -> None:
        self.directory = temporary_directory()
        self.cache_path = os.path.join(self.directory, "widget-data.json")
        write_cache(self.cache_path, sample_cache())
        self.config: Config = make_config(
            self.directory,
            cache_path=self.cache_path,
            token_sha256=hash_token(TOKEN),
        )
        self.application = UsageApplication(
            self.config,
            allow_loopback_clients=self.allow_loopback_clients,
            clock=lambda: NOW,
        )
        self.server = UsageHTTPServer(("127.0.0.1", 0), self.application)
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": 0.05})
        self.thread.daemon = True
        self.thread.start()

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=5)

    def request(self, method="GET", path="/v1/usage", headers=None, body=None):
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        connection.request(method, path, body=body, headers=headers or {})
        response = connection.getresponse()
        payload = response.read()
        status = response.status
        response_headers = dict(response.getheaders())
        connection.close()
        return status, response_headers, payload

    def raw_request(self, lines, body=b""):
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        connection.putrequest("GET", "/v1/usage")
        for name, value in lines:
            connection.putheader(name, value)
        connection.endheaders()
        if body:
            connection.send(body)
        response = connection.getresponse()
        payload = response.read()
        status = response.status
        headers = dict(response.getheaders())
        connection.close()
        return status, headers, payload


class AuthenticatedAccessTests(ServerFixture):
    def test_authenticated_request_returns_the_projection(self) -> None:
        status, headers, body = self.request(headers=AUTH)
        self.assertEqual(status, 200)
        self.assertIn("application/json", headers["Content-Type"])
        self.assertEqual(headers["Cache-Control"], "no-store")
        self.assertIsNone(headers.get("Access-Control-Allow-Origin"))
        self.assertNotIn("Python", headers.get("Server", ""))
        payload = json.loads(body)
        self.assertEqual(payload["schemaVersion"], 1)
        self.assertEqual(payload["cache"]["refreshedAt"], iso(NOW - timedelta(minutes=5)))
        self.assertEqual(payload["providers"]["minimax"]["creditUsd"], 4.25)
        self.assertEqual(payload["providers"]["openai"]["fiveHour"]["remainingPercent"], 88.0)
        self.assertEqual(payload["providers"]["openai"]["weekly"]["remainingPercent"], 42.5)
        self.assertIn("recentInputTokens", payload)
        self.assertEqual(payload["qualifications"]["providerFreshnessKnown"], False)

    def test_missing_authorization_is_rejected(self) -> None:
        status, headers, body = self.request()
        self.assertEqual(status, 401)
        self.assertEqual(headers["WWW-Authenticate"], 'Bearer realm="frontier-usage"')
        self.assertEqual(json.loads(body)["error"]["code"], "unauthorized")

    def test_incorrect_token_is_rejected(self) -> None:
        status, _, body = self.request(headers={"Authorization": "Bearer " + generate_token()})
        self.assertEqual(status, 401)
        self.assertNotIn(TOKEN, body.decode())

    def test_basic_scheme_is_rejected(self) -> None:
        status, _, _ = self.request(headers={"Authorization": "Basic " + TOKEN})
        self.assertEqual(status, 401)

    def test_token_without_scheme_is_rejected(self) -> None:
        status, _, _ = self.request(headers={"Authorization": TOKEN})
        self.assertEqual(status, 401)

    def test_duplicate_authorization_headers_are_rejected(self) -> None:
        status, _, body = self.raw_request(
            [("Authorization", "Bearer " + TOKEN), ("Authorization", "Bearer " + TOKEN)]
        )
        self.assertEqual(status, 401)
        self.assertEqual(json.loads(body)["error"]["code"], "unauthorized")

    def test_token_in_query_string_is_rejected(self) -> None:
        status, _, body = self.request(path="/v1/usage?token=" + TOKEN, headers=AUTH)
        self.assertEqual(status, 400)
        self.assertEqual(json.loads(body)["error"]["code"], "bad_request")

    def test_origin_header_is_rejected(self) -> None:
        headers = dict(AUTH)
        headers["Origin"] = "https://example.com"
        status, _, _ = self.request(headers=headers)
        self.assertEqual(status, 403)

    def test_referer_header_is_rejected(self) -> None:
        headers = dict(AUTH)
        headers["Referer"] = "https://example.com/"
        status, _, _ = self.request(headers=headers)
        self.assertEqual(status, 403)


class RoutingTests(ServerFixture):
    def test_unknown_path_is_404(self) -> None:
        status, _, body = self.request(path="/v1/other", headers=AUTH)
        self.assertEqual(status, 404)
        self.assertEqual(json.loads(body)["error"]["code"], "not_found")

    def test_root_is_404(self) -> None:
        self.assertEqual(self.request(path="/", headers=AUTH)[0], 404)

    def test_path_traversal_is_404(self) -> None:
        for path in (
            "/v1/../v1/usage",
            "/v1/usage/../../etc/passwd",
            "/v1/%75sage",
            "/v1/usage/",
        ):
            with self.subTest(path=path):
                self.assertEqual(self.request(path=path, headers=AUTH)[0], 404)

    def test_unsupported_methods_are_405(self) -> None:
        for method in ("POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS", "TRACE"):
            with self.subTest(method=method):
                status, headers, _ = self.request(method=method, headers=AUTH)
                self.assertEqual(status, 405)
                self.assertEqual(headers.get("Allow"), "GET")

    def test_method_check_happens_before_authentication(self) -> None:
        status, headers, _ = self.request(method="POST")
        self.assertEqual(status, 405)
        self.assertEqual(headers.get("Allow"), "GET")

    def test_request_body_is_rejected(self) -> None:
        headers = dict(AUTH)
        headers["Content-Length"] = "5"
        status, _, body = self.request(headers=headers, body=b"hello")
        self.assertEqual(status, 400)
        self.assertEqual(json.loads(body)["error"]["code"], "bad_request")

    def test_negative_or_malformed_content_length_is_rejected(self) -> None:
        for value in ("-1", "abc"):
            with self.subTest(value=value):
                headers = dict(AUTH)
                headers["Content-Length"] = value
                status, _, _ = self.raw_request(list(headers.items()))
                self.assertEqual(status, 400)

    def test_transfer_encoding_is_rejected(self) -> None:
        headers = dict(AUTH)
        headers["Transfer-Encoding"] = "chunked"
        status, _, _ = self.request(headers=headers, body=b"0\r\n\r\n")
        self.assertEqual(status, 400)


class CacheFailureTests(ServerFixture):
    def test_missing_cache_is_503_and_leaks_nothing(self) -> None:
        os.remove(self.cache_path)
        status, _, body = self.request(headers=AUTH)
        self.assertEqual(status, 503)
        text = body.decode()
        self.assertEqual(json.loads(text)["error"]["code"], "cache_unavailable")
        self.assertNotIn(self.cache_path, text)
        self.assertNotIn("Traceback", text)
        self.assertNotIn("widget-data", text)

    def test_malformed_cache_is_503(self) -> None:
        write_cache(self.cache_path, "{not json")
        status, _, body = self.request(headers=AUTH)
        self.assertEqual(status, 503)
        self.assertEqual(json.loads(body)["error"]["code"], "cache_unavailable")

    def test_oversized_cache_is_503(self) -> None:
        self.config = make_config(
            self.directory,
            cache_path=self.cache_path,
            token_sha256=hash_token(TOKEN),
            max_cache_bytes=1024,
        )
        self.application.config = self.config
        with open(self.cache_path, "wb") as handle:
            handle.write(b"{" + b"0" * 4096 + b"}")
        status, _, _ = self.request(headers=AUTH)
        self.assertEqual(status, 503)

    def test_future_dated_cache_is_503(self) -> None:
        document = sample_cache()
        document["lastUpdated"] = iso(NOW + timedelta(hours=2))
        write_cache(self.cache_path, document)
        status, _, _ = self.request(headers=AUTH)
        self.assertEqual(status, 503)

    def test_cache_missing_last_updated_is_503(self) -> None:
        write_cache(self.cache_path, {"deepseek": {"balance": 1.0, "currency": "USD"}})
        self.assertEqual(self.request(headers=AUTH)[0], 503)

    def test_cache_path_is_a_directory_is_503(self) -> None:
        self.config = make_config(
            self.directory,
            cache_path=self.directory,
            token_sha256=hash_token(TOKEN),
        )
        self.application.config = self.config
        self.assertEqual(self.request(headers=AUTH)[0], 503)


class SandboxedClientTests(ServerFixture):
    allow_loopback_clients = False

    def test_loopback_is_rejected_when_not_trusted(self) -> None:
        status, _, body = self.request(headers=AUTH)
        self.assertEqual(status, 403)
        self.assertEqual(json.loads(body)["error"]["code"], "forbidden")


class ClientPolicyTests(unittest.TestCase):
    def test_pinned_client_is_allowed(self) -> None:
        policy = ClientPolicy(["192.168.1.50"])
        self.assertTrue(policy.allows("192.168.1.50"))
        self.assertFalse(policy.allows("192.168.1.51"))

    def test_loopback_is_allowed_by_default(self) -> None:
        policy = ClientPolicy([])
        self.assertTrue(policy.allows("127.0.0.1"))
        self.assertTrue(policy.allows("::1"))

    def test_ipv4_mapped_and_zoned_addresses_are_normalized(self) -> None:
        policy = ClientPolicy(["192.168.1.50"])
        self.assertTrue(policy.allows("::ffff:192.168.1.50"))
        self.assertFalse(policy.allows("fe80::1%en0"))

    def test_garbage_addresses_are_rejected(self) -> None:
        policy = ClientPolicy(["192.168.1.50"])
        self.assertFalse(policy.allows(""))
        self.assertFalse(policy.allows("not-an-ip"))
        self.assertFalse(policy.allows("999.1.1.1"))

    def test_unpinned_private_address_is_rejected(self) -> None:
        policy = ClientPolicy(["192.168.1.50"])
        self.assertFalse(policy.allows("192.168.1.99"))


class DefaultClockTests(unittest.TestCase):
    """Regression: a naive local clock must not shift freshness by the UTC offset."""

    def test_default_clock_is_real_utc(self) -> None:
        directory = temporary_directory()
        application = UsageApplication(
            make_config(directory, token_sha256=hash_token(TOKEN))
        )
        now = application._now()
        self.assertIsNotNone(now.tzinfo)
        self.assertLess(
            abs((now - datetime.now(timezone.utc)).total_seconds()), 30
        )

    def test_fresh_cache_is_not_stale_when_the_server_uses_local_time(self) -> None:
        directory = temporary_directory()
        cache_path = os.path.join(directory, "widget-data.json")
        refreshed = datetime.now(timezone.utc) - timedelta(minutes=5)
        write_cache(cache_path, sample_cache(refreshed_at=refreshed))
        config = make_config(
            directory,
            cache_path=cache_path,
            token_sha256=hash_token(TOKEN),
        )
        application = UsageApplication(config)
        server = UsageHTTPServer(("127.0.0.1", 0), application)
        port = server.server_address[1]
        thread = threading.Thread(
            target=server.serve_forever, kwargs={"poll_interval": 0.05}
        )
        thread.daemon = True
        thread.start()
        try:
            connection = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
            connection.request(
                "GET", "/v1/usage", headers={"Authorization": "Bearer " + TOKEN}
            )
            response = connection.getresponse()
            payload = json.loads(response.read())
            connection.close()
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=5)
        self.assertEqual(response.status, 200)
        self.assertLessEqual(payload["cache"]["ageSeconds"], 900)
        self.assertFalse(payload["cache"]["stale"])


if __name__ == "__main__":
    unittest.main()
