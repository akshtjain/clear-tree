#!/bin/bash
# Fails when VERSION differs from ClearTreeVersion in the sources, so a release
# never reports a different version than its tag.
# Usage: scripts/check-version.sh VERSION
# CLEARTREE_ALLOW_VERSION_MISMATCH=1 turns the failure into a warning (local builds only).
set -euo pipefail

VERSION="${1:?usage: scripts/check-version.sh VERSION}"
cd "$(dirname "$0")/.."

SOURCE=$(grep -rhoE 'ClearTreeVersion = "[^"]+"' Sources/ClearTreeCore | head -n 1 | sed -E 's/.*"([^"]+)"/\1/')
[ -n "$SOURCE" ] || { echo "error: ClearTreeVersion not found in Sources/ClearTreeCore" >&2; exit 1; }

if [ "$VERSION" != "$SOURCE" ]; then
  if [ "${CLEARTREE_ALLOW_VERSION_MISMATCH:-0}" = "1" ]; then
    echo "warning: building $VERSION but ClearTreeVersion is $SOURCE" >&2
  else
    echo "error: version $VERSION does not match ClearTreeVersion ($SOURCE) in Sources/ClearTreeCore. Update the constant, or set CLEARTREE_ALLOW_VERSION_MISMATCH=1 for a local build." >&2
    exit 1
  fi
fi
