"""Allowlisted projection of the dashboard cache.

Every field in the public payload is constructed here. The raw cache document is
never serialized, so new cache fields cannot leak into the API by accident.
"""

from __future__ import annotations

import json
import math
import os
import stat
from datetime import datetime, timedelta, timezone
from typing import Any, Dict, Optional, Tuple

from . import SCHEMA_VERSION

MAX_MONEY_USD = 1_000_000.0
MAX_PROMPTS = 1_000_000_000
MAX_TOKENS = 10 ** 15
MAX_FUTURE_SKEW_SECONDS = 300
TOKEN_WINDOW_HOURS = 24
ISO_SUFFIX = "+00:00"

TOKEN_SUMMARY_NOTE = (
    "Sum of real input-token counts in the 24 completed hourly buckets ending "
    "at the dashboard refresh hour; the end boundary is exclusive. Not total "
    "tokens and not provider billing data."
)
FRESHNESS_NOTE = (
    "The dashboard cache timestamp records a refresh attempt. Individual "
    "provider readings may be retained from an earlier attempt, so per-provider "
    "success times are unknown."
)
STALENESS_NOTE = (
    "Stale means the dashboard cache has not been refreshed recently; readings "
    "may be older than the cache timestamp because providers can fail "
    "independently."
)


class CacheUnavailable(Exception):
    """The cache file is missing, unreadable or too large."""


class CacheInvalid(Exception):
    """The cache file exists but cannot be projected safely."""


def _number(value: Any, maximum: float) -> Optional[float]:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    number = float(value)
    if not math.isfinite(number):
        return None
    if number < 0.0 or number > maximum:
        return None
    return number


def _integer(value: Any, maximum: int = MAX_PROMPTS) -> Optional[int]:
    if isinstance(value, bool) or not isinstance(value, int):
        return None
    if value < 0 or value > maximum:
        return None
    return value


def _round(value: Optional[float], digits: int) -> Optional[float]:
    if value is None:
        return None
    rounded = round(value, digits)
    # Avoid returning -0.0 from tiny negative inputs that slipped through.
    return 0.0 if rounded == 0 else rounded


def parse_timestamp(value: Any) -> Optional[datetime]:
    """Parse the dashboard's ISO 8601 dates; require an explicit offset."""
    if not isinstance(value, str):
        return None
    text = value.strip()
    if not text:
        return None
    if text.endswith("Z") or text.endswith("z"):
        text = text[:-1] + ISO_SUFFIX
    try:
        parsed = datetime.fromisoformat(text)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        return None
    try:
        return parsed.astimezone(timezone.utc)
    except (OverflowError, OSError, ValueError):
        return None


def format_timestamp(value: Optional[datetime]) -> Optional[str]:
    if value is None:
        return None
    return (
        value.astimezone(timezone.utc)
        .replace(microsecond=0)
        .isoformat()
        .replace(ISO_SUFFIX, "Z")
    )


def _hour_floor(value: datetime) -> datetime:
    epoch = int(value.timestamp())
    return datetime.fromtimestamp(epoch - (epoch % 3600), tz=timezone.utc)


def load_cache_document(path: str, max_bytes: int) -> Dict[str, Any]:
    """Read a bounded, regular cache file. Never follows a directory."""
    try:
        info = os.stat(path)
    except OSError:
        raise CacheUnavailable()
    if not stat.S_ISREG(info.st_mode):
        raise CacheUnavailable()
    if info.st_size > max_bytes:
        raise CacheUnavailable()
    try:
        with open(path, "rb") as handle:
            raw = handle.read(max_bytes + 1)
    except OSError:
        raise CacheUnavailable()
    if len(raw) > max_bytes:
        raise CacheUnavailable()
    try:
        document = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        raise CacheInvalid()
    if not isinstance(document, dict):
        raise CacheInvalid()
    return document


def validate_cache_document(
    document: Dict[str, Any], generated_at: datetime
) -> datetime:
    refreshed_at = parse_timestamp(document.get("lastUpdated"))
    if refreshed_at is None:
        raise CacheInvalid()
    if refreshed_at > generated_at + timedelta(seconds=MAX_FUTURE_SKEW_SECONDS):
        raise CacheInvalid()
    return refreshed_at


def _dict(value: Any) -> Dict[str, Any]:
    return value if isinstance(value, dict) else {}


def _deepseek_balance_usd(document: Dict[str, Any]) -> Optional[float]:
    provider = _dict(document.get("deepseek"))
    currency = provider.get("currency")
    if not isinstance(currency, str) or currency.strip().upper() != "USD":
        # The dashboard records provider currency; never invent USD.
        return None
    return _round(_number(provider.get("balance"), MAX_MONEY_USD), 6)


def _minimax_credit_usd(document: Dict[str, Any]) -> Optional[float]:
    # Only the explicit dollar credit field. `minimax.balance` can hold a
    # remaining-prompt count as a fallback and must never be shown as money.
    return _round(_number(document.get("minimaxCredit"), MAX_MONEY_USD), 6)


def _minimax_prompts(document: Dict[str, Any]) -> Dict[str, Optional[int]]:
    usage = _dict(document.get("minimaxUsage"))
    remaining = _integer(usage.get("remainingPrompts"))
    total = _integer(usage.get("totalPrompts"))
    if remaining is None or total is None or total <= 0 or remaining > total:
        return {"remaining": None, "total": None}
    return {"remaining": remaining, "total": total}


def _quota_window(
    percent_value: Any, reset_value: Any, generated_at: datetime
) -> Dict[str, Any]:
    percent = _round(_number(percent_value, 100.0), 2)
    reset = parse_timestamp(reset_value)
    return {
        "remainingPercent": percent,
        "resetsAt": format_timestamp(reset),
        "resetPassed": reset is not None and reset <= generated_at,
    }


def _token_coverage(
    document: Dict[str, Any], refreshed_at: datetime
) -> Dict[str, Any]:
    end_hour = _hour_floor(refreshed_at)
    start_hour = end_hour - timedelta(hours=TOKEN_WINDOW_HOURS)
    expected = [start_hour + timedelta(hours=offset) for offset in range(TOKEN_WINDOW_HOURS)]

    raw_buckets = document.get("hourlyUsage")
    available = isinstance(raw_buckets, list)
    by_hour: Dict[datetime, Tuple[Optional[int], Optional[int]]] = {}
    if available:
        for entry in raw_buckets:
            if not isinstance(entry, dict):
                continue
            hour = parse_timestamp(entry.get("hour"))
            if hour is None:
                continue
            hour = _hour_floor(hour)
            if hour < start_hour or hour >= end_hour:
                continue
            openai_tokens = _integer(entry.get("openAIInputTokens"), MAX_TOKENS)
            deepseek_tokens = _integer(entry.get("deepseekInputTokens"), MAX_TOKENS)
            if openai_tokens is None and deepseek_tokens is None:
                continue
            by_hour[hour] = (openai_tokens, deepseek_tokens)

    def summarize(index: int) -> Dict[str, Any]:
        total = 0
        present = 0
        complete = True
        for hour in expected:
            pair = by_hour.get(hour)
            if pair is None or pair[index] is None:
                complete = False
                continue
            present += 1
            total += pair[index]
        return {
            "inputTokens": total if complete else None,
            "bucketsPresent": present,
            "bucketsExpected": TOKEN_WINDOW_HOURS,
            "complete": complete,
        }

    openai = summarize(0)
    deepseek = summarize(1)

    history_incomplete = bool(document.get("usageHistoryWarning"))
    if not available:
        source_status = "unavailable"
    elif history_incomplete or not (openai["complete"] and deepseek["complete"]):
        source_status = "incomplete"
    else:
        source_status = "ok"

    return {
        "periodStart": format_timestamp(start_hour),
        "periodEnd": format_timestamp(end_hour),
        "windowHours": TOKEN_WINDOW_HOURS,
        "openai": openai,
        "deepseek": deepseek,
        "sourceStatus": source_status,
        "historyIncomplete": history_incomplete,
        "note": TOKEN_SUMMARY_NOTE,
    }


def build_usage_payload(
    document: Dict[str, Any],
    generated_at: datetime,
    stale_after_seconds: int,
) -> Dict[str, Any]:
    if not isinstance(document, dict):
        raise CacheInvalid()
    if not isinstance(generated_at, datetime) or generated_at.tzinfo is None:
        raise ValueError("generated_at must be timezone-aware")
    generated_at = generated_at.astimezone(timezone.utc)
    refreshed_at = validate_cache_document(document, generated_at)

    age_seconds = max(0, int((generated_at - refreshed_at).total_seconds()))
    stale = age_seconds > stale_after_seconds

    quota = _dict(document.get("openAIQuota"))
    tokens = _token_coverage(document, refreshed_at)
    prompts = _minimax_prompts(document)
    credit = _minimax_credit_usd(document)

    return {
        "schemaVersion": SCHEMA_VERSION,
        "generatedAt": format_timestamp(generated_at),
        "cache": {
            "refreshedAt": format_timestamp(refreshed_at),
            "ageSeconds": age_seconds,
            "stale": stale,
            "staleAfterSeconds": stale_after_seconds,
        },
        "providers": {
            "deepseek": {
                "balanceUsd": _deepseek_balance_usd(document),
            },
            "minimax": {
                "creditUsd": credit,
                "creditAvailable": credit is not None,
                "promptsRemaining": prompts["remaining"],
                "promptsTotal": prompts["total"],
            },
            "openai": {
                "fiveHour": _quota_window(
                    quota.get("fiveHourRemainingPercent"),
                    quota.get("fiveHourResetDate"),
                    generated_at,
                ),
                "weekly": _quota_window(
                    quota.get("remainingPercent"),
                    quota.get("resetDate"),
                    generated_at,
                ),
            },
        },
        "recentInputTokens": tokens,
        "qualifications": {
            "providerFreshnessKnown": False,
            "retainedProviderValuesPossible": True,
            "usageHistoryIncomplete": bool(tokens["historyIncomplete"])
            or tokens["sourceStatus"] != "ok",
            "notes": [FRESHNESS_NOTE, STALENESS_NOTE],
        },
    }


def cache_summary(path: str, max_bytes: int) -> str:
    """Human-readable cache state for the CLI; never prints cache content."""
    try:
        info = os.stat(path)
    except OSError:
        return "cache: absent (%s)" % path
    if not stat.S_ISREG(info.st_mode):
        return "cache: not a regular file (%s)" % path
    if info.st_size > max_bytes:
        return "cache: oversized (%d bytes > %d)" % (info.st_size, max_bytes)
    try:
        with open(path, "rb") as handle:
            document = json.loads(handle.read().decode("utf-8"))
    except (OSError, UnicodeDecodeError, ValueError):
        return "cache: unreadable or malformed (%s)" % path
    refreshed = parse_timestamp(_dict(document).get("lastUpdated"))
    if refreshed is None:
        return "cache: present but lastUpdated is invalid (%s)" % path
    return "cache: present, lastUpdated %s (%s)" % (format_timestamp(refreshed), path)
