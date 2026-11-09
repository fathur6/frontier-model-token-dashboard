"""Shared fixtures for the companion tests. Synthetic data only."""

from __future__ import annotations

import json
import os
import subprocess
import tempfile
from datetime import datetime, timedelta, timezone
from typing import Any, Dict, Optional

import logging

from frontier_usage_api.config import Config, validate_config
from frontier_usage_api.token import generate_token, hash_token

logging.getLogger("frontier_usage_api").addHandler(logging.NullHandler())
logging.getLogger("frontier_usage_api").propagate = False

UTC = timezone.utc
NOW = datetime(2026, 11, 9, 12, 0, 0, tzinfo=UTC)
SECRET_MARKER = "sk-SECRET-MARKER"


def iso(value: datetime) -> str:
    return (
        value.astimezone(UTC)
        .replace(microsecond=0)
        .isoformat()
        .replace("+00:00", "Z")
    )


def hour_floor(value: datetime) -> datetime:
    epoch = int(value.timestamp())
    return datetime.fromtimestamp(epoch - (epoch % 3600), tz=UTC)


def window_buckets(document: Dict[str, Any]) -> list:
    """The 24 completed buckets the API aggregates, for test arithmetic."""
    from frontier_usage_api.projection import parse_timestamp

    refreshed = parse_timestamp(document["lastUpdated"])
    end = hour_floor(refreshed)
    start = end - timedelta(hours=24)
    selected = []
    for entry in document.get("hourlyUsage", []):
        hour = parse_timestamp(entry.get("hour"))
        if hour is None:
            continue
        if start <= hour < end:
            selected.append(entry)
    return selected


def sample_cache(
    refreshed_at: Optional[datetime] = None,
    *,
    buckets: int = 48,
    openai_tokens: int = 100,
    deepseek_tokens: int = 10,
    minimax_credit: Optional[float] = 4.25,
    minimax_balance: Optional[float] = 999.0,
    deepseek_balance: Optional[float] = 1.5,
    deepseek_currency: str = "USD",
    quota: Optional[Dict[str, Any]] = None,
    usage_history_warning: Optional[str] = None,
) -> Dict[str, Any]:
    refreshed_at = refreshed_at or (NOW - timedelta(minutes=5))
    end_hour = hour_floor(refreshed_at)
    hourly = []
    for index in range(buckets):
        hour = end_hour - timedelta(hours=buckets - 1 - index)
        hourly.append(
            {
                "hour": iso(hour),
                "openAIInputTokens": openai_tokens + index,
                "deepseekInputTokens": deepseek_tokens + index,
                # Deliberately huge smoothed values: the API must ignore them.
                "smoothedOpenAIInputTokens": 999_999_999.0,
                "smoothedDeepseekInputTokens": 999_999_999.0,
            }
        )
    document: Dict[str, Any] = {
        "lastUpdated": iso(refreshed_at),
        "deepseek": {"balance": deepseek_balance, "currency": deepseek_currency},
        "minimax": {"balance": minimax_balance, "currency": "USD"},
        "minimaxUsage": {"remainingPrompts": 800, "totalPrompts": 1000},
        "minimaxCredit": minimax_credit,
        "minimaxCreditFetched": iso(refreshed_at),
        "dailyUsage": [],
        "openAIQuota": quota
        if quota is not None
        else {
            "remainingPercent": 42.5,
            "resetDate": iso(NOW + timedelta(days=2)),
            "fiveHourRemainingPercent": 88.0,
            "fiveHourResetDate": iso(NOW + timedelta(hours=3)),
        },
        "hourlyUsage": hourly,
        "deepseekBalanceHistory": [],
        "openAIQuotaHistory": [],
        # Markers that must never reach the public payload.
        "apiKey": SECRET_MARKER,
        "email": "someone@example.com",
        "localPath": "/Users/someone/private",
    }
    if usage_history_warning is not None:
        document["usageHistoryWarning"] = usage_history_warning
    return document


def write_cache(path: str, document: Any) -> None:
    with open(path, "w", encoding="utf-8") as handle:
        if isinstance(document, str):
            handle.write(document)
        else:
            json.dump(document, handle)


def make_config(directory: str, **overrides: Any) -> Config:
    raw: Dict[str, Any] = {
        "schemaVersion": 1,
        "bindAddress": overrides.pop("bind_address", "127.0.0.1"),
        "port": overrides.pop("port", 8787),
        "allowLan": overrides.pop("allow_lan", False),
        "allowedClients": overrides.pop("allowed_clients", []),
        "tokenSha256": overrides.pop("token_sha256", hash_token(generate_token())),
        "cachePath": overrides.pop(
            "cache_path", os.path.join(directory, "widget-data.json")
        ),
        "staleAfterSeconds": overrides.pop("stale_after_seconds", 1800),
        "maxCacheBytes": overrides.pop("max_cache_bytes", 8 * 1024 * 1024),
    }
    tls = overrides.pop("tls", None)
    if tls is not None:
        raw["tls"] = tls
    if overrides:
        raise AssertionError("unexpected overrides: %s" % sorted(overrides))
    return validate_config(raw)


OPENSSL_CONFIG = """\
[req]
distinguished_name = dn
x509_extensions = v3
prompt = no
[dn]
CN = 127.0.0.1
[v3]
subjectAltName = IP:127.0.0.1,DNS:localhost
basicConstraints = critical,CA:TRUE
keyUsage = critical,digitalSignature,keyEncipherment,keyCertSign
extendedKeyUsage = serverAuth
"""


def generate_test_certificate(directory: str) -> tuple:
    """Create a throwaway self-signed certificate for TLS tests."""
    config_path = os.path.join(directory, "openssl.cnf")
    cert_path = os.path.join(directory, "cert.pem")
    key_path = os.path.join(directory, "key.pem")
    with open(config_path, "w", encoding="utf-8") as handle:
        handle.write(OPENSSL_CONFIG)
    subprocess.run(
        [
            "/usr/bin/openssl",
            "req",
            "-x509",
            "-newkey",
            "rsa:2048",
            "-nodes",
            "-sha256",
            "-days",
            "2",
            "-config",
            config_path,
            "-extensions",
            "v3",
            "-keyout",
            key_path,
            "-out",
            cert_path,
        ],
        check=True,
        capture_output=True,
    )
    os.chmod(key_path, 0o600)
    return cert_path, key_path


def temporary_directory() -> str:
    return tempfile.mkdtemp(prefix="frontier-usage-test-")
