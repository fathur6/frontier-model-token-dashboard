# Windows port — technical spec

Companion to the macOS app in `opencode-widget/`. The goal is the same product
on Windows: a tray app that shows balances, quota and tokenomics, installed from
a GitHub release.

## 1. Stack decision

**Tauri 2** (Rust shell + plain HTML/CSS/JS), chosen over the alternatives:

| Option | Why not |
|---|---|
| .NET 8 + WPF | Viable and the most native tray, but the UI would be rewritten in XAML rather than reused as markup, and chart work restarts from zero. |
| Electron | 90–120 MB installer and a bundled browser for a 360 px panel. |
| Python + pystray | Hard to make look native, awkward packaging and signing. |
| Porting Swift | Not possible. |

WebView2 is present on Windows 10 and 11, so no runtime ships with the app.

## 2. Module mapping

| macOS (`opencode-widget/Sources`) | Windows counterpart |
|---|---|
| `OpencodeWidgetShared/Tokenomics.swift` | `src-tauri/src/tokenomics.rs` — same formulas, same clamps |
| `OpencodeWidgetShared/UsageWindow.swift` | `src-tauri/src/usage.rs` |
| `OpencodeWidgetApp/OpenAIQuotaFetcher.swift` | `src-tauri/src/providers/openai.rs` |
| `OpencodeWidgetApp/DataFetcher.swift` | `src-tauri/src/providers/{deepseek,minimax}.rs` |
| `OpencodeWidgetApp/LocalUsageReader.swift` | `src-tauri/src/usage_reader.rs` |
| `OpencodeWidgetLedger/QuotaLedger.swift` | `src-tauri/src/ledger.rs` (same schema) |
| `OpencodeWidgetApp/TokenomicsPanel.swift` | `ui/index.html` |
| `OpencodeWidgetApp/UpdateChecker.swift` | update check in Rust, manifest shared |

The formulas must stay identical. Keep `docs/TOKENOMICS.md` (to be written) as
the single source for WCE / WTC / CQP / QWR and for the rate
**500 credits = USD 20 ($0.04/credit)**.

## 3. Windows file paths

| Data | Windows path |
|---|---|
| OpenCode auth | `%USERPROFILE%\.local\share\opencode\auth.json` |
| OpenCode database | `%USERPROFILE%\.local\share\opencode\opencode.db` |
| Codex auth | `%USERPROFILE%\.codex\auth.json` |
| Codex sessions | `%USERPROFILE%\.codex\sessions`, `.codex\archived_sessions` |
| Hermes database | `%USERPROFILE%\.hermes\state.db` |
| Widget cache | `%LOCALAPPDATA%\FrontierWidget\widget-data.json` |
| Ledger | `%LOCALAPPDATA%\FrontierWidget\quota.db` |

Paths are derived from the environment, never hardcoded to a drive letter.

## 4. Credentials

macOS uses the Keychain. On Windows:

- **Primary**: Windows Credential Manager, target `FrontierWidget/deepseek` and
  `FrontierWidget/minimax` (via the `windows` crate or `keyring`).
- **Fallback**: the read-only legacy `auth.json` files above, same precedence as
  macOS — widget credential first, then only that provider's legacy value.
- The Codex OAuth token from `~/.codex/auth.json` is read in memory only and is
  never persisted by the widget.

Identifiers in the `wham/usage` response (`email`, `user_id`, `account_id`) are
not modelled, exactly as on macOS.

## 5. Ledger schema

Copy `QuotaLedger.createSchema()` verbatim so the two platforms stay
interchangeable:

```
quota_snapshots(hour PK, deepseek_usd, openai_percent, deepseek_input_tokens,
                openai_input_tokens, openai_estimated_cost_usd, source,
                recorded_at, openai_five_hour_percent, openai_five_hour_reset_at)
quota_month_mark(yyyy_mm PK, emailed_at)
usage_observations(source, id, provider, session_id, request_id, hour, tokens, cost)
usage_managed_hours(hour, provider)
usage_source_state(source PK, observed_through)
```

Retention: 12 months, pruned monthly. Timestamps stay ISO-8601 strings so a
database can move between machines.

## 6. Release contract

`version.json` at the repository root is read by the macOS app today with
`JSONDecoder`, which ignores unknown keys. Add a platform block without
disturbing it:

```json
{
  "latest": "1.5.19", "build": 27, "url": "https://github.com/…/tag/v1.5.19",
  "notes": "…",
  "windows": { "latest": "0.1.0", "build": 1,
               "url": "https://github.com/…/tag/win-v0.1.0" }
}
```

Rules that keep the two apps honest:

- Tags: `vX.Y.Z` for macOS, `win-vX.Y.Z` for Windows. Never reuse a build.
- The Windows updater reads the same raw URL (`…/main/version.json`) once a day,
  skips versions the user dismissed, and links to the release page — no silent
  installs.
- GitHub CDN can serve a stale manifest for up to five minutes after a push
  (`cache-control: max-age=300`). Harmless daily, but never test a prompt
  immediately after publishing.

## 7. Phases

| Phase | Scope | Exit criteria |
|---|---|---|
| 1 ✅ | Tray, window, tabs, layout, typed `snapshot`, CI build | Installer artifact produced by `windows-latest` |
| 2 ✅ | Real fetches (DeepSeek, MiniMax, `wham/usage`) + credential resolution | Live balances matching the macOS app |
| 3a ✅ | Ledger (same schema), hourly recording, 168-hour Quota chart | History survives restart |
| 3b ✅ | `LocalUsageReader` port: OpenCode DB, Codex JSONL, Hermes DB, de-duplication | Real token totals match macOS |
| 4 ✅ | Tokenomics from telemetry (WCE, WTC, CQP, QWR) plus the by-source donut | Numbers match the macOS panel |
| 5 ✅ | Daily update check against `version.json`, dismissable row, optional signing hook | Users notified; unsigned builds still install |

### Version numbering

Both apps share **one sequence**: Windows follows the macOS version and build,
even when a release only touches one platform. macOS 1.5.19 (27) and Windows
1.5.20 (28) are therefore adjacent builds, not competing schemes.

The manifest keeps two blocks because the two apps read different ones, but the
numbers they carry come from the same counter.| 4 | Tokenomics from real telemetry, donut by source | WCE/QWR computed, not representative |
| 5 | Update check, NSIS polish, code signing | Users notified; SmartScreen clean |

## 8. Risks

- **No Rust toolchain on the authoring Mac.** Phase 1 is validated by the first
  CI run; expect one round of compile fixes.
- **SmartScreen.** Unsigned installers show "Windows protected your PC". Either
  buy an OV certificate or document the More info → Run anyway step.
- **`wham/usage` is undocumented.** Same risk as macOS; keep the fetch isolated
  in one module and fall back to cached values.
- **Path case.** The ledger stores `openAI` (capital AI) as a provider value;
  queries must match exactly. This already caused one bug on macOS.
- **WebView2 absence.** Old Windows 10 builds may lack it; Tauri's bootstrapper
  can install it, at the cost of a larger first run.
