# Frontier Model Token Dashboard — Windows

Windows tray build of the dashboard, in Tauri 2 (Rust shell + plain-HTML UI).
The macOS Swift app is untouched and lives in `../opencode-widget`.

## Status: phase 1 scaffold

| Works | Not yet |
|---|---|
| Tray icon with a menu, window, hide-to-tray | Live provider fetches |
| The full card layout: DeepSeek, MiniMax, OpenAI with both quota bars | SQLite ledger and 168-hour charts |
| Charts / Tokenomics tabs, four metric tiles, usage block, SVG donut | Auto-update prompt |
| Typed `snapshot` command the UI renders from | Code signing |

Phase 1 returns **representative data** and the UI labels it `POC data`, so
nobody mistakes it for live numbers.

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
