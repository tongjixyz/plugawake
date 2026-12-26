#!/bin/bash
set -euo pipefail

TMP_DIR=""
DIALOG_ICON_DIR=""
cleanup() {
  if [[ -n "${TMP_DIR:-}" ]]; then
    rm -rf "$TMP_DIR"
  fi
  if [[ -n "${DIALOG_ICON_DIR:-}" ]]; then
    rm -rf "$DIALOG_ICON_DIR"
  fi
}
trap cleanup EXIT

ensure_service_account() {
  local SERVICE_USER="$1"
  local SERVICE_GROUP="$2"
  local SERVICE_GID=""
  local SERVICE_UID=""

  find_free_system_id() {
    local USED_IDS
    USED_IDS="$(
      {
        /usr/bin/dscl . -list /Users UniqueID 2>/dev/null | /usr/bin/awk '{print $2}'
        /usr/bin/dscl . -list /Groups PrimaryGroupID 2>/dev/null | /usr/bin/awk '{print $2}'
      } | /usr/bin/sort -u
    )"
    local id
    for ((id = 399; id >= 200; id--)); do
      if ! printf '%s\n' "$USED_IDS" | /usr/bin/grep -qx "$id"; then
        echo "$id"
        return 0
      fi
    done
    return 1
  }

  if /usr/bin/dscl . -read "/Groups/$SERVICE_GROUP" >/dev/null 2>&1; then
    SERVICE_GID="$(/usr/bin/dscl . -read "/Groups/$SERVICE_GROUP" PrimaryGroupID 2>/dev/null | /usr/bin/awk '{print $2}')"
  else
    SERVICE_GID="$(find_free_system_id)"
    if [[ -z "$SERVICE_GID" ]]; then
      echo "Error: failed to allocate a free system GID (200-399) for $SERVICE_GROUP." >&2
      exit 1
    fi
    /usr/bin/dscl . -create "/Groups/$SERVICE_GROUP"
    /usr/bin/dscl . -create "/Groups/$SERVICE_GROUP" PrimaryGroupID "$SERVICE_GID"
    /usr/bin/dscl . -create "/Groups/$SERVICE_GROUP" RealName "plugawake daemon group"
    /usr/bin/dscl . -create "/Groups/$SERVICE_GROUP" Password "*"
  fi

  if /usr/bin/dscl . -read "/Users/$SERVICE_USER" >/dev/null 2>&1; then
    /usr/bin/dscl . -create "/Users/$SERVICE_USER" PrimaryGroupID "$SERVICE_GID"
    /usr/bin/dscl . -create "/Users/$SERVICE_USER" UserShell /usr/bin/false
    /usr/bin/dscl . -create "/Users/$SERVICE_USER" NFSHomeDirectory /var/empty
    /usr/bin/dscl . -create "/Users/$SERVICE_USER" IsHidden 1
  else
    SERVICE_UID="$SERVICE_GID"
    if /usr/bin/dscl . -list /Users UniqueID 2>/dev/null | /usr/bin/awk '{print $2}' | /usr/bin/grep -qx "$SERVICE_UID"; then
      SERVICE_UID="$(find_free_system_id)"
    fi
    if [[ -z "$SERVICE_UID" ]]; then
      echo "Error: failed to allocate a free system UID (200-399) for $SERVICE_USER." >&2
      exit 1
    fi
    /usr/bin/dscl . -create "/Users/$SERVICE_USER"
    /usr/bin/dscl . -create "/Users/$SERVICE_USER" UniqueID "$SERVICE_UID"
    /usr/bin/dscl . -create "/Users/$SERVICE_USER" PrimaryGroupID "$SERVICE_GID"
    /usr/bin/dscl . -create "/Users/$SERVICE_USER" UserShell /usr/bin/false
    /usr/bin/dscl . -create "/Users/$SERVICE_USER" NFSHomeDirectory /var/empty
    /usr/bin/dscl . -create "/Users/$SERVICE_USER" RealName "plugawake daemon"
    /usr/bin/dscl . -create "/Users/$SERVICE_USER" Password "*"
    /usr/bin/dscl . -create "/Users/$SERVICE_USER" IsHidden 1
  fi

  local tries=0
  while ! /usr/bin/id -u "$SERVICE_USER" >/dev/null 2>&1; do
    tries=$((tries + 1))
    if [[ $tries -ge 15 ]]; then
      echo "Error: service user $SERVICE_USER did not become visible in OpenDirectory." >&2
      exit 1
    fi
    sleep 0.2
  done
}

register_app_bundle() {
  local APP_PATH="$1"
  local LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
  if [[ ! -x "$LSREGISTER" ]]; then
    return 0
  fi
  "$LSREGISTER" -f "$APP_PATH" 2>/dev/null || true

  local CONSOLE_USER=""
  local CONSOLE_UID=""
  CONSOLE_USER="$(/usr/bin/stat -f%Su /dev/console 2>/dev/null || true)"
  if [[ -n "$CONSOLE_USER" && "$CONSOLE_USER" != "root" && "$CONSOLE_USER" != "loginwindow" ]]; then
    CONSOLE_UID="$(/usr/bin/id -u "$CONSOLE_USER" 2>/dev/null || true)"
    if [[ -n "$CONSOLE_UID" ]]; then
      /bin/launchctl asuser "$CONSOLE_UID" /usr/bin/sudo -u "$CONSOLE_USER" "$LSREGISTER" -f "$APP_PATH" 2>/dev/null || true
    fi
  fi
}

prompt_auto_update() {
  local ICON_PATH="${1:-}"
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
      -e 'set iconPath to item 5 of argv' \
      -e 'activate' \
      -e 'if iconPath is not "" then' \
      -e 'try' \
      -e 'return display dialog dialogMsg with title dialogTitle buttons {btnNo, btnYes} default button btnYes with icon (POSIX file iconPath as alias) giving up after 120' \
      -e 'end try' \
      -e 'end if' \
      -e 'return display dialog dialogMsg with title dialogTitle buttons {btnNo, btnYes} default button btnYes with icon note giving up after 120' \
      -e 'end run' \
      -- "$DIALOG_MSG" "$DIALOG_TITLE" "$BTN_NO" "$BTN_YES" "$ICON_PATH" 2>/dev/null)"; then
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
  local SERVICE_USER="_plugawake"
  local SERVICE_GROUP="_plugawake"
  local SUDOERS_DIR="/private/etc/sudoers.d"
  local SUDOERS_PATH="$SUDOERS_DIR/plugawake"
  local LABEL="com.local.plugawake"
  local PLIST_PATH="/Library/LaunchDaemons/$LABEL.plist"
  local STATE_DIR="/Library/Application Support/plugawake"
  local UPDATE_DIR="$STATE_DIR/update"
  local APP_PATH="$STATE_DIR/plugawake.app"
  local APP_CONTENTS="$APP_PATH/Contents"
  local APP_MACOS="$APP_CONTENTS/MacOS"
  local APP_RESOURCES="$APP_CONTENTS/Resources"
  local APP_BIN_PATH="$APP_MACOS/plugawake"
  local APP_INFO_PLIST="$APP_CONTENTS/Info.plist"
  local APP_ICON_PATH="$APP_RESOURCES/AppIcon.icns"
  local CONFIG_PATH="$STATE_DIR/config"
  local HASH_PATH="$UPDATE_DIR/source.sha256"
  local LOG_DIR="/var/log/plugawake"
  local LOG_PATH="$LOG_DIR/plugawake.log"
  local ERR_LOG_PATH="$LOG_DIR/plugawake.err.log"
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

  TMP_DIR="$(mktemp -d /tmp/plugawake.build.XXXXXX)"

  local SCRIPT_DIR=""
  if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  fi

  local ICON_SRC=""
  if [[ -n "$SCRIPT_DIR" && -f "$SCRIPT_DIR/Assets/AppIcon.icns" ]]; then
    ICON_SRC="$SCRIPT_DIR/Assets/AppIcon.icns"
  else
    local ICON_URL="https://raw.githubusercontent.com/$REPO/$REF/Assets/AppIcon.icns"
    if /usr/bin/curl -fsSL --connect-timeout 8 --max-time 15 "$ICON_URL" -o "$TMP_DIR/AppIcon.icns" 2>/dev/null; then
      ICON_SRC="$TMP_DIR/AppIcon.icns"
    fi
  fi

  if [[ -z "$AUTO_UPDATE_SETTING" && "$FORCE_PROMPT" == "0" && -f "$CONFIG_PATH" ]]; then
    local SAVED_VAL=""
    SAVED_VAL="$(/usr/bin/sed -n 's/^AUTO_UPDATE=\([01]\)$/\1/p' "$CONFIG_PATH" 2>/dev/null | /usr/bin/head -n 1 || true)"
    if [[ "$SAVED_VAL" == "0" || "$SAVED_VAL" == "1" ]]; then
      AUTO_UPDATE_SETTING="$SAVED_VAL"
    fi
  fi

  if [[ -z "$AUTO_UPDATE_SETTING" ]]; then
    local DIALOG_ICON_PATH=""
    if [[ -n "$ICON_SRC" && -f "$ICON_SRC" ]]; then
      DIALOG_ICON_DIR="$(mktemp -d /tmp/plugawake.icon.XXXXXX)"
      chmod 755 "$DIALOG_ICON_DIR"
      cp "$ICON_SRC" "$DIALOG_ICON_DIR/AppIcon.icns"
      chmod 644 "$DIALOG_ICON_DIR/AppIcon.icns"
      DIALOG_ICON_PATH="$DIALOG_ICON_DIR/AppIcon.icns"
    fi
    echo "Waiting for auto-update preference dialog..."
    AUTO_UPDATE_SETTING="$(prompt_auto_update "$DIALOG_ICON_PATH")"
  fi

  if [[ "$AUTO_UPDATE_SETTING" == "1" ]]; then
    echo "Auto-update on startup: enabled ($REPO@$REF)"
  else
    echo "Auto-update on startup: disabled"
  fi

  local SRC=""
  if [[ -n "$SCRIPT_DIR" && -f "$SCRIPT_DIR/Sources/plugawake/main.swift" ]]; then
    SRC="$SCRIPT_DIR/Sources/plugawake/main.swift"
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

  local APP_VERSION=""
  APP_VERSION="$("$TMP_DIR/plugawake" --version 2>/dev/null | /usr/bin/awk '{print $2}' | /usr/bin/sed 's/^v//' || true)"
  if [[ -z "$APP_VERSION" ]]; then
    APP_VERSION="1.3.0"
  fi

  echo "[2/4] Setting up least-privilege account ($SERVICE_USER), app bundle, and sudoers allowlist..."
  launchctl bootout "system/$LABEL" 2>/dev/null || true
  pkill -x plugawake 2>/dev/null || true

  ensure_service_account "$SERVICE_USER" "$SERVICE_GROUP"

  mkdir -p "$BIN_DIR" "$STATE_DIR" "$UPDATE_DIR" "$APP_MACOS" "$APP_RESOURCES" "$LOG_DIR"
  rm -f "$STATE_DIR/source.sha256" "/var/log/plugawake.log" "/var/log/plugawake.log.1" "/var/log/plugawake.err.log"

  chown root:wheel "$STATE_DIR"
  chmod 755 "$STATE_DIR" "$APP_PATH" "$APP_CONTENTS" "$APP_MACOS" "$APP_RESOURCES" "$UPDATE_DIR" "$LOG_DIR"

  install -o root -g wheel -m 755 "$TMP_DIR/plugawake" "$APP_BIN_PATH"

  if [[ -n "$ICON_SRC" && -f "$ICON_SRC" ]]; then
    install -o root -g wheel -m 644 "$ICON_SRC" "$APP_ICON_PATH"
  fi

  cat > "$APP_INFO_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>$LABEL</string>
    <key>CFBundleName</key>
    <string>plugawake</string>
    <key>CFBundleDisplayName</key>
    <string>plugawake</string>
    <key>CFBundleExecutable</key>
    <string>plugawake</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$APP_VERSION</string>
    <key>CFBundleVersion</key>
    <string>$APP_VERSION</string>
    <key>LSBackgroundOnly</key>
    <true/>
    <key>LSUIElement</key>
    <true/>
    <key>LSMinimumSystemVersion</key>
    <string>12.0</string>
</dict>
</plist>
EOF
  chown root:wheel "$APP_INFO_PLIST"
  chmod 644 "$APP_INFO_PLIST"

  /usr/bin/codesign --force --deep --sign - "$APP_PATH" 2>/dev/null || true

  cat > "$CONFIG_PATH" <<EOF
AUTO_UPDATE=$AUTO_UPDATE_SETTING
EOF
  chown root:wheel "$CONFIG_PATH"
  chmod 644 "$CONFIG_PATH"

  printf '%s\n' "$SRC_SHA256" > "$HASH_PATH"
  chmod 644 "$HASH_PATH"

  # Keep app bundle strictly read-only to the service user unless auto-update is enabled.
  if [[ "$AUTO_UPDATE_SETTING" == "1" ]]; then
    chown -R "$SERVICE_USER:$SERVICE_GROUP" "$APP_PATH" "$UPDATE_DIR"
  else
    chown -R root:wheel "$APP_PATH" "$UPDATE_DIR"
  fi
  chown -R "$SERVICE_USER:$SERVICE_GROUP" "$LOG_DIR"

  register_app_bundle "$APP_PATH"

  rm -f "$BIN_PATH" "${BIN_PATH}.new"
  ln -s "$APP_BIN_PATH" "$BIN_PATH"

  # Install strictly-scoped sudoers allowlist (only exact pmset commands needed for clamshell sleep control).
  local TMP_SUDOERS="$TMP_DIR/plugawake.sudoers"
  cat > "$TMP_SUDOERS" <<EOF
Defaults:$SERVICE_USER !requiretty, lecture=never
$SERVICE_USER ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset sleepnow
EOF
  if ! /usr/sbin/visudo -cf "$TMP_SUDOERS" >/dev/null 2>&1; then
    echo "Error: generated sudoers rule failed visudo syntax check." >&2
    exit 1
  fi
  mkdir -p "$SUDOERS_DIR"
  chmod 755 "$SUDOERS_DIR"
  install -o root -g wheel -m 440 "$TMP_SUDOERS" "$SUDOERS_PATH"

  echo "[3/4] Writing LaunchDaemon to $PLIST_PATH ..."
  cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>UserName</key>
    <string>$SERVICE_USER</string>
    <key>GroupName</key>
    <string>$SERVICE_GROUP</string>
    <key>WorkingDirectory</key>
    <string>/var/empty</string>
    <key>Umask</key>
    <integer>18</integer>
    <key>AssociatedBundleIdentifiers</key>
    <array>
        <string>$LABEL</string>
    </array>
    <key>ProgramArguments</key>
    <array>
        <string>$APP_BIN_PATH</string>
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
  echo "Installed successfully! (running as least-privilege user: $SERVICE_USER)"
  /usr/bin/sudo -u "$SERVICE_USER" "$BIN_PATH" --status
  echo "Log file: $LOG_PATH"
  tail -n 10 "$LOG_PATH" 2>/dev/null || true
}

main "$@"
