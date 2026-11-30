# Shed 维护与发布说明

本项目按 `melon-ops` 多云运维规范（项目基线 `v6` · 独立桌面应用）接入，通过 GitHub Actions + 阿里云 OSS 分发签名公证后的 macOS DMG 安装包。

## 技术选型例外

- **默认基线**：桌面端默认 Electron + Vue 3。
- **本项目例外**：使用纯原生 **Swift + SwiftUI + AppKit** 与 **macOS 26 SDK**（`runner: macos-26`）。
- **原因**：Shed 需要直接调用 macOS 26 的 `CGWindowList`、`AXUIElement`、`NSStatusItem` 与液态玻璃面板，且要求零 Dock 占用与极低内存开销；Electron 无法满足系统级菜单栏交互与原生外观要求。

## GitHub `production` 环境配置

通过 `project-init/scripts/github-apply.sh imelonkid/shed --kind desktop` 统一应用仓库基线（合并方式、`main` 分支保护、`production` 环境仅允许 `main`）。

- **Variables（非机密）**：
  - `OSS_BUCKET`：`melon-download`
  - `OSS_ENDPOINT`：`oss-cn-beijing.aliyuncs.com`
- **Secrets（由凭据持有人本机写入，不进仓库）**：
  - `OSS_ACCESS_KEY_ID`、`OSS_ACCESS_KEY_SECRET`（仅限 `melon-download/shed/desktop/*` 写权限的子账号）
  - `MACOS_CERT_P12_BASE64`、`MACOS_CERT_P12_PASSWORD`（Developer ID Application 证书与私钥）
  - `NOTARY_KEY_P8_BASE64`、`NOTARY_KEY_ID`、`NOTARY_ISSUER_ID`（Apple 公证 API 密钥）

## 发布与回滚

- 日常 PR 与 `main` 推送走 `.github/workflows/ci.yml`（Linux 基础检查、密钥扫描、运维规范）。
- 正式发版统一从内网门户发起（兜底：GitHub Actions → `发布` → 选 `patch` / `minor` / `major`），调用 `imelonkid/melon-ci/.github/workflows/desktop-release.yml@v2`（`tag-prefix: v`、`manifest: oss`、`runner: macos-26`、`sign: true`）。
- 版本号在构建时通过 `scripts/package-desktop.sh` 注入 `Info.plist`（`CFBundleShortVersionString` = `X.Y.Z`，`CFBundleVersion` = `vX.Y.Z`），不改源码。
- 发布窗口为 `08:00–23:00`；窗口外需勾选紧急变更并在 24 小时内补复盘。
- 桌面客户端安装后无法远程回滚；若新版出现问题，修复后发新的 `patch` 版本覆盖 `latest.json`。

## 上线准入检查

- [x] GitHub 仓库托管与 `main` 分支保护就位
- [x] `CLAUDE.md`（含边界节）、`.melon-baseline`、`.gitignore` 就位
- [x] `ci.yml`、`release-desktop.yml`、`ci-test.sh`、`package-desktop.sh`、`release-desktop.sh`、`lib-release.sh` 就位
- [ ] 阿里云 RAM 写入策略与 Bucket 匿名读策略配置并实测通过
- [ ] `production` 环境 7 项 Secret 写入并通过检查
- [ ] 门户 Token 授权 `imelonkid/shed` 并合并运维登记 PR
- [ ] 首次发版与 `verify.py delivery` 端到端验收通过
