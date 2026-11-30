---
quick_id: 261130-settings
status: complete
date: 2026-11-30
---

# Quick Task 261130-settings: Settings window on top + email persistence

## Goal

Move the Settings window to the top of the screen (like the chart popup) and
shrink it to remove the empty space below the Monthly report section. While
testing, the recipient typed earlier had not persisted — fix that too.

## Tasks

1. **Placement and size**
   - Frame min/ideal height 600 (was 640/760).
   - `SettingsWindowSizer` places the window at the top-left of the visible
     frame (16 pt from the left, 8 pt under the menu bar) on appearance, and
     re-applies after the Settings scene restores its saved frame.

2. **Persistence**
   - Bindings now pass the new value into `persistReportSettings(recipient:enabled:)`
     instead of reading `@State` immediately after assignment.

3. **Verify**
   - Open Settings with ⌘,: window at (16, 46), 440 × 632, full section visible.
   - Type `fathur6@gmail.com`; `defaults read` confirms it saved and the status
     line shows the green confirmation.

## Done

- Installed 1.5.9 (15). Not published.
