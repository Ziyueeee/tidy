#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/cache Tidy.app/Contents/MacOS
flags=(-target "$(uname -m)-apple-macosx14.0" -module-cache-path .build/cache)
swiftc "${flags[@]}" Sources/*.swift -o .build/Tidy
cp .build/Tidy .build/Tidy.new
mv -f .build/Tidy.new Tidy.app/Contents/MacOS/Tidy
cp Info.plist Tidy.app/Contents/
mkdir -p Tidy.app/Contents/Resources
cp Assets/Tidy.icns Assets/TidyTemplate.png Assets/TidyTemplate@2x.png Tidy.app/Contents/Resources/
codesign --force --sign "${SIGN_IDENTITY:--}" Tidy.app
codesign --verify --strict Tidy.app
if [[ ${1:-} == test ]]; then
    swiftc "${flags[@]}" Sources/Core.swift Sources/Mac.swift Tests/Checks.swift -o .build/Checks
    .build/Checks
    swiftc "${flags[@]}" Sources/{Core,Mac,HipoClient,ScreenContext,Memory}.swift Tests/MemoryChecks.swift -o .build/MemoryChecks
    .build/MemoryChecks
fi
