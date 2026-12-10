# Frontier Model Token Dashboard — Windows

Windows tray build of the dashboard, in Tauri 2 (Rust shell + plain-HTML UI).
The macOS Swift app is untouched and lives in `../opencode-widget`.

## Status: phase 2

| Works | Not yet |
|---|---|
| Tray icon with a menu, window, hide-to-tray | Auto-update prompt |
| Live DeepSeek balance, MiniMax credit + prompts, ChatGPT Plus 5h/weekly quota | Code signing |
| Credentials from the widget store, falling back to OpenCode's `auth.json` | |
| Durable SQLite ledger — 12 months, same schema as macOS | |
| 168-hour Quota chart with both provider lines, refreshed every 5 minutes | |
| Local token telemetry — OpenCode, Codex and Hermes, de-duplicated | |
| **Tokenomics** — WCE, WTC, CQP, QWR with USD at 500 credits = $20 | |
| **Update prompt** — checked once a day against `version.json`, dismissable | |

## Updates

Once a day the app fetches the `windows` block of
[`version.json`](../../version.json) from `main`, compares it with the running
version and build, and shows a `vX.Y.Z available` row that opens the release
page. Nothing installs itself, and a dismissed version stays hidden until a
newer one appears.

Pushing `version.json` is what notifies users — tagging a release alone is not
enough. GitHub's CDN can serve a stale manifest for up to five minutes.

## Signing (optional)

Unsigned installers trigger SmartScreen. To sign in CI, add two repository
secrets and the workflow will use them:

| Secret | Value |
|---|---|
| `WINDOWS_CERT_PFX_BASE64` | base64 of your `.pfx` code-signing certificate |
| `WINDOWS_CERT_PASSWORD` | the certificate password |

Without them the signing step is skipped and the build still succeeds.

Cards show `—` plus a warning line when a provider cannot be reached, so a stale
value is never mistaken for a fresh one.

## Where credentials come from

Same precedence as macOS:

1. **The widget's own store** — Windows Credential Manager (`FrontierWidget/deepseek`,
   `FrontierWidget/minimax`; Keychain on macOS).
2. **OpenCode's shared file**, read-only: `%USERPROFILE%\.local\share\opencode\auth.json`.
3. ChatGPT Plus uses the Codex session in `%USERPROFILE%\.codex\auth.json`
   (`tokens.access_token`), read in memory only. Run `codex login` once.

Register a key with the widget store:

```powershell
# Windows: cmdkey can create a generic credential, but the simplest path is the
# macOS-style helper once Settings ships in phase 5.
```

Until Settings exists, the `auth.json` fallback is what most installs will use.

## Build on Windows

```powershell
winget install Rustlang.Rustup      # if Rust is missing
cd windows
npm install
npm run tauri dev                   # development
npm run tauri build                 # NSIS installer + portable exe
```

Output:

```
src-tauri/target/release/bundle/nsis/Frontier Model Token Dashboard_0.1.0_x64-setup.exe
src-tauri/target/release/frontier-widget.exe
```

The installer runs per-user, so no administrator prompt.

## Build in CI

`.github/workflows/windows.yml` builds on `windows-latest` for any `win-v*` tag
or manual dispatch, and uploads the NSIS installer plus the raw exe.

```bash
git tag win-v0.1.0
git push origin win-v0.1.0
```

## Why Tauri

- The UI is cards, bars and a donut — the same shapes the macOS app draws, and
  the reference design is HTML.
- Installer stays small (WebView2 ships with Windows 10/11; no bundled browser).
- Rust gives us a real tray, file access and SQLite without a JS runtime.

Full mapping of the macOS modules, Windows file paths, credential storage and
the release contract: [`../docs/windows/SPEC.md`](../docs/windows/SPEC.md).
