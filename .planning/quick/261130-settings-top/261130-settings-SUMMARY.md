---
quick_id: 261130-settings
status: complete
date: 2026-11-30
---

# Quick Task 261130-settings: Settings window on top + email persistence

## What shipped

- Settings opens at the **top-left** of the active screen, 8 pt under the menu
  bar (16 pt from the left), instead of the saved low position.
- Height reduced to **600 pt content (632 pt window)**; the Monthly report
  section ends with only the normal bottom padding, so the large empty area is
  gone.
- The window sizer re-applies after AppKit restores the saved frame, so the old
  450/732 pt positions cannot win.
- **Fix:** the recipient binding now persists the value passed by the field
  instead of reading `@State` straight after assignment. The email survives quit
  and relaunch.

## Files changed

- `opencode-widget/Sources/OpencodeWidgetApp/ProviderSettingsView.swift`
- `opencode-widget/project.yml`, `OpencodeWidgetApp/Info.plist`,
  `project.pbxproj` (1.5.9 / 15)

## Verification

- Window measured **440 × 632 at (16, 46)**; Providers and the whole Monthly
  report block visible without scrolling.
- Typed `fathur6@gmail.com`; `defaults read com.opencode.widget.app
  monthly-report.recipient` returns `fathur6@gmail.com`, and the status line
  shows “The report will be emailed to fathur6@gmail.com.”
- All four Swift test suites pass.
- DMG: `OpencodeWidget-1.5.9.dmg`,
  SHA-256 `07c5475635f1ed1336e37a4fb2e4b69c3daac86f4a813b436263f8a409e8acdb`.
- Installed 1.5.9 (15).

## Published

- Released everything as **v1.5.9 (build 15)**:
  https://github.com/fathur6/frontier-model-token-dashboard/releases/tag/v1.5.9
- `main` pushed through `451ee2a`; tag `v1.5.9` pushed.
- Manifest serves 1.5.9 / 15; downloaded asset checksum matches.
- The installed 1.5.9 (15) matches the published DMG.
