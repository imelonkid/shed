import AppKit
import ApplicationServices
import ScreenCaptureKit
import SwiftUI
import ServiceManagement
import os

enum PanelSection: String {
    case hidden = "隐藏"
    case shown = "常驻"
    case fixed = "不可移动"
}

@MainActor
final class PanelModel: ObservableObject {
    @Published var items = [BarItem]()
    @Published var images = [CGWindowID: NSImage]()
    @Published var hidden = Set<CGWindowID>()
    @Published var hiddenOrder = [CGWindowID]()
    @Published var overflow = Set<CGWindowID>()
    @Published var accessible = AXIsProcessTrusted()
    @Published var capture = CGPreflightScreenCaptureAccess()
    @Published var busy = false
    @Published var message = ""
    @Published var unreadable = 0
    @Published var pendingReturn = false
    @Published var settings = false
    @Published var deleteMode = false
    @Published var dragging = false
    @Published var loginStatus = SMAppService.mainApp.status
    @Published var iconsPerRow = UserDefaults.standard.object(forKey: "iconsPerRow") as? Int ?? 4 {
        didSet { UserDefaults.standard.set(iconsPerRow, forKey: "iconsPerRow") }
    }
    @Published var autoCollapse = UserDefaults.standard.bool(forKey: "autoCollapse") {
        didSet { UserDefaults.standard.set(autoCollapse, forKey: "autoCollapse") }
    }
    @Published private(set) var removed = UserDefaults.standard.dictionary(forKey: "removedIcons") as? [String: String] ?? [:]
    @Published private var sessionRemoved = [CGWindowID: String]()

    func updateLoginStatus() { loginStatus = SMAppService.mainApp.status }

    func setLogin(_ value: Bool) {
        do {
            if value { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { message = error.localizedDescription }
        updateLoginStatus()
    }

    private func removalKey(_ item: BarItem) -> String? {
        guard let bundle = item.source?.bundle, !bundle.isEmpty else { return nil }
        let name = item.window.title.isEmpty ? item.name : item.window.title
        guard !items.contains(where: { other in
            other.id != item.id && other.source?.bundle == bundle &&
                (other.window.title.isEmpty ? other.name : other.window.title) == name
        }) else { return nil }
        return bundle + "/" + name
    }

    func group(_ target: PanelSection) -> [BarItem] {
        var group = items.filter { item in
            let section: PanelSection = item.isFixed ? .fixed : (hidden.contains(item.id) ? .hidden : .shown)
            return section == target && sessionRemoved[item.id] == nil &&
                removalKey(item).flatMap { removed[$0] } == nil
        }
        if target == .hidden, !hiddenOrder.isEmpty {
            let rank = Dictionary(uniqueKeysWithValues: hiddenOrder.enumerated().map { ($1, $0) })
            group.sort { (rank[$0.id] ?? Int.max) < (rank[$1.id] ?? Int.max) }
        }
        return group
    }

    var removedEntries: [String: String] {
        removed.merging(Dictionary(uniqueKeysWithValues: sessionRemoved.map { ("session:\($0.key)", $0.value) })) { first, _ in first }
    }

    func remove(_ item: BarItem) {
        guard !busy && !pendingReturn else { return }
        if let key = removalKey(item) {
            removed[key] = item.name
            UserDefaults.standard.set(removed, forKey: "removedIcons")
        } else {
            sessionRemoved[item.id] = item.name
        }
        deleteMode = false
        updateUnreadableCount()
    }

    func restoreIcon(_ key: String) {
        if key.hasPrefix("session:"), let id = CGWindowID(key.dropFirst(8)) {
            sessionRemoved.removeValue(forKey: id)
        } else {
            removed.removeValue(forKey: key)
            UserDefaults.standard.set(removed, forKey: "removedIcons")
        }
        updateUnreadableCount()
    }

    let controls: MenuControl
    private let iconCache: IconCache
    var closePanel: () -> Void = {}
    var frontPID: pid_t?
    private var load: Task<Void, Never>?
    private var preloadTask: Task<Void, Never>?
    private var resumeTask: Task<Void, Never>?
    private struct DropSnapshot {
        let items: [BarItem]
        let hidden: Set<CGWindowID>
        let hiddenOrder: [CGWindowID]
    }

    private struct QueuedDrop {
        let item: BarItem
        let targetHidden: Bool
        let wasHidden: Bool
        let drop: GridInsertion
        let snapshot: DropSnapshot
    }

    private var temporary: (item: BarItem, place: Placement?, collapsed: Bool)?
    private var userFinished = false
    private var hasAttemptedCapture = false
    private var pendingBackgroundRefresh = false
    private var isExclusiveOpRunning = false
    private var dropQueue = [QueuedDrop]()
    private var isDrainingDrops = false

    init(controls: MenuControl, iconCache: IconCache? = nil) {
        self.controls = controls
        self.iconCache = iconCache ?? IconCache()
    }

    private static let iconLog = Logger(subsystem: "cn.melonkid.shed", category: "icons")

    func scheduleResumeGrouping() {
        guard resumeTask == nil,
              let saved = UserDefaults.standard.array(forKey: "collapsedWindowOrder") as? [NSNumber],
              !saved.isEmpty else { return }
        let expected = Set(saved.map(\.uint32Value))
        resumeTask = Task { [weak self] in
            guard let self else { return }
            defer { self.resumeTask = nil }
            for attempt in 0..<25 {
                if attempt > 0 { try? await Task.sleep(for: .milliseconds(100)) }
                guard !Task.isCancelled else { return }
                guard let row = try? self.controls.row(),
                      let divider = try? self.controls.ownID(self.controls.divider, in: row) else { continue }
                let left = Array(row.prefix { $0.id != divider })
                let resolvedExpected = Set(expected.map { MenuWindows.resolveWindowID($0, in: row) })
                if Set(left.map(\.id)) == resolvedExpected {
                    await self.finishResumeGrouping(left: left)
                    return
                }
            }
            UserDefaults.standard.removeObject(forKey: "collapsedWindowOrder")
            self.controls.setCollapsed(false)
        }
    }

    func resumeGrouping() {
        guard resumeTask == nil else { return }
        let defaults = UserDefaults.standard
        guard let saved = defaults.array(forKey: "collapsedWindowOrder") as? [NSNumber] else { return }
        let expected = Set(saved.map(\.uint32Value))
        guard !expected.isEmpty else {
            defaults.removeObject(forKey: "collapsedWindowOrder")
            controls.setCollapsed(false)
            return
        }
        guard controls.divider.isVisible,
              let row = try? controls.row(),
              let divider = try? controls.ownID(controls.divider, in: row) else { return }
        let left = Array(row.prefix { $0.id != divider })
        let resolvedExpected = Set(expected.map { MenuWindows.resolveWindowID($0, in: row) })
        guard Set(left.map(\.id)) == resolvedExpected else {
            defaults.removeObject(forKey: "collapsedWindowOrder")
            controls.setCollapsed(false)
            return
        }
        resumeTask = Task { [weak self] in
            guard let self else { return }
            defer { self.resumeTask = nil }
            await self.finishResumeGrouping(left: left)
        }
    }

    private func finishResumeGrouping(left: [BarWindow]) async {
        UserDefaults.standard.removeObject(forKey: "collapsedWindowOrder")
        permissions()
        if capture {
            await captureExpandedWindows(left)
        }
        hidden = Set(left.map(\.id))
        hiddenOrder = left.map(\.id)
        controls.setCollapsed(true)
        Self.iconLog.notice("Resumed collapsed group: left=\(left.count), cached=\(self.images.count)")
    }

    /// Warm up menu bar item catalog and icon cache in the background immediately after launch
    /// so opening the panel for the first time displays all icons instantaneously.
    func startBackgroundPreload(onReady: (@MainActor () -> Void)? = nil) {
        preloadTask?.cancel()
        preloadTask = Task { [weak self] in
            guard let self else { return }
            defer { self.preloadTask = nil }
            if let resumeTask = self.resumeTask { await resumeTask.value }
            for attempt in 0..<50 {
                if Task.isCancelled { return }
                if attempt > 0 { try? await Task.sleep(for: .milliseconds(80)) }
                self.permissions()
                guard self.accessible else { continue }
                if let row = try? self.controls.row(),
                   (try? self.controls.ownID(self.controls.entry, in: row)) != nil,
                   (!self.controls.divider.isVisible || (try? self.controls.ownID(self.controls.divider, in: row)) != nil) {
                    self.refresh { [weak self] in
                        if let self {
                            Self.iconLog.notice("Background preload ready: items=\(self.items.count), cached=\(self.images.count)")
                        }
                        onReady?()
                    }
                    return
                }
            }
        }
    }

    func permissions() {
        accessible = AXIsProcessTrusted()
        capture = CGPreflightScreenCaptureAccess()
        if !capture {
            images.removeAll()
            unreadable = 0
            hasAttemptedCapture = false
        }
        if !accessible {
            items.removeAll()
            unreadable = 0
            hasAttemptedCapture = false
        }
    }

    func requestAccess() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        openPrivacy("Accessibility")
    }

    func requestCapture() {
        Task {
            _ = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            permissions()
            if capture { refreshIcons() } else { openPrivacy("ScreenCapture") }
        }
    }

    private func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane) {
            NSWorkspace.shared.open(url)
        }
    }

    func restoreCachedImages(for targets: [BarItem]) -> [CGWindowID: NSImage] {
        guard capture else { return [:] }
        var restored = [CGWindowID: NSImage]()
        for item in targets {
            if let cached = iconCache.image(for: item, in: targets) {
                restored[item.id] = cached
            }
        }
        return restored
    }

    private func storeCachedImage(_ image: NSImage, for item: BarItem, in allItems: [BarItem]) {
        images[item.id] = image
        iconCache.store(image, for: item, in: allItems)
    }

    private func updateUnreadableCount() {
        guard capture, accessible, hasAttemptedCapture else {
            unreadable = 0
            return
        }
        let displayed = group(.hidden) + group(.shown) + group(.fixed)
        unreadable = displayed.filter { images[$0.id] == nil }.count
    }

    private func captureIcon(for item: BarItem, available: [CGWindowID: SCWindow]) async -> NSImage? {
        if let window = available[item.id], let icon = try? await ItemCatalog.icon(window) {
            return icon
        }
        if let image = ShedCopyExtraImage(item.id) {
            return ItemCatalog.statusImage(image, size: item.window.frame.size)
        }
        return nil
    }

    private func captureAndCache(_ targets: [BarItem], allItems: [BarItem], retryMissingOnScreen: Bool) async {
        guard capture, !targets.isEmpty else { return }
        var remaining = targets
        let attempts = retryMissingOnScreen ? 2 : 1
        for attempt in 0..<attempts {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(80)) }
            guard !Task.isCancelled else { return }
            let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            let available = Dictionary(uniqueKeysWithValues: (content?.windows ?? []).map { ($0.windowID, $0) })
            var nextRemaining = [BarItem]()
            var capturedBatch = [(image: NSImage, item: BarItem)]()
            for item in remaining {
                guard !Task.isCancelled else { return }
                if let icon = await captureIcon(for: item, available: available) {
                    capturedBatch.append((icon, item))
                } else if attempt + 1 < attempts {
                    nextRemaining.append(item)
                }
            }
            if !capturedBatch.isEmpty {
                var merged = images
                for (icon, item) in capturedBatch { merged[item.id] = icon }
                images = merged
                iconCache.storeBatch(capturedBatch, in: allItems)
            }
            if nextRemaining.isEmpty { break }
            remaining = nextRemaining
        }
    }

    private func captureExpandedWindows(_ targets: [BarWindow], allItems: [BarItem]? = nil) async {
        guard capture, !targets.isEmpty else { return }
        let catalog: [BarItem]
        let preferredDisplay = controls.preferredDisplay
        if let allItems, !allItems.isEmpty {
            catalog = allItems
        } else if accessible,
                  let found = try? await Task.detached(priority: .userInitiated, operation: { try ItemCatalog.read(preferredDisplay: preferredDisplay) }).value {
            catalog = found
        } else {
            catalog = targets.map { BarItem(window: $0, source: nil) }
        }
        let byID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
        let itemsToCapture = targets.map { window in
            BarItem(window: window, source: byID[window.id]?.source)
        }
        await captureAndCache(itemsToCapture, allItems: catalog, retryMissingOnScreen: true)
    }

    /// Fast synchronous icon cache check during drag-and-drop: never blocks the move or
    /// menu-bar collapse on slow `SCShareableContent` IPC (~170ms per call). Uses memory
    /// cache, persistent disk cache, or `<1.5ms` `ShedCopyExtraImage` directly.
    private func ensureCachedIconsSync(_ targets: [BarWindow], allItems: [BarItem]) {
        guard capture, !targets.isEmpty else { return }
        var resolvedSource = [CGWindowID: BarItem]()
        for existing in allItems {
            resolvedSource[existing.id] = existing
            let mapped = MenuWindows.resolveWindowID(existing.id, in: targets)
            resolvedSource[mapped] = existing
        }
        let targetItems = targets.map { window in
            BarItem(window: window, source: resolvedSource[window.id]?.source)
        }
        let catalog = allItems.isEmpty ? targetItems : allItems
        for target in targetItems {
            if images[target.id] != nil { continue }
            if let old = resolvedSource[target.id], let mem = images[old.id] {
                storeCachedImage(mem, for: target, in: catalog)
                continue
            }
            if let disk = iconCache.image(for: target, in: catalog) {
                images[target.id] = disk
                continue
            }
            if let raw = ShedCopyExtraImage(target.id),
               let captured = ItemCatalog.statusImage(raw, size: target.window.frame.size) {
                storeCachedImage(captured, for: target, in: catalog)
            }
        }
    }

    func refresh(onComplete: (@MainActor () -> Void)? = nil) {
        resumeGrouping()
        permissions()
        load?.cancel()
        guard accessible, !busy else { return }
        load = Task {
            do {
                if let resumeTask { await resumeTask.value }
                try Task.checkCancellation()
                let preferredDisplay = controls.preferredDisplay
                let found = try await Task.detached(priority: .userInitiated) { try ItemCatalog.read(preferredDisplay: preferredDisplay) }.value
                try Task.checkCancellation()
                let windows = try controls.row()
                let entry = try controls.ownID(controls.entry, in: windows)
                let divider = controls.divider.isVisible ? (try? controls.ownID(controls.divider, in: windows)) : nil
                let scope = Set(windows.map(\.id))
                let nextHidden: Set<CGWindowID>
                if controls.collapsed, let divider {
                    nextHidden = Set(windows.prefix { $0.id != divider }.map(\.id))
                } else {
                    nextHidden = []
                }
                let mappedExistingOrder = hiddenOrder.map { MenuWindows.resolveWindowID($0, in: windows) }
                    .filter { nextHidden.contains($0) }
                var seenOrder = Set(mappedExistingOrder)
                let mergedHiddenOrder = mappedExistingOrder + windows.prefix { $0.id != divider }
                    .map(\.id).filter { nextHidden.contains($0) && seenOrder.insert($0).inserted }
                let previous = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
                let nextItems = found.filter { scope.contains($0.id) && $0.id != entry && $0.id != divider }.map { item in
                    guard item.source == nil, let old = previous[item.id],
                          old.window.title == item.window.title, old.window.ownerPID == item.window.ownerPID,
                          let source = old.source, NSRunningApplication(processIdentifier: source.pid)?.isTerminated == false
                    else { return item }
                    return BarItem(window: item.window, source: source)
                }
                let area = controls.presentationArea(for: windows, frontPID: frontPID)
                let nextOverflow = Set(nextItems.filter { !MenuControl.canPresent($0.window, row: windows, area: area) && !nextHidden.contains($0.id) }.map(\.id))
                guard capture else {
                    hidden = nextHidden
                    hiddenOrder = mergedHiddenOrder
                    items = nextItems
                    overflow = nextOverflow
                    images.removeAll()
                    unreadable = 0
                    hasAttemptedCapture = false
                    onComplete?()
                    return
                }
                // Populate `images` (from memory/disk cache + fast CGS window read for uncached items)
                // BEFORE updating `items` so the very first render has zero placeholder flash.
                var nextImages = restoreCachedImages(for: nextItems)
                var fastBatch = [(image: NSImage, item: BarItem)]()
                for item in nextItems where nextImages[item.id] == nil {
                    if let existing = images[item.id] {
                        nextImages[item.id] = existing
                    } else if !nextHidden.contains(item.id),
                              let raw = ShedCopyExtraImage(item.id),
                              let icon = ItemCatalog.statusImage(raw, size: item.window.frame.size) {
                        nextImages[item.id] = icon
                        fastBatch.append((icon, item))
                    }
                }
                if !fastBatch.isEmpty {
                    iconCache.storeBatch(fastBatch, in: nextItems)
                }
                images = nextImages
                hidden = nextHidden
                hiddenOrder = mergedHiddenOrder
                items = nextItems
                overflow = nextOverflow
                onComplete?()

                // Refresh live visible icons in a single background batch without per-item UI churn.
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
                try Task.checkCancellation()
                let available = Dictionary(uniqueKeysWithValues: content.windows.map { ($0.windowID, $0) })
                var capturedBatch = [(image: NSImage, item: BarItem)]()
                for item in nextItems {
                    try Task.checkCancellation()
                    // Keep cached icons of collapsed hidden items intact unless still missing.
                    if nextHidden.contains(item.id) && nextImages[item.id] != nil { continue }
                    if let icon = await captureIcon(for: item, available: available) {
                        capturedBatch.append((icon, item))
                    }
                }
                try Task.checkCancellation()
                if !capturedBatch.isEmpty {
                    var merged = images
                    for (icon, item) in capturedBatch { merged[item.id] = icon }
                    images = merged
                    iconCache.storeBatch(capturedBatch, in: nextItems)
                }
                hasAttemptedCapture = true
                updateUnreadableCount()
                onComplete?()
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }

    func refreshIcons() {
        permissions()
        guard accessible, capture, controls.collapsed, !busy, !pendingReturn else {
            refresh()
            return
        }
        perform { [self] in
            if let resumeTask { await resumeTask.value }
            defer { controls.setCollapsed(true) }
            let windows = try await controls.expandedRow()
            let split = try controls.ownID(controls.divider, in: windows)
            let nowLeft = Array(windows.prefix { $0.id != split })
            await captureExpandedWindows(nowLeft, allItems: items.isEmpty ? nil : items)
        }
    }

    private func perform(refreshAfterSuccess: Bool = true, _ body: @escaping () async throws -> Void) {
        guard !busy else { return }
        load?.cancel()
        busy = true
        isExclusiveOpRunning = true
        pendingBackgroundRefresh = false
        message = ""
        let start = ContinuousClock.now
        Task {
            var shouldRefresh = refreshAfterSuccess
            do {
                try await body()
                let d = start.duration(to: .now).components
                let ms = Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15
                MoveDiagnosticLog.write(String(format: "OP ok collapsed=%@ elapsed=%.1fms", String(controls.collapsed), ms))
            } catch {
                message = error.localizedDescription
                shouldRefresh = true
                MoveDiagnosticLog.write("OP error='\(error.localizedDescription)'")
            }
            let needsRefresh = shouldRefresh || pendingBackgroundRefresh
            pendingBackgroundRefresh = false
            isExclusiveOpRunning = false
            busy = false
            if needsRefresh { refresh() }
        }
    }

    private func applyOptimisticDrop(item: BarItem, targetHidden: Bool, drop: GridInsertion) {
        if targetHidden {
            hidden.insert(item.id)
            hiddenOrder = drop.expected
            if !items.contains(where: { $0.id == item.id }) {
                items.insert(item, at: 0)
            }
        } else {
            hidden.remove(item.id)
            hiddenOrder.removeAll { $0 == item.id }
            let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
            let expectedSet = Set(drop.expected)
            let reorderedShown = drop.expected.compactMap { byID[$0] ?? ($0 == item.id ? item : nil) }
            var result = [BarItem]()
            var insertedShown = false
            for existing in items {
                if expectedSet.contains(existing.id) {
                    if !insertedShown {
                        result.append(contentsOf: reorderedShown)
                        insertedShown = true
                    }
                } else {
                    result.append(existing)
                }
            }
            if !insertedShown {
                result.append(contentsOf: reorderedShown)
            }
            items = result
        }
    }

    func drop(_ item: BarItem, hidden targetHidden: Bool, at index: Int) {
        guard !pendingReturn, !isExclusiveOpRunning else { return }
        let currentGroup = group(targetHidden ? .hidden : .shown)
        let drop = GridInsertion(source: item.id, destination: currentGroup.map(\.id), index: index)
        if drop.unchanged { return }
        if item.isFixed {
            message = "系统未允许移动这个图标。"
            return
        }
        guard accessible else {
            message = "该项目无法移动，或辅助功能尚未授权。"
            return
        }
        let wasHidden = hidden.contains(item.id)
        // Reordering within the Hidden grid is purely visual inside Shed's panel (hidden icons
        // are off-screen in the menu bar), so update instantaneously with zero system lag!
        if wasHidden && targetHidden {
            message = ""
            hiddenOrder = drop.expected
            MoveDiagnosticLog.write("DROP instant-hidden-reorder item=\(item.id)(\(item.name)) index=\(drop.index)")
            return
        }

        let snapshot = DropSnapshot(items: items, hidden: hidden, hiddenOrder: hiddenOrder)
        message = ""
        load?.cancel()
        applyOptimisticDrop(item: item, targetHidden: targetHidden, drop: drop)
        MoveDiagnosticLog.write("DROP queued item=\(item.id)(\(item.name)) source=\(item.source?.bundle ?? "nil") wasHidden=\(wasHidden) targetHidden=\(targetHidden) index=\(drop.index) collapsed=\(controls.collapsed) queueLen=\(dropQueue.count + 1)")
        dropQueue.append(QueuedDrop(item: item, targetHidden: targetHidden, wasHidden: wasHidden, drop: drop, snapshot: snapshot))
        drainDropQueueIfNeeded()
    }

    private func drainDropQueueIfNeeded() {
        guard !isDrainingDrops else { return }
        isDrainingDrops = true
        busy = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            var needsFinalRefresh = false
            while !self.dropQueue.isEmpty {
                let op = self.dropQueue.removeFirst()
                let hasMoreCrossMoves = self.dropQueue.contains { $0.targetHidden != $0.wasHidden }
                let start = ContinuousClock.now
                do {
                    let shouldRefresh = try await self.executeQueuedDrop(op, keepExpandedForNext: hasMoreCrossMoves)
                    needsFinalRefresh = needsFinalRefresh || shouldRefresh
                    let d = start.duration(to: .now).components
                    let ms = Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15
                    MoveDiagnosticLog.write(String(format: "OP ok collapsed=%@ elapsed=%.1fms remainingQueue=%d", String(self.controls.collapsed), ms, self.dropQueue.count))
                } catch {
                    self.dropQueue.removeAll()
                    self.items = op.snapshot.items
                    self.hidden = op.snapshot.hidden
                    self.hiddenOrder = op.snapshot.hiddenOrder
                    self.controls.setCollapsed(!self.hidden.isEmpty)
                    self.message = error.localizedDescription
                    MoveDiagnosticLog.write("OP error='\(error.localizedDescription)'")
                    needsFinalRefresh = true
                    break
                }
            }
            self.controls.setCollapsed(!self.hidden.isEmpty)
            self.isDrainingDrops = false
            self.busy = false
            if needsFinalRefresh && (try? self.controls.row().contains(where: { win in self.items.contains { $0.id == win.id } })) == true {
                self.refresh()
            }
        }
    }

    private func executeQueuedDrop(_ op: QueuedDrop, keepExpandedForNext: Bool) async throws -> Bool {
        if let resumeTask { await resumeTask.value }
        var item = op.item
        let targetHidden = op.targetHidden
        let wasHidden = op.wasHidden
        let drop = op.drop

        if item.source == nil {
            let id = item.id
            let preferredDisplay = controls.preferredDisplay
            let fresh = try await Task.detached { try ItemCatalog.read(preferredDisplay: preferredDisplay) }.value
            guard let resolved = fresh.first(where: { $0.id == id && $0.source != nil }) else {
                MoveDiagnosticLog.write("DROP fail: source unresolved for \(id)")
                throw ShedError("暂时无法识别这个图标的来源，无法移动。")
            }
            item = resolved
        }
        guard item.movable else { throw ShedError("系统未允许移动这个图标。") }
        if targetHidden {
            ensureCachedIconsSync([item.window], allItems: items)
        }

        // Case A: Same-side Shown -> Shown reorder NEVER expands ShedDivider (works whether collapsed or not!).
        if !wasHidden && !targetHidden {
            let windows = try controls.row()
            let resolvedID = MenuWindows.resolveWindowID(item.id, in: windows)
            if resolvedID != item.id, let win = windows.first(where: { $0.id == resolvedID }) {
                if let img = images[item.id] { images[resolvedID] = img }
                item = BarItem(window: win, source: item.source)
            }
            guard let primary = drop.placement else { return false }
            do {
                try await controls.move(item, to: primary, adjacent: true)
            } catch {
                let live = try controls.row()
                let expected = drop.expected.map { MenuWindows.resolveWindowID($0, in: live) }
                let expectedSet = Set(expected)
                if live.map(\.id).filter(expectedSet.contains) != expected {
                    guard let alternate = MenuControl.alternateDropPlacement(drop: drop, split: 0,
                                                                             targetHidden: false,
                                                                             wasCollapsed: controls.collapsed),
                          alternate.anchor != primary.anchor || alternate.before != primary.before else {
                        throw error
                    }
                    try await controls.move(item, to: alternate)
                }
            }
            let result = try controls.row()
            let dividerID = controls.divider.isVisible ? (try? controls.ownID(controls.divider, in: result)) : nil
            return applyDropResult(result, divider: dividerID, collapsed: controls.collapsed)
        }

        // Case B: Cross-divider move (Shown -> Hidden or Hidden -> Shown).
        let wasCollapsed = controls.collapsed
        let hadExistingHidden = !op.snapshot.hidden.subtracting([op.item.id]).isEmpty
        var collapseAfter = !self.hidden.isEmpty && !keepExpandedForNext
        defer {
            if !keepExpandedForNext {
                controls.setCollapsed(collapseAfter)
            }
        }
        let windows = try await controls.expandedRow()
        let resolvedID = MenuWindows.resolveWindowID(item.id, in: windows)
        if resolvedID != item.id, let win = windows.first(where: { $0.id == resolvedID }) {
            if let img = images[item.id] { images[resolvedID] = img }
            item = BarItem(window: win, source: item.source)
        }
        let split = try controls.ownID(controls.divider, in: windows)
        let entry = try controls.ownID(controls.entry, in: windows)
        let left = windows.prefix { $0.id != split }
        if left.contains(where: { $0.id == entry }) && wasCollapsed {
            throw ShedError("请按住 ⌘ 将 Shed 入口拖到竖线右侧。")
        }

        @MainActor func currentSplit(in row: [BarWindow]) -> CGWindowID {
            (try? controls.ownID(controls.divider, in: row)) ?? MenuWindows.resolveWindowID(split, in: row)
        }

        var result: [BarWindow]
        if targetHidden && !hadExistingHidden {
            result = try await controls.hideFirst(item, in: windows, divider: split)
        } else if targetHidden {
            result = try await controls.moveIntoHidden(item, in: windows, divider: split)
        } else {
            // Hidden -> Shown: place at exact requested slot in Shown.
            let plan = MenuControl.primaryDropPlacement(drop: drop, split: split, targetHidden: false, wasCollapsed: true)
            do {
                try await controls.move(item, to: plan.placement, adjacent: plan.adjacent)
            } catch {
                let live = try controls.row()
                let s = currentSplit(in: live)
                let moved = MenuWindows.resolveWindowID(item.id, in: live)
                let onShownSide = !live.prefix { $0.id != s }.contains { $0.id == moved }
                let expected = drop.expected.map { MenuWindows.resolveWindowID($0, in: live) }
                let expectedSet = Set(expected)
                if !onShownSide || live.map(\.id).filter(expectedSet.contains) != expected {
                    guard let alternate = MenuControl.alternateDropPlacement(drop: drop, split: s,
                                                                             targetHidden: false,
                                                                             wasCollapsed: true),
                          alternate.anchor != plan.placement.anchor || alternate.before != plan.placement.before else {
                        throw error
                    }
                    try await controls.move(item, to: alternate)
                }
            }
            result = try controls.row()
        }

        // STRICT PARTITION INVARIANT:
        // Never allow any already-hidden item to escape back to the visible area unless the user
        // explicitly moved it to Shown, and never allow an unrequested Shown item to stay left of `split`.
        result = try await enforceHiddenPartition(in: result, initialSplit: split, entry: entry)

        let finalSplit = currentSplit(in: result)
        let finalItemID = MenuWindows.resolveWindowID(item.id, in: result)
        let nowLeft = Array(result.prefix { $0.id != finalSplit })
        guard nowLeft.contains(where: { $0.id == finalItemID }) == targetHidden else {
            throw ShedError("系统未将图标放入所选分组。")
        }
        collapseAfter = !self.hidden.isEmpty
        if collapseAfter {
            ensureCachedIconsSync(nowLeft, allItems: items)
        }
        return applyDropResult(result, divider: finalSplit, collapsed: !self.hidden.isEmpty)
    }

    /// Guarantee that every item in `self.hidden` physically sits to the left of `divider`
    /// and no movable non-hidden item sits to the left of `divider`.
    private func enforceHiddenPartition(in initialRow: [BarWindow], initialSplit: CGWindowID, entry: CGWindowID) async throws -> [BarWindow] {
        var current = initialRow
        let itemLookup: [CGWindowID: BarItem] = {
            var map = [CGWindowID: BarItem]()
            for it in items {
                map[it.id] = it
                map[MenuWindows.resolveWindowID(it.id, in: current)] = it
            }
            return map
        }()

        for _ in 0..<4 {
            let splitID = (try? controls.ownID(controls.divider, in: current)) ?? MenuWindows.resolveWindowID(initialSplit, in: current)
            let entryID = (try? controls.ownID(controls.entry, in: current)) ?? MenuWindows.resolveWindowID(entry, in: current)
            let authoritativeHidden = Set(self.hidden.map { MenuWindows.resolveWindowID($0, in: current) })
            let leftIDs = Set(current.prefix { $0.id != splitID }.map(\.id))

            // 1. Pull back any hidden icon that slipped to the right of `splitID`.
            if let escapedID = authoritativeHidden.first(where: { id in
                !leftIDs.contains(id) && current.contains(where: { $0.id == id })
            }), let win = current.first(where: { $0.id == escapedID }) {
                let source = itemLookup[escapedID]?.source
                let barItem = BarItem(window: win, source: source)
                if barItem.movable {
                    MoveDiagnosticLog.write("  -> GUARD pulling back escaped hidden item \(escapedID)(\(barItem.name))")
                    current = try await controls.moveIntoHidden(barItem, in: current, divider: splitID)
                    continue
                }
            }

            // 2. Push out any movable Shown icon that accidentally ended up to the left of `splitID`.
            if let strayID = leftIDs.first(where: { id in
                !authoritativeHidden.contains(id) && id != entryID && id != splitID
            }), let win = current.first(where: { $0.id == strayID }) {
                let source = itemLookup[strayID]?.source
                let barItem = BarItem(window: win, source: source)
                if barItem.movable {
                    MoveDiagnosticLog.write("  -> GUARD restoring stray shown item \(strayID)(\(barItem.name))")
                    try await controls.move(barItem, to: Placement(anchor: splitID, before: false), adjacent: false)
                    current = try controls.row()
                    continue
                }
            }
            break
        }
        return current
    }

    @discardableResult
    private func applyDropResult(_ row: [BarWindow], divider: CGWindowID?, collapsed: Bool) -> Bool {
        let entryID = try? controls.ownID(controls.entry, in: row)
        var previousByResolvedID = [CGWindowID: BarItem]()
        var migratedImages = [CGWindowID: NSImage]()
        for old in items {
            let resolved = MenuWindows.resolveWindowID(old.id, in: row)
            previousByResolvedID[resolved] = old
            if let img = images[old.id] {
                migratedImages[resolved] = img
            }
        }
        var hasUnknownWindow = false
        let updatedItems = row.compactMap { window -> BarItem? in
            if window.id == divider || window.id == entryID { return nil }
            if let old = previousByResolvedID[window.id] {
                return BarItem(window: window, source: old.source)
            }
            hasUnknownWindow = true
            return BarItem(window: window, source: nil)
        }
        items = updatedItems
        if capture {
            var nextImages = restoreCachedImages(for: updatedItems)
            for item in updatedItems {
                if nextImages[item.id] == nil, let mem = migratedImages[item.id] ?? images[item.id] {
                    nextImages[item.id] = mem
                    iconCache.store(mem, for: item, in: updatedItems)
                }
            }
            images = nextImages
        }
        let validIDs = Set(updatedItems.map(\.id))
        let resolvedHidden: Set<CGWindowID>
        if collapsed {
            resolvedHidden = Set(self.hidden.map { MenuWindows.resolveWindowID($0, in: row) }).intersection(validIDs)
        } else {
            resolvedHidden = []
        }
        hidden = resolvedHidden
        hiddenOrder = hiddenOrder.map { MenuWindows.resolveWindowID($0, in: row) }.filter { resolvedHidden.contains($0) }
        for id in resolvedHidden where !hiddenOrder.contains(id) {
            hiddenOrder.append(id)
        }
        let area = controls.presentationArea(for: row, frontPID: frontPID)
        overflow = Set(updatedItems.filter { !MenuControl.canPresent($0.window, row: row, area: area) && !resolvedHidden.contains($0.id) }.map(\.id))
        updateUnreadableCount()
        return hasUnknownWindow || updatedItems.contains(where: { $0.source == nil || (capture && images[$0.id] == nil) })
    }

    func activate(_ item: BarItem) {
        perform { [self] in
            if let resumeTask { await resumeTask.value }
            guard AXIsProcessTrusted(), let source = item.source else { throw ShedError("无法确认图标所属应用。") }
            var windows = try controls.row()
            let wasCollapsed = controls.collapsed
            do {
                if hidden.contains(item.id) {
                    temporary = (item, nil, wasCollapsed)
                    windows = try await controls.expandedRow()
                }
                windows = await controls.revealIfRetracted(windows)
                let area = controls.presentationArea(for: windows, frontPID: frontPID)
                guard let current = windows.first(where: { $0.id == item.id }) else {
                    throw ShedError("图标已经离开菜单栏。")
                }
                // A covered icon can anchor its original menu below the notch.
                // Only move it when the underlying window is outside the display.
                if !MenuControl.canPresent(current, row: windows, area: controls.screenBounds(for: windows)) {
                    let target = try controls.temporaryPlacement(for: item, windows: windows, area: area)
                    temporary = (item, try Placement.original(of: item.id, in: windows), wasCollapsed)
                    try await controls.move(item, to: target)
                    let updated = try controls.row()
                    guard let moved = updated.first(where: { $0.id == item.id }),
                          MenuControl.canPresent(moved, row: updated, area: area) else {
                        throw ShedError("顶部空间不足，图标未能进入可见区域。")
                    }
                }
            } catch {
                let originalError = error
                try await restore(captureIcons: false)
                throw originalError
            }
            userFinished = false
            pendingReturn = temporary != nil
            let initial = Self.interfaceWindows(source.pid)
            closePanel()
            // AXPress is sent exactly once. A timeout can mean an open menu is
            // still tracking, so retrying the press could execute a direct action twice.
            let result = await Task.detached { AXUIElementPerformAction(source.element, kAXPressAction as CFString) }.value
            if temporary != nil {
                try await Task.sleep(for: .milliseconds(650))
                var tracked = false
                while !userFinished && Self.interfaceWindows(source.pid).contains(where: { window in
                    !initial.contains(where: { $0.id == window.id || (window.level == 0 && $0.level == 0 && $0.frame.contains(window.frame)) })
                }) {
                    tracked = true
                    try await Task.sleep(for: .milliseconds(250))
                }
                if result != .cannotComplete || userFinished || tracked { try await restore() }
                if result == .cannotComplete && tracked { return }
            }
            guard result == .success else {
                throw ShedError(result == .cannotComplete ? "应用未确认点击。请在操作结束后回到 Shed 检查归位。" : "原应用没有接受点击（\(result.rawValue)）。")
            }
        }
    }

    private struct InterfaceWindow {
        let id: CGWindowID
        let frame: CGRect
        let level: Int
    }

    private static func interfaceWindows(_ pid: pid_t) -> [InterfaceWindow] {
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]] ?? []
        return rows.compactMap { row in
            guard row[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let id = row[kCGWindowNumber as String] as? CGWindowID,
                  let level = row[kCGWindowLayer as String] as? Int,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return InterfaceWindow(id: id, frame: frame, level: level)
        }
    }

    func finishUse() {
        userFinished = true
        if !busy { perform { [self] in try await restore() } }
    }

    private func restore(captureIcons: Bool = true) async throws {
        guard let temporary else { return }
        if captureIcons, capture, temporary.place != nil {
            await captureAndCache([temporary.item], allItems: items, retryMissingOnScreen: false)
        }
        if let place = temporary.place { try await controls.move(temporary.item, to: place) }
        if captureIcons, capture, temporary.collapsed,
           let windows = try? controls.row(),
           let split = try? controls.ownID(controls.divider, in: windows) {
            let nowLeft = Array(windows.prefix { $0.id != split })
            let targets = nowLeft.filter { $0.id == temporary.item.id || images[$0.id] == nil }
            if !targets.isEmpty {
                await captureExpandedWindows(targets, allItems: items)
            }
        }
        controls.setCollapsed(temporary.collapsed)
        self.temporary = nil
        pendingReturn = false
    }

    func prepareToQuit() async throws {
        // Do not interrupt an in-flight mouse gesture. The quit control is
        // disabled while it is being sent.
        if let resumeTask { await resumeTask.value }
        try await restore(captureIcons: false)
        if controls.collapsed, let row = try? controls.row(),
           let divider = try? controls.ownID(controls.divider, in: row) {
            UserDefaults.standard.set(row.prefix { $0.id != divider }.map { NSNumber(value: $0.id) },
                                      forKey: "collapsedWindowOrder")
            controls.uncollapseForQuit()
        } else {
            controls.setCollapsed(false)
        }
    }
}
