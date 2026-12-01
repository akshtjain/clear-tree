#!/bin/bash
# Runs `swift test`. With only the Command Line Tools selected, the Testing
# framework lives outside the default search paths, so add them explicitly.
set -euo pipefail

CLT=/Library/Developer/CommandLineTools
if [ "$(xcode-select -p)" = "$CLT" ]; then
  F=$CLT/Library/Developer/Frameworks
  L=$CLT/Library/Developer/usr/lib
  swift test -Xswiftc -F"$F" -Xlinker -F"$F" -Xlinker -rpath -Xlinker "$F" -Xlinker -rpath -Xlinker "$L" "$@"
else
  swift test "$@"
fi
