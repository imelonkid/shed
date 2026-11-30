import AppKit
import ServiceManagement
import SwiftUI

struct ShedPanel: View {
    @ObservedObject var model: PanelModel
    let fitWindow: (CGSize) -> Void
    let quit: () -> Void
    @State private var showBusySpinner = false
    private let muted = Color(white: 0.68)
    private let cornerRadius: CGFloat = 17

    var body: some View {
        let hidden = model.group(.hidden)
        let shown = model.group(.shown)
        let fixed = model.group(.fixed)
        let limit = min(6, max(2, model.iconsPerRow))
        let columnWidth = CGFloat(limit) * 40
        let dividerWidth: CGFloat = 12
        let fixedDividerHeight: CGFloat = 13
        let gridWidth = columnWidth + dividerWidth + columnWidth
        VStack(alignment: .leading, spacing: 0) {
            if model.settings {
                settings
            } else {
                boardHeader
                let hiddenRows = max(1, (hidden.count + limit - 1) / limit)
                let shownRows = max(1, (shown.count + limit - 1) / limit)
                let fixedRows = fixed.isEmpty ? 0 : (fixed.count + limit - 1) / limit
                let leftHeight = CGFloat(hiddenRows) * IconGrid.rowHeight
                let fixedHeight = CGFloat(fixedRows) * IconGrid.rowHeight
                let fixedSectionHeight = fixed.isEmpty ? 0 : fixedDividerHeight + fixedHeight
                let rightHeight = CGFloat(shownRows) * IconGrid.rowHeight + fixedSectionHeight
                let height = max(leftHeight, rightHeight)
                let shownAreaHeight = max(CGFloat(shownRows) * IconGrid.rowHeight, height - fixedSectionHeight)
                let maxScrollHeight = 5 * IconGrid.rowHeight + (fixed.isEmpty ? 0 : fixedDividerHeight)
                VStack(spacing: 0) {
                    ScrollView(.vertical) {
                        HStack(alignment: .top, spacing: 0) {
                            IconGrid(items: hidden, section: .hidden, columns: limit, model: model)
                                .frame(width: columnWidth, height: height)
                                .accessibilityLabel("隐藏图标")
                            Path { path in
                                path.move(to: CGPoint(x: dividerWidth / 2, y: 0))
                                path.addLine(to: CGPoint(x: dividerWidth / 2, y: height))
                            }
                            .stroke(.white.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                            .frame(width: dividerWidth, height: height)
                            .allowsHitTesting(false)
                            VStack(spacing: 0) {
                                IconGrid(items: shown, section: .shown, columns: limit, model: model)
                                    .frame(width: columnWidth, height: shownAreaHeight)
                                    .accessibilityLabel("常驻图标")
                                if !fixed.isEmpty {
                                    Rectangle()
                                        .fill(.white.opacity(0.14))
                                        .frame(height: 1)
                                        .padding(.horizontal, 6)
                                        .frame(height: fixedDividerHeight)
                                        .allowsHitTesting(false)
                                    IconGrid(items: fixed, section: .fixed, columns: limit, model: model)
                                        .frame(width: columnWidth, height: fixedHeight)
                                        .accessibilityLabel("不可移动图标")
                                }
                            }
                            .frame(width: columnWidth, height: height, alignment: .top)
                        }.frame(height: height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: min(height, maxScrollHeight))
                    HStack(spacing: dividerWidth) {
                        HStack { Text("隐藏"); Spacer(); Text("Hidden") }.frame(width: columnWidth)
                        HStack { Text("Shown"); Spacer(); Text("常驻") }.frame(width: columnWidth)
                    }
                    .font(.caption).foregroundStyle(muted).padding(.vertical, 8)
                }
                .frame(width: gridWidth)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                boardControls(columns: limit)
            }
            if !model.message.isEmpty {
                HStack(alignment: .top) {
                    Text(model.message).font(.caption).foregroundStyle(.orange)
                    Spacer()
                    Button { model.message = "" } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("关闭提示")
                }.padding(.top, 6)
            }
            if model.pendingReturn { Button("使用完毕，归位") { model.finishUse() }.padding(.top, 6) }
        }
        .buttonStyle(.plain)
        .padding(18)
        .frame(width: model.settings ? 424 : max(260, gridWidth + 36), height: model.settings ? 492 : nil)
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { fitWindow($0) }
        .foregroundStyle(Color(white: 0.91))
        .background {
            Color.clear
                .glassEffect(.clear, in: .rect(cornerRadius: cornerRadius))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius).fill(.black.opacity(0.72)))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .environment(\.colorScheme, .dark)
        .task(id: model.busy) {
            if model.busy {
                try? await Task.sleep(for: .milliseconds(250))
                if !Task.isCancelled && model.busy { showBusySpinner = true }
            } else {
                showBusySpinner = false
            }
        }
    }

    @ViewBuilder private var boardHeader: some View {
        HStack {
            Text(model.deleteMode ? "点选要移除的图标" : "拖动以排序")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(muted)
            Spacer()
            if showBusySpinner { ProgressView().controlSize(.small) }
            RemoveTarget(model: model).frame(width: 28, height: 26)
        }
        if !model.accessible || !model.capture {
            Button("在设置中查看权限") { model.settings = true }.font(.caption).foregroundStyle(.orange)
        } else if model.unreadable > 0 {
            Text("有 \(model.unreadable) 个项目暂未读取菜单栏图标")
                .font(.caption).foregroundStyle(muted)
        }
    }

    @ViewBuilder private func boardControls(columns: Int) -> some View {
        Divider()
        HStack {
            Text("每行图标数")
            Spacer()
            Stepper(value: $model.iconsPerRow, in: 2...6) { Text("\(columns)").monospacedDigit() }
                .fixedSize().accessibilityLabel("每行图标数")
        }.frame(height: 45)
        Divider()
        Toggle(isOn: $model.autoCollapse) { HStack { Text("10 秒后自动收起"); Spacer() } }.toggleStyle(.switch).controlSize(.small).padding(.top, 12)
        Toggle(isOn: Binding(get: {
            model.loginStatus == .enabled || model.loginStatus == .requiresApproval
        }, set: model.setLogin)) { HStack { Text("登录时启动"); Spacer() } }.toggleStyle(.switch).controlSize(.small).padding(.top, 8)
        if model.loginStatus == .requiresApproval {
            Button("在系统设置中允许登录启动") { SMAppService.openSystemSettingsLoginItems() }.font(.caption)
        }
        HStack {
            Spacer()
            Button { model.settings = true; model.deleteMode = false } label: { Image(systemName: "gearshape") }
                .accessibilityLabel("设置").help("设置")
        }.padding(.top, 8)
    }

    @ViewBuilder private var settings: some View {
        HStack {
            Button { model.settings = false } label: { Image(systemName: "chevron.left") }.accessibilityLabel("返回面板")
            Text("设置").font(.headline)
            Spacer()
        }.padding(.bottom, 16)
        setting("辅助功能", enabled: model.accessible, action: model.requestAccess)
        setting("屏幕读取", enabled: model.capture, action: model.requestCapture)
        Divider().padding(.vertical, 12)
        Text("已从面板移除").font(.headline)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if model.removedEntries.isEmpty { Text("暂无移除的图标").foregroundStyle(muted) }
                ForEach(model.removedEntries.sorted(by: { ($0.value, $0.key) < ($1.value, $1.key) }), id: \.key) { entry in
                    HStack {
                        Text(entry.value).lineLimit(1)
                        Spacer()
                        Button("恢复") { model.restoreIcon(entry.key) }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        }
        Divider().padding(.vertical, 12)
        HStack {
            Button("刷新图标") { model.refreshIcons() }
            Spacer()
            Button("退出 Shed", action: quit)
        }.disabled(model.busy)
    }

    private func setting(_ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Text(title)
            Spacer()
            if enabled { Text("已授权").foregroundStyle(muted) }
            else { Button("授权", action: action).accessibilityLabel("授权" + title) }
        }.padding(.vertical, 6)
    }
}
