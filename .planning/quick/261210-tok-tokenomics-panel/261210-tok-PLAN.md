---
quick_id: 261210-tok
status: in-progress
date: 2026-12-10
linear: DAF-74
---

# Quick Task 261210-tok: Tokenomics panel with USD equivalents

## Scope

Add a **Tokenomics** panel to the existing chart popup showing the four GPT-6.2 Sol
metrics from the shared analysis, and put a USD figure beside every credit value
at the purchased rate **500 credits = USD 20** (`$0.04` per credit).

Ship on macOS only; `companion/` and `scriptable/` are untouched.

## Model

| Metric | Formula | Baseline |
|--------|---------|----------|
| WCE — weekly credit equivalent | `C_equivalent ÷ (weekly% used / 100)` | 923 cr |
| WTC — weekly token capacity | `WCE × 10⁶ ÷ (50·fᵢ + 2.5·f_c + 250·f_o)` | 41.95M |
| CQP — credit-to-quota parity | `C_purchased ÷ WCE × 100` | 13.54% at 125 cr |
| QWR — quota window ratio | `ΣΔ(5h%) ÷ ΣΔ(weekly%)`, pooled | 6.403× |

Official Sol credit rates per 1M tokens: input 50, cached 2.5, output 250.

## Tasks

1. **Pure model** — `OpencodeWidgetShared/Tokenomics.swift`: credit rates, USD
   conversion, distribution, estimate with per-metric provenance and clamps.
   No SwiftUI, no I/O.
2. **Unit tests** — baseline reproduction (923 → 41.95M, 125 cr → 13.54%),
   USD rate (500 → $20, 125 → $5), pooling, reset-boundary exclusion, zero and
   non-finite guards.
3. **Measurement** — `QuotaLedgerService.tokenomicsEstimate(cache:)` reads the
   ledger only: tokens inside the active weekly window, and QWR from consecutive
   snapshot deltas where the 5-hour reset timestamp is unchanged.
4. **Presentation** — `TokenomicsPanel.swift` with the four tiles plus a
   calibration-status block, monochrome.
5. **Wiring** — a Charts / Tokenomics segmented control in `ChartDetailView`;
   `MenuBarState.tokenomics` set during refresh.

## Guardrails

- No ledger schema change; the metrics read existing rows.
- Provisional fallbacks are labelled as such — never presented as measured.
- No NaN, infinity or divide-by-zero reaches the UI.
