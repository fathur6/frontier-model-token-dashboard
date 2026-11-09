#!/bin/bash
# End-to-end HTTPS smoke test using curl and a throwaway certificate.
#
# Safe by design: temporary certificate, synthetic cache, loopback only, a free
# port, and no system trust, firewall or LaunchAgent changes. It never prints
# the widget token.

set -euo pipefail

COMPANION_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
PORT="${PORT:-$(/usr/bin/python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')}"
SERVER_PID=""

cleanup() {
  if [ -n "$SERVER_PID" ]; then
    kill "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
  fi
  rm -rf "$TMP"
}
trap cleanup EXIT

cd "$COMPANION_DIR"

cat > "$TMP/openssl.cnf" <<'CNF'
[req]
distinguished_name = dn
x509_extensions = v3
prompt = no
[dn]
CN = 127.0.0.1
[v3]
subjectAltName = IP:127.0.0.1,DNS:localhost
basicConstraints = critical,CA:TRUE
keyUsage = critical,digitalSignature,keyEncipherment,keyCertSign
extendedKeyUsage = serverAuth
CNF

/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 2 \
  -config "$TMP/openssl.cnf" -extensions v3 \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" >/dev/null 2>&1
chmod 600 "$TMP/key.pem"

TOKEN="$(/usr/bin/python3 -c 'from frontier_usage_api.token import generate_token; print(generate_token())')"

/usr/bin/python3 - "$TMP" "$TOKEN" "$PORT" <<'PY'
import json
import os
import sys
from datetime import datetime, timedelta, timezone

from frontier_usage_api.token import hash_token

tmp, token, port = sys.argv[1], sys.argv[2], int(sys.argv[3])
now = datetime.now(timezone.utc).replace(microsecond=0)
end = now.replace(minute=0, second=0) - timedelta(hours=1)
buckets = [
    {
        "hour": (end - timedelta(hours=47 - index)).isoformat().replace("+00:00", "Z"),
        "openAIInputTokens": 100 + index,
        "deepseekInputTokens": 10 + index,
    }
    for index in range(48)
]
cache = {
    "lastUpdated": (now - timedelta(minutes=2)).isoformat().replace("+00:00", "Z"),
    "deepseek": {"balance": 1.5, "currency": "USD"},
    "minimax": {"balance": 999.0, "currency": "USD"},
    "minimaxUsage": {"remainingPrompts": 800, "totalPrompts": 1000},
    "minimaxCredit": 4.25,
    "dailyUsage": [],
    "openAIQuota": {
        "remainingPercent": 42.5,
        "resetDate": (now + timedelta(days=2)).isoformat().replace("+00:00", "Z"),
        "fiveHourRemainingPercent": 88.0,
        "fiveHourResetDate": (now + timedelta(hours=3)).isoformat().replace("+00:00", "Z"),
    },
    "hourlyUsage": buckets,
    "deepseekBalanceHistory": [],
    "openAIQuotaHistory": [],
}
with open(os.path.join(tmp, "cache.json"), "w", encoding="utf-8") as handle:
    json.dump(cache, handle)

config = {
    "schemaVersion": 1,
    "bindAddress": "127.0.0.1",
    "port": port,
    "allowLan": False,
    "allowedClients": [],
    "tokenSha256": hash_token(token),
    "cachePath": os.path.join(tmp, "cache.json"),
    "staleAfterSeconds": 1800,
    "maxCacheBytes": 8388608,
    "icloudSnapshotPath": os.path.join(tmp, "snapshot.json"),
    "tls": {
        "certFile": os.path.join(tmp, "cert.pem"),
        "keyFile": os.path.join(tmp, "key.pem"),
    },
}
path = os.path.join(tmp, "config.json")
descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
    json.dump(config, handle)
PY

/usr/bin/python3 -m frontier_usage_api serve --config "$TMP/config.json" --export-every 0 \
  >"$TMP/serve.log" 2>&1 &
SERVER_PID=$!

for _ in 1 2 3 4 5 6 7 8 9 10; do
  if /usr/bin/curl -s -o /dev/null --cacert "$TMP/cert.pem" \
      "https://127.0.0.1:$PORT/v1/usage"; then
    break
  fi
  sleep 0.3
done

FAILURES=0
expect() {
  local label="$1" expected="$2"
  shift 2
  local code
  code="$(/usr/bin/curl -s -o /dev/null -w '%{http_code}' "$@" || true)"
  if [ "$code" = "$expected" ]; then
    printf 'PASS  %-32s %s\n' "$label" "$code"
  else
    printf 'FAIL  %-32s got %s want %s\n' "$label" "$code" "$expected"
    FAILURES=$((FAILURES + 1))
  fi
}

BASE="https://127.0.0.1:$PORT/v1/usage"
CA="--cacert $TMP/cert.pem"
AUTH="Authorization: Bearer $TOKEN"

expect "authenticated GET" 200 $CA -H "$AUTH" "$BASE"
expect "missing authorization" 401 $CA "$BASE"
expect "wrong token" 401 $CA -H "Authorization: Bearer wrong" "$BASE"
expect "duplicate authorization" 401 $CA -H "$AUTH" -H "$AUTH" "$BASE"
expect "token in query string" 400 $CA -H "$AUTH" "$BASE?token=$TOKEN"
expect "unknown path" 404 $CA -H "$AUTH" "https://127.0.0.1:$PORT/other"
expect "path traversal" 404 $CA --path-as-is -H "$AUTH" "https://127.0.0.1:$PORT/v1/../v1/usage"
expect "encoded traversal" 404 $CA --path-as-is -H "$AUTH" "https://127.0.0.1:$PORT/v1/%2e%2e/v1/usage"
expect "trailing slash" 404 $CA --path-as-is -H "$AUTH" "$BASE/"
expect "POST" 405 $CA -X POST -H "$AUTH" "$BASE"
expect "HEAD" 405 $CA -I -H "$AUTH" "$BASE"
expect "OPTIONS" 405 $CA -X OPTIONS -H "$AUTH" "$BASE"
expect "browser Origin" 403 $CA -H "Origin: https://example.com" -H "$AUTH" "$BASE"
expect "request body" 400 $CA -X GET -H "$AUTH" -H "Content-Length: 5" --data-binary "hello" "$BASE"

untrusted="$(/usr/bin/curl -s -o /dev/null -w '%{http_code}' "$BASE" || true)"
if [ "$untrusted" = "000" ]; then
  printf 'PASS  %-32s refused without CA\n' "untrusted TLS"
else
  printf 'FAIL  %-32s got %s\n' "untrusted TLS" "$untrusted"
  FAILURES=$((FAILURES + 1))
fi

if /usr/bin/curl -s $CA -H "$AUTH" "$BASE" | /usr/bin/python3 -c '
import json
import sys

payload = json.load(sys.stdin)
assert payload["schemaVersion"] == 1
assert payload["providers"]["minimax"]["creditUsd"] == 4.25
assert payload["providers"]["minimax"]["promptsRemaining"] == 800
assert payload["providers"]["minimax"]["promptsTotal"] == 1000
assert payload["providers"]["openai"]["fiveHour"]["remainingPercent"] == 88.0
assert payload["providers"]["openai"]["weekly"]["remainingPercent"] == 42.5
assert payload["providers"]["deepseek"]["balanceUsd"] == 1.5
assert payload["recentInputTokens"]["openai"]["bucketsPresent"] == 24
assert payload["cache"]["stale"] is False
assert payload["cache"]["ageSeconds"] <= 900
assert "apiKey" not in json.dumps(payload)
'; then
  printf 'PASS  %-32s schema and mapping\n' "response body"
else
  printf 'FAIL  %-32s schema or mapping\n' "response body"
  FAILURES=$((FAILURES + 1))
fi

if grep -qi "Bearer $TOKEN" "$TMP/serve.log"; then
  printf 'FAIL  %-32s token in log\n' "log hygiene"
  FAILURES=$((FAILURES + 1))
else
  printf 'PASS  %-32s no token in log\n' "log hygiene"
fi

if [ "$FAILURES" -ne 0 ]; then
  echo "$FAILURES HTTPS smoke check(s) failed"
  exit 1
fi
echo "HTTPS smoke test passed"
