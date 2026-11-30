---
quick_id: 261130-rls
status: complete
date: 2026-11-30
---

# Quick Task 261130-rls: Prepare v1.5.5 release

## Prepared

| Item | Value |
|---|---|
| Marketing version | 1.5.5 |
| Build | 11 |
| Manifest | `version.json` → 1.5.5 / 11 / tag v1.5.5 |
| Release notes | `docs/releases/v1.5.5.md` |
| DMG | `opencode-widget/build/OpencodeWidget-1.5.5.dmg` |
| SHA-256 | `9f2c9561d1bb925ed1e41ee194f8179a82d634af6432841ef7bb2c2a4a7a684a` |
| Architecture | arm64 |
| Signing | ad-hoc, not notarized |

## Files changed

- `version.json`
- `opencode-widget/project.yml`
- `opencode-widget/OpencodeWidgetApp/Info.plist`
- `opencode-widget/OpencodeWidgetApp.xcodeproj/project.pbxproj` (regenerated)
- `docs/releases/v1.5.5.md` (new)
- `README.md`

## Verification

- All four Swift test suites pass after the bump.
- `package-dmg.sh` Release build + DMG packaging succeed.
- Mounted DMG reports `CFBundleShortVersionString 1.5.5`,
  `CFBundleVersion 11`, `arm64`, identifier `com.opencode.widget.app`,
  signature `adhoc`.
- `version.json` parses as valid JSON.

## Published and installed (2026-11-30, approved by Aman)

- Pushed `main` (`7df2e80..e4fa068`, 18 commits).
- Tag `v1.5.5` created and pushed.
- GitHub release published with the DMG:
  https://github.com/fathur6/frontier-model-token-dashboard/releases/tag/v1.5.5
- Downloaded the published asset and verified its SHA-256 matches the local DMG.
- Installed over `/Applications/OpencodeWidgetApp.app`; running build reports
  1.5.5 (11), arm64, ad-hoc signature.
- Previous 1.5.4 bundle backed up at `/tmp/OpencodeWidgetApp-1.5.4-backup.app`.

## Follow-up for Aman

- Open **Settings → Monthly report** and enter the recipient address. The
  install starts with no recipient, so no month-end email is sent until then.
