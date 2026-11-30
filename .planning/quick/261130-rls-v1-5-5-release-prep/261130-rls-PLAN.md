---
quick_id: 261130-rls
status: complete
date: 2026-11-30
---

# Quick Task 261130-rls: Prepare v1.5.5 release

## Goal

Prepare everything needed to publish v1.5.5, without pushing, tagging or
publishing the GitHub release. Aman reviews first.

## Tasks

1. **Bump the bundle**
   - `opencode-widget/project.yml`, `OpencodeWidgetApp/Info.plist`, and the
     regenerated `project.pbxproj`: 1.5.4 (10) → 1.5.5 (11).
   - Verify: `PlistBuddy`, `grep MARKETING_VERSION`, `xcodegen generate`.

2. **Advertise the release**
   - `version.json`: latest 1.5.5, build 11, tag URL, one-line notes.
   - `docs/releases/v1.5.5.md`: highlights, behaviour, verification, artifact
     checksum, signing notes.
   - `README.md`: features line + v1.5.5 section.
   - Verify: manifest is valid JSON.

3. **Build the artifact**
   - `opencode-widget/package-dmg.sh` (Release).
   - Verify: mount DMG, read bundle version 1.5.5 (11), `lipo` architecture,
     ad-hoc signature, SHA-256.

## Done

- DMG built at `opencode-widget/build/OpencodeWidget-1.5.5.dmg`.
- SHA-256 recorded in the release notes.
- All four Swift test suites pass.
- Nothing pushed, tagged or published.
