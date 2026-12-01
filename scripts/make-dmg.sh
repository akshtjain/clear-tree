#!/bin/bash
# Packs dist/Clear Tree.app into dist/ClearTree-VERSION.dmg and .zip.
# Usage: scripts/make-dmg.sh VERSION   (run scripts/build-app.sh first)
set -euo pipefail

VERSION="${1:?usage: scripts/make-dmg.sh VERSION}"
cd "$(dirname "$0")/.."

APP="dist/Clear Tree.app"
[ -d "$APP" ] || { echo "error: $APP not found. Run scripts/build-app.sh $VERSION first." >&2; exit 1; }

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

rm -f "dist/ClearTree-$VERSION.dmg" "dist/ClearTree-$VERSION.zip"
hdiutil create -volname "Clear Tree" -srcfolder "$STAGE" -ov -format UDZO "dist/ClearTree-$VERSION.dmg"
ditto -c -k --norsrc --noextattr --keepParent "$APP" "dist/ClearTree-$VERSION.zip"
echo "Wrote dist/ClearTree-$VERSION.dmg and dist/ClearTree-$VERSION.zip"
