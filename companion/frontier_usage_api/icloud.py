"""Hourly iCloud snapshot export.

Writes the same sanitized projection the HTTP API serves into Scriptable's
iCloud Drive documents folder. No credentials, tokens or raw cache content are
included; the widget reads the file with FileManager.iCloud().
"""

from __future__ import annotations

import json
import os
from datetime import datetime, timezone
from typing import Any, Dict, Optional

from .projection import (
    CacheInvalid,
    CacheUnavailable,
    build_usage_payload,
    load_cache_document,
)

DEFAULT_ICLOUD_DIR = "~/Library/Mobile Documents/iCloud~dk~simonbs~Scriptable/Documents"
DEFAULT_ICLOUD_FILE = "FrontierUsage-usage.json"


def default_snapshot_path() -> str:
    return os.path.join(
        os.path.abspath(os.path.expanduser(DEFAULT_ICLOUD_DIR)), DEFAULT_ICLOUD_FILE
    )


def write_atomically(path: str, payload: bytes) -> None:
    directory = os.path.dirname(os.path.abspath(path))
    if directory:
        os.makedirs(directory, mode=0o700, exist_ok=True)
    temporary = path + ".tmp"
    descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        with os.fdopen(descriptor, "wb") as handle:
            descriptor = None
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
    finally:
        if descriptor is not None:
            os.close(descriptor)
    os.chmod(temporary, 0o600)
    os.replace(temporary, path)


def export_snapshot(
    cache_path: str,
    destination: str,
    stale_after_seconds: int,
    max_cache_bytes: int,
    now: Optional[datetime] = None,
) -> Dict[str, Any]:
    """Project the dashboard cache and write it atomically to `destination`."""
    document = load_cache_document(cache_path, max_cache_bytes)
    payload = build_usage_payload(
        document,
        generated_at=now or datetime.now(timezone.utc),
        stale_after_seconds=stale_after_seconds,
    )
    encoded = json.dumps(
        payload, separators=(",", ":"), ensure_ascii=False, allow_nan=False
    ).encode("utf-8")
    write_atomically(destination, encoded)
    return payload


__all__ = [
    "DEFAULT_ICLOUD_DIR",
    "DEFAULT_ICLOUD_FILE",
    "CacheInvalid",
    "CacheUnavailable",
    "default_snapshot_path",
    "export_snapshot",
    "write_atomically",
]
