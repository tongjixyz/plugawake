#!/bin/bash
set -euo pipefail

TMP_DIR=""
cleanup() {
  if [[ -n "${TMP_DIR:-}" ]]; then
    rm -rf "$TMP_DIR"
  fi
}
trap cleanup EXIT

prompt_auto_update() {
  local CONSOLE_USER=""
  local CONSOLE_UID=""
  local LOCALE=""
  local DIALOG_TITLE=""
  local DIALOG_MSG=""
  local BTN_NO=""
  local BTN_YES=""
  local RESULT=""

  CONSOLE_USER="$(/usr/bin/stat -f%Su /dev/console 2>/dev/null || true)"
  if [[ -n "$CONSOLE_USER" && "$CONSOLE_USER" != "root" && "$CONSOLE_USER" != "loginwindow" ]]; then
    CONSOLE_UID="$(/usr/bin/id -u "$CONSOLE_USER" 2>/dev/null || true)"
    LOCALE="$(/usr/bin/sudo -u "$CONSOLE_USER" /usr/bin/defaults read -g AppleLocale 2>/dev/null || true)"
  fi

  if [[ "$LOCALE" == zh* || "${LC_ALL:-${LANG:-}}" == zh* ]]; then
    DIALOG_TITLE="plugawake 自动更新设置"
    DIALOG_MSG="是否开启自动更新？

选择「是」后，每次 plugawake 启动时都会自动从 GitHub 检查并拉取最新版本。
选择「否」则保持当前版本，后续可随时重新运行安装脚本修改。"
    BTN_NO="否"
    BTN_YES="是"
  else
    DIALOG_TITLE="plugawake Auto-Update"
    DIALOG_MSG="Enable automatic updates for plugawake?

If you choose Yes, plugawake will automatically check and pull updates from GitHub each time it starts.
You can change this setting anytime by re-running the installer."
    BTN_NO="No"
    BTN_YES="Yes"
  fi

  if [[ -n "$CONSOLE_UID" ]]; then
    if RESULT="$(/bin/launchctl asuser "$CONSOLE_UID" /usr/bin/sudo -u "$CONSOLE_USER" /usr/bin/osascript \
      -e 'on run argv' \
      -e 'set dialogMsg to item 1 of argv' \
      -e 'set dialogTitle to item 2 of argv' \
      -e 'set btnNo to item 3 of argv' \
      -e 'set btnYes to item 4 of argv' \
      -e 'activate' \
      -e 'display dialog dialogMsg with title dialogTitle buttons {btnNo, btnYes} default button btnYes with icon note giving up after 120' \
      -e 'end run' \
      -- "$DIALOG_MSG" "$DIALOG_TITLE" "$BTN_NO" "$BTN_YES" 2>/dev/null)"; then
      if [[ "$RESULT" == *"button returned:$BTN_YES"* ]]; then
        echo "1"
        return 0
      else
        echo "0"
        return 0
      fi
    fi
  fi

  if [[ -r /dev/tty && -w /dev/tty ]]; then
    local ANSWER=""
    if [[ "$LOCALE" == zh* || "${LC_ALL:-${LANG:-}}" == zh* ]]; then
      printf "是否开启每次启动自动更新？[Y/n]: " >/dev/tty
    else
      printf "Enable automatic updates on startup? [Y/n]: " >/dev/tty
    fi
    read -r ANSWER </dev/tty || true
    case "$ANSWER" in
      n|N|no|NO|No) echo "0" ;;
      *) echo "1" ;;
    esac
    return 0
  fi

  echo "0"
}

main() {
  local REPO="${PLUGAWAKE_REPO:-tongjixyz/plugawake}"
  local REF="${PLUGAWAKE_REF:-main}"
  local BIN_DIR="/usr/local/libexec"
  local BIN_PATH="$BIN_DIR/plugawake"
  local LABEL="com.local.plugawake"
  local PLIST_PATH="/Library/LaunchDaemons/$LABEL.plist"
  local STATE_DIR="/Library/Application Support/plugawake"
  local CONFIG_PATH="$STATE_DIR/config"
  local HASH_PATH="$STATE_DIR/source.sha256"
  local LOG_PATH="/var/log/plugawake.log"
  local ERR_LOG_PATH="/var/log/plugawake.err.log"
  local AUTO_UPDATE_RAW="${AUTO_UPDATE:-}"
  local FORCE_PROMPT="0"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --ref)
        if [[ $# -lt 2 ]]; then
          echo "Error: --ref requires a branch, tag, or commit." >&2
          exit 2
        fi
        REF="$2"
        shift 2
        ;;
      --auto-update)
        AUTO_UPDATE_RAW="1"
        shift
        ;;
      --no-auto-update)
        AUTO_UPDATE_RAW="0"
        shift
        ;;
      --prompt-auto-update)
        FORCE_PROMPT="1"
        AUTO_UPDATE_RAW=""
        shift
        ;;
      *)
        echo "Error: unknown argument: $1" >&2
        exit 2
        ;;
    esac
  done

  if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Error: plugawake only supports macOS." >&2
    exit 1
  fi

  if ! [[ "$REPO" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
    echo "Error: invalid repository format: $REPO" >&2
    exit 2
  fi

  if ! [[ "$REF" =~ ^[A-Za-z0-9._/-]+$ ]] || [[ "$REF" == *".."* ]] || [[ "$REF" == /* ]]; then
    echo "Error: invalid ref: $REF" >&2
    exit 2
  fi

  local AUTO_UPDATE_SETTING=""
  if [[ -n "$AUTO_UPDATE_RAW" ]]; then
    case "$AUTO_UPDATE_RAW" in
      1|true|TRUE|yes|YES|on|ON) AUTO_UPDATE_SETTING="1" ;;
      0|false|FALSE|no|NO|off|OFF) AUTO_UPDATE_SETTING="0" ;;
      *)
        echo "Error: AUTO_UPDATE must be 1/0 (or true/false, yes/no). Got: $AUTO_UPDATE_RAW" >&2
        exit 2
        ;;
    esac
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

  if [[ -z "$AUTO_UPDATE_SETTING" && "$FORCE_PROMPT" == "0" && -f "$CONFIG_PATH" ]]; then
    local SAVED_VAL=""
    SAVED_VAL="$(/usr/bin/sed -n 's/^AUTO_UPDATE=\([01]\)$/\1/p' "$CONFIG_PATH" 2>/dev/null | /usr/bin/head -n 1 || true)"
    if [[ "$SAVED_VAL" == "0" || "$SAVED_VAL" == "1" ]]; then
      AUTO_UPDATE_SETTING="$SAVED_VAL"
    fi
  fi

  if [[ -z "$AUTO_UPDATE_SETTING" ]]; then
    echo "Waiting for auto-update preference dialog..."
    AUTO_UPDATE_SETTING="$(prompt_auto_update)"
  fi

  if [[ "$AUTO_UPDATE_SETTING" == "1" ]]; then
    echo "Auto-update on startup: enabled ($REPO@$REF)"
  else
    echo "Auto-update on startup: disabled"
  fi

  TMP_DIR="$(mktemp -d /tmp/plugawake.build.XXXXXX)"

  local SRC=""
  if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
    local SCRIPT_DIR
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [[ -f "$SCRIPT_DIR/Sources/plugawake/main.swift" ]]; then
      SRC="$SCRIPT_DIR/Sources/plugawake/main.swift"
    fi
  fi

  if [[ -z "$SRC" ]]; then
    local SRC_URL="https://raw.githubusercontent.com/$REPO/$REF/Sources/plugawake/main.swift"
    SRC="$TMP_DIR/main.swift"
    echo "[1/4] Downloading and compiling plugawake from $REPO@$REF..."
    /usr/bin/curl -fsSL "$SRC_URL" -o "$SRC"
  else
    echo "[1/4] Compiling plugawake..."
  fi

  local SRC_SHA256=""
  SRC_SHA256="$(/usr/bin/shasum -a 256 "$SRC" | /usr/bin/awk '{print $1}')"

  /usr/bin/swiftc -O \
    -module-cache-path "$TMP_DIR/ModuleCache" \
    "$SRC" \
    -framework IOKit -framework Foundation \
    -o "$TMP_DIR/plugawake"

  echo "[2/4] Installing binary and config..."
  mkdir -p "$BIN_DIR" "$STATE_DIR"
  chown root:wheel "$STATE_DIR"
  chmod 755 "$STATE_DIR"
  install -o root -g wheel -m 755 "$TMP_DIR/plugawake" "$BIN_PATH"

  cat > "$CONFIG_PATH" <<EOF
AUTO_UPDATE=$AUTO_UPDATE_SETTING
EOF
  chown root:wheel "$CONFIG_PATH"
  chmod 644 "$CONFIG_PATH"

  printf '%s\n' "$SRC_SHA256" > "$HASH_PATH"
  chown root:wheel "$HASH_PATH"
  chmod 644 "$HASH_PATH"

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
        <string>--log</string>
        <string>$LOG_PATH</string>
EOF
  if [[ "$AUTO_UPDATE_SETTING" == "1" ]]; then
    cat >> "$PLIST_PATH" <<EOF
        <string>--auto-update</string>
        <string>--repo</string>
        <string>$REPO</string>
        <string>--ref</string>
        <string>$REF</string>
EOF
  fi
  cat >> "$PLIST_PATH" <<EOF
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
