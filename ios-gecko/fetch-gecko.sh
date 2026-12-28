#!/bin/sh
# fetch-gecko.sh — download a Reynard release IPA and extract its embedded
# Gecko frameworks + helper extension for the experimental embed track.
#
# Usage (on macOS):  ios-gecko/fetch-gecko.sh [version]    (default: 0.26.1)
# Requires: curl, unzip.
# Output: ios-gecko/vendor/reynard-<version>/{Frameworks,PlugIns}
set -eu

VERSION="${1:-0.26.1}"
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
WORK="$HERE/vendor/reynard-$VERSION"
IPA_URL="https://github.com/minh-ton/reynard-browser/releases/download/$VERSION/Reynard.ipa"

mkdir -p "$WORK"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

echo "Downloading Reynard $VERSION from $IPA_URL"
curl -L --fail -o "$TMP/Reynard.ipa" "$IPA_URL"
unzip -q "$TMP/Reynard.ipa" -d "$TMP/unpacked"

APP=$(find "$TMP/unpacked/Payload" -maxdepth 1 -name '*.app' | head -n 1)
if [ -z "$APP" ]; then
    echo "error: no .app found inside the IPA" >&2
    exit 1
fi
echo "App: $APP"

if [ -d "$APP/Frameworks" ]; then
    cp -R "$APP/Frameworks" "$WORK/"
fi
if [ -d "$APP/PlugIns" ]; then
    cp -R "$APP/PlugIns" "$WORK/"
fi

echo
echo "Extracted to $WORK:"
find "$WORK" -maxdepth 2 | sort
echo
echo "Next steps: send the listing above back, then follow ios-gecko/README.md."
