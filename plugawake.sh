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

CONSOLE_USER=""
CONSOLE_UID=""
IS_ZH="0"

detect_console_and_locale() {
  CONSOLE_USER="$(/usr/bin/stat -f%Su /dev/console 2>/dev/null || true)"
  local LOCALE=""
  if [[ -n "$CONSOLE_USER" && "$CONSOLE_USER" != "root" && "$CONSOLE_USER" != "loginwindow" ]]; then
    CONSOLE_UID="$(/usr/bin/id -u "$CONSOLE_USER" 2>/dev/null || true)"
    LOCALE="$(/usr/bin/sudo -u "$CONSOLE_USER" /usr/bin/defaults read -g AppleLocale 2>/dev/null || true)"
  else
    CONSOLE_USER=""
    CONSOLE_UID=""
  fi
  if [[ "$LOCALE" == zh* || "${LC_ALL:-${LANG:-}}" == zh* ]]; then
    IS_ZH="1"
  else
    IS_ZH="0"
  fi
}

prepare_dialog_icon() {
  local SRC_ICON="${1:-}"
  if [[ -z "$SRC_ICON" || ! -f "$SRC_ICON" ]]; then
    echo ""
    return 0
  fi
  if [[ -z "$DIALOG_ICON_DIR" ]]; then
    DIALOG_ICON_DIR="$(mktemp -d /tmp/plugawake.icon.XXXXXX)"
    chmod 755 "$DIALOG_ICON_DIR"
  fi
  cp "$SRC_ICON" "$DIALOG_ICON_DIR/AppIcon.icns"
  chmod 644 "$DIALOG_ICON_DIR/AppIcon.icns"
  echo "$DIALOG_ICON_DIR/AppIcon.icns"
}

# Shows a 3-button native macOS dialog as the console user.
# Outputs: "CANCEL", "BTN2", or "BTN3". Returns non-zero if GUI dialog is unavailable (e.g. SSH).
show_gui_3btn_dialog() {
  local TITLE="$1"
  local MSG="$2"
  local BTN_CANCEL="$3"
  local BTN2="$4"
  local BTN3="$5"
  local DEFAULT_BTN="$6"
  local ICON_PATH="${7:-}"

  if [[ -z "$CONSOLE_UID" || -z "$CONSOLE_USER" ]]; then
    return 1
  fi

  local RESULT=""
  if ! RESULT="$(/bin/launchctl asuser "$CONSOLE_UID" /usr/bin/sudo -u "$CONSOLE_USER" /usr/bin/osascript \
    -e 'on run argv' \
    -e 'set dialogMsg to item 1 of argv' \
    -e 'set dialogTitle to item 2 of argv' \
    -e 'set btnCancel to item 3 of argv' \
    -e 'set btn2 to item 4 of argv' \
    -e 'set btn3 to item 5 of argv' \
    -e 'set defaultBtn to item 6 of argv' \
    -e 'set iconPath to item 7 of argv' \
    -e 'activate' \
    -e 'if iconPath is not "" then' \
    -e '  try' \
    -e '    return display dialog dialogMsg with title dialogTitle buttons {btnCancel, btn2, btn3} default button defaultBtn cancel button btnCancel with icon (POSIX file iconPath as alias) giving up after 120' \
    -e '  on error errMsg number errNum' \
    -e '    if errNum is -128 then return "CANCELLED"' \
    -e '  end try' \
    -e 'end if' \
    -e 'try' \
    -e '  return display dialog dialogMsg with title dialogTitle buttons {btnCancel, btn2, btn3} default button defaultBtn cancel button btnCancel with icon note giving up after 120' \
    -e 'on error errMsg number errNum' \
    -e '  if errNum is -128 then return "CANCELLED"' \
    -e '  error errMsg number errNum' \
    -e 'end try' \
    -e 'end run' \
    -- "$MSG" "$TITLE" "$BTN_CANCEL" "$BTN2" "$BTN3" "$DEFAULT_BTN" "$ICON_PATH" 2>/dev/null)"; then
    return 1
  fi

  if [[ "$RESULT" == "CANCELLED" || "$RESULT" == *"gave up:true"* || "$RESULT" == *"button returned:$BTN_CANCEL"* ]]; then
    echo "CANCEL"
  elif [[ "$RESULT" == *"button returned:$BTN3"* ]]; then
    echo "BTN3"
  elif [[ "$RESULT" == *"button returned:$BTN2"* ]]; then
    echo "BTN2"
  else
    echo "CANCEL"
  fi
  return 0
}

prompt_auto_update_only() {
  local ICON_PATH="${1:-}"
  local CURRENT_SETTING="${2:-}"
  local TITLE="" MSG="" BTN_CANCEL="" BTN_NO="" BTN_YES="" DEFAULT_BTN=""

  if [[ "$IS_ZH" == "1" ]]; then
    TITLE="plugawake 自动更新设置"
    MSG="是否开启每次启动自动更新？

选择「开启」后，每次 plugawake 启动时都会自动检查并拉取 GitHub 最新预编译版本。
选择「关闭」则保持当前版本，随时可再次运行此命令修改。"
    BTN_CANCEL="取消"
    BTN_NO="关闭自动更新"
    BTN_YES="开启自动更新"
  else
    TITLE="plugawake Auto-Update"
    MSG="Enable automatic updates on startup?

If enabled, plugawake checks GitHub Releases on each startup and updates automatically.
You can re-run this command anytime to change this setting."
    BTN_CANCEL="Cancel"
    BTN_NO="Disable"
    BTN_YES="Enable"
  fi

  if [[ "$CURRENT_SETTING" == "1" ]]; then
    DEFAULT_BTN="$BTN_NO"
  else
    DEFAULT_BTN="$BTN_YES"
  fi

  local CHOICE=""
  if CHOICE="$(show_gui_3btn_dialog "$TITLE" "$MSG" "$BTN_CANCEL" "$BTN_NO" "$BTN_YES" "$DEFAULT_BTN" "$ICON_PATH")"; then
    case "$CHOICE" in
      BTN3) echo "1" ;;
      BTN2) echo "0" ;;
      *) echo "CANCEL" ;;
    esac
    return 0
  fi

  if [[ -r /dev/tty && -w /dev/tty ]]; then
    local ANSWER=""
    if [[ "$IS_ZH" == "1" ]]; then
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
  local ACTION="${2:--f}"
  local LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
  if [[ ! -x "$LSREGISTER" ]]; then
    return 0
  fi
  "$LSREGISTER" "$ACTION" "$APP_PATH" 2>/dev/null || true
  if [[ -n "$CONSOLE_UID" && -n "$CONSOLE_USER" ]]; then
    /bin/launchctl asuser "$CONSOLE_UID" /usr/bin/sudo -u "$CONSOLE_USER" "$LSREGISTER" "$ACTION" "$APP_PATH" 2>/dev/null || true
  fi
}

# Tries downloading the prebuilt Universal Release tarball (arm64 + x86_64, macOS 12.0+).
# Populates PREBUILT_BIN, PREBUILT_ICON, PREBUILT_SHA256 on success.
PREBUILT_BIN=""
PREBUILT_ICON=""
PREBUILT_SHA256=""
REMOTE_RELEASE_SHA256=""

fetch_remote_release_sha() {
  local REPO="$1"
  if [[ -n "$REMOTE_RELEASE_SHA256" ]]; then
    return 0
  fi
  local SHA_URL="https://github.com/$REPO/releases/latest/download/plugawake-macos-universal.sha256"
  local SHA_CONTENT=""
  if SHA_CONTENT="$(/usr/bin/curl -fsSL --connect-timeout 8 --max-time 12 "$SHA_URL" 2>/dev/null)"; then
    local HASH=""
    HASH="$(printf '%s\n' "$SHA_CONTENT" | /usr/bin/awk '{print $1}' | /usr/bin/head -n 1)"
    if [[ "${#HASH}" -eq 64 ]]; then
      REMOTE_RELEASE_SHA256="$HASH"
      return 0
    fi
  fi
  return 1
}

download_prebuilt_release() {
  local REPO="$1"
  if [[ -n "$PREBUILT_BIN" && -x "$PREBUILT_BIN" ]]; then
    return 0
  fi
  if ! fetch_remote_release_sha "$REPO"; then
    return 1
  fi

  local TAR_URL="https://github.com/$REPO/releases/latest/download/plugawake-macos-universal.tar.gz"
  local TAR_PATH="$TMP_DIR/plugawake-macos-universal.tar.gz"
  local EXTRACT_DIR="$TMP_DIR/release"
  mkdir -p "$EXTRACT_DIR"

  if ! /usr/bin/curl -fsSL --connect-timeout 8 --max-time 25 "$TAR_URL" -o "$TAR_PATH" 2>/dev/null; then
    return 1
  fi

  local ACTUAL_SHA=""
  ACTUAL_SHA="$(/usr/bin/shasum -a 256 "$TAR_PATH" | /usr/bin/awk '{print $1}')"
  if [[ "$ACTUAL_SHA" != "$REMOTE_RELEASE_SHA256" ]]; then
    echo "Warning: prebuilt release SHA-256 mismatch; falling back." >&2
    return 1
  fi

  if ! /usr/bin/tar -xzf "$TAR_PATH" -C "$EXTRACT_DIR" 2>/dev/null; then
    return 1
  fi

  if [[ ! -f "$EXTRACT_DIR/plugawake" ]]; then
    return 1
  fi

  chmod 755 "$EXTRACT_DIR/plugawake"
  /usr/bin/xattr -d com.apple.quarantine "$EXTRACT_DIR/plugawake" 2>/dev/null || true
  /usr/bin/codesign --force --sign - "$EXTRACT_DIR/plugawake" 2>/dev/null || true

  if ! "$EXTRACT_DIR/plugawake" --version >/dev/null 2>&1; then
    return 1
  fi

  PREBUILT_BIN="$EXTRACT_DIR/plugawake"
  if [[ -f "$EXTRACT_DIR/AppIcon.icns" ]]; then
    PREBUILT_ICON="$EXTRACT_DIR/AppIcon.icns"
  fi
  PREBUILT_SHA256="$REMOTE_RELEASE_SHA256"
  return 0
}

compile_from_source() {
  local SRC="$1"
  local OUT_BIN="$2"

  if ! command -v /usr/bin/swiftc >/dev/null 2>&1 || ! /usr/bin/swiftc --version >/dev/null 2>&1; then
    echo "Error: prebuilt release unavailable and Xcode Command Line Tools (swiftc) not found." >&2
    echo "Install Command Line Tools via: xcode-select --install" >&2
    exit 1
  fi

  # Prefer compiling as the invoking user ($SUDO_USER) to reuse their warm macOS Clang ModuleCache (~1s vs ~16s)
  # and avoid running the compiler as root.
  local BUILD_USER="${SUDO_USER:-$CONSOLE_USER}"
  if [[ -n "$BUILD_USER" && "$BUILD_USER" != "root" ]] && /usr/bin/id -u "$BUILD_USER" >/dev/null 2>&1; then
    local USER_BUILD_DIR="$TMP_DIR/userbuild"
    mkdir -p "$USER_BUILD_DIR"
    chmod 755 "$TMP_DIR" "$USER_BUILD_DIR"
    cp "$SRC" "$USER_BUILD_DIR/main.swift"
    chmod 644 "$USER_BUILD_DIR/main.swift"
    chown -R "$BUILD_USER" "$USER_BUILD_DIR"
    if /usr/bin/sudo -u "$BUILD_USER" /usr/bin/swiftc -O \
      "$USER_BUILD_DIR/main.swift" \
      -framework IOKit -framework Foundation \
      -o "$USER_BUILD_DIR/plugawake" 2>/dev/null; then
      mv -f "$USER_BUILD_DIR/plugawake" "$OUT_BIN"
      chmod 755 "$OUT_BIN"
      return 0
    fi
  fi

  # Fallback: compile with system default cache or isolated module cache.
  if ! /usr/bin/swiftc -O "$SRC" -framework IOKit -framework Foundation -o "$OUT_BIN" 2>/dev/null; then
    /usr/bin/swiftc -O \
      -module-cache-path "$TMP_DIR/ModuleCache" \
      "$SRC" \
      -framework IOKit -framework Foundation \
      -o "$OUT_BIN"
  fi
  chmod 755 "$OUT_BIN"
}

do_uninstall() {
  local BIN_DIR="/usr/local/libexec"
  local BIN_PATH="$BIN_DIR/plugawake"
  local SERVICE_USER="_plugawake"
  local SERVICE_GROUP="_plugawake"
  local SUDOERS_PATH="/private/etc/sudoers.d/plugawake"
  local LABEL="com.local.plugawake"
  local PLIST_PATH="/Library/LaunchDaemons/$LABEL.plist"
  local STATE_DIR="/Library/Application Support/plugawake"
  local APP_PATH="$STATE_DIR/plugawake.app"
  local LOG_DIR="/var/log/plugawake"
  local LEGACY_LOG_PATH="/var/log/plugawake.log"
  local LEGACY_ERR_LOG_PATH="/var/log/plugawake.err.log"

  echo "[1/4] Stopping daemon and any running instances..."
  launchctl bootout "system/$LABEL" 2>/dev/null || true
  launchctl remove "$LABEL" 2>/dev/null || true
  pkill -x plugawake 2>/dev/null || true

  echo "[2/4] Removing app bundle, symlink, config, sudoers rule, service account, plist, logs, and temp files..."
  if [[ -d "$APP_PATH" ]]; then
    register_app_bundle "$APP_PATH" "-u"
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
  local RELEASE_HASH_PATH="$UPDATE_DIR/release.sha256"
  local SOURCE_HASH_PATH="$UPDATE_DIR/source.sha256"
  local LOG_DIR="/var/log/plugawake"
  local LOG_PATH="$LOG_DIR/plugawake.log"
  local ERR_LOG_PATH="$LOG_DIR/plugawake.err.log"

  local ACTION=""
  local AUTO_UPDATE_RAW="${AUTO_UPDATE:-}"
  local FORCE_PROMPT="0"
  local FORCE_SOURCE="0"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --install)
        ACTION="install"
        shift
        ;;
      --uninstall)
        ACTION="uninstall"
        shift
        ;;
      --ref)
        if [[ $# -lt 2 ]]; then
          echo "Error: --ref requires a branch, tag, or commit." >&2
          exit 2
        fi
        REF="$2"
        shift 2
        ;;
      --auto-update)
        ACTION="${ACTION:-install}"
        AUTO_UPDATE_RAW="1"
        shift
        ;;
      --no-auto-update)
        ACTION="${ACTION:-install}"
        AUTO_UPDATE_RAW="0"
        shift
        ;;
      --prompt-auto-update)
        ACTION="install"
        FORCE_PROMPT="1"
        AUTO_UPDATE_RAW=""
        shift
        ;;
      --source)
        FORCE_SOURCE="1"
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
      echo "Error: root privileges required. Run: curl -fsSL https://raw.githubusercontent.com/$REPO/$REF/plugawake.sh | sudo bash" >&2
    fi
    exit 1
  fi

  detect_console_and_locale

  if [[ "$ACTION" == "uninstall" ]]; then
    do_uninstall
    exit 0
  fi

  TMP_DIR="$(mktemp -d /tmp/plugawake.build.XXXXXX)"

  local SCRIPT_DIR=""
  local LOCAL_REPO_DIR=""
  if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [[ -f "$SCRIPT_DIR/Sources/plugawake/main.swift" ]]; then
      LOCAL_REPO_DIR="$SCRIPT_DIR"
    fi
  fi

  # Detect current installation state.
  local IS_INSTALLED="0"
  local INSTALLED_VERSION=""
  local SAVED_AUTO_UPDATE=""
  if [[ -f "$PLIST_PATH" || -d "$APP_PATH" || -e "$BIN_PATH" || -L "$BIN_PATH" ]]; then
    IS_INSTALLED="1"
    if [[ -x "$APP_BIN_PATH" ]]; then
      if /usr/bin/id -u "$SERVICE_USER" >/dev/null 2>&1; then
        INSTALLED_VERSION="$(/usr/bin/sudo -u "$SERVICE_USER" "$APP_BIN_PATH" --version 2>/dev/null || true)"
      else
        INSTALLED_VERSION="$("$APP_BIN_PATH" --version 2>/dev/null || true)"
      fi
    elif [[ -x "$BIN_PATH" ]]; then
      INSTALLED_VERSION="$("$BIN_PATH" --version 2>/dev/null || true)"
    fi
    if [[ -f "$CONFIG_PATH" ]]; then
      SAVED_AUTO_UPDATE="$(/usr/bin/sed -n 's/^AUTO_UPDATE=\([01]\)$/\1/p' "$CONFIG_PATH" 2>/dev/null | /usr/bin/head -n 1 || true)"
    fi
  fi

  # Prepare custom dialog icon fast (0ms when already installed or local clone; else via single prebuilt tarball).
  local ICON_SRC=""
  if [[ -f "$APP_ICON_PATH" ]]; then
    ICON_SRC="$APP_ICON_PATH"
  elif [[ -n "$LOCAL_REPO_DIR" && -f "$LOCAL_REPO_DIR/Assets/AppIcon.icns" ]]; then
    ICON_SRC="$LOCAL_REPO_DIR/Assets/AppIcon.icns"
  elif [[ "$FORCE_SOURCE" == "0" && "$REF" == "main" ]]; then
    echo "Fetching plugawake release package..."
    if download_prebuilt_release "$REPO"; then
      ICON_SRC="$PREBUILT_ICON"
    fi
  fi

  local DIALOG_ICON_PATH=""
  if [[ -n "$ICON_SRC" && -f "$ICON_SRC" ]]; then
    DIALOG_ICON_PATH="$(prepare_dialog_icon "$ICON_SRC")"
  fi

  # Interactive unified menu when no explicit --install / --uninstall action was passed.
  if [[ -z "$ACTION" ]]; then
    if [[ "$IS_INSTALLED" == "1" ]]; then
      local VER_DISPLAY="${INSTALLED_VERSION:-plugawake}"
      local AU_TEXT_ZH="未设置"
      local AU_TEXT_EN="Not set"
      if [[ "$SAVED_AUTO_UPDATE" == "1" ]]; then
        AU_TEXT_ZH="已开启"
        AU_TEXT_EN="Enabled"
      elif [[ "$SAVED_AUTO_UPDATE" == "0" ]]; then
        AU_TEXT_ZH="已关闭"
        AU_TEXT_EN="Disabled"
      fi

      local TITLE="" MSG="" BTN_CANCEL="" BTN_UNINSTALL="" BTN_UPDATE=""
      if [[ "$IS_ZH" == "1" ]]; then
        TITLE="plugawake 管理"
        MSG="当前已安装：$VER_DISPLAY
启动自动更新：$AU_TEXT_ZH

请选择要执行的操作："
        BTN_CANCEL="取消"
        BTN_UNINSTALL="彻底卸载"
        BTN_UPDATE="更新 / 更改自动更新"
      else
        TITLE="plugawake Manager"
        MSG="Installed: $VER_DISPLAY
Auto-update on startup: $AU_TEXT_EN

Choose an action:"
        BTN_CANCEL="Cancel"
        BTN_UNINSTALL="Uninstall"
        BTN_UPDATE="Update / Configure"
      fi

      local CHOICE=""
      if CHOICE="$(show_gui_3btn_dialog "$TITLE" "$MSG" "$BTN_CANCEL" "$BTN_UNINSTALL" "$BTN_UPDATE" "$BTN_UPDATE" "$DIALOG_ICON_PATH")"; then
        case "$CHOICE" in
          BTN2)
            do_uninstall
            exit 0
            ;;
          BTN3)
            ACTION="install"
            FORCE_PROMPT="1"
            ;;
          *)
            echo "Cancelled."
            exit 0
            ;;
        esac
      elif [[ -r /dev/tty && -w /dev/tty ]]; then
        local MENU_PICK=""
        if [[ "$IS_ZH" == "1" ]]; then
          printf "\nplugawake 管理（当前：%s，自动更新：%s）\n  1) 更新 / 更改自动更新设置\n  2) 彻底卸载\n  0) 取消\n请选择 [1/2/0]: " "$VER_DISPLAY" "$AU_TEXT_ZH" >/dev/tty
        else
          printf "\nplugawake Manager (current: %s, auto-update: %s)\n  1) Update / Change auto-update setting\n  2) Uninstall\n  0) Cancel\nSelect [1/2/0]: " "$VER_DISPLAY" "$AU_TEXT_EN" >/dev/tty
        fi
        read -r MENU_PICK </dev/tty || true
        case "$MENU_PICK" in
          1)
            ACTION="install"
            FORCE_PROMPT="1"
            ;;
          2)
            do_uninstall
            exit 0
            ;;
          *)
            echo "Cancelled."
            exit 0
            ;;
        esac
      else
        ACTION="install"
      fi
    else
      # Not yet installed: 1-click install + auto-update choice in GUI, or numbered menu in SSH.
      local TITLE="" MSG="" BTN_CANCEL="" BTN_NO_AU="" BTN_WITH_AU=""
      if [[ "$IS_ZH" == "1" ]]; then
        TITLE="plugawake 安装"
        MSG="尚未安装 plugawake。

插电合盖保持唤醒（含合盖休眠插电自动唤醒），拔电正常休眠省电。
请选择安装方式："
        BTN_CANCEL="取消"
        BTN_NO_AU="仅安装"
        BTN_WITH_AU="安装并开启自动更新"
      else
        TITLE="plugawake Setup"
        MSG="plugawake is not installed yet.

Stays awake on AC power (even with lid closed) and sleeps normally on battery.
Choose how to install:"
        BTN_CANCEL="Cancel"
        BTN_NO_AU="Install Only"
        BTN_WITH_AU="Install + Auto-Update"
      fi

      local CHOICE=""
      if [[ -z "$AUTO_UPDATE_SETTING" ]] && CHOICE="$(show_gui_3btn_dialog "$TITLE" "$MSG" "$BTN_CANCEL" "$BTN_NO_AU" "$BTN_WITH_AU" "$BTN_WITH_AU" "$DIALOG_ICON_PATH")"; then
        case "$CHOICE" in
          BTN3)
            ACTION="install"
            AUTO_UPDATE_SETTING="1"
            ;;
          BTN2)
            ACTION="install"
            AUTO_UPDATE_SETTING="0"
            ;;
          *)
            echo "Cancelled."
            exit 0
            ;;
        esac
      elif [[ -r /dev/tty && -w /dev/tty ]]; then
        local MENU_PICK=""
        if [[ "$IS_ZH" == "1" ]]; then
          printf "\nplugawake 安装（当前：未安装）\n  1) 安装 plugawake\n  2) 彻底卸载 / 清理残留\n  0) 取消\n请选择 [1/2/0]: " >/dev/tty
        else
          printf "\nplugawake Setup (not installed)\n  1) Install plugawake\n  2) Uninstall / Clean up\n  0) Cancel\nSelect [1/2/0]: " >/dev/tty
        fi
        read -r MENU_PICK </dev/tty || true
        case "$MENU_PICK" in
          1) ACTION="install" ;;
          2)
            do_uninstall
            exit 0
            ;;
          *)
            echo "Cancelled."
            exit 0
            ;;
        esac
      else
        ACTION="install"
      fi
    fi
  fi

  # Resolve auto-update preference for install/configure flow.
  if [[ -z "$AUTO_UPDATE_SETTING" && "$FORCE_PROMPT" == "0" && ( "$SAVED_AUTO_UPDATE" == "0" || "$SAVED_AUTO_UPDATE" == "1" ) ]]; then
    AUTO_UPDATE_SETTING="$SAVED_AUTO_UPDATE"
  fi

  if [[ -z "$AUTO_UPDATE_SETTING" ]]; then
    echo "Waiting for auto-update preference..."
    local PROMPT_RES=""
    PROMPT_RES="$(prompt_auto_update_only "$DIALOG_ICON_PATH" "$SAVED_AUTO_UPDATE")"
    if [[ "$PROMPT_RES" == "CANCEL" ]]; then
      echo "Cancelled."
      exit 0
    fi
    AUTO_UPDATE_SETTING="$PROMPT_RES"
  fi

  if [[ "$AUTO_UPDATE_SETTING" == "1" ]]; then
    echo "Auto-update on startup: enabled ($REPO@$REF)"
  else
    echo "Auto-update on startup: disabled"
  fi

  # Step 1: Acquire binary (fast path: reuse up-to-date installed binary, or download prebuilt Universal Release, or warm-cache compile fallback).
  local READY_BIN=""
  local NEW_RELEASE_SHA=""
  local NEW_SOURCE_SHA=""
  local REUSED_EXISTING="0"

  if [[ "$FORCE_SOURCE" == "0" && "$REF" == "main" && -z "$LOCAL_REPO_DIR" ]]; then
    local LOCAL_RELEASE_SHA=""
    if [[ -f "$RELEASE_HASH_PATH" ]]; then
      LOCAL_RELEASE_SHA="$(/usr/bin/tr -d '[:space:]' < "$RELEASE_HASH_PATH" 2>/dev/null || true)"
    fi

    if [[ -n "$PREBUILT_BIN" && -x "$PREBUILT_BIN" ]]; then
      echo "[1/4] Using verified prebuilt Universal binary (arm64 + x86_64)..."
      READY_BIN="$PREBUILT_BIN"
      NEW_RELEASE_SHA="$PREBUILT_SHA256"
    elif [[ -x "$APP_BIN_PATH" && -n "$LOCAL_RELEASE_SHA" ]] && fetch_remote_release_sha "$REPO" && [[ "$LOCAL_RELEASE_SHA" == "$REMOTE_RELEASE_SHA256" ]]; then
      echo "[1/4] Already on latest prebuilt release (${LOCAL_RELEASE_SHA:0:12}); applying configuration..."
      READY_BIN="$APP_BIN_PATH"
      NEW_RELEASE_SHA="$LOCAL_RELEASE_SHA"
      REUSED_EXISTING="1"
    else
      echo "[1/4] Downloading prebuilt Universal binary from GitHub Releases..."
      if download_prebuilt_release "$REPO"; then
        READY_BIN="$PREBUILT_BIN"
        NEW_RELEASE_SHA="$PREBUILT_SHA256"
        if [[ -n "$PREBUILT_ICON" ]]; then
          ICON_SRC="$PREBUILT_ICON"
        fi
      fi
    fi
  fi

  if [[ -z "$READY_BIN" ]]; then
    local SRC=""
    if [[ -n "$LOCAL_REPO_DIR" && -f "$LOCAL_REPO_DIR/Sources/plugawake/main.swift" ]]; then
      SRC="$LOCAL_REPO_DIR/Sources/plugawake/main.swift"
      echo "[1/4] Compiling plugawake from local source..."
    else
      local SRC_URL="https://raw.githubusercontent.com/$REPO/$REF/Sources/plugawake/main.swift"
      SRC="$TMP_DIR/main.swift"
      echo "[1/4] Prebuilt release unavailable; downloading and compiling from $REPO@$REF..."
      /usr/bin/curl -fsSL "$SRC_URL" -o "$SRC"
    fi
    NEW_SOURCE_SHA="$(/usr/bin/shasum -a 256 "$SRC" | /usr/bin/awk '{print $1}')"
    READY_BIN="$TMP_DIR/plugawake"
    compile_from_source "$SRC" "$READY_BIN"
    if [[ -z "$ICON_SRC" && ! -f "$APP_ICON_PATH" ]]; then
      local ICON_URL="https://raw.githubusercontent.com/$REPO/$REF/Assets/AppIcon.icns"
      if /usr/bin/curl -fsSL --connect-timeout 8 --max-time 12 "$ICON_URL" -o "$TMP_DIR/AppIcon.icns" 2>/dev/null; then
        ICON_SRC="$TMP_DIR/AppIcon.icns"
      fi
    fi
  fi

  local APP_VERSION=""
  APP_VERSION="$("$READY_BIN" --version 2>/dev/null | /usr/bin/awk '{print $2}' | /usr/bin/sed 's/^v//' || true)"
  if [[ -z "$APP_VERSION" ]]; then
    APP_VERSION="2.0.0"
  fi

  echo "[2/4] Configuring least-privilege account ($SERVICE_USER), app bundle, and sudoers allowlist..."
  launchctl bootout "system/$LABEL" 2>/dev/null || true
  pkill -x plugawake 2>/dev/null || true

  ensure_service_account "$SERVICE_USER" "$SERVICE_GROUP"

  mkdir -p "$BIN_DIR" "$STATE_DIR" "$UPDATE_DIR" "$APP_MACOS" "$APP_RESOURCES" "$LOG_DIR"
  rm -f "$STATE_DIR/source.sha256" "/var/log/plugawake.log" "/var/log/plugawake.log.1" "/var/log/plugawake.err.log"

  chown root:wheel "$STATE_DIR"
  chmod 755 "$STATE_DIR" "$APP_PATH" "$APP_CONTENTS" "$APP_MACOS" "$APP_RESOURCES" "$UPDATE_DIR" "$LOG_DIR"

  if [[ "$REUSED_EXISTING" == "0" ]]; then
    install -o root -g wheel -m 755 "$READY_BIN" "$APP_BIN_PATH"
    /usr/bin/xattr -d com.apple.quarantine "$APP_BIN_PATH" 2>/dev/null || true
  fi

  if [[ -n "$ICON_SRC" && -f "$ICON_SRC" && "$ICON_SRC" != "$APP_ICON_PATH" ]]; then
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

  if [[ -n "$NEW_RELEASE_SHA" ]]; then
    printf '%s\n' "$NEW_RELEASE_SHA" > "$RELEASE_HASH_PATH"
    chmod 644 "$RELEASE_HASH_PATH"
  fi
  if [[ -n "$NEW_SOURCE_SHA" ]]; then
    printf '%s\n' "$NEW_SOURCE_SHA" > "$SOURCE_HASH_PATH"
    chmod 644 "$SOURCE_HASH_PATH"
  fi

  # Keep app bundle strictly read-only to the service user unless auto-update is enabled.
  if [[ "$AUTO_UPDATE_SETTING" == "1" ]]; then
    chown -R "$SERVICE_USER:$SERVICE_GROUP" "$APP_PATH" "$UPDATE_DIR"
  else
    chown -R root:wheel "$APP_PATH" "$UPDATE_DIR"
  fi
  chown -R "$SERVICE_USER:$SERVICE_GROUP" "$LOG_DIR"

  register_app_bundle "$APP_PATH" "-f"

  rm -f "$BIN_PATH" "${BIN_PATH}.new"
  ln -s "$APP_BIN_PATH" "$BIN_PATH"

  # Install strictly-scoped sudoers allowlist (only the 3 exact pmset commands needed).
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

  # Poll briefly until the daemon is running and logs startup (typically ~0.1-0.2s).
  local wait_i=0
  while [[ $wait_i -lt 10 ]]; do
    if pgrep -x plugawake >/dev/null 2>&1 && [[ -s "$LOG_PATH" ]]; then
      break
    fi
    sleep 0.1
    wait_i=$((wait_i + 1))
  done

  echo ""
  echo "Done! plugawake v$APP_VERSION is running as least-privilege user: $SERVICE_USER"
  /usr/bin/sudo -u "$SERVICE_USER" "$BIN_PATH" --status
  echo "Log file: $LOG_PATH"
  tail -n 6 "$LOG_PATH" 2>/dev/null || true
}

main "$@"
