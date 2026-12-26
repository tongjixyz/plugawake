#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC="$SCRIPT_DIR/Sources/ac-keepawake/main.swift"
BIN_DIR="/usr/local/libexec"
BIN_PATH="$BIN_DIR/ac-keepawake"
LABEL="com.local.ac-keepawake"
PLIST_PATH="/Library/LaunchDaemons/$LABEL.plist"
LOG_PATH="/var/log/ac-keepawake.log"
ERR_LOG_PATH="/var/log/ac-keepawake.err.log"
DEBOUNCE_SECONDS="${DEBOUNCE_SECONDS:-5}"

TMP_DIR="$(mktemp -d /tmp/ac-keepawake.build.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: ac-keepawake only supports macOS." >&2
  exit 1
fi

if [[ $EUID -ne 0 ]]; then
  echo "Error: root privileges required. Run: sudo \"$0\"" >&2
  exit 1
fi

if ! command -v /usr/bin/swiftc >/dev/null 2>&1 || ! /usr/bin/swiftc --version >/dev/null 2>&1; then
  echo "Error: Xcode Command Line Tools (swiftc) not found. Run: xcode-select --install" >&2
  exit 1
fi

echo "[1/4] Compiling ac-keepawake..."
/usr/bin/swiftc -O \
  -module-cache-path "$TMP_DIR/ModuleCache" \
  "$SRC" \
  -framework IOKit -framework Foundation \
  -o "$TMP_DIR/ac-keepawake"

echo "[2/4] Installing binary to $BIN_PATH ..."
mkdir -p "$BIN_DIR"
install -o root -g wheel -m 755 "$TMP_DIR/ac-keepawake" "$BIN_PATH"

echo "[3/4] Writing LaunchDaemon to $PLIST_PATH ..."
cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$BIN_PATH</string>
        <string>--debounce</string>
        <string>$DEBOUNCE_SECONDS</string>
        <string>--log</string>
        <string>$LOG_PATH</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardErrorPath</key>
    <string>$ERR_LOG_PATH</string>
</dict>
</plist>
EOF
chown root:wheel "$PLIST_PATH"
chmod 644 "$PLIST_PATH"

echo "[4/4] Loading and starting daemon..."
launchctl bootout "system/$LABEL" 2>/dev/null || true
launchctl bootstrap system "$PLIST_PATH"
launchctl kickstart -k "system/$LABEL"

sleep 1
echo ""
echo "Installed successfully!"
"$BIN_PATH" --status
echo "Log file: $LOG_PATH"
tail -n 10 "$LOG_PATH" 2>/dev/null || true
