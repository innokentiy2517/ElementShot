#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# != 3 ]]; then
    echo "Usage: $0 primary|secondary forward|reverse ISOLATED_POSTMAN_PID" >&2
    exit 2
fi
mkdir -p .build/drag
if [[ ! -x .build/drag/DragCheck || Tests/Postman/DragCheck.swift -nt .build/drag/DragCheck ]]; then
    xcrun swiftc -O -module-cache-path "$PWD/.build/postman-check/ModuleCache" \
      -parse-as-library -target "$(uname -m)-apple-macosx26.0" Tests/Postman/DragCheck.swift -o .build/drag/DragCheck
fi
exec .build/drag/DragCheck "$@"
