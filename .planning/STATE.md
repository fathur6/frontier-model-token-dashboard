---
gsd_state_version: 1.0
milestone: v1.0
milestone_name: milestone
current_phase: 05
current_phase_name: settings-provider-display-preferences
status: complete
stopped_at: Windows 1.5.20 (build 28) — chart hover and pan; both apps now share one version sequence
last_updated: "2026-12-10T00:00:00.000Z"
last_activity: 2026-12-01
last_activity_desc: v1.5.12 released and installed
progress:
  total_phases: 5
  completed_phases: 1
  total_plans: 5
  completed_plans: 5
  percent: 20
---

# Project State

## Project Reference

See: .planning/PROJECT.md (updated 2026-08-09)

**Core value:** Show the user their remaining AI budget and when it resets, at a glance from the menu bar — with zero interaction required.
**Current focus:** Phase 05 — settings-provider-display-preferences

## Current Position

Phase: 05 (settings-provider-display-preferences) — COMPLETE
Plan: 5 of 5
Status: Phase complete — verified (human gate approved 2026-09-18)
Last activity: 2026-12-01 — v1.5.12 (build 20) released and installed

Progress: [██████████] 100%

## Performance Metrics

**Velocity:**

- Total plans completed: 5
- Average duration: 6 min
- Total execution time: 32 min

**By Phase:**

| Phase | Plans | Total | Avg/Plan |
|-------|-------|-------|----------|
| 05 | 5 | - | - |

**Recent Trend:**

- Last 5 plans: 2 min, 12 min, 4 min, 8 min, 6 min
- Trend: Steady

*Updated after each plan completion*
| Phase 05 P01 | 2 min | 2 tasks | 2 files |
| Phase 05 P02 | 12 min | 2 tasks | 4 files |
| Phase 05 P03 | 4 min | 2 tasks | 2 files |
| Phase 05 P04 | 8 min | 2 tasks | 5 files |
| Phase 05 P05 | 6 min | 2 tasks | 4 files |

## Accumulated Context

### Roadmap Evolution

- Phase 5 added: Settings: Provider Display Preferences

### Decisions

- [Roadmap]: The card does NOT exist on `main` — Phase 1 must port `origin/feature/openai-quota` (commits `667fefb`, `d506519`), not re-derive it.
- [Roadmap]: Anchor all reset math to server `reset_at`; never `Date + 604800` (DST safety).
- [Roadmap]: Decode both quota windows; readout anchors to `secondary_window` (7d/168h).
- [Roadmap]: Marker is a pure function of `(resetDate, now)` via `TimelineView(.periodic(by: 60))`; never compute it in the 900s refresh loop.
- [Roadmap]: `QuotaResetTimeline` stays pure in `OpencodeWidgetShared`; rounding occurs at display only and values clamp to 0...168.
- [Roadmap]: Preserve stale-while-revalidate quota fallback (`previousQuota ?? fetched`).
- [Phase 05]: Typed per-provider UserDefaults Booleans default missing or malformed visibility values to visible.
- [Phase 05]: ProviderCardLayout filters fixed ProviderID order and returns an empty sequence for charts-only mode.
- [Phase 05]: Use explicit, release-stable generic-password Keychain service and account constants rather than UI-derived names.
- [Phase 05]: Resolve each provider independently from Keychain first, then only its matching read-only legacy auth value.
- [Phase 05]: Inject an optional ProviderCredentialResolver seam to keep production Keychain-first while tests use in-memory fixtures.
- [Phase 05]: Resolve DeepSeek and MiniMax once each before selected endpoint calls; card visibility never affects refresh.
- [Phase 05]: Use SwiftUI Settings and SettingsLink rather than custom AppKit settings-window ownership.
- [Phase 05]: Keep candidate credentials local to validation and Keychain upsert calls; observable state contains only redacted categories.
- [Phase 05]: Make display preferences observable so Settings toggles update the already-open menu immediately while persistence remains presentation-only.
- [Phase 05]: Treat XCTest as the contract proof and reserve native macOS window focus, live Keychain persistence, and remote provider accounts for a single observed human gate.
- [Phase 05]: Inspect Keychain metadata only; never copy, render, log, or persist secret values in verification evidence.
- [Phase 05]: Record the approved human verification explicitly rather than weakening any requirement when a native behavior cannot be automated.
- [Phase Quick 260918-rkx]: Release provenance uses only the freshly downloaded GitHub asset after SHA-256 comparison with the exact locally verified package. — Keeps the public package, GitHub release, and deployed bundle traceably identical without exposing local data.
- [Quick 261201-b18]: The monthly report reports the most recent **completed** month on the first successful refresh after month end and retries until sent, oldest first — never on the last calendar day, so the CSV is final and a sleeping Mac catches up one month per refresh.
- [Quick 261201-b18]: Charts plot real `openAIInputTokens` / `deepseekInputTokens`; OpenAI keeps its own auto-max but on a labelled trailing axis, hidden only when both maxima agree within 2%.
- [Quick 261201-mmx]: `ProviderDisplayPreferences.MiniMaxDisplayMode` (`credit` / `plan` / `both`, default `both`) drives one row model shared by layout and live update; a figure the account does not have is omitted in `both` rather than printed as unavailable.
- [Quick 261201-cred]: `ProviderCredentialResolver.resolveWithOrigin(_:)` is the single precedence implementation; `resolve(_:)` delegates to it so Settings can report `widgetKeychain` vs `openCodeAuthFile` from the same decision the app acts on.
- [Quick 261201-cred]: MiniMax key validation accepts either the balance endpoint or the Coding Plan endpoint, because a balance-only account returns no `modelRemains`.
- [Quick 261201-cred]: `SingleInstanceGuard.waitUntilSoleInstance(timeout:)` waits up to two seconds for a departing predecessor so a relaunch can never leave a process with no status item.
- [Process 2026-12-10]: Releases run "issue first, tag last" — the Linear issue is opened before the build and the project update is posted before `vX.Y.Z` is tagged, because tagging first is how the project update drifted nine releases behind. Recorded in `README.md` § Publishing a release.
- [Quick 261210-tok]: `SolCreditModel` owns the published GPT-6.2 Sol credit rates and the pack price; `usdPerCredit` is derived from `usdPerPack / creditsPerPack`, so a pack-price change is one constant rather than a literal `0.04` in views.
- [Quick 261210-tok]: Every tokenomics metric carries `measured` / `modelled` / `provisional` provenance — a number that came from an assumed distribution is never presented as observed.
- [Quick 261210-tok]: QWR pools consecutive ledger snapshots only when `openai_five_hour_reset_at` is unchanged and both windows moved forward by a plausible amount; a reset boundary is excluded rather than smoothed.
- [Quick 261210-tok]: Tokenomics reads the existing ledger only — no schema change — which leaves WCE `modelled` until the uncached/cached/output split is persisted.
- [DAF-75 2026-12-10]: The iOS companion and Scriptable widget are withdrawn on Aman's instruction while a different approach is developed. The macOS app, quota ledger, monthly report and update checker are untouched; the removed code stays in git history and can be restored from commit `c9039f7`.
- [DAF-76 2026-12-10]: OpenAI cost is estimated from purchased credits (`credits × $0.04`) whenever a model has no list price, because this account pays for credits rather than API tokens. The ledger sums the hours it can price instead of returning nil for one unpriced hour.

### Pending Todos

None yet. (Linear drift resolved 2026-12-10 — see Session Continuity.)

### Blockers/Concerns

- [Phase 1] `wham/usage` is undocumented — schema/auth drift risk; Codable plus stale fallback mitigates it.
- [Phase 3] Marker visual composition and locale time format require user acceptance validation.
- [Phase 05] RESOLVED 2026-09-18: Native Settings focus reuse, bounded scrolling, Keychain setup/rollback, legacy fallback, and copy-only Codex behavior approved by Aman in the 05-05 human gate.

## Deferred Items

| Category | Item | Status | Deferred At |
|----------|------|--------|-------------|
| *(none)* | | | |

## Quick Tasks Completed

| ID | Description | Completed | Status |
|----|-------------|-----------|--------|
| 260816-v97 | Add and deploy 168-hour OpenAI/DeepSeek usage chart | 2026-08-16 | Complete |
| 260912-ns1 | DAF-23 add OpenAI 5-hour quota bar, preserve ledger, ship v1.3.0 | 2026-09-12 | Complete |
| 260918-rkx | Release Phase 5 Settings and provider credentials as v1.5.0/build 6 | 2026-09-18 | Complete |
| 261028-uuc | Fix provider settings not applying (duplicate instances, menu re-fit, refresh) | 2026-10-28 | Complete |
| 261109-luw | Local iPhone Home Screen widget: authenticated read-only Mac companion + Scriptable widget | 2026-11-09 | Complete |
| 261130-b1f | Configurable monthly report email recipient in Settings | 2026-11-30 | Complete |
| 261130-rls | Prepare v1.5.5 release (bump, manifest, notes, DMG) | 2026-11-30 | Complete |
| 261130-cmb | Combined Usage & Quota popup (70% floating window, hover on lines and bars) | 2026-11-30 | Complete |
| 261130-vis | Make the Monthly report email visible in Settings (tall window) | 2026-11-30 | Complete |
| 261130-anchor | Anchor the chart popup top-right and cap its size | 2026-11-30 | Complete |
| 261130-settings | Move Settings to the top, shrink empty space, persist the report email | 2026-11-30 | Complete |
| 261201-b18 | Finalise the monthly report after month close, plot real hourly tokens on labelled scales, sync manifest/version, clean DMG+ZIP packaging — shipped v1.5.10 (18) | 2026-12-01 | Complete |
| 261201-mmx | Selectable MiniMax figures (API Credit / Token Plan / Both) in Settings — shipped v1.5.11 (19) | 2026-12-01 | Complete |
| 261201-cred | Settings reports the real credential source, MiniMax dual-endpoint validation, two-second launch guard — shipped v1.5.12 (20) | 2026-12-01 | Complete |
| 261210-tok | Tokenomics panel (WCE / WTC / CQP / QWR) with USD at 500 credits = $20 — DAF-74, commit 7a386c9, unreleased | 2026-12-10 | Complete |

## Session Continuity

Last session: 2026-12-10T00:00:00+0800
Resumed: 2026-12-10 — recorded the v1.5.10–v1.5.12 releases in this file, cleaned the repository root with `core.fileMode false` and untracked `.DS_Store`, reset the stale clone onto `origin/main`, and backfilled Linear.
Stopped at: Published v1.5.12 (20) covering real credential-source reporting, selectable MiniMax figures and the launch guard; 1.5.12 installed locally as `/Applications/OpencodeWidgetApp.app`.
Linear: project update `be478e14` (v1.5.12, onTrack) plus retrospective issues DAF-67–DAF-73 for every shipped release that had no record — v1.5.0 Settings, v1.5.5 report recipient + iPhone widget, v1.5.6 popup, v1.5.7–v1.5.9 placement fixes, v1.5.10 honest figures, v1.5.11 MiniMax display mode, v1.5.12 credential source. All 13 project issues are Done.
Housekeeping: the superseded local branch `backup/dfc-local-popup` (`7111480`) was archived to `~/Documents/frontier-archive` as a verified git bundle plus a three-patch series, then deleted, so the only branch is `main`. Release hygiene is now codified as issue-first/tag-last in `README.md`.
Feature: DAF-74 tokenomics panel implemented in `7a386c9` — four GPT-6.2 Sol metrics with USD at $0.04/credit, measured QWR and modelled WCE, 332 tests green. Not released; needs a version bump, DMG/ZIP, Linear update and tag.
Removed: DAF-75 withdrew the iOS companion, Scriptable widget and their docs (22 files) at Aman's request; macOS behaviour unchanged.
Released v1.5.13 (build 21) on 2026-12-10 via the tag-last checklist: 337 tests green, DMG `611d20d9…` and ZIP `321e5f5a…` verified, manifest pushed to `main` before the tag, and this Mac updated from the published GitHub asset with `quota.db` intact at 1,323 rows.
Windows: phases 1-5 complete and released (win-v0.3.0). DAF-84..90 cover scaffold, live reads, ledger, telemetry, tokenomics and the update check. Rust 1.100.1 installed locally; cargo test 17/17.
Versioning: Windows now follows the macOS sequence — 1.5.20 (28) is the next Windows build, adjacent to macOS 1.5.19 (27), with version.json carrying both blocks.
Resume file: .planning/quick/261201-cred-credential-source-reporting/261201-cred-SUMMARY.md
