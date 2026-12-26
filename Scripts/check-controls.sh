#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --target ShotCore
bin="$(swift build -c release --show-bin-path)"
xcrun swiftc -O -target "$(uname -m)-apple-macosx14.0" -parse-as-library \
    -I "$bin/Modules" "$bin"/ShotCore.build/*.swift.o \
    Sources/ElementShot/{Capture,CaptureSession,Overlay,Accessibility,Settings,Shortcut}.swift \
    Tests/Controls/Controls.swift -o "$bin/ControlsCheck"
"$bin/ControlsCheck" "$@"
