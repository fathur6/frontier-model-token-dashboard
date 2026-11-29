---
quick_id: 261130-b1f
status: complete
date: 2026-11-30
---

# Quick Task 261130-b1f: Configurable monthly report email recipient

## What shipped

- New **Settings → Monthly report** section with:
  - an enable toggle,
  - a recipient email field,
  - inline states for off / missing / invalid / valid.
- Recipient and enablement persist in UserDefaults and apply on the next
  refresh — no restart needed.
- `QuotaLedgerService.runMonthlyReportIfDue()` resolves the recipient at send
  time and sends nothing when the feature is off or the address is unusable.
  The hardcoded `fathur6@gmail.com` is gone.
- Address validation is conservative: one `@`, no whitespace, dotted domain,
  RFC length limits. It rejects empty, `name@`, `@example.com`, `name@example`,
  `name@.example.com`, and spaces.

## Files changed

- `opencode-widget/Sources/OpencodeWidgetShared/MonthlyReportPreferences.swift` (new)
- `opencode-widget/Sources/OpencodeWidgetApp/QuotaLedgerService.swift`
- `opencode-widget/Sources/OpencodeWidgetApp/ProviderSettingsView.swift`
- `opencode-widget/Tests/OpencodeWidgetSharedTests/MonthlyReportPreferencesTests.swift` (new)
- `opencode-widget/OpencodeWidgetApp.xcodeproj/project.pbxproj` (regenerated)
- `README.md`

## Verification

- `swift build` — passes.
- `swift test` — all suites pass (132 app tests + 6 new preference tests).
- Settings window rendered with real AppKit: toggle, field, and all four status
  states display correctly at 440×640.
- Defaults left clean after testing (no test recipient saved to the app domain).

## Notes

- Existing installs start with the email feature enabled but no recipient, so
  they will not send until an address is entered. This removes the previous
  behaviour of always emailing one hardcoded address.
- No version bump in this commit; release numbering is left to the publish step.
