#!/bin/bash
set -euo pipefail

# Backward-compatible wrapper: delegates to unified plugawake.sh (--uninstall).
if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  if [[ -f "$SCRIPT_DIR/plugawake.sh" ]]; then
    exec /bin/bash "$SCRIPT_DIR/plugawake.sh" --uninstall "$@"
  fi
fi

REPO="${PLUGAWAKE_REPO:-tongjixyz/plugawake}"
REF="${PLUGAWAKE_REF:-main}"
TMP_SCRIPT="$(mktemp /tmp/plugawake.setup.XXXXXX)"
trap 'rm -f "$TMP_SCRIPT"' EXIT
/usr/bin/curl -fsSL "https://raw.githubusercontent.com/$REPO/$REF/plugawake.sh" -o "$TMP_SCRIPT"
exec /bin/bash "$TMP_SCRIPT" --uninstall "$@"
