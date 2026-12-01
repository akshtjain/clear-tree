#!/bin/bash
# Builds dist/Clear Tree.app (universal when both architectures build).
# Usage: scripts/build-app.sh VERSION
set -euo pipefail

VERSION="${1:?usage: scripts/build-app.sh VERSION}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || { echo "error: VERSION must look like 1.2.3 or 1.2.3-beta.1, got: $VERSION" >&2; exit 2; }
cd "$(dirname "$0")/.."
scripts/check-version.sh "$VERSION"

APP="dist/Clear Tree.app"
STAGE="dist/.build-stage"
ARCHS=(arm64 x86_64)

rm -rf "$APP" "$STAGE"
mkdir -p "$STAGE"

# Build each architecture separately, then join them with lipo.
built=()
for arch in "${ARCHS[@]}"; do
  if swift build -c release --triple "$arch-apple-macosx14.0" --product ClearTreeApp \
     && swift build -c release --triple "$arch-apple-macosx14.0" --product cleartree; then
    built+=("$arch")
  else
    echo "warning: $arch build failed" >&2
  fi
done
[ "${#built[@]}" -gt 0 ] || { echo "error: no architecture built" >&2; exit 1; }
if [ "${#built[@]}" -ne "${#ARCHS[@]}" ] && [ "${CLEARTREE_ALLOW_PARTIAL:-0}" != "1" ]; then
  echo "error: only built: ${built[*]}. Set CLEARTREE_ALLOW_PARTIAL=1 to continue with a partial build." >&2
  exit 1
fi

for product in ClearTreeApp cleartree; do
  inputs=()
  for arch in "${built[@]}"; do
    inputs+=(".build/$arch-apple-macosx/release/$product")
  done
  lipo -create "${inputs[@]}" -output "$STAGE/$product"
done

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$STAGE/ClearTreeApp" "$APP/Contents/MacOS/ClearTreeApp"
cp "$STAGE/cleartree" "$APP/Contents/Resources/cleartree"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
sed "s/__VERSION__/$VERSION/g" Resources/Info.plist > "$APP/Contents/Info.plist"
rm -rf "$STAGE"

# Ad-hoc signature: no Developer ID yet. Gatekeeper still asks on first launch.
codesign --force --deep -s - "$APP"
codesign -v "$APP"
echo "Built $APP ($VERSION, ${built[*]})"
