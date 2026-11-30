import AppKit
import SwiftUI
import os

final class MenuPanel: NSPanel {
    var lastActivity = Date()
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .scrollWheel, .keyDown:
            lastActivity = Date()
        default: break
        }
        super.sendEvent(event)
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}

@main @MainActor
final class ShedApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var controls: MenuControl!
    private var model: PanelModel!
    private var panelAnchor: (x: CGFloat, screen: NSScreen)?
    private let panel = MenuPanel(contentRect: CGRect(x: 0, y: 0, width: 424, height: 492),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private var timer: Timer?
    private var workspaceObservers = [NSObjectProtocol]()
    private var backgroundSyncTask: Task<Void, Never>?
    private var readyToQuit = false

    static func main() {
        let app = NSApplication.shared
        let delegate = ShedApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        controls = MenuControl()
        model = PanelModel(controls: controls)
        model.scheduleResumeGrouping()
        Logger(subsystem: "cn.melonkid.shed", category: "startup").notice("Permissions: accessibility=\(self.model.accessible), screen=\(self.model.capture)")
        controls.entry.button?.target = self
        controls.entry.button?.action = #selector(toggle)
        model.closePanel = { [weak self] in self?.panel.orderOut(nil) }
        panel.title = "Shed"
        panel.isMovable = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.acceptsMouseMovedEvents = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        let host = NSHostingController(rootView: ShedPanel(model: model, fitWindow: { [weak self] size in
            self?.fitPanel(size)
        }, quit: { NSApp.terminate(nil) }))
        host.sizingOptions = []
        panel.contentViewController = host
        panel.contentView?.layoutSubtreeIfNeeded()
        model.startBackgroundPreload { [weak self] in
            self?.panel.contentView?.layoutSubtreeIfNeeded()
        }
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let token = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.scheduleBackgroundSync()
                }
            }
            workspaceObservers.append(token)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let before = (self.model.accessible, self.model.capture)
                self.model.permissions()
                if before != (self.model.accessible, self.model.capture) {
                    self.model.refresh { [weak self] in
                        self?.panel.contentView?.layoutSubtreeIfNeeded()
                    }
                }
                guard self.panel.isVisible else { return }
                if self.model.autoCollapse && !self.model.settings && !self.model.busy && !self.model.pendingReturn &&
                    !self.model.dragging && NSEvent.pressedMouseButtons == 0 &&
                    Date().timeIntervalSince(self.panel.lastActivity) >= 10 {
                    self.panel.orderOut(nil)
                }
            }
        }
    }

    private func scheduleBackgroundSync() {
        backgroundSyncTask?.cancel()
        backgroundSyncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled, let self, !self.panel.isVisible,
                  !self.model.busy, !self.model.pendingReturn else { return }
            self.model.refresh { [weak self] in
                self?.panel.contentView?.layoutSubtreeIfNeeded()
            }
        }
    }

    @objc private func toggle() {
        if panel.isVisible { panel.orderOut(nil) } else { showPanel(fromMenuBar: true) }
    }

    private func showPanel(fromMenuBar: Bool = false) {
        guard let button = controls.entry.button else { return }
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() {
            model.frontPID = front.processIdentifier
        }
        model.settings = false
        model.deleteMode = false
        panel.lastActivity = Date()
        model.updateLoginStatus()
        let cursor = NSEvent.mouseLocation
        let pointerScreen = NSScreen.screens.first { $0.frame.contains(cursor) }
        var target = pointerScreen
        if !fromMenuBar {
            let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, 0) as? [[String: Any]] ?? []
            let bars = rows.compactMap { info -> CGRect? in
                guard info[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.mainMenuWindow)),
                      info[kCGWindowName as String] as? String == "Menubar",
                      let bounds = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
                return CGRect(dictionaryRepresentation: bounds)
            }
            let visibleScreens = NSScreen.screens.filter { screen in
                guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return false }
                let frame = CGDisplayBounds(id)
                return bars.contains { frame.contains(CGPoint(x: $0.midX, y: $0.midY)) }
            }
            target = visibleScreens.first { $0 == pointerScreen } ?? visibleScreens.first ?? pointerScreen
        }
        guard let screen = target ?? NSScreen.main else { return }
        controls.preferredDisplay = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        let area = screen.visibleFrame
        let anchor = button.window?.frame.midX ?? cursor.x
        let x = area.minX...area.maxX ~= anchor ? anchor : area.maxX
        panelAnchor = (x, screen)
        panel.contentView?.layoutSubtreeIfNeeded()
        if let fitting = panel.contentViewController?.view.fittingSize,
           fitting.width > 0, fitting.height > 0 {
            fitPanel(fitting)
        } else {
            fitPanel(panel.frame.size)
        }
        panel.makeKeyAndOrderFront(nil)
        model.refresh()
    }

    private func fitPanel(_ size: CGSize) {
        guard let anchor = panelAnchor else {
            panel.setContentSize(size)
            return
        }
        let area = anchor.screen.visibleFrame
        let left = min(max(anchor.x - size.width / 2, area.minX), area.maxX - size.width)
        let frame = NSRect(x: left, y: area.maxY - 3 - size.height, width: size.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    func windowDidResignKey(_ notification: Notification) {
        if !model.dragging { panel.orderOut(nil) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !panel.isVisible { showPanel() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if readyToQuit { return .terminateNow }
        guard !model.busy else { return .terminateCancel }
        Task {
            do {
                try await model.prepareToQuit()
                readyToQuit = true
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                controls.setCollapsed(false)
                model.message = error.localizedDescription
                sender.reply(toApplicationShouldTerminate: false)
                showPanel()
            }
        }
        return .terminateLater
    }
}
