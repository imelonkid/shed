# shed

原生 macOS 26 菜单栏图标收纳与排序工具（`cn.melonkid.shed`）。

## 边界（强制）

Claude 在本项目里只做下面「负责」的事；越界的需求先停下来和用户确认，不要顺手改到别的项目里。

- **本项目负责**：macOS 桌面端应用源码（`Sources/`）、测试（`Tests/`）、应用图标与清单（`Resources/`、`Info.plist`）、本地构建与桌面打包发布脚本（`scripts/`）以及本仓库的 GitHub Actions 工作流（`.github/workflows/`）。
- **本项目不负责**：
  - 官网 Hero 宣传页（`shed.melonkid.cn`）：统一维护在 `imelonkid/melon-pages`（`site/shed.melonkid.cn/`），不放进本仓库。
  - 内网门户登记、反代配置与多云运维配置：统一维护在私有仓库 `melon-ops`（`portal/config.json` 等）。
  - 通用 CI / 发布可复用流水线：统一维护在 `imelonkid/melon-ci`。
- **与其他项目的关系**：
  - 构建发布调用 `imelonkid/melon-ci/.github/workflows/pr-check.yml@v2` 与 `desktop-release.yml@v2`。
  - 发布产物（DMG 与 `latest.json`）上传至 OSS `melon-download/shed/desktop/`，供 `melon-pages` 官网下载按钮与门户探测读取。

## 运行与测试

```bash
# 本地构建并签名（无本机证书时传 SIGN_IDENTITY=-）
bash scripts/build.sh

# 运行全量检查（macOS 会执行原生 P0 检查）
bash scripts/ci-test.sh
```

## 开发与运维约定

- **技术栈**：纯 Swift + SwiftUI + AppKit，面向 macOS 26 SDK（Apple Silicon），不引入 Electron 或第三方运行依赖。
- **版本号注入**：`Info.plist` 中的版本仅作开发默认；正式发布由 `scripts/package-desktop.sh` 在构建副本中注入 `CFBundleShortVersionString` 与 `CFBundleVersion`，不改源码。
- **发布一律走 tag**：由门户触发 `release-desktop.yml`（`tag-prefix: v`，`manifest: oss`，`runner: macos-26`，`sign: true`），不在本机手工上传 OSS 或发 Release。
- **密钥与证书不进仓库**：签名证书 `.p12`、公证 `.p8`、OSS AccessKey 仅存放于 GitHub `production` Secrets。
- **PR 规范**：PR 一律以 `main` 为目标，不开叠加 PR；PR 合并后分支即作废，后续改动切回 `main` 拉新分支。
