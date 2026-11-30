---
quick_id: 261130-cmb
status: complete
date: 2026-11-30
---

# Quick Task 261130-cmb: Combined Usage & Quota popup

## Goal

Clicking either chart must open one large popup (70% of the screen, centred)
with **Quota on the left and Usage on the right**. Hovering a line shows the
point and its values; hovering a consumption bar shows the bar's value.

## Tasks

1. **Popup shell**
   - `Sources/OpencodeWidgetApp/ChartDetailWindow.swift` (new): floating
     `NSPanel` at 70% of the active screen, centred; pure frame/clamp helpers.
   - Verify: unit tests for frame size/centring and pan clamp.

2. **Combined view**
   - `Sources/OpencodeWidgetApp/ChartDetailView.swift` (new): HStack of Quota
     (left) and Usage (right), shared time window, drag/arrow panning, hover
     crosshair, per-series point marks, line tooltips, bar highlight and
     consumption tooltip.
   - Verify: runtime check with real data + unit tests for tooltips/format.

3. **Menu wiring and release**
   - Wrap both chart cards in buttons with the expand glyph
     (`OpencodeWidgetApp.swift`, `UsageHistoryChart.swift`,
     `DeepSeekRemainingChart.swift`).
   - Bump 1.5.6 (12), update manifest and release notes, build DMG.

## Done

- Popup opens at 70% (1344×810 on the 1920-wide screen) with Quota left, Usage right.
- Hovering a quota line showed `$3.84 / 38% / 0 tokens`; hovering a usage line
  showed `7.9M / 3.7K` tokens with point marks; a bar hover reported
  `5.1M tokens` and highlighted the bar.
- Dragging panned both charts from Nov 23–30 to Nov 18–25.
- Installed 1.5.6 (12) locally. **Not published** (no push/tag/release yet).
