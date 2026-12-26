#!/bin/bash
set -euo pipefail

main() {
  local REPO="${PLUGAWAKE_REPO:-tongjixyz/plugawake}"
  local REF="${PLUGAWAKE_REF:-main}"
  local BIN_DIR="/usr/local/libexec"
  local BIN_PATH="$BIN_DIR/plugawake"
  local SERVICE_USER="_plugawake"
  local SERVICE_GROUP="_plugawake"
  local SUDOERS_PATH="/private/etc/sudoers.d/plugawake"
  local LABEL="com.local.plugawake"
  local PLIST_PATH="/Library/LaunchDaemons/$LABEL.plist"
  local STATE_DIR="/Library/Application Support/plugawake"
  local APP_PATH="$STATE_DIR/plugawake.app"
  local LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
  local LOG_DIR="/var/log/plugawake"
  local LEGACY_LOG_PATH="/var/log/plugawake.log"
  local LEGACY_ERR_LOG_PATH="/var/log/plugawake.err.log"

  if [[ $EUID -ne 0 ]]; then
    if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
      echo "Error: root privileges required. Run: sudo \"${BASH_SOURCE[0]}\"" >&2
    else
      echo "Error: root privileges required. Run: curl -fsSL https://raw.githubusercontent.com/$REPO/$REF/uninstall.sh | sudo bash" >&2
    fi
    exit 1
  fi

  echo "[1/4] Stopping daemon and any running instances..."
  launchctl bootout "system/$LABEL" 2>/dev/null || true
  launchctl remove "$LABEL" 2>/dev/null || true
  pkill -x plugawake 2>/dev/null || true

  echo "[2/4] Removing app bundle, binary, config, sudoers rule, service account, plist, logs, and temp files..."
  if [[ -d "$APP_PATH" && -x "$LSREGISTER" ]]; then
    "$LSREGISTER" -u "$APP_PATH" 2>/dev/null || true
    local CONSOLE_USER=""
    local CONSOLE_UID=""
    CONSOLE_USER="$(/usr/bin/stat -f%Su /dev/console 2>/dev/null || true)"
    if [[ -n "$CONSOLE_USER" && "$CONSOLE_USER" != "root" && "$CONSOLE_USER" != "loginwindow" ]]; then
      CONSOLE_UID="$(/usr/bin/id -u "$CONSOLE_USER" 2>/dev/null || true)"
      if [[ -n "$CONSOLE_UID" ]]; then
        /bin/launchctl asuser "$CONSOLE_UID" /usr/bin/sudo -u "$CONSOLE_USER" "$LSREGISTER" -u "$APP_PATH" 2>/dev/null || true
      fi
    fi
  fi
  rm -f \
    "$PLIST_PATH" \
    "$SUDOERS_PATH" \
    "$BIN_PATH" \
    "${BIN_PATH}.new" \
    "$LEGACY_LOG_PATH" \
    "${LEGACY_LOG_PATH}.1" \
    "$LEGACY_ERR_LOG_PATH"
  rm -rf "$STATE_DIR" "$LOG_DIR" /tmp/plugawake.build.* /tmp/plugawake.update.* /tmp/plugawake.icon.* 2>/dev/null || true
  rmdir "$BIN_DIR" 2>/dev/null || true

  if /usr/bin/dscl . -read "/Users/$SERVICE_USER" >/dev/null 2>&1; then
    /usr/bin/dscl . -delete "/Users/$SERVICE_USER" 2>/dev/null || true
  fi
  if /usr/bin/dscl . -read "/Groups/$SERVICE_GROUP" >/dev/null 2>&1; then
    /usr/bin/dscl . -delete "/Groups/$SERVICE_GROUP" 2>/dev/null || true
  fi

  echo "[3/4] Restoring default macOS sleep settings..."
  /usr/bin/pmset -a disablesleep 0

  echo "[4/4] Verifying clean removal..."
  local RESIDUE=0
  for f in "$PLIST_PATH" "$SUDOERS_PATH" "$BIN_PATH" "${BIN_PATH}.new" "$STATE_DIR" "$LOG_DIR" "$LEGACY_LOG_PATH" "${LEGACY_LOG_PATH}.1" "$LEGACY_ERR_LOG_PATH"; do
    if [[ -e "$f" || -L "$f" ]]; then
      echo "Warning: remaining file: $f" >&2
      RESIDUE=1
    fi
  done
  if /usr/bin/dscl . -read "/Users/$SERVICE_USER" >/dev/null 2>&1; then
    echo "Warning: service user still exists: $SERVICE_USER" >&2
    RESIDUE=1
  fi
  if /usr/bin/dscl . -read "/Groups/$SERVICE_GROUP" >/dev/null 2>&1; then
    echo "Warning: service group still exists: $SERVICE_GROUP" >&2
    RESIDUE=1
  fi
  if launchctl print "system/$LABEL" >/dev/null 2>&1; then
    echo "Warning: launchd job still registered: system/$LABEL" >&2
    RESIDUE=1
  fi
  if pgrep -x plugawake >/dev/null 2>&1; then
    echo "Warning: plugawake process still running" >&2
    RESIDUE=1
  fi

  if [[ $RESIDUE -eq 0 ]]; then
    echo "Uninstalled cleanly with zero residue."
    pmset -g live | grep -E "SleepDisabled" || true
  else
    exit 1
  fi
}

main "$@"
