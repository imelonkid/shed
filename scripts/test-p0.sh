#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
target="$(uname -m)-apple-macosx26.0"
xcrun clang -mmacosx-version-min=26.0 -c Sources/IconCapture.c -o build/P0CheckCapture.o
xcrun swiftc -parse-as-library -swift-version 5 -target "$target" -import-objc-header Sources/IconCapture.h \
    build/P0CheckCapture.o Sources/MenuItems.swift Sources/IconCache.swift Sources/MenuControl.swift Sources/PanelModel.swift \
    Sources/IconGrid.swift Sources/ShedPanel.swift Tests/P0Checks.swift -o build/P0Checks
build/P0Checks

if [[ "${1:-}" == "--probe" ]]; then
    app="$PWD/build/ShedProbe.app"
    mkdir -p "$app/Contents/MacOS"
    xcrun swiftc -parse-as-library -swift-version 5 -target "$target" Tests/ProbeApp.swift -o "$app/Contents/MacOS/ShedProbe"
    cp Info.plist "$app/Contents/Info.plist"
    for key in CFBundleName CFBundleExecutable; do
        plutil -replace "$key" -string ShedProbe "$app/Contents/Info.plist"
    done
    plutil -replace CFBundleIdentifier -string cn.melonkid.shed.probe "$app/Contents/Info.plist"
    codesign --force --sign - "$app"
    shift
    open "$app" --args "$@"
fi
