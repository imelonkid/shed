# Shed 菜单栏管理可行性调研

**结论**　建议进入原型验证。Ice 已有竖线分区、收起图标、面板展示、拖动和唤起原菜单的实现。走同类路线时，「辅助功能」和「屏幕与系统音频录制」均可由用户在系统设置中授予。最大的产品风险是顶部极度拥挤时，面板可以显示目标，但原图标可能没有合适的位置接受点击。

本次以 [Shed 产品方案](产品方案.md) 为对照，重点检查 Ice 的 macOS 26 预发布版本 `0.11.13-dev.2`（提交 `da2dd23`），并核对 Apple 的权限与分发文档。本机为 macOS 26.7.3。本次证据来自源码、版本说明和官方文档，Shed 的授权与交互仍待实机验证。[Ice 版本说明](https://github.com/jordanbaird/Ice/releases/tag/0.11.13-dev.2)

## 产品能力对照

| Shed 需求 | Ice 的实现及对 Shed 的含义 |
| --- | --- |
| 竖线分区、收起一侧 | Ice 在菜单栏创建自己的控制项。收起时扩大控制项的占位宽度，让左侧项目退出可见区域。Shed 可以采纳这一思路，并将入口保留在常驻侧。首次启动时分隔项的位置会直接影响既有布局，需要验收。[控制项源码](https://github.com/jordanbaird/Ice/blob/0.11.13-dev.2/Ice/MenuBar/ControlItem/ControlItem.swift) |
| 找到已被挤出的图标 | Ice 枚举当前桌面空间的菜单栏项目，查询范围包含屏幕外的项目。对于系统仍保留窗口、能够识别的状态项，这给出了发现路径。首次启动前已溢出、多显示器切换、同一应用多个图标需要分别测试。[项目枚举](https://github.com/jordanbaird/Ice/blob/0.11.13-dev.2/Ice/MenuBar/MenuBarItems/MenuBarItemManager.swift#L330-L385) |
| 在面板显示原图标 | Ice 按窗口读取图像并缓存，可保留图标所表达的状态。拒绝屏幕录制时，Ice Bar 显示授权提示。启用系统自动隐藏菜单栏时，该版本也明确提示无法在 Ice Bar 显示项目。[图像缓存](https://github.com/jordanbaird/Ice/blob/0.11.13-dev.2/Ice/MenuBar/MenuBarItems/MenuBarItemImageCache.swift) · [面板显示条件](https://github.com/jordanbaird/Ice/blob/0.11.13-dev.2/Ice/MenuBar/IceBar/IceBar.swift#L345-L372) |
| 拖动排序和跨区 | Ice 的整理界面会移动真实状态项。系统项有例外，该版本在 macOS 26 将时钟、控制中心列为不可移动项，将部分音视频和屏幕捕捉指示项列为不可隐藏项。Shed 应按实际能力提供拖放。[拖放处理](https://github.com/jordanbaird/Ice/blob/0.11.13-dev.2/Ice/MenuBar/LayoutBar/LayoutBarPaddingView.swift) · [系统项限制](https://github.com/jordanbaird/Ice/blob/0.11.13-dev.2/Ice/MenuBar/MenuBarItems/MenuBarItemTag.swift#L77-L109) |
| 从面板打开原菜单或执行动作 | Ice 记录图标原位置，根据应用菜单、刘海和图标宽度寻找目标位置，临时移入并点击真实状态项，再尝试归位。若找不到合适的目标位置，会直接提示空间不足。因此应分别验收「所有图标不能同时放下」和「单个目标也无法临时移入」。[临时显示与归位](https://github.com/jordanbaird/Ice/blob/0.11.13-dev.2/Ice/MenuBar/MenuBarItems/MenuBarItemManager.swift#L1316-L1455) |
| 自动收起、重启恢复和退出 | 面板关闭和真实图标归位是两件事。Ice 对暂时移出的项目保存返回位置，并检查原菜单是否仍在使用。第三方应用重启后能否重新识别、组内顺序能否恢复，以及退出 Shed 后是否解除收起，仍是 Shed 的独立验收项。[归位判断](https://github.com/jordanbaird/Ice/blob/0.11.13-dev.2/Ice/MenuBar/MenuBarItems/MenuBarItemManager.swift#L1395-L1455) |

双栏网格、每行数量与面板的 10 秒计时都在 Shed 自己的窗口内实现。登录启动可以使用系统的 `SMAppService.mainApp`，由用户选择开启，与读取和操作第三方图标的授权分开。[Apple 登录项 API](https://developer.apple.com/documentation/servicemanagement/smappservice/mainapp)

## 用户如何授权

| 系统设置 → 隐私与安全性 | 用途与拒绝后的行为 |
| --- | --- |
| 辅助功能 | Ice 将其列为必需权限，用于获取菜单栏信息和整理项目。App 可以触发系统提示，用户为 Shed 打开开关。建议缺少此权限时仍可打开 Shed 的说明与设置，暂停第三方图标整理和点击。[Ice 权限声明](https://github.com/jordanbaird/Ice/blob/0.11.13-dev.2/Ice/Permissions/Permission.swift) · [Apple 授权说明](https://support.apple.com/guide/mac-help/allow-accessibility-apps-to-access-your-mac-mh43185/mac) |
| 屏幕与系统音频录制 | 同类实现需要屏幕读取权限，才能显示第三方状态项的真实图像。Ice 将其设为整体可选，但图标面板依赖它。用户可以在同一设置页授予或撤回。Shed 的功能只需要图标画面，无需采集音频。建议在首次打开图标面板时说明用途并请求授权。[Ice 屏幕权限请求](https://github.com/jordanbaird/Ice/blob/0.11.13-dev.2/Ice/Utilities/ScreenCapture.swift) · [Apple 授权说明](https://support.apple.com/guide/mac-help/control-access-screen-system-audio-recording-mchld6aa7d23/mac) |

这两项均有面向普通第三方 App 的用户授权流程。Ice 的主应用在该版本关闭 App Sandbox、启用 Hardened Runtime，签名设置中没有为这两项指定专用 entitlement。给 Shed 签名或公证之后，用户仍需为 Shed 本身授权。[Ice 构建配置](https://github.com/jordanbaird/Ice/blob/0.11.13-dev.2/Ice.xcodeproj/project.pbxproj#L412-L460)

## 分发与版本维护

Ice 用未公开的 WindowServer 接口枚举菜单栏窗口，包括 `CGSGetProcessMenuBarWindowList`。用户授权解决的是本机访问许可，无法使这些接口成为公开、稳定的 SDK。Mac App Store 要求适当沙盒化并使用公开 API，因此不能按 Ice 的现有实现规划商店上架。若接受官网分发，可按 Developer ID 签名、公证、DMG 下载规划；Shed 的实际构建和公证结果需要单独验证。[Ice 窗口枚举](https://github.com/jordanbaird/Ice/blob/0.11.13-dev.2/Shared/Bridging/Bridging.swift#L340-L359) · [Apple 审核规则 2.4.5、2.5.1](https://developer.apple.com/app-store/review/guidelines/) · [Apple 分发说明](https://developer.apple.com/macos/distribution/)

## 建议的原型验收

1. 在 macOS 26.7.3 上用独立签名身份的 Shed 测试应用，分别验证拒绝辅助功能、仅授予辅助功能、两项全部授予及撤回屏幕权限后的实际行为。
2. 在启动 Shed 前先让一个第三方图标自然溢出，检查能否找到并识别。另选一个用户主动收起的图标作对照，覆盖菜单型和直接动作型两种行为。
3. 制造两种拥挤程度。全部放不下、单个仍可移入时，应能完成取用和归位；目标也无法移入时，确认实际限制，记录能否提供有效操作或明确提示。此结果决定产品方案能否保留无条件取用的承诺。
4. 保持第三方原菜单打开超过 10 秒，检查是否被提前收起；随后关闭菜单、重启第三方应用、重启及退出 Shed，核对归属与顺序。在自动隐藏菜单栏、刘海屏和外接屏上复查入口可达性。

## 2026-11-27 · 哪些功能适合 Shed

本次核对的是原作者 jordanbaird 的 Ice。官方发布页列出正式版 0.11.12 和面向 macOS Tahoe 的预发布版 0.11.13-dev.2。以下能力依据官方功能清单和演示整理，优先级是对 Shed 后续开发的建议。[正式版](https://github.com/jordanbaird/Ice/releases/tag/0.11.12) · [Tahoe 预发布版](https://github.com/jordanbaird/Ice/releases/tag/0.11.13-dev.2) · [官方功能清单](https://github.com/jordanbaird/Ice#featuresroadmap)

| 建议顺序 | Ice 已有能力 | 在 Shed 中的用法与验收 |
| --- | --- | --- |
| P1 首选 | 搜索菜单栏项目、用快捷键调出搜索 | 在现有面板按应用名或菜单项名称查找。允许自定义全局快捷键打开面板并聚焦搜索；方向键选择，回车取用，Esc 清除筛选。搜索结果复用点击和归位逻辑。图标被挤出或外观相似时仍能找到。 |
| P1 | 在独立的 Ice Bar 中取用隐藏项、自动重新隐藏 | Shed 已有双栏面板和 10 秒空闲收起。优先补齐原菜单的使用周期：隐藏图标打开原菜单后停留超过 10 秒，选中命令或取消后再归位；在刘海屏、外接屏和菜单栏自动隐藏时分别验证。 |
| P2 | 悬停、点击菜单栏空白处或滚动以显示隐藏项 | 先尝试可选的「悬停 Shed 入口打开面板」。默认关闭，设置短延迟；鼠标经过入口不误开，从入口移入面板时保持打开。观察实际使用后再决定其他触发方式。 |

搜索和快捷键能减少从打开面板到找到目标的步骤；原菜单的交互验收决定找到以后能否用完。两项都可以沿用主面板和设置页。[Ice 功能与快捷键](https://github.com/jordanbaird/Ice#featuresroadmap) · [Ice 搜索与独立栏演示](https://icemenubar.app/)

建议暂缓 Ice 的「始终隐藏」第三分区和整条菜单栏的外观定制。Shed 已支持把低频项目从面板移除后在设置中恢复；新增分区需要先找到这套操作覆盖不到的用例。布局配置文件、任意项目分组和条件触发在 Ice 官方路线图仍为未勾选项。[Ice 路线图](https://github.com/jordanbaird/Ice#featuresroadmap)
