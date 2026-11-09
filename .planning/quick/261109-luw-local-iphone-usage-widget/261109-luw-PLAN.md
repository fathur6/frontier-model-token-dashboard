---
phase: quick-261109-luw
plan: "01"
status: in-progress
date: 2026-11-09
---

# Quick Task 261109-luw — Local iPhone Usage Widget

## Goal

Expose the existing dashboard cache as a minimal, authenticated, read-only
HTTPS JSON API on the Mac, and ship a Scriptable iPhone Home Screen widget that
reads it, caches sanitized readings locally, and degrades honestly when the Mac
is unreachable.

## Boundaries

- No changes to the Swift dashboard, provider refresh, quota ledger, reporting,
  credentials or update mechanism.
- No provider network calls from the companion.
- No cloud backend, port forwarding, native iOS app or public endpoint.
- No automatic CA install, firewall change, LaunchAgent load, push or release.

## Architecture

```
dashboard (unchanged) -> widget-data.json (existing cache)
                                  |
                     companion/frontier_usage_api (Python 3.9 stdlib)
                                  |  GET /v1/usage, Bearer token, HTTPS
                                  v
                     scriptable/FrontierUsage.js (Keychain + local cache)
```

## Tasks

1. `companion/frontier_usage_api` package: config/permission validation, token
   hashing, cache loader, allowlisted projection, bounded HTTP(S) server, CLI.
2. `companion/tests`: projection, token/config, live HTTP + real TLS tests.
3. `scriptable/FrontierUsage.js`: pairing, fetch, validate, cache, render S/M/L.
4. `tests/scriptable`: Scriptable API mock + widget state/layout tests.
5. Docs: `docs/local-widget/README.md`, launchd template, example config,
   root README link, ignore rules for local secrets/certs.
6. Verification: Python suite, Node widget suite, `swift build` (no launch).

## Semantics locked from source inspection

- `minimaxCredit` is the only dollar credit. `minimax.balance` may hold a
  remaining-prompt count (`DataFetcher.refreshAll` line 165) and is never
  exposed as money.
- `lastUpdated` is a refresh/cache timestamp, not per-provider success.
  OpenAI windows and MiniMax credit can be retained from earlier attempts.
- `HourlyUsageBucket.*InputTokens` are real input-token counts (not the
  smoothed chart fields). Buckets are zero-filled by the ledger projection, so
  presence is not proof of source health; `usageHistoryWarning` carries that.
- Token window = 24 completed hourly buckets ending at the cache refresh hour,
  period end exclusive.
- A passed `resetDate` does not imply a new percentage; it is flagged as
  awaiting refresh.
