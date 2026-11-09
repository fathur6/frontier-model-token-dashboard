#!/bin/sh
# Render (but do not load) a user LaunchAgent for the local companion.
# Handles absolute paths and spaces via plistlib.

set -eu

CONFIG_PATH="${1:-$HOME/.config/frontier-usage-api/config.json}"
COMPANION_DIR="$(cd "$(dirname "$0")/.." && pwd)"
LABEL="com.fathur6.frontier-usage-api"
DEST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG_FILE="$HOME/Library/Logs/frontier-usage-api.log"

if [ ! -f "$CONFIG_PATH" ]; then
  echo "error: configuration not found: $CONFIG_PATH" >&2
  echo "run: python3 -m frontier_usage_api init --config \"$CONFIG_PATH\"" >&2
  exit 2
fi

mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"

/usr/bin/python3 - "$CONFIG_PATH" "$COMPANION_DIR" "$DEST" "$LOG_FILE" "$LABEL" <<'PY'
import os
import plistlib
import shlex
import shutil
import sys

config_path, companion_dir, destination, log_file, label = sys.argv[1:6]

local_root = os.path.expanduser("~/Library/Application Support/FrontierUsage/companion")
os.makedirs(local_root, exist_ok=True)
target = os.path.join(local_root, "frontier_usage_api")
if os.path.exists(target):
    shutil.rmtree(target)
shutil.copytree(os.path.join(companion_dir, "frontier_usage_api"), target)

shell_command = (
    "cd " + shlex.quote(local_root)
    + " && PYTHONPATH=" + shlex.quote(local_root)
    + " exec /usr/bin/python3 -m frontier_usage_api serve"
    + " --config " + shlex.quote(config_path)
)

payload = {
    "Label": label,
    "ProgramArguments": [
        "/bin/sh",
        "-c",
        shell_command,
    ],
    "RunAtLoad": True,
    "KeepAlive": {"SuccessfulExit": False},
    "ProcessType": "Background",
    "StandardOutPath": log_file,
    "StandardErrorPath": log_file,
}

with open(destination, "wb") as handle:
    plistlib.dump(payload, handle)
os.chmod(destination, 0o644)
print(destination)
PY

echo ""
echo "Wrote the LaunchAgent but did not load it."
echo "Start it when ready:"
echo "  launchctl bootstrap gui/\$(id -u) \"$DEST\""
echo "Stop it:"
echo "  launchctl bootout gui/\$(id -u)/$LABEL"
