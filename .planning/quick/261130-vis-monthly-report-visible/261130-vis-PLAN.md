---
quick_id: 261130-vis
status: complete
date: 2026-11-30
---

# Quick Task 261130-vis: Make the Monthly report email visible in Settings

## Problem

The Monthly report recipient field shipped in 1.5.6, but the Settings window
restored a saved frame of 440×450. The section sat below the fold, so it looked
missing unless the user scrolled.

## Tasks

1. **Taller Settings layout**
   - `ProviderSettingsView`: frame minHeight 700 / ideal 760 / max 900 and a
     visible scroll indicator.
   - `SettingsWindowSizer`: on appearance, grow a saved short window to 760 pt
     content height and centre it.

2. **Release**
   - Bump 1.5.7 (13), update version.json, release notes, README.
   - Build DMG, install, verify the section is visible without scrolling.

## Done

- Settings opens at 440×732 with the whole Monthly report section visible
  (toggle, field, guidance), including after the old 450 pt frame.
- Installed 1.5.7 (13) and opened Settings via ⌘, to verify.
- All four Swift test suites pass.
