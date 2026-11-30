#!/usr/bin/env bash
set -euo pipefail

# Build a Connect IQ Store package (.iq) for every product in manifest.xml.
#
# Usage:
#   ./release.sh            # bump patch (0.2.0 -> 0.2.1), then build
#   ./release.sh minor      # 0.2.1 -> 0.3.0
#   ./release.sh major      # 0.3.0 -> 1.0.0
#   ./release.sh 0.4.2      # set an explicit version
#   ./release.sh --no-bump  # rebuild the current version
#
# Output: bin/uknav-<version>.iq  (upload this in the Connect IQ developer dashboard)
#
# Store builds never contain an access key: Config.mc must have an empty
# DEFAULT_API_TOKEN (each user enters the key in the app's settings). The
# backend URL baked in is Config.DEFAULT_BASE_URL.
#
# Optional: UKNAV_VERIFY_TOKEN=<key> ./release.sh --no-bump
#   unzips the .iq and fails if that key appears in any .prg. The key is only
#   used for the check and is never printed or compiled in.
#
# The version lives in two places, kept in step by this script:
#   manifest.xml              <iq:application version="X.Y.Z">  (what the store compares)
#   resources/strings/strings.xml  AppVersion                    (shown on the watch: Home + menu title)
# and the build stops (check-version.sh) if they differ.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

SDK_CFG="${HOME}/.Garmin/ConnectIQ/current-sdk.cfg"
KEY_PATH="${GARMIN_DEV_KEY:-${HOME}/.config/garmin-ciq/developer_key.der}"
MANIFEST="manifest.xml"
STRINGS="resources/strings/strings.xml"
CONFIG="source/Config.mc"

[ -f "$SDK_CFG" ] || { echo "ERROR: Connect IQ SDK not configured ($SDK_CFG missing)." >&2; exit 1; }
MONKEYC="$(cat "$SDK_CFG")/bin/monkeyc"
[ -x "$MONKEYC" ] || { echo "ERROR: monkeyc not found at $MONKEYC" >&2; exit 1; }
[ -f "$KEY_PATH" ] || { echo "ERROR: developer key not found at $KEY_PATH (use the SAME key for every upload)." >&2; exit 1; }

# --- guard: no baked-in token -------------------------------------------------
if ! grep -qE '^\s*const DEFAULT_API_TOKEN = "";' "$CONFIG"; then
  echo "ERROR: $CONFIG has a non-empty DEFAULT_API_TOKEN. Store builds must not contain a key." >&2
  echo "       (build.sh restores it after cable builds; check git diff $CONFIG)" >&2
  exit 1
fi

# --- version ---------------------------------------------------------------
current="$(sed -nE 's/.*<iq:application [^>]*version="([0-9]+\.[0-9]+\.[0-9]+)".*/\1/p' "$MANIFEST" | head -1)"
[ -n "$current" ] || { echo "ERROR: no version=\"X.Y.Z\" on <iq:application> in $MANIFEST" >&2; exit 1; }
IFS=. read -r MA MI PA <<<"$current"

arg="${1:-patch}"
case "$arg" in
  patch) new="$MA.$MI.$((PA + 1))" ;;
  minor) new="$MA.$((MI + 1)).0" ;;
  major) new="$((MA + 1)).0.0" ;;
  --no-bump) new="$current" ;;
  [0-9]*.[0-9]*.[0-9]*) new="$arg" ;;
  *) echo "Usage: $0 [patch|minor|major|X.Y.Z|--no-bump]" >&2; exit 1 ;;
esac

if [ "$new" != "$current" ]; then
  sed -i -E "s/(<iq:application [^>]*version=\")[0-9]+\.[0-9]+\.[0-9]+(\")/\1${new}\2/" "$MANIFEST"
  sed -i -E "s|(<string id=\"AppVersion\">)[^<]*(</string>)|\1${new}\2|" "$STRINGS"
  echo "Version: $current -> $new"
else
  echo "Version: $new (unchanged)"
fi
# The watch shows AppVersion on Home and in the menu title: it must match the
# manifest, or the store build would show the wrong version. Never patch it up
# silently: stop so the mismatch is seen.
checked="$(./check-version.sh)" || exit 1
if [ "$checked" != "$new" ]; then
  echo "ERROR: expected version $new after the bump, found $checked." >&2
  exit 1
fi

# --- build -----------------------------------------------------------------
mkdir -p bin
OUT="bin/uknav-${new}.iq"
echo "Exporting $OUT for: $(grep -oE 'iq:product id="[^"]+"' "$MANIFEST" | cut -d'"' -f2 | tr '\n' ' ')"
"$MONKEYC" \
  -e \
  -r \
  -f monkey.jungle \
  -o "$OUT" \
  -y "$KEY_PATH" \
  -l 2 \
  -w
echo "Built: $SCRIPT_DIR/$OUT ($(stat -c%s "$OUT") bytes)"

# --- optional leak check -----------------------------------------------------
if [ -n "${UKNAV_VERIFY_TOKEN:-}" ]; then
  # SDK 9 exports .iq as a 7-zip archive (older SDKs used zip).
  # Unpacked copy is kept (gitignored) next to the .iq for inspection.
  tmp="bin/iq-check-${new}"
  mkdir -p "$tmp"
  if command -v bsdtar >/dev/null; then
    bsdtar -xf "$OUT" -C "$tmp"
  elif command -v 7z >/dev/null; then
    7z x -y -o"$tmp" "$OUT" >/dev/null
  else
    unzip -q -o "$OUT" -d "$tmp"
  fi
  n=0; files=0; hits=0
  while IFS= read -r -d '' f; do
    files=$((files + 1))
    case "$f" in *.prg) n=$((n + 1)) ;; esac
    if grep -qaF -- "$UKNAV_VERIFY_TOKEN" "$f"; then
      echo "LEAK: access key found in ${f#"$tmp"/}" >&2
      hits=$((hits + 1))
    fi
  done < <(find "$tmp" -type f -print0)
  if [ "$hits" -gt 0 ] || [ "$n" -eq 0 ]; then
    echo "ERROR: token check failed ($hits files contain the key; $n .prg files checked)." >&2
    rm -f -- "$OUT"
    exit 1
  fi
  echo "Token check: key absent from all $files files ($n .prg) in the package."
fi

echo
echo "Next: Connect IQ developer dashboard > UK Transit Nav (beta) > Upload a new version > $OUT"
