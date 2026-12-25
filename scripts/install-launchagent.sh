#!/usr/bin/env bash
# Installs PresenceLock.app into ~/Applications and registers a macOS LaunchAgent.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DEST="$HOME/Applications/PresenceLock.app"
PLIST_DEST="$HOME/Library/LaunchAgents/io.github.lellansin.presence-lock.plist"
LOG_DIR="$HOME/Library/Logs/PresenceLock"

"$ROOT_DIR/scripts/build.sh"

mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents" "$LOG_DIR"
rm -rf "$APP_DEST"
cp -R "$ROOT_DIR/build/PresenceLock.app" "$APP_DEST"

cat > "$PLIST_DEST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>io.github.lellansin.presence-lock</string>
	<key>LimitLoadToSessionType</key>
	<string>Aqua</string>
	<key>ProgramArguments</key>
	<array>
		<string>$APP_DEST/Contents/MacOS/PresenceLock</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<dict>
		<key>SuccessfulExit</key>
		<false/>
	</dict>
	<key>StandardOutPath</key>
	<string>$LOG_DIR/stdout.log</string>
	<key>StandardErrorPath</key>
	<string>$LOG_DIR/stderr.log</string>
</dict>
</plist>
EOF

UID_NUM="$(id -u)"
launchctl bootout "gui/$UID_NUM/io.github.lellansin.presence-lock" 2>/dev/null || true
sleep 0.3
launchctl bootstrap "gui/$UID_NUM" "$PLIST_DEST"

echo "Installed and started PresenceLock."
echo "Opening settings window..."
open "$APP_DEST"
