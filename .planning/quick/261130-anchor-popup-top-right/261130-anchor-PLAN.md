---
quick_id: 261130-anchor
status: complete
date: 2026-11-30
---

# Quick Task 261130-anchor: Anchor the chart popup top-right and compact it

## Goal

The chart popup opened centred and low with spare height. Anchor it near the
status item/menu bar, over the active app, and cap the size so there is no empty
space.

## Tasks

1. **Layout**
   - `ChartDetailWindowLayout.frame(in:)` now returns a top-right anchored
     rectangle: right edge 12 pt from the screen edge, top edge 8 pt under the
     menu bar, width capped at 1280, height capped at 700 (72% × 62% on smaller
     screens).
   - Update the frame tests.

2. **Verify and install**
   - Runtime check of placement and hover at the new size.
   - Bump 1.5.8 (14), build the DMG, install over /Applications.

## Done

- Window measured 1280×700 at (628, 46) on the 1920×1243 screen: directly under
  the menu bar and beside the status item, overlaying the frontmost app.
- Hover tooltip still fits and works at the narrower quota card width.
- Installed 1.5.8 (14). Not published (manifest still 1.5.7).
