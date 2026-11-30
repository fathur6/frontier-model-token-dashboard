---
quick_id: 261130-cmb
status: complete
date: 2026-11-30
---

# Quick Task 261130-cmb: Combined Usage & Quota popup

## What shipped

- Both chart cards now open the same floating window, sized to 70% of the active
  screen and centred. **Quota is on the left, Usage on the right.**
- Hovering a line draws a crosshair, a point mark on each series, and a tooltip
  with the hour plus DeepSeek/OpenAI values.
- Hovering the consumption bars highlights that hour's bar and reports its
  combined token count in the tooltip.
- Both charts share one visible window; dragging either pans both, the footer
  arrows step a day, and **Latest** returns to the newest 168 hours.
- Menu cards show an expand glyph and open the popup after the menu closes.

## Files changed

- `Sources/OpencodeWidgetApp/ChartDetailWindow.swift` (new)
- `Sources/OpencodeWidgetApp/ChartDetailView.swift` (new)
- `Sources/OpencodeWidgetApp/OpencodeWidgetApp.swift`
- `Sources/OpencodeWidgetApp/UsageHistoryChart.swift`
- `Sources/OpencodeWidgetApp/DeepSeekRemainingChart.swift`
- `Tests/OpencodeWidgetAppTests/ChartDetailTests.swift` (new, 14 tests)
- `project.yml`, `OpencodeWidgetApp/Info.plist`, `project.pbxproj` (1.5.6/12)
- `version.json`, `docs/releases/v1.5.6.md`, `README.md`

## Verification

- `swift build` and all four test suites pass.
- Runtime (real data): window frame 1344×810 at (288, 212) on a 1920×1243 screen;
  tooltips/point marks/bar highlight verified; drag panned both charts.
- DMG `OpencodeWidget-1.5.6.dmg` built and mounted; reports 1.5.6 (12), arm64.
- SHA-256: `91ddaf1a08091c72b687e32d5d3814ad0d4bb1c507aea7401b7cb7bbf2dfa198`
- Installed over `/Applications`; previous 1.5.5 bundle backed up at
  `/tmp/OpencodeWidgetApp-1.5.5-backup.app`.

## Published

- Pushed `main` (`fc198f8..0caf248`) and tag `v1.5.6`.
- GitHub release published:
  https://github.com/fathur6/frontier-model-token-dashboard/releases/tag/v1.5.6
- Manifest on `main` serves 1.5.6 / 12; release page returns HTTP 200.
- Downloaded the published DMG and verified SHA-256 matches the local artifact.
- Installed build (1.5.6 / 12) is the same source as the published DMG.
