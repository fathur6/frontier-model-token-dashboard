---
quick_id: 261201-cred
status: complete
date: 2026-12-01
---

# Quick Task 261201-cred: Settings must report the credential the app actually uses

Released as **1.5.12 (build 20)**.

## Problem

Settings showed `Not configured` for DeepSeek and MiniMax while both cards showed
live balances. `ProviderSetupCoordinator.loadStoredStatuses()` read only
`KeychainProviderCredentialStore`, but `ProviderCredentialResolver` also falls
back to OpenCode's `~/.local/share/opencode/auth.json`. On this Mac both keys
live in the auth file, so the resolver had them and Settings never saw them.

Two related defects surfaced while fixing it:

1. **MiniMax validation used the wrong product.** `DataFetcherProviderSetupValidator`
   validated with `fetchMiniMaxUsage` (Coding Plan). A balance-only account
   returns no `modelRemains`, so pasting a valid key reported *Validation failed*.
2. **Launch could strand the menu bar.** Quitting and immediately reopening let
   the new process see the shutting-down predecessor and decline to become
   primary, leaving a process with no status item.

## What shipped

- `ProviderCredentialOrigin` (`widgetKeychain`, `openCodeAuthFile`) with a
  `summary` used verbatim in the Settings row, and
  `ProviderCredentialResolver.resolveWithOrigin(_:)`; `resolve(_:)` now delegates
  to it so the precedence rule has one implementation.
- `ProviderSetupCoordinator` tracks an origin per provider, reports it for
  `.saved`, sets `widgetKeychain` after a successful save, and clears it on
  removal. The test-facing initialiser takes an `authPath` so the developer's
  real auth file cannot leak into tests.
- MiniMax validation accepts either the balance or the Coding Plan endpoint.
- `SingleInstanceGuard.waitUntilSoleInstance(timeout:)` polls for a departing
  predecessor with an injectable clock and sleep, called from
  `applicationWillFinishLaunching`.

## Verification

- `swift test` — **316 tests, 0 failures**.
- Live on the installed build: DeepSeek and MiniMax both report
  `Configured · OpenCode auth.json`; cards still show `$12.14` and `$14.20`.
- `defaults`/Keychain untouched: no test or build step writes the OpenCode file.

## Note on verification friction

The missing menu bar item reproduced several times during this task. Temporary
`NSLog` probes confirmed both delegate callbacks ran with
`primary=1`, so the guard was not the cause in every case; the installed build
with the wait fix reliably created the status item once launched after a clean
quit. The probes were removed before packaging.

## Follow-up

- The status item can still take a moment to appear when many menu bar extras are
  running; macOS hides overflow items, which also hides them from accessibility.
