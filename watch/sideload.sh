#!/usr/bin/env bash
set -euo pipefail

# Copy a compiled .prg to a USB-connected Garmin watch mounted via GVFS/MTP on Linux.
# Usage: ./sideload.sh bin/uknav-venu3.prg

PRG="${1:-}"
if [ -z "$PRG" ] || [ ! -f "$PRG" ]; then
  echo "Usage: $0 <path-to-.prg>" >&2
  exit 1
fi

APPS_DIR=""
for cand in \
  "/run/user/$(id -u)/gvfs"/mtp:host=Garmin*/Primary/GARMIN/APPS \
  "/run/user/$(id -u)/gvfs"/mtp:host=*Garmin*/Internal*/GARMIN/APPS \
  "/run/media/${USER}"/GARMIN/GARMIN/APPS \
  "/media/${USER}"/GARMIN/GARMIN/APPS; do
  if [ -d "$cand" ]; then
    APPS_DIR="$cand"
    break
  fi
done

if [ -z "$APPS_DIR" ]; then
  echo "Could not auto-detect mounted Garmin GARMIN/APPS folder." >&2
  echo "Plug your watch in via USB (MTP), mount it in your file manager (or gio mount), and copy:" >&2
  echo "  $PRG -> <watch>/GARMIN/APPS/uknav.prg" >&2
  exit 1
fi

cp "$PRG" "$APPS_DIR/uknav.prg"
echo "Copied $PRG -> $APPS_DIR/uknav.prg"
echo "Unplug your watch — it will show 'Verifying Connect IQ' and install UK Transit Nav."
