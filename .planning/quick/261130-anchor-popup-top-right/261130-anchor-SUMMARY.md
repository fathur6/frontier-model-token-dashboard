---
quick_id: 261130-anchor
status: complete
date: 2026-11-30
---

# Quick Task 261130-anchor: Anchor the chart popup top-right and compact it

## What shipped

- The Usage & Quota popup is now a top-right overlay: right edge 12 pt from the
  screen, top edge 8 pt below the menu bar, beside the status item, floating over
  the frontmost app.
- Size is capped at **1280×700** (72% width / 62% height on smaller screens)
  instead of 70% of both dimensions, removing the spare vertical space.
- Charts still fill the cards; hover, point marks, bar highlight and drag/arrow
  panning are unchanged.

## Files changed

- `opencode-widget/Sources/OpencodeWidgetApp/ChartDetailWindow.swift`
- `opencode-widget/Tests/OpencodeWidgetAppTests/ChartDetailTests.swift`
- `opencode-widget/project.yml`, `OpencodeWidgetApp/Info.plist`,
  `project.pbxproj` (1.5.8 / 14)

## Verification

- Window frame measured **1280×700 at (628, 46)** on the 1920×1243 screen —
  directly under the menu bar, overlaying the active app.
- Hover at the new size showed `$3.84 / 38% / 0 tokens` with the tooltip fully
  inside the quota card.
- 14 chart-detail tests and all suites pass.
- DMG: `OpencodeWidget-1.5.8.dmg`,
  SHA-256 `149698e3692ab75731dce61321c651b523da6b81a1b37f7e2119f7e9717d6092`.
- Installed 1.5.8 (14); previous 1.5.7 at
  `/tmp/OpencodeWidgetApp-1.5.7-backup.app`.

## Not done

- Published together with the Settings work as **v1.5.9 (15)** on 2026-11-30:
  https://github.com/fathur6/frontier-model-token-dashboard/releases/tag/v1.5.9
