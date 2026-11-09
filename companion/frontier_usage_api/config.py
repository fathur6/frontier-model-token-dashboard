"""Configuration loading and validation.

Secure defaults: loopback-only, LAN disabled, no TLS requirement on loopback,
and the token stored only as a SHA-256 digest. Anything that widens exposure
requires explicit configuration and fails closed.
"""

from __future__ import annotations

import ipaddress
import json
import os
import stat
from dataclasses import dataclass, field
from typing import Any, Dict, Optional, Tuple

from .icloud import DEFAULT_ICLOUD_DIR, DEFAULT_ICLOUD_FILE
from .token import is_sha256_hex

DEFAULT_CONFIG_PATH = "~/.config/frontier-usage-api/config.json"
DEFAULT_CACHE_PATH = "~/Library/Application Support/OpencodeWidgetApp/widget-data.json"
DEFAULT_PORT = 8787
DEFAULT_STALE_AFTER_SECONDS = 1800
DEFAULT_MAX_CACHE_BYTES = 8 * 1024 * 1024
DEFAULT_MAX_THREADS = 8
CONFIG_KEYS = {
    "schemaVersion",
    "bindAddress",
    "port",
    "allowLan",
    "allowedClients",
    "tokenSha256",
    "cachePath",
    "staleAfterSeconds",
    "maxCacheBytes",
    "icloudSnapshotPath",
    "tls",
}
TLS_KEYS = {"certFile", "keyFile"}


class ConfigError(Exception):
    """Raised for malformed or unsafe configuration."""


@dataclass(frozen=True)
class TlsConfig:
    cert_file: str
    key_file: str


@dataclass(frozen=True)
class Config:
    bind_address: str
    port: int
    allow_lan: bool
    allowed_clients: Tuple[str, ...]
    token_sha256: str
    cache_path: str
    stale_after_seconds: int
    max_cache_bytes: int
    icloud_snapshot_path: str = ""
    tls: Optional[TlsConfig] = None
    source_path: Optional[str] = field(default=None, compare=False)


def _expand(path: str) -> str:
    return os.path.abspath(os.path.expanduser(path))


def _require_owner_only(path: str, label: str) -> None:
    try:
        info = os.stat(path)
    except OSError:
        raise ConfigError("%s is missing or unreadable" % label)
    if not stat.S_ISREG(info.st_mode):
        raise ConfigError("%s must be a regular file" % label)
    if info.st_mode & 0o077:
        raise ConfigError("%s must be owner-only (chmod 600)" % label)


def _is_loopback(address: ipaddress._BaseAddress) -> bool:
    return address.is_loopback


def _is_local_scope(address: ipaddress._BaseAddress) -> bool:
    if address.version == 4:
        return address.is_private or address.is_link_local
    return address.is_private or address.is_link_local or address.is_loopback


def _parse_ip(value: Any, label: str) -> ipaddress._BaseAddress:
    if not isinstance(value, str):
        raise ConfigError("%s must be an IP address string" % label)
    try:
        return ipaddress.ip_address(value.strip())
    except ValueError:
        raise ConfigError("%s must be a literal IP address (no hostnames)" % label)


def load_config(path: str = DEFAULT_CONFIG_PATH) -> Config:
    resolved = _expand(path)
    try:
        info = os.stat(resolved)
    except OSError:
        raise ConfigError("configuration file not found: %s" % resolved)
    if not stat.S_ISREG(info.st_mode):
        raise ConfigError("configuration path must be a regular file")
    if info.st_mode & 0o077:
        raise ConfigError("configuration file must be owner-only (chmod 600)")
    try:
        with open(resolved, "r", encoding="utf-8") as handle:
            raw = json.load(handle)
    except (OSError, ValueError):
        # Never echo parser output: it can quote file content.
        raise ConfigError("configuration file is not valid JSON")
    config = validate_config(raw)
    return Config(
        bind_address=config.bind_address,
        port=config.port,
        allow_lan=config.allow_lan,
        allowed_clients=config.allowed_clients,
        token_sha256=config.token_sha256,
        cache_path=config.cache_path,
        stale_after_seconds=config.stale_after_seconds,
        max_cache_bytes=config.max_cache_bytes,
        icloud_snapshot_path=config.icloud_snapshot_path,
        tls=config.tls,
        source_path=resolved,
    )


def validate_config(raw: Dict[str, Any]) -> Config:
    if not isinstance(raw, dict):
        raise ConfigError("configuration must be a JSON object")
    unknown = set(raw) - CONFIG_KEYS
    if unknown:
        raise ConfigError("unknown configuration keys: %s" % ", ".join(sorted(unknown)))

    if raw.get("schemaVersion", 1) != 1:
        raise ConfigError("unsupported configuration schemaVersion")

    bind_raw = raw.get("bindAddress", "127.0.0.1")
    bind = _parse_ip(bind_raw, "bindAddress")
    if bind.is_unspecified:
        raise ConfigError("bindAddress must be a specific address, not all interfaces")
    if bind.is_multicast:
        raise ConfigError("bindAddress cannot be a multicast address")

    allow_lan = raw.get("allowLan", False)
    if not isinstance(allow_lan, bool):
        raise ConfigError("allowLan must be a boolean")

    if not _is_loopback(bind):
        if not allow_lan:
            raise ConfigError(
                "LAN exposure requires \"allowLan\": true; default is loopback-only"
            )
        if not _is_local_scope(bind):
            raise ConfigError(
                "bindAddress must be a private or link-local address on this Mac"
            )

    port = raw.get("port", DEFAULT_PORT)
    if isinstance(port, bool) or not isinstance(port, int) or not (1024 <= port <= 65535):
        raise ConfigError("port must be an integer between 1024 and 65535")

    clients_raw = raw.get("allowedClients", [])
    if not isinstance(clients_raw, list):
        raise ConfigError("allowedClients must be a list of IP addresses")
    clients = []
    for entry in clients_raw:
        address = _parse_ip(entry, "allowedClients entry")
        if address.is_unspecified or address.is_multicast:
            raise ConfigError("allowedClients entries must be concrete client addresses")
        text = str(address)
        if text not in clients:
            clients.append(text)
    if not _is_loopback(bind) and not clients:
        raise ConfigError(
            "LAN exposure requires at least one pinned address in allowedClients"
        )

    token_sha256 = raw.get("tokenSha256", "")
    if not is_sha256_hex(token_sha256):
        raise ConfigError(
            "tokenSha256 must be the lowercase SHA-256 hex digest of the widget token"
        )

    cache_path = raw.get("cachePath", DEFAULT_CACHE_PATH)
    if not isinstance(cache_path, str) or not cache_path.strip():
        raise ConfigError("cachePath must be a path string")
    cache_path = _expand(cache_path)
    if not os.path.isabs(cache_path):
        raise ConfigError("cachePath must be absolute after expansion")

    stale_after = raw.get("staleAfterSeconds", DEFAULT_STALE_AFTER_SECONDS)
    if isinstance(stale_after, bool) or not isinstance(stale_after, int):
        raise ConfigError("staleAfterSeconds must be an integer")
    if not (60 <= stale_after <= 86_400):
        raise ConfigError("staleAfterSeconds must be between 60 and 86400")

    max_cache = raw.get("maxCacheBytes", DEFAULT_MAX_CACHE_BYTES)
    if isinstance(max_cache, bool) or not isinstance(max_cache, int):
        raise ConfigError("maxCacheBytes must be an integer")
    if not (1024 <= max_cache <= 64 * 1024 * 1024):
        raise ConfigError("maxCacheBytes must be between 1024 and 67108864")

    snapshot_path = raw.get(
        "icloudSnapshotPath",
        os.path.join(DEFAULT_ICLOUD_DIR, DEFAULT_ICLOUD_FILE),
    )
    if not isinstance(snapshot_path, str) or not snapshot_path.strip():
        raise ConfigError("icloudSnapshotPath must be a path string")
    snapshot_path = _expand(snapshot_path)

    tls_raw = raw.get("tls")
    tls: Optional[TlsConfig] = None
    if tls_raw is not None:
        if not isinstance(tls_raw, dict):
            raise ConfigError("tls must be an object with certFile and keyFile")
        unknown_tls = set(tls_raw) - TLS_KEYS
        if unknown_tls:
            raise ConfigError(
                "unknown tls keys: %s" % ", ".join(sorted(unknown_tls))
            )
        cert = tls_raw.get("certFile")
        key = tls_raw.get("keyFile")
        if not isinstance(cert, str) or not isinstance(key, str):
            raise ConfigError("tls.certFile and tls.keyFile must be path strings")
        cert = _expand(cert)
        key = _expand(key)
        _require_owner_only(key, "TLS private key")
        if not os.path.isfile(cert):
            raise ConfigError("TLS certificate file is missing")
        tls = TlsConfig(cert_file=cert, key_file=key)

    if not _is_loopback(bind) and tls is None:
        raise ConfigError(
            "LAN exposure requires TLS; configure tls.certFile and tls.keyFile"
        )

    return Config(
        bind_address=str(bind),
        port=port,
        allow_lan=allow_lan,
        allowed_clients=tuple(clients),
        token_sha256=token_sha256,
        cache_path=cache_path,
        stale_after_seconds=stale_after,
        max_cache_bytes=max_cache,
        icloud_snapshot_path=snapshot_path,
        tls=tls,
    )


def base_document(bind_address: str = "127.0.0.1", port: int = DEFAULT_PORT) -> Dict[str, Any]:
    """A starter document written by `init`; no token secret is included."""
    return {
        "schemaVersion": 1,
        "bindAddress": bind_address,
        "port": port,
        "allowLan": False,
        "allowedClients": [],
        "tokenSha256": "",
        "cachePath": DEFAULT_CACHE_PATH,
        "staleAfterSeconds": DEFAULT_STALE_AFTER_SECONDS,
        "maxCacheBytes": DEFAULT_MAX_CACHE_BYTES,
    }


def write_private_json(document: Dict[str, Any], path: str) -> None:
    """Write JSON with owner-only permissions from the first byte."""
    resolved = _expand(path)
    directory = os.path.dirname(resolved)
    if directory:
        os.makedirs(directory, mode=0o700, exist_ok=True)
    payload = json.dumps(document, indent=2, sort_keys=False) + "\n"
    descriptor = os.open(
        resolved, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600
    )
    try:
        os.fchmod(descriptor, 0o600)
        with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
            descriptor = None
            handle.write(payload)
    finally:
        if descriptor is not None:
            os.close(descriptor)
    os.chmod(resolved, 0o600)
