#!/usr/bin/env bash
# Shed 桌面应用打包钩子（项目基线 · 桌面应用，技术选型例外：原生 Swift + AppKit，macOS 26 SDK）
# 由 scripts/release-desktop.sh build 在 tag 内容里调用：
#   scripts/package-desktop.sh <版本号 X.Y.Z> <tag vX.Y.Z> <输出目录>
set -euo pipefail
VER="${1:?版本号}"
TAG="${2:?tag}"
OUT="${3:?输出目录}"
cd "$(dirname "$0")/.."
mkdir -p "$OUT"

echo "▸ 运行原生 P0 校验"
bash scripts/test-p0.sh

echo "▸ 构建并签名 Shed.app（版本 ${VER} / ${TAG}）"
BUILD_DIR="$OUT" \
APP_VERSION="$VER" \
APP_BUILD="$TAG" \
SIGN_IDENTITY="${SIGN_IDENTITY:--}" \
SIGNING_KEYCHAIN="${SIGNING_KEYCHAIN:-${SIGN_KEYCHAIN:-}}" \
bash scripts/build.sh

app="$OUT/Shed.app"
[[ -d "$app" ]] || { echo "✗ 未生成 $app" >&2; exit 1; }
codesign --verify --strict "$app"

got_ver="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
got_build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")"
[[ "$got_ver" == "$VER" && "$got_build" == "$TAG" ]] || {
    echo "✗ Info.plist 版本注入不符：实际 ${got_ver} (${got_build})，预期 ${VER} (${TAG})" >&2
    exit 1
}
echo "✓ 已产出 ${app}（${got_ver} / ${got_build}）"
