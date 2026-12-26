#!/bin/bash
# Non-interactive checks are the default. --overlay opts in to a brief
# synthetic display test. No real screenshot or general pasteboard is used.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
  ""|--overlay) ;;
  *) echo "Usage: $0 [--overlay]" >&2; exit 2 ;;
esac
swift build -c release --product ElementShot
./Scripts/test.sh --benchmark
./Scripts/check-controls.sh --benchmark
if [[ "${1:-}" == "--overlay" ]]; then
    ./Scripts/check-gestures.sh
fi
if [[ -d dist/ElementShot.app ]]; then
    plutil -lint dist/ElementShot.app/Contents/Info.plist
    codesign --verify --strict --verbose=2 dist/ElementShot.app
fi
