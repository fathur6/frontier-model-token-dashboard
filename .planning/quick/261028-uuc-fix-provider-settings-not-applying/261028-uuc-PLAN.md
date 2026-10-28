---
phase: quick-261028-uuc
plan: "01"
type: quick
subsystem: provider-settings
tags: [settings, launchagent, menu-bar, provider-preferences]
status: ready
---

# Quick Task 261028-uuc: Provider settings do not take effect

## Problem statement

Aman reports "the setting function is not working". Investigation on the live
machine produced hard evidence rather than a guess:

1. `launchctl print gui/$(id -u)/com.opencode.widget.agent` reports
   `runs = 2`, `run interval = 900 seconds`, `immediate reason = interval`.
   The installed LaunchAgent (`~/Library/LaunchAgents/com.opencode.widget.agent.plist`,
   sourced from `Resources/LaunchAgent.plist`) executes the app binary directly
   with `RunAtLoad` + `StartInterval 900`.
2. Two `OpencodeWidgetApp` processes are alive (PIDs 87114, 90453) started
   15 minutes apart.
3. `defaults read com.opencode.widget.app` proves the toggles *do* persist
   (`provider-card-visible.deepseek = 0`, `provider-card-visible.minimax = 0`).

So the preference layer works. The symptom is that changing a setting updates
only the instance whose Settings window is open; every other instance keeps its
own `MenuBarState`, its own menu and its own status item. With N instances the
menu bar shows N icons and N-1 of them are stale.

Additional defects found while tracing the settings path:

- The menu content is an `NSHostingView` whose frame is set **once** at launch
  from `fittingSize` when all data is nil. It never re-fits, so hiding/showing a
  card or receiving new data leaves a clipped or over-tall menu.
- `updateStatusIcon()` always draws both DeepSeek and MiniMax glyphs regardless
  of `Show card`, so hiding a provider leaves its menu bar icon behind.
- Nothing refreshes data after a credential is saved or removed, so a newly
  configured provider keeps showing `--` for up to 15 minutes.
- `ProviderSetupCoordinator` starts with empty statuses, so a provider with a
  stored Keychain credential always reads "Not configured" when Settings opens.
- The Settings window can open behind the frontmost app because the app runs as
  an `LSUIElement` accessory.

## Tasks

1. **Single-instance enforcement** — add `SingleInstanceGuard` and bail out of a
   duplicate launch before building a menu or status item.
2. **LaunchAgent** — launch through `open -a` and drop the redundant
   `StartInterval`; the app already self-refreshes every 900s.
3. **Menu re-fit** — make `AppDelegate` an `NSMenuDelegate` and re-fit the
   hosting view to `fittingSize` in `menuWillOpen`.
4. **Icon follows preferences** — compose the status icon from visible cards
   only, and refresh it when defaults change.
5. **Refresh after credential change** — thread an `onCredentialsChanged`
   callback from `ProviderSettingsView` to `AppDelegate`.
6. **Truthful status** — load stored Keychain credentials when Settings opens,
   and clear the SecureField after a successful save.

## Verification

- `swift build` clean.
- `swift test --filter ProviderSettings` plus the full existing suite.
- New unit tests for `SingleInstanceGuard` decision logic and for the stored-status
  loader against a fake credential store.
- Runtime check: exactly one `OpencodeWidgetApp` process after reloading the agent.
