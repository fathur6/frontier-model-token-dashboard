"""Projection semantics: allowlisting, ranges, token window, staleness."""

from __future__ import annotations

import json
import math
import os
import unittest
from datetime import timedelta
from typing import Any, Dict

from frontier_usage_api import SCHEMA_VERSION
from frontier_usage_api.projection import (
    CacheInvalid,
    build_usage_payload,
)

from .support import (
    NOW,
    SECRET_MARKER,
    hour_floor,
    iso,
    sample_cache,
    temporary_directory,
    window_buckets,
    write_cache,
)


def project(document: Dict[str, Any], **kwargs: Any) -> Dict[str, Any]:
    return build_usage_payload(
        document, generated_at=kwargs.pop("now", NOW), stale_after_seconds=kwargs.pop("stale", 1800)
    )


class AllowlistTests(unittest.TestCase):
    def test_payload_never_contains_cache_secret_markers(self) -> None:
        document = sample_cache()
        payload = project(document)
        encoded = json.dumps(payload)
        self.assertNotIn(SECRET_MARKER, encoded)
        self.assertNotIn("someone@example.com", encoded)
        self.assertNotIn("/Users/someone", encoded)
        self.assertNotIn("apiKey", encoded)
        self.assertNotIn("hourlyUsage", payload)
        self.assertNotIn("minimaxCredit", payload)
        self.assertEqual(payload["schemaVersion"], SCHEMA_VERSION)

    def test_top_level_keys_are_the_documented_allowlist(self) -> None:
        payload = project(sample_cache())
        self.assertEqual(
            sorted(payload),
            sorted(
                [
                    "schemaVersion",
                    "generatedAt",
                    "cache",
                    "providers",
                    "recentInputTokens",
                    "qualifications",
                ]
            ),
        )
        self.assertEqual(
            sorted(payload["providers"]["minimax"]),
            sorted(
                [
                    "creditUsd",
                    "creditAvailable",
                    "promptsRemaining",
                    "promptsTotal",
                ]
            ),
        )


class ProviderValueTests(unittest.TestCase):
    def test_minimax_prompt_fallback_is_never_presented_as_money(self) -> None:
        document = sample_cache(minimax_credit=None, minimax_balance=999.0)
        minimax = project(document)["providers"]["minimax"]
        self.assertIsNone(minimax["creditUsd"])
        self.assertFalse(minimax["creditAvailable"])
        self.assertEqual(minimax["promptsRemaining"], 800)
        self.assertEqual(minimax["promptsTotal"], 1000)

    def test_minimax_balance_only_is_not_money(self) -> None:
        document = sample_cache(minimax_credit=None, minimax_balance=12.5)
        document.pop("minimaxUsage")
        minimax = project(document)["providers"]["minimax"]
        self.assertIsNone(minimax["creditUsd"])
        self.assertIsNone(minimax["promptsRemaining"])
        self.assertIsNone(minimax["promptsTotal"])

    def test_minimax_credit_is_used_when_present(self) -> None:
        minimax = project(sample_cache(minimax_credit=4.25))["providers"]["minimax"]
        self.assertEqual(minimax["creditUsd"], 4.25)
        self.assertTrue(minimax["creditAvailable"])

    def test_minimax_inconsistent_prompt_counts_become_null(self) -> None:
        document = sample_cache()
        document["minimaxUsage"] = {"remainingPrompts": 1200, "totalPrompts": 1000}
        minimax = project(document)["providers"]["minimax"]
        self.assertIsNone(minimax["promptsRemaining"])
        self.assertIsNone(minimax["promptsTotal"])

    def test_deepseek_balance_requires_usd_currency(self) -> None:
        document = sample_cache(deepseek_currency="CNY")
        self.assertIsNone(project(document)["providers"]["deepseek"]["balanceUsd"])
        usd = sample_cache(deepseek_currency="usd")
        self.assertEqual(project(usd)["providers"]["deepseek"]["balanceUsd"], 1.5)

    def test_invalid_numbers_become_null(self) -> None:
        document = sample_cache(minimax_credit=-1.0)
        document["deepseek"]["balance"] = float("nan")
        payload = project(document)
        self.assertIsNone(payload["providers"]["minimax"]["creditUsd"])
        self.assertIsNone(payload["providers"]["deepseek"]["balanceUsd"])

        document = sample_cache(minimax_credit=math.inf)
        document["deepseek"]["balance"] = "12.00"
        payload = project(document)
        self.assertIsNone(payload["providers"]["minimax"]["creditUsd"])
        self.assertIsNone(payload["providers"]["deepseek"]["balanceUsd"])

    def test_out_of_range_values_become_null(self) -> None:
        document = sample_cache(minimax_credit=1_000_001.0)
        document["openAIQuota"]["remainingPercent"] = 101.0
        document["openAIQuota"]["fiveHourRemainingPercent"] = -0.5
        payload = project(document)
        self.assertIsNone(payload["providers"]["minimax"]["creditUsd"])
        self.assertIsNone(payload["providers"]["openai"]["weekly"]["remainingPercent"])
        self.assertIsNone(payload["providers"]["openai"]["fiveHour"]["remainingPercent"])

    def test_missing_providers_yield_nulls(self) -> None:
        payload = project({"lastUpdated": iso(NOW - timedelta(minutes=1))})
        providers = payload["providers"]
        self.assertIsNone(providers["deepseek"]["balanceUsd"])
        self.assertIsNone(providers["minimax"]["creditUsd"])
        self.assertIsNone(providers["openai"]["fiveHour"]["remainingPercent"])
        self.assertIsNone(providers["openai"]["weekly"]["remainingPercent"])
        self.assertIsNone(payload["recentInputTokens"]["openai"]["inputTokens"])


class QuotaWindowTests(unittest.TestCase):
    def test_five_hour_and_weekly_map_to_their_own_windows(self) -> None:
        document = sample_cache(
            quota={
                "remainingPercent": 42.5,
                "resetDate": iso(NOW + timedelta(days=2)),
                "fiveHourRemainingPercent": 88.0,
                "fiveHourResetDate": iso(NOW + timedelta(hours=3)),
            }
        )
        openai = project(document)["providers"]["openai"]
        self.assertEqual(openai["fiveHour"]["remainingPercent"], 88.0)
        self.assertEqual(openai["weekly"]["remainingPercent"], 42.5)
        self.assertFalse(openai["fiveHour"]["resetPassed"])
        self.assertEqual(
            openai["fiveHour"]["resetsAt"], iso(NOW + timedelta(hours=3))
        )

    def test_expired_reset_is_flagged_not_reinvented(self) -> None:
        document = sample_cache(
            quota={
                "remainingPercent": 12.0,
                "resetDate": iso(NOW - timedelta(days=1)),
                "fiveHourRemainingPercent": 0.0,
                "fiveHourResetDate": iso(NOW - timedelta(hours=1)),
            }
        )
        openai = project(document)["providers"]["openai"]
        self.assertEqual(openai["weekly"]["remainingPercent"], 12.0)
        self.assertTrue(openai["weekly"]["resetPassed"])
        self.assertEqual(openai["fiveHour"]["remainingPercent"], 0.0)
        self.assertTrue(openai["fiveHour"]["resetPassed"])

    def test_reset_without_percent_keeps_percent_null(self) -> None:
        document = sample_cache(quota={"resetDate": iso(NOW + timedelta(days=1))})
        weekly = project(document)["providers"]["openai"]["weekly"]
        self.assertIsNone(weekly["remainingPercent"])
        self.assertIsNotNone(weekly["resetsAt"])

    def test_reset_timestamp_accepts_offsets_and_rejects_naive(self) -> None:
        document = sample_cache(
            quota={
                "remainingPercent": 50.0,
                "resetDate": "2026-11-10T12:00:00+08:00",
            }
        )
        weekly = project(document)["providers"]["openai"]["weekly"]
        self.assertEqual(weekly["resetsAt"], "2026-11-10T04:00:00Z")

        document["openAIQuota"]["resetDate"] = "2026-11-10T12:00:00"
        self.assertIsNone(
            project(document)["providers"]["openai"]["weekly"]["resetsAt"]
        )


class TokenWindowTests(unittest.TestCase):
    def test_window_is_the_24_completed_buckets_before_the_refresh_hour(self) -> None:
        refreshed = NOW - timedelta(minutes=5)
        document = sample_cache(refreshed_at=refreshed, buckets=48)
        tokens = project(document)["recentInputTokens"]
        end_hour = hour_floor(refreshed)
        self.assertEqual(tokens["periodEnd"], iso(end_hour))
        self.assertEqual(tokens["periodStart"], iso(end_hour - timedelta(hours=24)))
        self.assertEqual(tokens["windowHours"], 24)

        expected_openai = sum(
            entry["openAIInputTokens"] for entry in window_buckets(document)
        )
        expected_deepseek = sum(
            entry["deepseekInputTokens"] for entry in window_buckets(document)
        )
        self.assertEqual(tokens["openai"]["inputTokens"], expected_openai)
        self.assertEqual(tokens["deepseek"]["inputTokens"], expected_deepseek)
        self.assertEqual(tokens["openai"]["bucketsPresent"], 24)
        self.assertTrue(tokens["openai"]["complete"])
        self.assertEqual(tokens["sourceStatus"], "ok")

    def test_smoothed_chart_values_are_ignored(self) -> None:
        tokens = project(sample_cache())["recentInputTokens"]
        self.assertLess(tokens["openai"]["inputTokens"], 10_000)
        self.assertNotIn("smoothed", json.dumps(tokens))

    def test_buckets_outside_the_window_do_not_count(self) -> None:
        refreshed = NOW - timedelta(minutes=5)
        document = sample_cache(refreshed_at=refreshed, buckets=48)
        end_hour = hour_floor(refreshed)
        # Decoys: one hour after the period end, one hour before the start.
        for offset, value in ((0, 5_000_000), (-49, 7_000_000)):
            document["hourlyUsage"].append(
                {
                    "hour": iso(end_hour + timedelta(hours=offset)),
                    "openAIInputTokens": value,
                    "deepseekInputTokens": value,
                }
            )
        tokens = project(document)["recentInputTokens"]
        self.assertEqual(
            tokens["openai"]["inputTokens"],
            sum(entry["openAIInputTokens"] for entry in window_buckets(document)),
        )

    def test_missing_buckets_null_the_total_and_mark_incomplete(self) -> None:
        refreshed = NOW - timedelta(minutes=5)
        document = sample_cache(refreshed_at=refreshed, buckets=48)
        del document["hourlyUsage"][30:33]
        tokens = project(document)["recentInputTokens"]
        self.assertIsNone(tokens["openai"]["inputTokens"])
        self.assertIsNone(tokens["deepseek"]["inputTokens"])
        self.assertEqual(tokens["openai"]["bucketsPresent"], 21)
        self.assertEqual(tokens["sourceStatus"], "incomplete")

    def test_history_warning_marks_incomplete_even_with_full_coverage(self) -> None:
        document = sample_cache(usage_history_warning="Usage history incomplete")
        tokens = project(document)["recentInputTokens"]
        self.assertEqual(tokens["openai"]["bucketsPresent"], 24)
        self.assertEqual(tokens["sourceStatus"], "incomplete")
        self.assertTrue(tokens["historyIncomplete"])
        self.assertTrue(project(document)["qualifications"]["usageHistoryIncomplete"])

    def test_missing_hourly_usage_is_unavailable_not_zero(self) -> None:
        document = sample_cache()
        document.pop("hourlyUsage")
        tokens = project(document)["recentInputTokens"]
        self.assertIsNone(tokens["openai"]["inputTokens"])
        self.assertEqual(tokens["openai"]["bucketsPresent"], 0)
        self.assertEqual(tokens["sourceStatus"], "unavailable")

    def test_invalid_bucket_values_do_not_sum_silently(self) -> None:
        document = sample_cache()
        window_buckets(document)[-1]["openAIInputTokens"] = -5
        tokens = project(document)["recentInputTokens"]
        self.assertIsNone(tokens["openai"]["inputTokens"])
        self.assertEqual(tokens["openai"]["bucketsPresent"], 23)
        # The same bucket still carries a valid DeepSeek count.
        self.assertIsNotNone(tokens["deepseek"]["inputTokens"])
        self.assertEqual(tokens["deepseek"]["bucketsPresent"], 24)

    def test_zero_usage_is_a_real_zero(self) -> None:
        zeroed = sample_cache(buckets=48)
        for entry in window_buckets(zeroed):
            entry["openAIInputTokens"] = 0
            entry["deepseekInputTokens"] = 0
        tokens = project(zeroed)["recentInputTokens"]
        self.assertEqual(tokens["openai"]["inputTokens"], 0)
        self.assertEqual(tokens["deepseek"]["inputTokens"], 0)
        self.assertTrue(tokens["openai"]["complete"])


class CacheValidationTests(unittest.TestCase):
    def test_missing_last_updated_is_invalid(self) -> None:
        with self.assertRaises(CacheInvalid):
            project({"deepseek": {"balance": 1.0, "currency": "USD"}})

    def test_naive_last_updated_is_invalid(self) -> None:
        document = sample_cache()
        document["lastUpdated"] = "2026-11-09T12:00:00"
        with self.assertRaises(CacheInvalid):
            project(document)

    def test_far_future_last_updated_is_invalid(self) -> None:
        document = sample_cache()
        document["lastUpdated"] = iso(NOW + timedelta(minutes=10))
        with self.assertRaises(CacheInvalid):
            project(document)

    def test_small_clock_skew_is_tolerated_and_clamped(self) -> None:
        document = sample_cache()
        document["lastUpdated"] = iso(NOW + timedelta(seconds=30))
        payload = project(document)
        self.assertEqual(payload["cache"]["ageSeconds"], 0)
        self.assertFalse(payload["cache"]["stale"])

    def test_staleness_uses_the_cache_timestamp(self) -> None:
        fresh = project(sample_cache(refreshed_at=NOW - timedelta(minutes=5)))
        self.assertFalse(fresh["cache"]["stale"])
        self.assertEqual(fresh["cache"]["ageSeconds"], 300)

        stale = project(sample_cache(refreshed_at=NOW - timedelta(minutes=31)))
        self.assertTrue(stale["cache"]["stale"])

        boundary = project(sample_cache(refreshed_at=NOW - timedelta(seconds=1800)))
        self.assertFalse(boundary["cache"]["stale"])

    def test_freshness_qualification_is_explicit(self) -> None:
        qualifications = project(sample_cache())["qualifications"]
        self.assertFalse(qualifications["providerFreshnessKnown"])
        self.assertTrue(qualifications["retainedProviderValuesPossible"])
        self.assertTrue(qualifications["notes"])


class CacheFileTests(unittest.TestCase):
    def setUp(self) -> None:
        self.directory = temporary_directory()
        self.path = os.path.join(self.directory, "widget-data.json")

    def test_projection_reads_a_real_file(self) -> None:
        from frontier_usage_api.projection import load_cache_document

        write_cache(self.path, sample_cache())
        document = load_cache_document(self.path, 1024 * 1024)
        self.assertEqual(project(document)["schemaVersion"], SCHEMA_VERSION)

    def test_directory_is_not_a_cache(self) -> None:
        from frontier_usage_api.projection import CacheUnavailable, load_cache_document

        with self.assertRaises(CacheUnavailable):
            load_cache_document(self.directory, 1024)


if __name__ == "__main__":
    unittest.main()
