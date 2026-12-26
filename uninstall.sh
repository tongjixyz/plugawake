#!/bin/bash
set -euo pipefail

BIN_DIR="/usr/local/libexec"
BIN_PATH="$BIN_DIR/ac-keepawake"
LABEL="com.local.ac-keepawake"
PLIST_PATH="/Library/LaunchDaemons/$LABEL.plist"
LOG_PATH="/var/log/ac-keepawake.log"
ERR_LOG_PATH="/var/log/ac-keepawake.err.log"

if [[ $EUID -ne 0 ]]; then
  echo "Error: root privileges required. Run: sudo \"$0\"" >&2
  exit 1
fi

echo "[1/4] Stopping daemon and any running instances..."
launchctl bootout "system/$LABEL" 2>/dev/null || true
launchctl remove "$LABEL" 2>/dev/null || true
pkill -x ac-keepawake 2>/dev/null || true

echo "[2/4] Removing binary, LaunchDaemon plist, logs, and temp files..."
rm -f \
  "$PLIST_PATH" \
  "$BIN_PATH" \
  "$LOG_PATH" \
  "${LOG_PATH}.1" \
  "$ERR_LOG_PATH"
rm -rf /tmp/ac-keepawake.build.* 2>/dev/null || true
rmdir "$BIN_DIR" 2>/dev/null || true

echo "[3/4] Restoring default macOS sleep settings..."
/usr/bin/pmset -a disablesleep 0

echo "[4/4] Verifying clean removal..."
RESIDUE=0
for f in "$PLIST_PATH" "$BIN_PATH" "$LOG_PATH" "${LOG_PATH}.1" "$ERR_LOG_PATH"; do
  if [[ -e "$f" ]]; then
    echo "Warning: remaining file: $f" >&2
    RESIDUE=1
  fi
done
if launchctl print "system/$LABEL" >/dev/null 2>&1; then
  echo "Warning: launchd job still registered: system/$LABEL" >&2
  RESIDUE=1
fi
if pgrep -x ac-keepawake >/dev/null 2>&1; then
  echo "Warning: ac-keepawake process still running" >&2
  RESIDUE=1
fi

if [[ $RESIDUE -eq 0 ]]; then
  echo "Uninstalled cleanly with zero residue."
  pmset -g live | grep -E "SleepDisabled" || true
else
  exit 1
fi
