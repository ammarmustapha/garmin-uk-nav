#!/usr/bin/env bash
# Fails unless the app version is the same in its two places:
#   manifest.xml                   <iq:application version="X.Y.Z">  (what the store compares)
#   resources/strings/strings.xml  <string id="AppVersion">          (shown on the watch: Home + menu title)
# Monkey C has no API that returns the app's own version, so the watch reads the
# string resource. release.sh writes both and build.sh / release.sh run this check.
# Usage: ./check-version.sh            (prints the version on success)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
m="$(sed -nE 's/.*<iq:application [^>]*version="([0-9]+\.[0-9]+\.[0-9]+)".*/\1/p' manifest.xml | head -1)"
s="$(sed -nE 's|.*<string id="AppVersion">([^<]*)</string>.*|\1|p' resources/strings/strings.xml | head -1)"
if [ -z "$m" ] || [ -z "$s" ] || [ "$m" != "$s" ]; then
  echo "ERROR: version mismatch: manifest.xml has '${m:-?}', strings.xml AppVersion has '${s:-?}'." >&2
  echo "       Use ./release.sh (it writes both) or fix them by hand to the same X.Y.Z." >&2
  exit 1
fi
echo "$m"
