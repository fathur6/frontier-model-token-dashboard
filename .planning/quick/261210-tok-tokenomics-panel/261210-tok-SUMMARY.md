---
quick_id: 261210-tok
status: complete
date: 2026-12-10
linear: DAF-74
---

# Quick Task 261210-tok: Tokenomics panel with USD equivalents

Implemented as **commit `7a386c9`** on `main`. Not yet released — no version bump,
DMG or tag, per the tag-last checklist in `README.md`.

## What shipped

### 1. One constant owns the money

`SolCreditModel` holds the published GPT-6.2 Sol rates (input 50, cached input
2.5, output 250 credits per 1M tokens) and the purchased pack price
(`creditsPerPack = 500`, `usdPerPack = 20`). `usdPerCredit` is derived, so moving
to a different pack price is a one-line change rather than a hunt for `0.04`.

### 2. Four metrics with provenance

| Metric | Rule | Baseline shown |
|--------|------|----------------|
| WCE | tokens × blended rate ÷ (weekly% used / 100) | 923 cr |
| WTC | `WCE × 10⁶ ÷ (50·fᵢ + 2.5·f_c + 250·f_o)` | 41.95M |
| CQP | `C_purchased ÷ WCE × 100` | 13.54% |
| QWR | `ΣΔ(5h%) ÷ ΣΔ(weekly%)`, pooled | 6.403× |

Each metric carries `measured`, `modelled` or `provisional`. Nothing is presented
as a measurement unless it came from this account's own observations.

### 3. Measurement without a schema change

`QuotaLedgerService.tokenomicsEstimate(cache:now:)` reads existing rows:

- tokens inside the active weekly window (`resetDate − 168 h` to now);
- QWR from consecutive snapshots where `openai_five_hour_reset_at` is unchanged,
  so a 5-hour reset never enters the sample as a bogus delta;
- weekly consumption from the live quota reading.

No new columns, no new tables, no network calls.

### 4. USD everywhere credits appear

| Tile | Credit | USD |
|------|--------|-----|
| Weekly credit equivalent | 923 cr | $36.92 / week |
| Weekly token capacity | 41.95M | $0.88 / 1M tokens |
| Credit-to-quota parity | 125 cr | $5.00 |
| Quota window ratio | 6.403× | ≈ $5.77 per 5 h window |

A footer states the rate and the per-million credit prices so a reader can audit
the arithmetic without opening code.

### 5. Placement

`ChartDetailView` gained a Charts / Tokenomics segmented control; the menu panel
is unchanged. The popup title became "Frontier Dashboard" and pan controls hide
on the Tokenomics tab.

## Verification

- `swift test` — **332 tests, 0 failures** (316 baseline + 16 new).
- `TokenomicsTests` reproduces the shared analysis exactly: 923 → 41.95M,
  125 cr → 13.54%, $36.92 per week, $0.88 per 1M tokens.
- Guard tests cover `nan`, `infinity`, negative tokens, a malformed distribution,
  a 0 % weekly reading, backwards deltas and oversized (>25 %) jumps.

## Limits / next

- WCE is **modelled**, not measured: the ledger stores combined input tokens, not
  the uncached / cached / output split, so the 15 : 80 : 5 distribution is applied
  as the shared analysis does. Persisting the split would upgrade WCE to
  `measured`; that needs columns in `quota_snapshots` and a schema migration.
- Purchased credits are fixed at 125 (one $5 pack). A Settings field would let the
  parity tile answer "what would my balance buy" for any amount.
- The iPhone widget is untouched by design.
- Release steps (version bump, DMG/ZIP, Linear update, tag) are still pending.
