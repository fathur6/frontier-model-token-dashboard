# Local iPhone usage widget (Mac companion API + Scriptable)

This feature mirrors the existing macOS dashboard to an iPhone Home Screen
widget **without** exposing any provider account to the phone and **without**
changing the dashboard.

```
Frontier Model Token Dashboard (unchanged)
        │  writes its normal cache
        ▼
~/Library/Application Support/OpencodeWidgetApp/widget-data.json
        │  read-only, allowlisted projection
        ▼
companion/frontier_usage_api   ── HTTPS + Bearer token ──▶  Scriptable widget
   (Python 3.9+, stdlib only)                                   (iPhone Keychain)
```

- The companion never calls DeepSeek, MiniMax or OpenAI.
- The companion never opens provider auth files or session databases.
- The dashboard, quota ledger, reporting and update mechanism are untouched.
- Fresh readings require the Mac to be awake and reachable. Otherwise the widget
  shows its last cached readings with an explicit offline/stale state. An opt-in
  hourly iCloud snapshot (section 13b) also works away from home.

> **Scope:** this is a private service for one Mac and one iPhone on the same
> trusted Wi-Fi network. It is not a public server. Do not port-forward it, put
> it behind a public reverse proxy, or reuse a provider API key as its token.

---

## 1. Prerequisites

| Component | Requirement |
|-----------|-------------|
| macOS | 14 or newer (the dashboard target) |
| Dashboard | the existing app from this repository, already refreshing |
| Python | 3.9+ (`/usr/bin/python3` is sufficient; no packages) |
| Node.js | optional, only for the widget test suite (18+) |
| iPhone | iOS 16+ with [Scriptable](https://scriptable.app) installed |
| Certificates | `mkcert` (recommended) or any TLS certificate with an IP SAN |
| Network | Mac and iPhone on the same trusted Wi-Fi/LAN |

Set one shell variable for the checkout path (quotations handle spaces):

```bash
REPO="$HOME/path/to/frontier-model-token-dashboard"
```

The Swift package declares `swift-tools-version: 6.3` and needs Swift 6.3+
(Xcode 16+). The companion does **not** build or modify the Swift project.

## 2. Confirm the dashboard cache exists

You only need to build or reinstall the dashboard if it is not already running
and refreshing.

```bash
cd opencode-widget
xcodegen generate          # if project.yml changed
xcodebuild -scheme OpencodeWidgetApp -configuration Debug build
```

Launch the dashboard once and let it perform a refresh (it polls every 900 s).
Then confirm the cache exists **without printing its contents**:

```bash
ls -lh "$HOME/Library/Application Support/OpencodeWidgetApp/widget-data.json"
```

A non-zero file that is being updated is enough. Do not paste the file into
issues or chats: it contains provider balances and local usage.

## 3. Install the companion (loopback first)

```bash
cd "$REPO/companion"
/usr/bin/python3 -m frontier_usage_api init
/usr/bin/python3 -m frontier_usage_api check
```

`init` creates `~/.config/frontier-usage-api/config.json` with mode `0600` and
prints the widget token **once**. Only its SHA-256 digest is written to disk.
Copy the token straight into Scriptable (step 10); do not save it to a shared
note, shell history, or CI log.

Defaults are deliberately narrow:

- binds `127.0.0.1:8787` (loopback only)
- `allowLan` is `false`
- no TLS is required for loopback; TLS is mandatory for any LAN address
- the token is only accepted in an `Authorization: Bearer …` header

Run it in the foreground once to confirm it starts:

```bash
/usr/bin/python3 -m frontier_usage_api serve
```

## 4. Find the Mac and iPhone local IPv4 addresses

Mac (Wi-Fi is usually `en0`):

```bash
ipconfig getifaddr en0
```

iPhone: **Settings → Wi-Fi → ⓘ** next to the network → **IP Address**.

Use addresses from the same subnet (for example `192.168.1.20` for the Mac and
`192.168.1.50` for the iPhone). Do not use `0.0.0.0`, a public address, or a
hostname: the companion only accepts literal private IPs.

## 5. Reserve stable addresses (recommended)

DHCP can hand out a different address after a lease change or router reboot,
which silently breaks the widget and invalidates an IP-based certificate. Add
DHCP reservations for both devices in the router, or configure a static lease
for the Mac. If an address must change later, see step 15.

## 6. Generate the dedicated widget token

The token must be independent of every provider credential:

```bash
cd "$REPO/companion"
/usr/bin/python3 -m frontier_usage_api rotate-token
```

This prints a new 256-bit token once and replaces only its digest in the
configuration. Run it in a private terminal. Never pipe it to a file, a chat, or
a shared log. To copy it on the same Mac without echoing it:

```bash
# macOS clipboard; avoid shell history and terminal scrollback
/usr/bin/python3 -m frontier_usage_api rotate-token | pbcopy
```

If you use `pbcopy`, clear the clipboard after pairing.

## 7. Configure HTTPS for the Mac address

`mkcert` creates a local CA and a certificate whose SAN matches the IP. Install
it on the Mac only (user-run):

```bash
brew install mkcert
mkcert -install                       # adds the local CA to the Mac trust store
mkdir -p "$HOME/.config/frontier-usage-api/tls"
cd "$HOME/.config/frontier-usage-api/tls"
mkcert -cert-file cert.pem -key-file key.pem 192.168.1.20 localhost 127.0.0.1
chmod 600 key.pem
chmod 644 cert.pem
```

If you use another CA, the certificate **must** include the Mac's LAN IP in
`subjectAltName` (for example `IP:192.168.1.20`). Scriptable validates
certificates; a mismatched name fails closed.

Edit `~/.config/frontier-usage-api/config.json`. Only the bind, LAN, client,
TLS and staleness keys change; keep the `tokenSha256` digest exactly as `init`
wrote it (the digest below is a placeholder):

```json
{
  "schemaVersion": 1,
  "bindAddress": "192.168.1.20",
  "port": 8787,
  "allowLan": true,
  "allowedClients": ["192.168.1.50"],
  "tokenSha256": "<unchanged digest>",
  "cachePath": "~/Library/Application Support/OpencodeWidgetApp/widget-data.json",
  "staleAfterSeconds": 1800,
  "maxCacheBytes": 8388608,
  "tls": {
    "certFile": "~/.config/frontier-usage-api/tls/cert.pem",
    "keyFile": "~/.config/frontier-usage-api/tls/key.pem"
  }
}
```

Rules enforced at startup:

- a non-loopback bind requires `allowLan: true`
- it must be a private/link-local literal IP (never `0.0.0.0`)
- `allowedClients` must pin at least one address
- TLS is mandatory off loopback
- the config and TLS private key must be owner-only (`0600`)
- unknown keys are rejected so typos cannot silently weaken the policy

Then verify:

```bash
cd "$REPO/companion"
/usr/bin/python3 -m frontier_usage_api check
/usr/bin/python3 -m frontier_usage_api serve
```

`check` reports the certificate expiry and cache presence without printing
cache contents.

## 8. Trust only the public CA certificate on the iPhone

Transfer **only** the public root certificate. Never transfer
`rootCA-key.pem`; the CA private key must stay on the Mac.

```bash
open "$(mkcert -CAROOT)"      # reveals rootCA.pem, not the key
```

1. AirDrop `rootCA.pem` to the iPhone (or email it to yourself).
2. Tap the file → **Settings → Profile Downloaded → Install**.
3. **Settings → General → About → Certificate Trust Settings** → enable full
   trust for the mkcert root.
4. Confirm the certificate has not expired (`check` on the Mac).

Do not use `allowInsecureRequest = true` in Scriptable, and do not install a CA
you did not create.

## 9. Grants and local-network permission

The first time Scriptable contacts the Mac, iOS may ask for **Local Network**
access. Allow it for Scriptable. If it was denied, enable it in
**Settings → Privacy & Security → Local Network → Scriptable**.

Also allow incoming connections for `python3` if macOS prompts. Do not disable
the firewall globally; allow the specific app or leave the prompt default.

## 10. Pair Scriptable securely

1. Open **Scriptable → +** and paste the contents of
   [`scriptable/FrontierUsage.js`](../../scriptable/FrontierUsage.js), or import
   the file from Files.
2. Run the script **in the app** (not from a widget).
3. Enter `https://192.168.1.20:8787/v1/usage` and the token from step 6.
4. The token is stored in the iOS Keychain and only sent as
   `Authorization: Bearer …`. It is never embedded in the script, the widget
   parameter, or a URL.

The endpoint must be HTTPS and exactly `/v1/usage`, with no query string,
trailing slash, or embedded credentials. The widget also refuses redirects: if
the final response URL differs from the configured endpoint, the reading is
discarded.

## 11. Add the Home Screen widget

1. Long-press the Home Screen → **+** → **Scriptable**.
2. Choose **Medium** (primary layout; small and large are supported).
3. Long-press the widget → **Edit Widget** → Script: `FrontierUsage`.
4. Leave the parameter empty. (The parameter is ignored on purpose; the endpoint
   comes from the Keychain.)

The medium and large layouts draw the OpenAI **5h** and **weekly** bars with
`DrawContext`: the filled portion is the remaining percentage, and the vertical
marker is the elapsed fraction of that window (5 hours / 168 hours) computed
from `resetsAt`. Small stays a compact text grid.

The widget requests a refresh about every 15 minutes via
`refreshAfterDate`, but **iOS decides** when widgets actually reload. Do not
expect exact 15-minute updates.

## 12. Verify authenticated access and rejection

On the Mac, with the token in an environment variable that is not echoed:

```bash
read -rs WIDGET_TOKEN        # paste the token, press Return
```

Authenticated (expect `200` and a JSON body):

```bash
curl -sS --cacert "$(mkcert -CAROOT)/rootCA.pem" \
  -H "Authorization: Bearer $WIDGET_TOKEN" \
  https://192.168.1.20:8787/v1/usage \
  | /usr/bin/python3 -m json.tool | head -40
```

Unauthenticated (expect `401`):

```bash
curl -sS -o /dev/null -w '%{http_code}\n' \
  --cacert "$(mkcert -CAROOT)/rootCA.pem" \
  https://192.168.1.20:8787/v1/usage
```

Wrong token (expect `401`), unsupported method (expect `405`), unknown path
(expect `404`), token in the query string (expect `400`):

```bash
curl -sS -o /dev/null -w '%{http_code}\n' --cacert "$(mkcert -CAROOT)/rootCA.pem" \
  -H "Authorization: Bearer wrong" https://192.168.1.20:8787/v1/usage
curl -sS -o /dev/null -w '%{http_code}\n' --cacert "$(mkcert -CAROOT)/rootCA.pem" \
  -X POST -H "Authorization: Bearer $WIDGET_TOKEN" https://192.168.1.20:8787/v1/usage
curl -sS -o /dev/null -w '%{http_code}\n' --cacert "$(mkcert -CAROOT)/rootCA.pem" \
  -H "Authorization: Bearer $WIDGET_TOKEN" https://192.168.1.20:8787/other
curl -sS -o /dev/null -w '%{http_code}\n' --cacert "$(mkcert -CAROOT)/rootCA.pem" \
  -H "Authorization: Bearer $WIDGET_TOKEN" "https://192.168.1.20:8787/v1/usage?token=x"
unset WIDGET_TOKEN
```

The response never contains provider credentials, emails, local paths, cache
contents, or the token.

## 13. Start the companion at login (optional)

The helper renders absolute paths with `plistlib`, so paths containing spaces
are handled correctly. It writes the plist but **does not load it**:

```bash
cd "$REPO/companion"
./launchd/install-launch-agent.sh
```

Then, when you are ready:

```bash
launchctl bootstrap gui/$(id -u) "$HOME/Library/LaunchAgents/com.fathur6.frontier-usage-api.plist"
launchctl print "gui/$(id -u)/com.fathur6.frontier-usage-api"
```

To stop or remove it:

```bash
launchctl bootout "gui/$(id -u)/com.fathur6.frontier-usage-api"
rm "$HOME/Library/LaunchAgents/com.fathur6.frontier-usage-api.plist"
```

Logs go to `~/Library/Logs/frontier-usage-api.log` and contain only method,
status and client address — never tokens or headers.

## 13b. Hourly iCloud bridge (opt-in, works away from home)

The LAN API is the freshest source, but it only works on the same network. For
office/cellular use the companion can publish the **same sanitized projection**
to Scriptable's iCloud Drive folder once an hour.

```
dashboard cache → companion (serve, hourly) → iCloud Drive
   → Scriptable reads FrontierUsage-usage.json → widget shows ICLOUD
```

**Privacy boundary:** the snapshot contains only the allowlisted projection
(balances, quota percentages, reset times, token summary). It never contains the
widget token, provider keys, emails, local paths or raw cache. It is stored in
your iCloud account, so anyone with access to that Apple ID can read those
figures. Delete the file to remove it.

### Enable / verify

There are two ways to run it. Pick one:

1. **Standalone, independent of Wi-Fi (recommended for travel/office)** — no
   port is bound, so it keeps exporting on any network or with Wi-Fi off:

   ```bash
   cd "$REPO/companion"
   /usr/bin/python3 -m frontier_usage_api snapshot --every 3600
   ```

   It exports immediately, then hourly. Run it from Terminal (see the privacy
   limitation below about launchd).

2. **Inside the LAN server** — `serve` also exports at startup and hourly
   (`--export-every`, default 3600 seconds):

```bash
cd "$REPO/companion"
/usr/bin/python3 -m frontier_usage_api serve --config ~/.config/frontier-usage-api/config.json
```

If both run, add `--export-every 0` to `serve` so only one process writes the
snapshot. Duplicate writers are harmless (atomic replace) but redundant.

Manual one-off (useful for testing):

```bash
/usr/bin/python3 -m frontier_usage_api export-icloud
```

The destination can be overridden with `icloudSnapshotPath` in the config, and
`--export-every 0` disables the hourly loop. Test harnesses should always set a
temporary destination so synthetic caches never reach the real snapshot.

It writes, atomically with mode `0600`:

```
~/Library/Mobile Documents/iCloud~dk~simonbs~Scriptable/Documents/FrontierUsage-usage.json
```

### Widget behaviour with the bridge

| Situation | Status |
|---|---|
| Mac reachable on the LAN | `LIVE` (LAN wins) |
| LAN unreachable, snapshot fresh | `ICLOUD` |
| LAN unreachable, snapshot or dashboard data older than 2 hours | `STALE CLOUD` |
| No LAN, no snapshot | `OFFLINE` with local cached readings, or `NO DATA` |

The widget calls `downloadFileFromiCloud()` before reading, then recomputes
staleness from the dashboard's `refreshedAt` and the snapshot's `generatedAt`.
The bridge allows two hours so one missed hourly export is not alarming; LAN
readings keep the stricter 30-minute threshold.

### macOS privacy limitation

A launchd job cannot write to iCloud Drive without Full Disk Access; macOS
returns `Operation not permitted`. Because of that, the hourly export runs inside
the `serve` process that **you** start, not as a separate LaunchAgent.

- Start `serve` from Terminal (as above) and the bridge works.
- If you start it with the LaunchAgent from section 13, LAN serving works but the
  iCloud export may be blocked. To make it work at login, grant Full Disk Access
  to `/usr/bin/python3` in System Settings → Privacy & Security, or start the
  server from Terminal after login.
- If the snapshot cannot be written, the widget simply shows the previous
  snapshot age (eventually `STALE CLOUD`); nothing else breaks.

### Remove the bridge

```bash
rm -f "$HOME/Library/Mobile Documents/iCloud~dk~simonbs~Scriptable/Documents/FrontierUsage-usage.json"
```

Then restart `serve` without `--export-every`, or with `--export-every 0`.
The widget reverts to LAN + local cache only.

## 14. Rotate, stop, uninstall and remove pairing

Rotate the token (widgets keep their cached readings until updated):

```bash
cd "$REPO/companion"
/usr/bin/python3 -m frontier_usage_api rotate-token
```

Then in Scriptable open the script, choose **Replace token**, and paste the new
token.

Stop the service: `Ctrl-C` in the foreground, or `launchctl bootout …` above.

Remove pairing and cached readings on the iPhone: run the script in Scriptable →
**Forget pairing & clear cache**.

Full uninstall:

```bash
# on the Mac
launchctl bootout "gui/$(id -u)/com.fathur6.frontier-usage-api" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/com.fathur6.frontier-usage-api.plist"
rm -rf "$HOME/.config/frontier-usage-api"
# delete the Scriptable script from the phone
```

Nothing in the dashboard, its cache, the ledger, or provider accounts is
modified by this feature.

## 15. When addresses or certificates change

1. Update the router reservation first.
2. Regenerate the certificate for the new IP:
   ```bash
   cd "$HOME/.config/frontier-usage-api/tls"
   mkcert -cert-file cert.pem -key-file key.pem 192.168.1.31 localhost 127.0.0.1
   chmod 600 key.pem
   ```
3. Update `bindAddress` and (if the phone changed) `allowedClients`.
4. Run `check`, restart the service.
5. In Scriptable choose **Change endpoint**; this clears the old local cache so
   readings from another address cannot be mixed in.

## 16. Troubleshooting

| Symptom | Check |
|---------|-------|
| `certificate verify failed` on the phone | Was `rootCA.pem` installed **and** trusted in Certificate Trust Settings? Does the SAN contain the exact current IP? Is the cert expired (`check`)? |
| Widget shows `NO DATA` and never loads | Is the companion running (`check`/`print`)? Is the phone's IP in `allowedClients`? |
| Connection works in Safari but not the widget | iOS Local Network permission for Scriptable; VPN/Private Relay may route traffic off-LAN. |
| `403 forbidden` | Client address mismatch: DHCP changed the phone's IP. Update `allowedClients`. |
| `503 cache_unavailable` | Dashboard has not refreshed, cache was deleted, or the cache is malformed/oversized/future-dated. Launch the dashboard and refresh. |
| `401 unauthorized` | Token rotated or mistyped; use **Replace token**. |
| `BLOCKED REDIRECT` | A proxy or captive portal redirected the request. Connect to the trusted Wi-Fi directly. |
| Widget says `STALE CACHE` while `LIVE` earlier | The Mac is reachable but the dashboard has not refreshed within `staleAfterSeconds`. Launch or unpause the dashboard. |
| Widget says `OFFLINE` | The Mac is asleep/off/unreachable. Last successful readings are shown with the dashboard refresh time. |
| Wi-Fi client isolation | Many guest networks block device-to-device traffic. Use the main trusted network or disable AP isolation. |
| Firewall blocks the port | Allow `python3` for incoming connections; do not disable the firewall globally. |
| Launcher fails on a path with spaces | Re-run `launchd/install-launch-agent.sh`; it uses absolute paths and `plistlib`. |

## 17. Mac sleep, dashboard runtime and iOS refresh are three different things

- **Mac awake and reachable**: the widget can fetch fresh readings.
- **Dashboard running**: the cache keeps updating. If the dashboard is closed but
  the companion runs, the API still answers with the last cache and reports its
  age. It never pretends the providers are still being refreshed.
- **iOS widget refresh**: controlled by iOS; `refreshAfterDate` is a request, not
  a guarantee. Opening the app or tapping the widget refreshes sooner.
- **iCloud bridge**: the Mac must run `serve` to publish a new hourly snapshot.
  When the Mac is off, the phone keeps the last synced snapshot; its age is shown
  and it becomes `STALE CLOUD` after two hours (one missed hourly export).

## 18. API reference

`GET /v1/usage` — the only route. `GET` only; no query strings, bodies,
redirects, CORS, cookies, file access, refresh triggers, or mutation endpoints.

Limits: 10 s socket timeout, 8 concurrent connections, 8 MiB cache read cap,
no request bodies, and `Cache-Control: no-store` on every response.

Success (`200`):

```json
{
  "schemaVersion": 1,
  "generatedAt": "2026-11-09T12:00:00Z",
  "cache": {
    "refreshedAt": "2026-11-09T11:45:39Z",
    "ageSeconds": 861,
    "stale": false,
    "staleAfterSeconds": 1800
  },
  "providers": {
    "deepseek": { "balanceUsd": 1.23 },
    "minimax": {
      "creditUsd": 4.56,
      "creditAvailable": true,
      "promptsRemaining": 800,
      "promptsTotal": 1000
    },
    "openai": {
      "fiveHour": { "remainingPercent": 88, "resetsAt": "2026-11-09T15:00:00Z", "resetPassed": false },
      "weekly": { "remainingPercent": 42.5, "resetsAt": "2026-11-11T12:00:00Z", "resetPassed": false }
    }
  },
  "recentInputTokens": {
    "periodStart": "2026-11-08T11:00:00Z",
    "periodEnd": "2026-11-09T11:00:00Z",
    "windowHours": 24,
    "openai": { "inputTokens": 3252, "bucketsPresent": 24, "bucketsExpected": 24, "complete": true },
    "deepseek": { "inputTokens": 1092, "bucketsPresent": 24, "bucketsExpected": 24, "complete": true },
    "sourceStatus": "ok",
    "historyIncomplete": false,
    "note": "Sum of real input-token counts in the 24 completed hourly buckets ending at the dashboard refresh hour; the end boundary is exclusive. Not total tokens and not provider billing data."
  },
  "qualifications": {
    "providerFreshnessKnown": false,
    "retainedProviderValuesPossible": true,
    "usageHistoryIncomplete": false,
    "notes": ["…"]
  }
}
```

Errors: `{"error":{"code":"unauthorized|forbidden|not_found|bad_request|method_not_allowed|cache_unavailable|internal"}}`.

### Data semantics (why fields look the way they do)

- **MiniMax money vs prompts.** `DataFetcher.refreshAll` can put a remaining
  prompt count into `minimax.balance`. The API only reports `minimaxCredit` as
  `creditUsd`; prompt counts are separate integer fields. If genuine dollar
  credit is absent, `creditUsd` is `null` and the widget shows `—`.
- **Provider freshness.** `lastUpdated` is a dashboard refresh/cache timestamp,
  not proof every provider succeeded. OpenAI's two windows and MiniMax credit can
  be retained from earlier attempts, so `providerFreshnessKnown` is `false`.
- **Input tokens.** Real `openAIInputTokens` / `deepseekInputTokens` counts, not
  the smoothed chart values. Window = the 24 completed hourly buckets ending at
  the refresh hour, end exclusive. If buckets are missing or history is flagged
  incomplete, totals are `null` rather than a misleading zero.
- **Expired resets.** A passed reset keeps the last percentage and sets
  `resetPassed: true`; the widget says the reading awaits refresh.
- **USD.** DeepSeek `total_balance` and MiniMax `available_amount` are USD per
  this repository's documented endpoint behaviour; the projection still requires
  the cache currency to say `USD`, otherwise it returns `null`.

## Tests

```bash
cd companion
/usr/bin/python3 -m unittest discover -s tests -t . -v     # API, config, TLS
./tests/smoke_https.sh                                     # curl end-to-end, temp cert

cd ..
node tests/scriptable/widget.test.js                       # widget logic
```

The test suites use synthetic caches, throwaway tokens and temporary
certificates. They do not launch the dashboard or contact providers.

Manual checks that only a real iPhone can confirm: Scriptable rendering,
certificate trust, Local Network permission, and end-to-end widget refresh
timing.
