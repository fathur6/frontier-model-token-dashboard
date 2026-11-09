"""Authenticated read-only HTTP(S) endpoint and request policy.

Request handling is split from the socket handler so the policy can be tested
without opening a port. The public surface is exactly one path and one method.
"""

from __future__ import annotations

import ipaddress
import json
import logging
import socket
import ssl
import threading
from dataclasses import dataclass, field
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer
from socketserver import ThreadingMixIn
from typing import Any, Dict, Iterable, List, Optional, Tuple

from .config import Config, TlsConfig
from .projection import (
    CacheInvalid,
    CacheUnavailable,
    build_usage_payload,
    load_cache_document,
)
from .token import token_matches

LOGGER = logging.getLogger("frontier_usage_api")

API_PATH = "/v1/usage"
MAX_BODY_BYTES = 0
MAX_THREADS = 8
SOCKET_TIMEOUT_SECONDS = 10
ACCEPT_TIMEOUT_SECONDS = 5

JSON_TYPE = "application/json; charset=utf-8"
SECURITY_HEADERS = (
    ("Cache-Control", "no-store"),
    ("Pragma", "no-cache"),
    ("X-Content-Type-Options", "nosniff"),
    ("Referrer-Policy", "no-referrer"),
    ("Content-Security-Policy", "default-src 'none'; frame-ancestors 'none'"),
)


@dataclass(frozen=True)
class Response:
    status: int
    body: bytes
    headers: Tuple[Tuple[str, str], ...] = field(default=())

    @property
    def json(self) -> Dict[str, Any]:
        return json.loads(self.body.decode("utf-8"))


def _error_response(status: int, code: str, extra_headers: Iterable[Tuple[str, str]] = ()) -> Response:
    body = json.dumps({"error": {"code": code}}, separators=(",", ":")).encode("utf-8")
    headers: List[Tuple[str, str]] = [("Content-Type", JSON_TYPE)]
    headers.extend(SECURITY_HEADERS)
    headers.extend(extra_headers)
    return Response(status=status, body=body, headers=tuple(headers))


class ClientPolicy:
    """Loopback is trusted by default; every other address must be pinned."""

    def __init__(self, allowed_clients: Iterable[str], allow_loopback: bool = True) -> None:
        self._allowed = set()
        for entry in allowed_clients:
            try:
                self._allowed.add(ipaddress.ip_address(entry))
            except ValueError:
                continue
        self._allow_loopback = allow_loopback

    @staticmethod
    def _normalize(text: str) -> Optional[ipaddress._BaseAddress]:
        if not isinstance(text, str):
            return None
        candidate = text.split("%", 1)[0].strip()
        if not candidate:
            return None
        try:
            address = ipaddress.ip_address(candidate)
        except ValueError:
            return None
        if address.version == 6 and address.ipv4_mapped is not None:
            return address.ipv4_mapped
        return address

    def allows(self, client_ip: str) -> bool:
        address = self._normalize(client_ip)
        if address is None:
            return False
        if address.is_loopback:
            return self._allow_loopback
        return address in self._allowed


class UsageApplication:
    def __init__(
        self,
        config: Config,
        *,
        allow_loopback_clients: bool = True,
        clock=lambda: datetime.now(timezone.utc),
    ) -> None:
        self.config = config
        self.clock = clock
        self.client_policy = ClientPolicy(
            config.allowed_clients, allow_loopback=allow_loopback_clients
        )

    def _now(self) -> datetime:
        current = self.clock()
        if current.tzinfo is None:
            # A naive clock is local time (the default before this guard);
            # converting avoids marking fresh data stale by the UTC offset.
            return current.astimezone(timezone.utc)
        return current.astimezone(timezone.utc)

    def respond(
        self,
        method: str,
        target: str,
        header_items: Iterable[Tuple[str, str]],
        client_ip: str,
    ) -> Response:
        headers = list(header_items)

        if not self.client_policy.allows(client_ip):
            LOGGER.info("rejected client outside allowlist")
            return _error_response(403, "forbidden")

        lowered = [(name.lower(), value) for name, value in headers]
        if any(name in ("origin", "referer") for name, _ in lowered):
            # No browser or cross-origin caller has a legitimate reason to use
            # this private endpoint, and no CORS headers are ever sent.
            return _error_response(403, "forbidden")

        if method != "GET":
            return _error_response(
                405, "method_not_allowed", extra_headers=(("Allow", "GET"),)
            )

        if target != API_PATH:
            if target.split("?", 1)[0] == API_PATH:
                return _error_response(400, "bad_request")
            return _error_response(404, "not_found")

        for name, value in lowered:
            if name == "content-length":
                try:
                    length = int(value.strip())
                except (TypeError, ValueError):
                    return _error_response(400, "bad_request")
                if length < 0 or length > MAX_BODY_BYTES:
                    return _error_response(400, "bad_request")
            if name == "transfer-encoding":
                return _error_response(400, "bad_request")

        if not self._authorized(lowered):
            return _error_response(
                401,
                "unauthorized",
                extra_headers=(('WWW-Authenticate', 'Bearer realm="frontier-usage"'),),
            )

        try:
            document = load_cache_document(
                self.config.cache_path, self.config.max_cache_bytes
            )
            payload = build_usage_payload(
                document,
                generated_at=self._now(),
                stale_after_seconds=self.config.stale_after_seconds,
            )
        except CacheUnavailable:
            LOGGER.warning("cache unavailable")
            return _error_response(503, "cache_unavailable")
        except CacheInvalid:
            LOGGER.warning("cache invalid")
            return _error_response(503, "cache_unavailable")
        except Exception as error:  # noqa: BLE001 - never leak internals
            LOGGER.warning("projection failed: %s", type(error).__name__)
            return _error_response(500, "internal")

        body = json.dumps(
            payload, separators=(",", ":"), ensure_ascii=False, allow_nan=False
        ).encode("utf-8")
        response_headers: List[Tuple[str, str]] = [
            ("Content-Type", JSON_TYPE),
            ("X-Frontier-Schema", str(payload["schemaVersion"])),
        ]
        response_headers.extend(SECURITY_HEADERS)
        return Response(status=200, body=body, headers=tuple(response_headers))

    def _authorized(self, lowered: List[Tuple[str, str]]) -> bool:
        values = [value for name, value in lowered if name == "authorization"]
        if len(values) != 1:
            return False
        scheme, separator, token = values[0].partition(" ")
        if not separator or scheme.lower() != "bearer":
            return False
        token = token.strip()
        if not token or " " in token:
            return False
        return token_matches(token, self.config.token_sha256)


class UsageRequestHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "frontier-usage"
    sys_version = ""
    timeout = SOCKET_TIMEOUT_SECONDS

    def version_string(self) -> str:  # no Python version disclosure
        return self.server_version

    def log_message(self, fmt: str, *args: Any) -> None:  # noqa: A003
        # Never let the stock handler write raw request lines or headers.
        LOGGER.debug("http handler event")

    def log_request(self, code: Any = "-", size: Any = "-") -> None:
        return

    def __getattr__(self, name: str):
        if name.startswith("do_"):
            return self._method_not_allowed
        raise AttributeError(name)

    def do_GET(self) -> None:  # noqa: N802
        self._dispatch()

    def _method_not_allowed(self) -> None:
        self._dispatch()

    def _dispatch(self) -> None:
        try:
            response = self.server.application.respond(
                self.command,
                self.path,
                list(self.headers.items()),
                self.client_address[0],
            )
        except Exception as error:  # noqa: BLE001 - defensive boundary
            LOGGER.warning("request failure: %s", type(error).__name__)
            response = _error_response(500, "internal")

        if self.path == API_PATH:
            logged_path = API_PATH
        else:
            logged_path = "<other>"
        LOGGER.info(
            "%s %s -> %d client=%s",
            self.command,
            logged_path,
            response.status,
            self.client_address[0],
        )

        try:
            self.send_response(response.status)
            for name, value in response.headers:
                self.send_header(name, value)
            self.send_header("Content-Length", str(len(response.body)))
            self.send_header("Connection", "close")
            self.end_headers()
            if response.body and self.command != "HEAD":
                self.wfile.write(response.body)
        except (BrokenPipeError, ConnectionResetError, socket.timeout):
            LOGGER.debug("client disconnected early")
        finally:
            self.close_connection = True


class UsageHTTPServer(ThreadingMixIn, HTTPServer):
    daemon_threads = True
    allow_reuse_address = True
    request_queue_size = 8

    def __init__(
        self,
        server_address: Tuple[str, int],
        application: UsageApplication,
        tls_context: Optional[ssl.SSLContext] = None,
    ) -> None:
        host = server_address[0]
        self.address_family = socket.AF_INET6 if ":" in host else socket.AF_INET
        self.application = application
        self._slots = threading.BoundedSemaphore(MAX_THREADS)
        super().__init__(server_address, UsageRequestHandler)
        self.socket.settimeout(ACCEPT_TIMEOUT_SECONDS)
        if tls_context is not None:
            self.socket = tls_context.wrap_socket(self.socket, server_side=True)

    def process_request(self, request, client_address) -> None:  # type: ignore[no-untyped-def]
        if not self._slots.acquire(timeout=2.0):
            LOGGER.warning("connection limit reached")
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except BaseException:
            self._slots.release()
            raise

    def process_request_thread(self, request, client_address) -> None:  # type: ignore[no-untyped-def]
        try:
            super().process_request_thread(request, client_address)
        finally:
            self._slots.release()


def build_tls_context(tls: TlsConfig) -> ssl.SSLContext:
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.options |= ssl.OP_NO_COMPRESSION
    context.load_cert_chain(certfile=tls.cert_file, keyfile=tls.key_file)
    return context


def create_server(config: Config) -> UsageHTTPServer:
    application = UsageApplication(config)
    tls_context = build_tls_context(config.tls) if config.tls else None
    return UsageHTTPServer(
        (config.bind_address, config.port), application, tls_context=tls_context
    )
