#!/usr/bin/env bash
set -euo pipefail

# Build Garmin Connect IQ .prg for one or more target watches.
# Usage:
#   ./build.sh venu3
#   ./build.sh venu3 fr265 fr965
# Optional env overrides (never committed to git):
#   WATCH_BASE_URL=https://your-app.vercel.app WATCH_API_TOKEN=secret ./build.sh venu3

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SDK_CFG="${HOME}/.Garmin/ConnectIQ/current-sdk.cfg"
KEY_PATH="${GARMIN_DEV_KEY:-${HOME}/.config/garmin-ciq/developer_key.der}"

if [ ! -f "$SDK_CFG" ]; then
  echo "ERROR: Connect IQ SDK not configured ($SDK_CFG missing)." >&2
  echo "Run: connect-iq-sdk-manager sdk download 9.3.0 && connect-iq-sdk-manager sdk set 9.3.0" >&2
  exit 1
fi

SDK_DIR="$(cat "$SDK_CFG")"
MONKEYC="${SDK_DIR}/bin/monkeyc"

if [ ! -x "$MONKEYC" ]; then
  echo "ERROR: monkeyc not found at $MONKEYC" >&2
  exit 1
fi

if [ ! -f "$KEY_PATH" ]; then
  echo "ERROR: Developer signing key not found at $KEY_PATH" >&2
  exit 1
fi

# The version shown on the watch must match the manifest.
APP_VERSION="$("$SCRIPT_DIR/check-version.sh")" || exit 1
echo "App version: $APP_VERSION"

DEVICES=("$@")
if [ ${#DEVICES[@]} -eq 0 ]; then
  DEVICES=("venu3")
fi

mkdir -p "$SCRIPT_DIR/bin"

# Optional temporary config override without modifying git-tracked Config.mc
CONFIG_FILE="$SCRIPT_DIR/source/Config.mc"
BACKUP_CONFIG=""
cleanup() {
  if [ -n "$BACKUP_CONFIG" ] && [ -f "$BACKUP_CONFIG" ]; then
    mv "$BACKUP_CONFIG" "$CONFIG_FILE"
  fi
}
trap cleanup EXIT

if [ -n "${WATCH_BASE_URL:-}" ] || [ -n "${WATCH_API_TOKEN:-}" ]; then
  BACKUP_CONFIG="$(mktemp)"
  cp "$CONFIG_FILE" "$BACKUP_CONFIG"
  if [ -n "${WATCH_BASE_URL:-}" ]; then
    sed -i "s|const DEFAULT_BASE_URL = \".*\";|const DEFAULT_BASE_URL = \"${WATCH_BASE_URL}\";|" "$CONFIG_FILE"
  fi
  if [ -n "${WATCH_API_TOKEN:-}" ]; then
    sed -i "s|const DEFAULT_API_TOKEN = \".*\";|const DEFAULT_API_TOKEN = \"${WATCH_API_TOKEN}\";|" "$CONFIG_FILE"
  fi
fi

# Type check level 2 (informative). Level 3 (strict) flags every untyped JSON
# Dictionary access and null-narrowing the compiler cannot follow; the code guards
# those at runtime.
for DEV in "${DEVICES[@]}"; do
  OUT="$SCRIPT_DIR/bin/uknav-${DEV}.prg"
  echo "Building for ${DEV} -> ${OUT}"
  "$MONKEYC" \
    -d "$DEV" \
    -f "$SCRIPT_DIR/monkey.jungle" \
    -o "$OUT" \
    -y "$KEY_PATH" \
    -l 2 \
    -w
  echo "Built: $OUT ($(stat -c%s "$OUT") bytes)"
done
