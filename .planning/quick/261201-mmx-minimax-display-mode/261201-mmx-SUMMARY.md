---
quick_id: 261201-mmx
status: complete
date: 2026-12-01
---

# Quick Task 261201-mmx: Selectable MiniMax figures (API Credit / Token Plan)

Released as **1.5.11 (build 19)**.

## Problem

The MiniMax card always drew a prompt line. API credit and Coding Plan prompts
come from two different MiniMax products, and `minimaxUsage` is `nil` whenever
the account has no Coding Plan, so a pay-as-you-go account saw
`MiniMax / $14.20 credit / Prompts unavailable` on every refresh.

## What shipped

- `ProviderDisplayPreferences.MiniMaxDisplayMode` — `credit`, `plan`, `both`,
  persisted under `provider-minimax-display-mode`, defaulting to `both` and
  falling back to `both` for unknown stored values.
- A segmented `Show` picker in the MiniMax row of Settings, with a caption
  explaining that the two figures are separate products.
- `MenuContent.miniMaxRows(mode:credit:usage:)` builds the card lines:
  - `credit` → credit figure, or `Credit unavailable` when missing/non-finite.
  - `plan` → prompt figure, or `Prompts unavailable` when there is no plan.
  - `both` → credit plus prompts **only for the figures that exist**; falls back
    to `Unavailable` when neither was fetched.
- The card renders rows from that model, so the same decision drives layout and
  the live update.

## Why "Both" is the default

It keeps prior behaviour for accounts that have both figures, and it now removes
the empty line for accounts that do not — which is the reported annoyance. An
explicit single-figure choice still shows an honest "unavailable" string instead
of silently hiding the request.

## Verification

- `swift test` — **305 tests, 0 failures** (10 new in `MenuContentTests`).
- Live, on the installed build 19:

| Mode | Card |
|---|---|
| Both | `MiniMax · $14.20 credit · ≈ RM63.90` |
| Token Plan | `MiniMax · Prompts unavailable` |
| API Credit | `MiniMax · $14.20 credit · ≈ RM63.90` |

- `defaults read com.opencode.widget.app provider-minimax-display-mode` returned
  `plan`, then `credit`, then `both`, confirming persistence and live re-render.
- `package-dmg.sh` and `package-zip.sh` both passed strict codesign verification
  and produced AppleDouble-free artifacts.

## Note on the earlier "missing status item"

While verifying, one launch produced a process with no menu-bar item. Cause was
not this change: launching while the previous instance was still shutting down
makes the single-instance guard call `NSApp.terminate(nil)` during
`applicationWillFinishLaunching`, and the process can linger without finishing
termination. A clean relaunch always restored the item. Worth hardening later by
exiting the duplicate immediately rather than calling terminate and continuing.
