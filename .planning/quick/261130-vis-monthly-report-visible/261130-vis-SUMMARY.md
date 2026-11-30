---
quick_id: 261130-vis
status: complete
date: 2026-11-30
---

# Quick Task 261130-vis: Make the Monthly report email visible in Settings

## What shipped

- Settings now uses a tall layout (min 700, ideal 760, max 900 pt) with a
  visible scroller, so the Monthly report section is on screen immediately.
- A small `SettingsWindowSizer` grows an existing short (450 pt) Settings window
  once on appearance and centres it, so upgrades cannot keep the section hidden.
- Released as **1.5.7 (build 13)**.

## Files changed

- `opencode-widget/Sources/OpencodeWidgetApp/ProviderSettingsView.swift`
- `opencode-widget/project.yml`, `OpencodeWidgetApp/Info.plist`,
  `project.pbxproj` (1.5.7 / 13)
- `version.json`, `docs/releases/v1.5.7.md`, `README.md`

## Verification

- Installed 1.5.7 (13), opened Settings with ⌘,; window measured 440×732 and the
  full Monthly report block — toggle, `you@example.com` field, guidance — was
  visible without scrolling.
- All four Swift test suites pass.
- DMG: `OpencodeWidget-1.5.7.dmg`,
  SHA-256 `b6f9dd5b646cbb0db36fd41dd4571e7ca1a7f40ad9493696847265789ea4b595`.

## Follow-up for Aman

- Type the recipient address into the field (the field is empty on installs that
  never set one) and close Settings. Today is the last day of November, so the
  report is due on the next refresh after a valid address is saved.

## Published

- Pushed `main` (`b9ea09b..10a570d`) and tag `v1.5.7`.
- Release: https://github.com/fathur6/frontier-model-token-dashboard/releases/tag/v1.5.7
- Manifest serves 1.5.7 / 13; downloaded asset checksum matches the local DMG.
