#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --target ShotCore
bin="$(swift build -c release --show-bin-path)"
xcrun swiftc -O -target "$(uname -m)-apple-macosx14.0" -parse-as-library \
    -I "$bin/Modules" "$bin"/ShotCore.build/*.swift.o \
    Sources/ElementShot/Capture.swift Tests/Fixtures/Check.swift -o "$bin/FixtureCheck"
"$bin/FixtureCheck"
