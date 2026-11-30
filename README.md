# Shed

把 macOS 菜单栏，留给常用。

Shed 是一款原生 macOS 26 菜单栏收纳工具：常用图标留在顶部，其余收进 Shed 浮动面板，拖过虚线即刻分组，需要时点开原来的菜单，用完自动归位。

## 主要特性

- **顶部无竖线干扰**：只保留常驻图标与 Shed 胶囊入口，不在菜单栏状态项中插入突兀的短竖线占位符。
- **跨线拖拽，连续顺滑**：拖过面板中线（甚至拖出面板外）即可自动排入目标侧末尾，支持连续整理多个图标。
- **隐藏锁位，随时取用**：已隐藏的图标不会被动挤回可见区；需要时在面板里单击即可唤起原菜单，用完自动归位。
- **后台预热，原生轻量**：纯 Swift 与 AppKit 打造，不占 Dock 空间，启动即静默缓存真实菜单栏图标。

## 系统要求

- macOS 26 (Tahoe) 及以上
- Apple Silicon (arm64)
- 首次运行需在「系统设置 → 隐私与安全性」中授予「辅助功能」与「屏幕录制与系统音频录制」权限

## 下载

- 官网主页：[shed.melonkid.cn](https://shed.melonkid.cn/)
- 历史版本：[GitHub Releases](https://github.com/imelonkid/shed/releases)

## 本地构建与测试

```bash
# 本地构建（默认使用本机 Developer ID Application；无证书时可传 SIGN_IDENTITY=- 做 ad-hoc 签名）
bash scripts/build.sh

# 运行 P0 校验测试
bash scripts/test-p0.sh
```
