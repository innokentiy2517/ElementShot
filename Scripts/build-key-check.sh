#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/dist/ElementShotKeyCheck.app"
src=Tests/Postman
# This helper is intentionally built separately. Avoid changing its ad hoc
# identity when rebuilding ElementShot or restarting a test instance.
if [[ -f "$app/Contents/MacOS/ElementShotKeyCheck" &&
      "$app/Contents/MacOS/ElementShotKeyCheck" -nt "$src/KeyCheck.swift" ]] &&
    cmp -s "$src/Info.plist" "$app/Contents/Info.plist" &&
    codesign --verify --strict "$app"; then
    echo "$app (unchanged)"
    exit 0
fi
mkdir -p .build/postman-check
xcrun swiftc -O -module-cache-path "$PWD/.build/postman-check/ModuleCache" \
    -target "$(uname -m)-apple-macosx14.0" "$src/KeyCheck.swift" -o .build/postman-check/KeyCheckStandalone
mkdir -p "$app/Contents/MacOS"
install -m 755 .build/postman-check/KeyCheckStandalone "$app/Contents/MacOS/ElementShotKeyCheck"
install -m 644 "$src/Info.plist" "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign "${SIGN_IDENTITY:--}" --timestamp=none "$app"
codesign --verify --strict "$app"
echo "$app"
