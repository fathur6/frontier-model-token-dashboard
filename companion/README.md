# Mac companion (local iPhone widget)

Read-only HTTPS projection of the dashboard cache. Python 3.9+ standard library
only; no provider access and no dashboard changes.

```bash
cd companion
/usr/bin/python3 -m frontier_usage_api init      # prints the widget token once
/usr/bin/python3 -m frontier_usage_api check
/usr/bin/python3 -m frontier_usage_api serve
/usr/bin/python3 -m frontier_usage_api export-icloud   # one-off iCloud snapshot
/usr/bin/python3 -m frontier_usage_api snapshot --every 3600   # hourly, no LAN bind
/usr/bin/python3 -m unittest discover -s tests -t .
./tests/smoke_https.sh                 # curl end-to-end with a throwaway cert
```

`serve` also writes the sanitized snapshot to Scriptable's iCloud folder at
startup and hourly (`--export-every 3600`), so the widget works away from home.

Full installation, pairing, security model and troubleshooting:
[docs/local-widget/README.md](../docs/local-widget/README.md).

Configuration lives outside the repository at
`~/.config/frontier-usage-api/config.json` (mode `0600`). Never commit tokens,
private keys or certificates; `config.example.json` contains placeholders only.
