#!/bin/bash
# Run against source without re-signing the user's Accessibility-approved app.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/cache
for suite in Checks Clipboard; do
    swiftc -target "$(uname -m)-apple-macosx14.0" -module-cache-path .build/cache Sources/Core.swift Sources/Mac.swift "Tests/$suite.swift" -o ".build/$suite"
    ".build/$suite"
done
