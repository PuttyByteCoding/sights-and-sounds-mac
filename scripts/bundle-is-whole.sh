#!/usr/bin/env bash
# Is the app bundle that make-app-bundle.sh built whole?
#
#   ./scripts/bundle-is-whole.sh [folder]     (default: ./dist)
#
# Needs a bundle: run make-app-bundle.sh first. Portable to bash 3.2.
set -uo pipefail

cd "$(dirname "$0")/.."
APP="${1:-dist}/SightsAndSounds.app"

failed=0
[ -x "$APP/Contents/MacOS/SightsAndSounds" ] || { echo "no program in $APP"; failed=1; }
[ -f "$APP/Contents/Info.plist" ] || { echo "no Info.plist in $APP"; failed=1; }
# Without the resource bundle the app runs in the system font.
ls -d "$APP"/Contents/Resources/*.bundle > /dev/null 2>&1 || { echo "no resource bundle in $APP"; failed=1; }
if [ "$failed" -ne 0 ]; then
    echo "bundle-is-whole: FAILED"
    exit 1
fi
echo "bundle-is-whole: whole"
