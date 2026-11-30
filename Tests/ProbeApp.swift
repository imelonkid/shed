import AppKit
import os

/// A separate, disposable status-item owner for P0 acceptance. Its menu and
/// direct action have no side effects outside this process.
@main @MainActor
final class ProbeApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItems = [NSStatusItem]()
    private var openedAt: TimeInterval?
    private var clicks = 0
    private var selections = 0
    private var resultWindow: NSWindow?
    private let resultLabel = NSTextField(labelWithString: "原生菜单命令已执行 0 次")
    private let log = Logger(subsystem: "cn.melonkid.shed.probe", category: "actions")

    static func main() {
        let delegate = ProbeApp()
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let actions = NSMenu()
        actions.delegate = self
        let command = actions.addItem(withTitle: "记录一次菜单选择", action: #selector(recordSelection), keyEquivalent: "")
        command.target = self
        actions.addItem(.separator())
        actions.addItem(withTitle: "退出测试应用", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        let menuItem = item("Probe Menu", name: "Shed 测试菜单")
        menuItem.menu = actions

        let counter = item("Probe 0", name: "Shed 测试计数")
        counter.button?.target = self
        counter.button?.action = #selector(count)
        if CommandLine.arguments.contains("--results") {
            let window = NSWindow(contentRect: CGRect(x: 40, y: 70, width: 260, height: 62),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "ShedProbe 验收结果"
            window.isReleasedWhenClosed = false
            resultLabel.frame = CGRect(x: 16, y: 18, width: 230, height: 24)
            window.contentView?.addSubview(resultLabel)
            resultWindow = window
            window.orderFront(nil)
        }
    }

    private func item(_ title: String, name: String) -> NSStatusItem {
        let compact = CommandLine.arguments.contains("--compact")
        let item = NSStatusBar.system.statusItem(withLength: compact ? 24 : NSStatusItem.variableLength)
        item.behavior = .removalAllowed
        item.isVisible = true
        item.autosaveName = name
        if compact {
            item.button?.image = NSImage(systemSymbolName: title.contains("Menu") ? "star.circle" : "bolt.circle",
                                         accessibilityDescription: name)
        } else {
            item.button?.title = title
        }
        item.button?.setAccessibilityLabel(name)
        statusItems.append(item)
        return item
    }

    func menuWillOpen(_ menu: NSMenu) {
        openedAt = ProcessInfo.processInfo.systemUptime
        log.notice("Native menu opened")
    }

    func menuDidClose(_ menu: NSMenu) {
        if let openedAt {
            let seconds = ProcessInfo.processInfo.systemUptime - openedAt
            log.notice("Native menu closed after \(seconds, privacy: .public) seconds")
        }
        openedAt = nil
    }

    @objc private func recordSelection() {
        selections += 1
        resultLabel.stringValue = "原生菜单命令已执行 \(selections) 次"
        log.notice("Menu command selected: \(self.selections)")
    }
    @objc private func count() {
        clicks += 1
        statusItems[1].button?.title = "Probe \(clicks)"
        log.notice("Direct action count: \(self.clicks)")
    }
}
