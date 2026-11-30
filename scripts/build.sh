#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

identity="${SIGN_IDENTITY:-Developer ID Application}"
keychain="${SIGNING_KEYCHAIN:-${SIGN_KEYCHAIN:-}}"
if [[ "$identity" == "-" ]]; then
    out="${BUILD_DIR:-$PWD/build/adhoc}"
else
    out="${BUILD_DIR:-$PWD/build/dev}"
fi
mkdir -p "$out"
stage=$(mktemp -d "$out/.shed-build.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Shed.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

sign_options=(--force --options runtime --sign "$identity")
if [[ "$identity" != "-" ]]; then
    sign_options+=(--timestamp)
fi
if [[ -n "$keychain" ]]; then
    sign_options+=(--keychain "$keychain")
fi

xcrun clang -mmacosx-version-min=26.0 -O2 -c Sources/IconCapture.c -o "$stage/IconCapture.o"
xcrun swiftc -import-objc-header Sources/IconCapture.h "$stage/IconCapture.o" -swift-version 5 \
    -target "$(uname -m)-apple-macosx26.0" -O -parse-as-library Sources/*.swift -o "$app/Contents/MacOS/Shed"
cp Info.plist "$app/Contents/Info.plist"
if [[ -n "${APP_VERSION:-}" ]]; then
    plutil -replace CFBundleShortVersionString -string "$APP_VERSION" "$app/Contents/Info.plist"
fi
if [[ -n "${APP_BUILD:-}" ]]; then
    plutil -replace CFBundleVersion -string "$APP_BUILD" "$app/Contents/Info.plist"
fi
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
codesign "${sign_options[@]}" "$app"
codesign --verify --strict "$app"

# Both directories live on the same filesystem. Swap only after verification
# so a failed build cannot replace the app to which the user granted access.
if [[ -e "$out/Shed.app" ]]; then
    /usr/bin/python3 - "$app" "$out/Shed.app" <<'PY'
import ctypes
import os
import sys

libc = ctypes.CDLL(None, use_errno=True)
RENAME_SWAP = 0x00000002
if libc.renamex_np(os.fsencode(sys.argv[1]), os.fsencode(sys.argv[2]), RENAME_SWAP):
    error = ctypes.get_errno()
    raise OSError(error, os.strerror(error))
PY
else
    mv "$app" "$out/Shed.app"
fi
echo "$out/Shed.app"
