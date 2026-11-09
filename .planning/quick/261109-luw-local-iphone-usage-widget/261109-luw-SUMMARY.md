---
phase: quick-261109-luw
plan: "01"
status: complete
date: 2026-11-09
---

# Quick Task 261109-luw Summary — Local iPhone Usage Widget

## What shipped

A separate, dependency-free Mac companion plus a Scriptable Home Screen widget.
The dashboard target, provider refresh, quota ledger, credentials, reporting and
update mechanism were not modified.

### Mac companion (`companion/`)

- `frontier_usage_api` package (Python 3.9+ stdlib): `config`, `token`,
  `projection`, `server`, `__main__`.
- One endpoint: `GET /v1/usage` with an explicit `schemaVersion: 1`.
- HTTPS + dedicated 256-bit bearer token (only its SHA-256 digest is stored);
  loopback-only default; LAN requires `allowLan`, a pinned `allowedClients`
  list, a private/link-local literal bind address and TLS.
- Explicit field allowlist. MiniMax prompt counts are never presented as USD;
  OpenAI 5h/weekly map to their own cache fields; expired resets are flagged,
  not recomputed; token summary = 24 completed hourly buckets ending at the
  refresh hour, end exclusive, `null` when coverage is incomplete.
- CLI: `init`, `serve`, `check`, `rotate-token`; optional LaunchAgent renderer.

### Scriptable widget (`scriptable/FrontierUsage.js`)

- First-run pairing in Scriptable; token in the iOS Keychain; endpoint in the
  Keychain (widget parameter ignored so no credentials can live there).
- Compatible with the current Scriptable Alert API (`addAction`,
  `addCancelAction`, `addDestructiveAction`) and older `addActionButton` builds.
- HTTPS-only endpoint validation, no `allowInsecureRequest`, 8 s timeout,
  post-request redirect refusal, strict payload validation.
- Sanitised local cache keyed by endpoint; pairing changes clear it; cached
  readings survive failures; distinct `LIVE`, `STALE CACHE`, `OFFLINE`,
  `AUTH FAILED`, `INVALID RESPONSE`, `BLOCKED REDIRECT`, `NO DATA` states.
- Small/medium/large monochrome layouts; MYT timestamps; reset and 24h token
  details on large; in-app reconfigure/forget menu.

### Hourly iCloud bridge (opt-in)

- `export-icloud` projects the same allowlisted payload into
  `iCloud Drive/Scriptable/FrontierUsage-usage.json` atomically, mode 0600.
- `serve` writes it at startup and hourly (`--export-every`, default 3600).
- The widget prefers LAN, falls back to the iCloud snapshot, and labels it
  `ICLOUD` / `STALE CLOUD`; works with no pairing at all.
- macOS blocks launchd jobs from writing iCloud Drive without Full Disk Access,
  so the export lives in the user-started `serve` process. Documented.

### Docs and assets

- `docs/local-widget/README.md` covers prerequisites, cache check, install,
  addresses/DHCP, token generation, mkcert + iPhone trust, pairing, Home Screen
  setup, verification, LaunchAgent, rotate/uninstall, address changes,
  troubleshooting, sleep-vs-refresh, API schema and data semantics.
- Root `README.md` feature link; `companion/config.example.json`;
  `companion/launchd/install-launch-agent.sh`; `.gitignore` rules for local
  secrets/certificates.

## Verification evidence

- `cd companion && /usr/bin/python3 -m unittest discover -s tests -t .`:
  **95 tests, 0 failures**. Covers authenticated HTTPS, missing/wrong/duplicate
  auth, methods, paths, query strings, traversal, client allowlist, missing/
  malformed/oversized/future cache, invalid and null provider values, MiniMax
  prompt-vs-dollar, OpenAI window mapping, token-window boundaries/partial
  coverage, staleness, allowlist markers, file permissions, secure defaults,
  real TLS via a throwaway certificate, and unauthenticated TLS rejection.
- `node tests/scriptable/widget.test.js`: **32/32** (includes the renamed
  Alert API with the legacy methods removed). Covers first-run/no-data,
  success, offline cache, stale, malformed, missing providers, auth failure,
  pairing change/cache clear, HTTPS enforcement, redirect refusal, parameter
  injection, S/M/L layouts, keychain/alert hygiene and MYT formatting.
- `swift build`: **Build complete**. `swift test`: **263 tests, 0 failures**
  across Shared, Ledger, WidgetApp and UsageTracker targets. No dashboard launch
  and no provider call.
- Real-cache projection smoke (key names/booleans only): schema 1, 24/24 token
  buckets, `sourceStatus: ok`; MiniMax dollar credit available; prompt counts
  honestly unavailable in the current cache.
- CLI lifecycle smoke: `init` (0600), `check`, authenticated `200`,
  unauthenticated `401`, unknown path `404`, `POST` `405`.
- LaunchAgent renderer validated with `plutil -lint` from the repo path that
  contains spaces and parentheses; not loaded.

## Live device verification

- Paired on the iPhone and confirmed a real `200` from the companion at
  `https://192.168.1.134:8787/v1/usage` (2026-11-10 00:00 MYT).
- iCloud snapshot written at 00:32 MYT and read back with no token or paths.
- The Mac's DHCP lease changed from `.135` to `.134` during setup; the
  certificate was reissued from the same mkcert CA and the endpoint updated.

## Limitations / manual iPhone checks

- Scriptable rendering, iOS certificate trust, Local Network permission and real
  background refresh timing were **not** observed; only mocked rendering and
  local TLS were exercised.
- Widget refresh is requested every ~15 min but iOS schedules it.
- The API cannot know per-provider last-success times, so
  `providerFreshnessKnown` is always `false`.
- No push, release, DMG, installed-app replacement, CA install, firewall change
  or LaunchAgent load was performed.

## Next user action

Run `python3 -m frontier_usage_api init`, follow
`docs/local-widget/README.md` for mkcert + LAN config, pair the script on the
iPhone, then add a medium Scriptable widget.
