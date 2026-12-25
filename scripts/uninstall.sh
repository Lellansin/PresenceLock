#!/usr/bin/env bash
# Unloads the LaunchAgent and removes ~/Applications/PresenceLock.app.
# User settings at ~/.config/presence-lock/config.json are preserved unless --purge is passed.
set -euo pipefail

UID_NUM="$(id -u)"
PLIST_DEST="$HOME/Library/LaunchAgents/io.github.lellansin.presence-lock.plist"
APP_DEST="$HOME/Applications/PresenceLock.app"

launchctl bootout "gui/$UID_NUM/io.github.lellansin.presence-lock" 2>/dev/null || true
rm -f "$PLIST_DEST"
rm -rf "$APP_DEST"

if [ "${1:-}" = "--purge" ]; then
  rm -rf "$HOME/.config/presence-lock" "$HOME/Library/Logs/PresenceLock"
  echo "Removed PresenceLock, LaunchAgent, config, and logs."
else
  echo "Removed PresenceLock and LaunchAgent (preserved ~/.config/presence-lock/config.json)."
fi
