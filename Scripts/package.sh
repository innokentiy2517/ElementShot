#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/checks dist
staging="$(mktemp -d "$PWD/.build/checks/package.XXXXXXXX")"
OUTPUT_DIR="$staging" ./Scripts/build.sh
app="$staging/ElementShot.app"
codesign --verify --strict "$app"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
arch="$(lipo -archs "$app/Contents/MacOS/ElementShot")"
archive="$PWD/dist/ElementShot-$version-macOS-${arch// /-}.zip"
ditto -c -k --norsrc --noextattr --keepParent "$app" "$staging/release.zip"
ditto -x -k "$staging/release.zip" "$staging/expanded"
copy="$staging/expanded/ElementShot.app"
codesign --verify --strict --verbose=2 "$copy"
cmp "$app/Contents/MacOS/ElementShot" "$copy/Contents/MacOS/ElementShot"
cmp "$app/Contents/Resources/ElementShot.icns" "$copy/Contents/Resources/ElementShot.icns"
cmp "$app/Contents/Info.plist" "$copy/Contents/Info.plist"
if LC_ALL=C grep -aqE '/Users/|/private/var/folders/' "$copy/Contents/MacOS/ElementShot"; then
    echo "Unexpected local path in distribution executable" >&2
    exit 1
fi
install -m 644 "$staging/release.zip" "$archive"
shasum -a 256 "$archive"
