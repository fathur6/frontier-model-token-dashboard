---
phase: quick-261028-uuc
plan: "01"
subsystem: provider-settings
tags: [settings, launchagent, menu-bar, provider-preferences]
requires: [Phase 5 Settings]
provides: [single-instance enforcement, menu re-fit on open, settings-driven icon and data refresh]
affects: [OpencodeWidgetApp, ProviderSettingsView, ProviderSetupCoordinator, LaunchAgent]
tech-stack:
  added: []
  patterns: [NSMenuDelegate re-fit, UserDefaults.didChangeNotification observation, pure decision function for instance guard]
key-files:
  created: [opencode-widget/Sources/OpencodeWidgetApp/SingleInstanceGuard.swift]
  modified:
    - opencode-widget/Sources/OpencodeWidgetApp/OpencodeWidgetApp.swift
    - opencode-widget/Sources/OpencodeWidgetApp/ProviderSettingsView.swift
    - opencode-widget/Sources/OpencodeWidgetApp/ProviderSetupCoordinator.swift
    - opencode-widget/Tests/OpencodeWidgetAppTests/ProviderSettingsTests.swift
    - opencode-widget/Resources/LaunchAgent.plist
    - opencode-widget/install-launch-agent.sh
    - opencode-widget/OpencodeWidgetApp.xcodeproj/project.pbxproj
decisions:
  - "Treat the duplicate-instance LaunchAgent as the root cause, not the preference layer: defaults already proved the toggles persisted."
  - "Keep SettingsLink and activation separate; the window did open, so activation is a defensive fix rather than a rewrite."
  - "Keep the guard decision pure so it is testable without spawning real processes."
metrics:
  duration: "~45 minutes"
  completed: 2026-10-28
status: complete
---

# Quick Task 261028-uuc: Provider settings do not take effect

## What was actually wrong

The preference layer was healthy. `defaults read com.opencode.widget.app` on the
live machine already contained `provider-card-visible.deepseek = 0` and
`provider-card-visible.minimax = 0`, so toggles were being written correctly.

The real fault was **multiple running instances**. The installed LaunchAgent
(`~/Library/LaunchAgents/com.opencode.widget.agent.plist`, generated from
`Resources/LaunchAgent.plist`) ran the app binary directly with `RunAtLoad` and
`StartInterval 900`. A menu bar app never exits, so launchd kept adding another
copy every 15 minutes — `launchctl print` reported `runs = 2` and two live
processes 15 minutes apart. Each copy owns its own `MenuBarState`, menu and
status item, so a setting changed in one Settings window left every other
instance stale.

## Changes

1. **Single instance** — `SingleInstanceGuard` terminates a duplicate launch
   before it creates a status item. The decision function is pure so it can be
   tested without real processes.
2. **LaunchAgent** — launched through `open -a` with `StartInterval` removed;
   the app already self-refreshes every 900s. `install-launch-agent.sh` now uses
   `launchctl bootout` + `bootstrap`.
3. **Menu re-fit** — `AppDelegate` is an `NSMenuDelegate`; `menuWillOpen`
   re-fits the hosting view to `fittingSize`. Previously the frame was set once
   at launch when all data was nil.
4. **Icon follows preferences** — the status icon is composed from visible cards
   only, with an SF Symbol fallback when every balance card is hidden, and is
   refreshed on `UserDefaults.didChangeNotification`.
5. **Refresh after credential change** — `onCredentialsChanged` threads from
   `ProviderSettingsView` to `AppDelegate.requestRefresh()`; the SecureField is
   cleared once the secret is stored.
6. **Truthful status** — `loadStoredStatuses()` reports "Configured" for a
   provider whose Keychain credential already exists.
7. **Window activation** — `NSApp.activate(ignoringOtherApps:)` on appear so the
   accessory app's Settings window cannot open behind the frontmost app.

## Verification

- `swift build`: clean.
- `swift test`: 132 tests, 0 failures (including 3 new settings tests).
- Runtime: launching the new bundle twice left exactly one process alive.
- Runtime: after bootout/bootstrap, the agent is one-shot and only one
  `OpencodeWidgetApp` process remains (previously two and climbing).

## Notes and remaining risks

- The fixed build was verified from a local Debug bundle. `/Applications` still
  holds v1.5.3 (build 9), so the menu re-fit, icon and refresh fixes are not live
  until a new build is installed. The LaunchAgent fix is already live.
- OneDrive repeatedly turned source files into `dataless` placeholders because
  the boot volume was 100% full (179 MiB free). Xcode `DerivedData` was cleared
  to recover ~71 GB. `opencode-widget/.build` still syncs to OneDrive and should
  be excluded.
- OneDrive also rewrites file modes to `0755`, producing spurious
  `old mode 100644 / new mode 100755` diffs across ~70 untouched files. The
  commit normalises modes for the files it touches; `git config core.fileMode
  false` would silence the rest.
