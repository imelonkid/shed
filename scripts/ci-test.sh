#!/usr/bin/env bash
# 项目基线 · 桌面应用 CI 检查入口（melon-ci pr-check 在 Linux 运行，本机 macOS 亦可直接运行）。
set -euo pipefail
cd "$(dirname "$0")/.."

echo "▸ 检查核心源码与资源存在"
for f in Info.plist Resources/AppIcon.icns Sources/IconCapture.h Sources/IconCapture.c Sources/ShedApp.swift Sources/ShedPanel.swift; do
    [[ -f "$f" ]] || { echo "✗ 缺少必需文件：$f" >&2; exit 1; }
done

echo "▸ 检查 Shell 脚本语法"
for sh in scripts/*.sh; do
    bash -n "$sh"
done

echo "▸ 校验 Info.plist 格式与关键字段"
python3 - <<'PY'
import plistlib
with open("Info.plist", "rb") as f:
    plist = plistlib.load(f)
assert plist.get("CFBundleIdentifier") == "cn.melonkid.shed", f"unexpected bundle id: {plist.get('CFBundleIdentifier')}"
assert plist.get("CFBundleExecutable") == "Shed", f"unexpected executable: {plist.get('CFBundleExecutable')}"
assert plist.get("LSMinimumSystemVersion") == "26.0", f"unexpected min macOS: {plist.get('LSMinimumSystemVersion')}"
print("✓ Info.plist 校验通过")
PY

if [[ "$(uname -s)" == "Darwin" ]]; then
    echo "▸ 运行 macOS 原生 P0 检查"
    bash scripts/test-p0.sh
else
    echo "▸ Linux CI 环境跳过 macOS 原生编译与运行（原生校验由 macOS tag 发布流水线执行）"
fi
