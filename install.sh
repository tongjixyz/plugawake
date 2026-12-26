#!/bin/bash
set -euo pipefail

TMP_DIR=""
cleanup() {
  if [[ -n "${TMP_DIR:-}" ]]; then
    rm -rf "$TMP_DIR"
  fi
}
trap cleanup EXIT

main() {
  local REPO="${AC_KEEPAWAKE_REPO:-tongjixyz/ac-keepawake}"
  local REF="${AC_KEEPAWAKE_REF:-main}"
  local BIN_DIR="/usr/local/libexec"
  local BIN_PATH="$BIN_DIR/ac-keepawake"
  local LABEL="com.local.ac-keepawake"
  local PLIST_PATH="/Library/LaunchDaemons/$LABEL.plist"
  local LOG_PATH="/var/log/ac-keepawake.log"
  local ERR_LOG_PATH="/var/log/ac-keepawake.err.log"
  local DEBOUNCE_SECONDS="${DEBOUNCE_SECONDS:-5}"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --debounce)
        if [[ $# -lt 2 ]]; then
          echo "Error: --debounce requires a numeric argument." >&2
          exit 2
        fi
        DEBOUNCE_SECONDS="$2"
        shift 2
        ;;
      --ref)
        if [[ $# -lt 2 ]]; then
          echo "Error: --ref requires a branch, tag, or commit." >&2
          exit 2
        fi
        REF="$2"
        shift 2
        ;;
      *)
        echo "Error: unknown argument: $1" >&2
        exit 2
        ;;
    esac
  done

  if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Error: ac-keepawake only supports macOS." >&2
    exit 1
  fi

  if ! [[ "$DEBOUNCE_SECONDS" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
    echo "Error: DEBOUNCE_SECONDS must be a non-negative number (got: $DEBOUNCE_SECONDS)." >&2
    exit 2
  fi

  if [[ $EUID -ne 0 ]]; then
    if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
      echo "Error: root privileges required. Run: sudo \"${BASH_SOURCE[0]}\"" >&2
    else
      echo "Error: root privileges required. Run: curl -fsSL https://raw.githubusercontent.com/$REPO/$REF/install.sh | sudo bash" >&2
    fi
    exit 1
  fi

  if ! command -v /usr/bin/swiftc >/dev/null 2>&1 || ! /usr/bin/swiftc --version >/dev/null 2>&1; then
    echo "Error: Xcode Command Line Tools (swiftc) not found. Run: xcode-select --install" >&2
    exit 1
  fi

  TMP_DIR="$(mktemp -d /tmp/ac-keepawake.build.XXXXXX)"

  local SRC=""
  if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
    local SCRIPT_DIR
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [[ -f "$SCRIPT_DIR/Sources/ac-keepawake/main.swift" ]]; then
      SRC="$SCRIPT_DIR/Sources/ac-keepawake/main.swift"
    fi
  fi

  if [[ -z "$SRC" ]]; then
    local SRC_URL="https://raw.githubusercontent.com/$REPO/$REF/Sources/ac-keepawake/main.swift"
    SRC="$TMP_DIR/main.swift"
    echo "[1/4] Downloading and compiling ac-keepawake from $REPO@$REF..."
    /usr/bin/curl -fsSL "$SRC_URL" -o "$SRC"
  else
    echo "[1/4] Compiling ac-keepawake..."
  fi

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
}

main "$@"
