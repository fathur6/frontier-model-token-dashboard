#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

DEST="$HOME/Library/LaunchAgents/com.opencode.widget.agent.plist"
cp Resources/LaunchAgent.plist "$DEST"

# Unload the previous definition first: its 900s StartInterval kept spawning a
# fresh app instance on top of the one already running.
launchctl bootout "gui/$(id -u)/com.opencode.widget.agent" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$DEST"

echo "LaunchAgent installed and loaded."
