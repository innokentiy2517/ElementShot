#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product ElementShot
bin="$(swift build -c release --show-bin-path)"
out="${OUTPUT_DIR:-$PWD/dist}"
mkdir -p "$out"
app="$out/ElementShot.app"
if [[ ! -s Resources/ElementShot.icns || Scripts/Icon.swift -nt Resources/ElementShot.icns ]]; then
    xcrun swift Scripts/Icon.swift .build/ElementShot.iconset
    iconutil -c icns -o Resources/ElementShot.icns .build/ElementShot.iconset
fi
plutil -lint Resources/Info.plist
# Reuse the exact signed bundle for unchanged builds, preserving macOS consent.
stamp="$PWD/.build/elementshot.inputs"
fingerprint="$(shasum -a 256 "$bin/ElementShot" Resources/Info.plist Resources/ElementShot.icns)"
fingerprint="$fingerprint ${SIGN_IDENTITY:--}"
if [[ "$out" == "$PWD/dist" && -f "$stamp" && "$(cat "$stamp")" == "$fingerprint" ]] &&
    codesign --verify --strict "$app" && cmp -s Resources/Info.plist "$app/Contents/Info.plist" &&
    cmp -s Resources/ElementShot.icns "$app/Contents/Resources/ElementShot.icns"; then
    echo "$app (unchanged)"
    exit 0
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin/ElementShot" "$app/Contents/MacOS/ElementShot"
# SwiftPM release builds can retain absolute source paths in the debug map.
# Remove that map before signing. Never modify a running copy to make a ZIP.
xcrun strip -S "$app/Contents/MacOS/ElementShot"
install -m 644 Resources/Info.plist "$app/Contents/Info.plist"
install -m 644 Resources/ElementShot.icns "$app/Contents/Resources/ElementShot.icns"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign "${SIGN_IDENTITY:--}" --timestamp=none "$app"
codesign --verify --strict "$app"
if [[ "$out" == "$PWD/dist" ]]; then printf '%s\n' "$fingerprint" > "$stamp"; fi
echo "$app"
