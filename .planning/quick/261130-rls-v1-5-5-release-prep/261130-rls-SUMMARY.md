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

## Not done (needs Aman's approval)

- `git push origin main`
- `git tag v1.5.5 && git push origin v1.5.5`
- `gh release create v1.5.5` with the DMG
- Installing the new build over `/Applications/OpencodeWidgetApp.app`
