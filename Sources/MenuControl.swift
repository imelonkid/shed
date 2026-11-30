import AppKit
import ApplicationServices
import os

struct Placement {
    let anchor: CGWindowID
    let before: Bool

    static func original(of id: CGWindowID, in items: [BarWindow]) throws -> Self {
        guard let index = items.firstIndex(where: { $0.id == id }) else { throw ShedError("图标已离开菜单栏。") }
        if index + 1 < items.count { return Self(anchor: items[index + 1].id, before: true) }
        guard index > 0 else { throw ShedError("没有可用于恢复原位置的相邻图标。") }
        return Self(anchor: items[index - 1].id, before: false)
    }

    func matches(_ id: CGWindowID, in items: [BarWindow], adjacent: Bool = true) -> Bool {
        guard let a = items.firstIndex(where: { $0.id == anchor }),
              let b = items.firstIndex(where: { $0.id == id }) else { return false }
        if adjacent { return b == a + (before ? -1 : 1) }
        return before ? b < a : b > a
    }
}

struct GridInsertion {
    let placement: Placement?
    let unchanged: Bool
    let preceding: CGWindowID?
    let following: CGWindowID?
    let expected: [CGWindowID]
    let index: Int

    init(source: CGWindowID, destination: [CGWindowID], index: Int) {
        let peers = destination.filter { $0 != source }
        let insertion = destination.prefix(index).filter { $0 != source }.count
        self.index = insertion
        preceding = insertion > 0 ? peers[insertion - 1] : nil
        following = insertion < peers.count ? peers[insertion] : nil
        var order = peers
        order.insert(source, at: insertion)
        expected = order
        unchanged = destination.firstIndex(of: source) == insertion
        if insertion < peers.count {
            placement = Placement(anchor: peers[insertion], before: true)
        } else {
            placement = peers.last.map { Placement(anchor: $0, before: false) }
        }
    }
}

struct FirstHideLayout {
    let target: CGWindowID
    let divider: CGWindowID

    func ready(_ row: [BarWindow]) -> Bool {
        row.prefix(2).map(\.id) == [target, divider]
    }
}

@MainActor
enum MoveDiagnosticLog {
    private static var fileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("cn.melonkid.shed", isDirectory: true)
            .appendingPathComponent("move.log")
    }

    static func write(_ line: String) {
        guard let url = fileURL else { return }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let entry = "[\(stamp)] \(line)\n"
        guard let data = entry.data(using: .utf8) else { return }
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let existing = try? Data(contentsOf: url), existing.count > 65_536 {
            let trimmed = existing.suffix(32_768) + data
            try? trimmed.write(to: url, options: .atomic)
        } else if FileManager.default.fileExists(atPath: url.path),
                  let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }
}

@MainActor
private final class SingleShotTap {
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private let handler: @MainActor (CGEventType, CGEvent) -> Bool

    init?(pid: pid_t?, tap: CGEventTapLocation?, options: CGEventTapOptions,
          eventType: CGEventType, handler: @MainActor @escaping (CGEventType, CGEvent) -> Bool) {
        self.handler = handler
        let mask: CGEventMask = (1 << eventType.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            return MainActor.assumeIsolated {
                let instance = Unmanaged<SingleShotTap>.fromOpaque(userInfo).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let p = instance.port { CGEvent.tapEnable(tap: p, enable: true) }
                    return nil
                }
                let passThrough = instance.handler(type, event)
                return passThrough ? Unmanaged.passUnretained(event) : nil
            }
        }
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let created: CFMachPort?
        if let pid {
            created = CGEvent.tapCreateForPid(pid: pid, place: .tailAppendEventTap, options: options,
                                              eventsOfInterest: mask, callback: callback, userInfo: selfPtr)
        } else if let tap {
            created = CGEvent.tapCreate(tap: tap, place: .tailAppendEventTap, options: options,
                                        eventsOfInterest: mask, callback: callback, userInfo: selfPtr)
        } else {
            created = nil
        }
        guard let created, let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0) else {
            if let created { CFMachPortInvalidate(created) }
            return nil
        }
        self.port = created
        self.source = src
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: created, enable: true)
    }

    func stop() {
        if let src = source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
            source = nil
        }
        if let p = port {
            CGEvent.tapEnable(tap: p, enable: false)
            CFMachPortInvalidate(p)
            port = nil
        }
    }

    deinit {
        if let src = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes) }
        if let p = port {
            CGEvent.tapEnable(tap: p, enable: false)
            CFMachPortInvalidate(p)
        }
    }
}

@MainActor
final class MenuControl {
    let entry: NSStatusItem
    let divider: NSStatusItem
    static let compact: CGFloat = 10
    var collapsed = false
    var preferredDisplay: CGDirectDisplayID?
    private var cachedDividerID: CGWindowID?

    static func entryIcon() -> NSImage {
        let size = NSSize(width: 22, height: 13)
        let image = NSImage(size: size, flipped: false) { rect in
            let w: CGFloat = 20.6
            let h: CGFloat = 11.0
            let x0 = (rect.width - w) / 2
            let y0 = (rect.height - h) / 2
            let stroke: CGFloat = 1.25
            let inset = NSRect(x: x0 + stroke / 2, y: y0 + stroke / 2, width: w - stroke, height: h - stroke)
            NSColor.black.setStroke()
            NSColor.black.setFill()

            let capsule = NSBezierPath(roundedRect: inset, xRadius: inset.height / 2, yRadius: inset.height / 2)
            capsule.lineWidth = stroke
            capsule.stroke()

            let divX = x0 + 0.373 * w
            let divider = NSBezierPath()
            divider.move(to: NSPoint(x: divX, y: inset.minY))
            divider.line(to: NSPoint(x: divX, y: inset.maxY))
            divider.lineWidth = stroke
            divider.stroke()

            let dotDiameter = 0.175 * h
            let midY = y0 + h / 2
            for ratio: CGFloat in [0.649, 0.809] {
                let cx = x0 + ratio * w
                let dotRect = NSRect(x: cx - dotDiameter / 2, y: midY - dotDiameter / 2,
                                     width: dotDiameter, height: dotDiameter)
                NSBezierPath(ovalIn: dotRect).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Shed"
        return image
    }

    init() {
        UserDefaults.standard.register(defaults: ["NSStatusItem Preferred Position ShedEntry": 0])
        let hasSavedGroup = ((UserDefaults.standard.array(forKey: "collapsedWindowOrder") as? [NSNumber])?.isEmpty == false)
        entry = NSStatusBar.system.statusItem(withLength: 28)
        entry.autosaveName = "ShedEntry"
        entry.button?.image = Self.entryIcon()
        entry.button?.toolTip = "Shed"
        divider = NSStatusBar.system.statusItem(withLength: Self.compact)
        divider.autosaveName = "ShedDivider"
        divider.button?.title = ""
        divider.button?.image = nil
        divider.button?.setAccessibilityLabel("Shed 隐形分隔占位")
        divider.isVisible = hasSavedGroup
        if !hasSavedGroup {
            UserDefaults.standard.removeObject(forKey: "NSStatusItem Preferred Position ShedDivider")
        }
    }

    func setCollapsed(_ value: Bool) {
        collapsed = value
        if value {
            if !divider.isVisible { divider.isVisible = true }
            divider.length = 10000
        } else {
            divider.length = Self.compact
            divider.isVisible = false
            UserDefaults.standard.removeObject(forKey: "NSStatusItem Preferred Position ShedDivider")
        }
    }

    func uncollapseForQuit() {
        collapsed = false
        divider.length = Self.compact
    }

    func expandedRow() async throws -> [BarWindow] {
        if !divider.isVisible {
            cachedDividerID = nil
            if !collapsed {
                UserDefaults.standard.removeObject(forKey: "NSStatusItem Preferred Position ShedDivider")
            }
            divider.isVisible = true
        } else if let current = try? row(), let id = try? ownID(divider, in: current) {
            cachedDividerID = id
        }
        if collapsed {
            collapsed = false
            divider.length = Self.compact
        }
        for attempt in 0...80 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(15)) }
            let windows = try row()
            // AppKit adds horizontal padding to a compact status item.
            if let dividerID = try? ownID(divider, in: windows),
               let split = windows.first(where: { $0.id == dividerID }),
               split.frame.width > 0,
               split.frame.width <= Self.compact + NSStatusBar.system.thickness {
                return windows
            }
        }
        throw ShedError("系统尚未展开分隔线，请重新打开面板再试。")
    }

    static func matchDisplay(anchor: CGRect, displays: [(bounds: CGRect, rightArea: CGRect?)]) -> (bounds: CGRect, rightArea: CGRect?)? {
        let mid = CGPoint(x: anchor.midX, y: anchor.midY)
        if let exact = displays.first(where: { $0.bounds.contains(mid) }) {
            return exact
        }
        let horizontal = displays.filter { anchor.midX >= $0.bounds.minX && anchor.midX <= $0.bounds.maxX }
        return horizontal.min { abs(anchor.minY - $0.bounds.minY) < abs(anchor.minY - $1.bounds.minY) }
    }

    private func displayInfo(for windows: [BarWindow]?) -> (bounds: CGRect, rightArea: CGRect?) {
        let displays: [(bounds: CGRect, rightArea: CGRect?)] = NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
            let right = screen.auxiliaryTopRightArea.flatMap { $0.width > 0 ? $0 : nil }
            return (CGDisplayBounds(id), right)
        }
        if let windows {
            let anchor = (try? ownID(entry, in: windows)).flatMap { id in windows.first(where: { $0.id == id }) }
                ?? windows.last
            if let anchor, let matched = Self.matchDisplay(anchor: anchor.frame, displays: displays) {
                return matched
            }
        }
        let screen = entry.button?.window?.screen ?? NSScreen.main
        let id = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        let right = screen?.auxiliaryTopRightArea.flatMap { $0.width > 0 ? $0 : nil }
        return (CGDisplayBounds(id ?? CGMainDisplayID()), right)
    }

    var screenBounds: CGRect {
        displayInfo(for: try? row()).bounds
    }

    func screenBounds(for windows: [BarWindow]) -> CGRect {
        displayInfo(for: windows).bounds
    }

    func row() throws -> [BarWindow] {
        let windows = try MenuWindows.list(preferredDisplay: preferredDisplay)
        let entryID = try ownID(entry, in: windows)
        guard let anchor = windows.first(where: { $0.id == entryID }) else {
            throw ShedError("Shed 入口已离开当前桌面。")
        }
        // WindowServer slides the entire row above a display when the menu bar hides.
        return windows.filter { abs($0.frame.minY - anchor.frame.minY) <= 2 }
    }

    func ownID(_ item: NSStatusItem, in windows: [BarWindow]) throws -> CGWindowID {
        if item === divider, let cached = cachedDividerID, windows.contains(where: { $0.id == cached }) {
            return cached
        }
        func remember(_ id: CGWindowID) -> CGWindowID {
            if item === divider { cachedDividerID = id }
            return id
        }
        guard let native = item.button?.window else { throw ShedError("菜单栏入口尚未就绪。") }
        if let id = CGWindowID(exactly: native.windowNumber), windows.contains(where: { $0.id == id }) { return remember(id) }
        let name = item.autosaveName.map { String($0) }
        let byName = windows.filter { $0.title == name }
        if byName.count == 1 { return remember(byName[0].id) }
        // On Tahoe, inactive-space mirror windows may omit `autosaveName` title; check active-space row and translate!
        if let name, let allRows = try? MenuWindows.visibleRows() {
            for other in allRows {
                let matches = other.windows.filter { $0.title == name }
                if matches.count == 1 {
                    let translated = MenuWindows.resolveWindowID(matches[0].id, in: windows)
                    if windows.contains(where: { $0.id == translated }) { return remember(translated) }
                    if other.windows.count == windows.count,
                       let idx = other.windows.firstIndex(where: { $0.id == matches[0].id }),
                       windows[idx].ownerPID == matches[0].ownerPID {
                        return remember(windows[idx].id)
                    }
                }
            }
        }
        // On Tahoe the AppKit status window can be a local proxy of the hosted item.
        let frame = native.frame
        let quartzMidY = CGDisplayBounds(CGMainDisplayID()).maxY - frame.midY
        let candidates = windows.filter {
            abs($0.frame.midX - frame.midX) < 1 && abs($0.frame.midY - quartzMidY) < 1 &&
            abs($0.frame.width - frame.width) < 2
        }
        if candidates.count == 1 { return remember(candidates[0].id) }
        // Multi-display mirror fallback when `windows` is on another monitor's visible row
        // and Screen Recording is off (so `title` is empty).
        if let allRows = try? MenuWindows.visibleRows() {
            for other in allRows {
                let matches = other.windows.filter {
                    abs($0.frame.midX - frame.midX) < 1 && abs($0.frame.midY - quartzMidY) < 1 &&
                    abs($0.frame.width - frame.width) < 2
                }
                if matches.count == 1 {
                    let targetMatch = matches[0]
                    let sameBucketOther = other.windows.filter {
                        $0.ownerPID == targetMatch.ownerPID && abs($0.frame.width - targetMatch.frame.width) < 1.5
                    }
                    let sameBucketTarget = windows.filter {
                        $0.ownerPID == targetMatch.ownerPID && abs($0.frame.width - targetMatch.frame.width) < 1.5
                    }
                    if let rank = sameBucketOther.firstIndex(where: { $0.id == targetMatch.id }),
                       sameBucketTarget.count == sameBucketOther.count {
                        return remember(sameBucketTarget[rank].id)
                    }
                    if other.windows.count == windows.count,
                       let idx = other.windows.firstIndex(where: { $0.id == targetMatch.id }),
                       windows[idx].ownerPID == targetMatch.ownerPID {
                        return remember(windows[idx].id)
                    }
                }
            }
        }
        throw ShedError("无法唯一定位 Shed 的菜单栏控件。")
    }

    func move(_ item: BarItem, to placement: Placement, adjacent: Bool = true) async throws {
        guard AXIsProcessTrusted(), item.movable, let source = item.source else { throw ShedError("该项目无法移动，或辅助功能尚未授权。") }
        try await move(window: item.id, element: source.element, to: placement, adjacent: adjacent)
    }

    /// Move `item` strictly to the left of `divider` in as few gestures as possible without
    /// jostling existing hidden items across the divider boundary.
    func moveIntoHidden(_ item: BarItem, in initialWindows: [BarWindow], divider initialSplit: CGWindowID) async throws -> [BarWindow] {
        guard AXIsProcessTrusted(), item.movable else { throw ShedError("该项目无法移动，或辅助功能尚未授权。") }
        guard let eventSource = CGEventSource(stateID: .hidSystemState) else {
            throw ShedError("无法定位图标的菜单栏宿主。")
        }
        @MainActor func currentSplit(in row: [BarWindow]) -> CGWindowID {
            (try? ownID(divider, in: row)) ?? MenuWindows.resolveWindowID(initialSplit, in: row)
        }
        @MainActor func isLeftOfSplit(_ row: [BarWindow]) -> Bool {
            let itemID = MenuWindows.resolveWindowID(item.id, in: row)
            let splitID = currentSplit(in: row)
            guard let b = row.firstIndex(where: { $0.id == itemID }),
                  let a = row.firstIndex(where: { $0.id == splitID }) else { return false }
            return b < a
        }
        var windows = initialWindows
        if isLeftOfSplit(windows) { return windows }
        let cursor = CGEvent(source: nil)?.location
        defer { if let cursor { CGWarpMouseCursorPosition(cursor) } }

        // Candidate 1: drop right after the rightmost already-hidden peer (strictly left of `split`,
        // avoiding `split`'s own narrow window and avoiding the camera notch wall at `row[0]`).
        let splitID1 = currentSplit(in: windows)
        let originID1 = MenuWindows.resolveWindowID(item.id, in: windows)
        if let origin = windows.first(where: { $0.id == originID1 }),
           let splitIdx = windows.firstIndex(where: { $0.id == splitID1 }),
           splitIdx > 0 {
            let lastHidden = windows[splitIdx - 1]
            if try await postMoveGesture(origin: origin, anchor: lastHidden,
                                         to: Placement(anchor: lastHidden.id, before: false),
                                         adjacent: false, row: windows, aim: .liveAnchorInset(3),
                                         eventSource: eventSource, customMatch: isLeftOfSplit) {
                return try row()
            }
            windows = try row()
            if isLeftOfSplit(windows) { return windows }
        }

        // Candidate 2: drop at the leading edge of `windows[0]`.
        let originID2 = MenuWindows.resolveWindowID(item.id, in: windows)
        if let origin = windows.first(where: { $0.id == originID2 }),
           let first = windows.first, first.id != origin.id {
            if try await postMoveGesture(origin: origin, anchor: first,
                                         to: Placement(anchor: first.id, before: true),
                                         adjacent: false, row: windows, aim: .liveAnchorInset(0),
                                         eventSource: eventSource, customMatch: isLeftOfSplit) {
                return try row()
            }
            windows = try row()
            if isLeftOfSplit(windows) { return windows }
        }

        // Candidate 3: fallback to standard move before `split` (non-adjacent).
        let splitID3 = currentSplit(in: windows)
        try await move(window: item.id, element: item.source?.element,
                       to: Placement(anchor: splitID3, before: true), adjacent: false)
        return try row()
    }

    func hideFirst(_ item: BarItem, in row: [BarWindow], divider initialSplit: CGWindowID) async throws -> [BarWindow] {
        var current = row
        @MainActor func isReady(_ windows: [BarWindow]) -> Bool {
            let t = MenuWindows.resolveWindowID(item.id, in: windows)
            let s = (try? ownID(divider, in: windows)) ?? MenuWindows.resolveWindowID(initialSplit, in: windows)
            return FirstHideLayout(target: t, divider: s).ready(windows)
        }
        if isReady(current) {
            try await Task.sleep(for: .milliseconds(15))
            let verified = try self.row()
            if isReady(verified) { return verified }
            current = verified
        }
        // First isolate the target at the leading edge, then place Shed's boundary.
        // WindowServer can publish intermediate orders (and swap mirror-space window IDs) after accepting the gesture.
        for _ in 0..<5 {
            if isReady(current) { break }
            guard let first = current.first else { throw ShedError("菜单栏布局已变化。") }
            let targetID = MenuWindows.resolveWindowID(item.id, in: current)
            let splitID = (try? ownID(divider, in: current)) ?? MenuWindows.resolveWindowID(initialSplit, in: current)
            let currentItem = current.first(where: { $0.id == targetID }).map { BarItem(window: $0, source: item.source) } ?? item
            do {
                if first.id == splitID {
                    try await move(currentItem, to: Placement(anchor: splitID, before: true))
                } else if first.id == targetID {
                    if current.count >= 2 {
                        try await move(window: splitID, element: nil, to: Placement(anchor: current[1].id, before: true), adjacent: false)
                    } else {
                        try await moveDivider(to: Placement(anchor: targetID, before: false))
                    }
                } else {
                    try await move(window: splitID, element: nil, to: Placement(anchor: first.id, before: true), adjacent: false)
                }
            } catch {
                current = try await settledRow()
                if isReady(current) { break }
                let liveTarget = MenuWindows.resolveWindowID(item.id, in: current)
                let liveSplit = (try? ownID(divider, in: current)) ?? MenuWindows.resolveWindowID(initialSplit, in: current)
                if current.prefix(2).map(\.id) == [liveSplit, liveTarget] { continue }
                if current.first?.id == liveTarget && first.id != targetID { continue }
                throw error
            }
            let immediate = try self.row()
            if isReady(immediate) {
                try await Task.sleep(for: .milliseconds(15))
                let verified = try self.row()
                if isReady(verified) { return verified }
                current = verified
            } else {
                current = try await settledRow()
            }
        }
        guard isReady(current) else {
            throw ShedError("系统未能将该图标单独放到分隔线左侧，菜单栏已保持展开。")
        }
        return current
    }

    private func settledRow() async throws -> [BarWindow] {
        var previous = try row()
        var identical = 0
        for _ in 0..<25 {
            try await Task.sleep(for: .milliseconds(20))
            let current = try row()
            if current.map(\.id) == previous.map(\.id) && current.map(\.frame) == previous.map(\.frame) {
                identical += 1
                if identical == 2 { return current }
            } else { identical = 0 }
            previous = current
        }
        throw ShedError("菜单栏位置仍在变化，请再次拖入隐藏栏。")
    }

    func moveDivider(to placement: Placement) async throws {
        guard AXIsProcessTrusted() else { throw ShedError("移动分隔线需要辅助功能权限。") }
        let id = try ownID(divider, in: row())
        try await move(window: id, element: nil, to: placement, adjacent: true)
    }

    private func revealMenuBar(on display: CGRect, near x: CGFloat) async -> [BarWindow]? {
        guard let eventSource = CGEventSource(stateID: .hidSystemState) else { return nil }
        let clampedX = min(max(x, display.minX + 40), display.maxX - 40)
        for yOffset: CGFloat in [2, 0] {
            let point = CGPoint(x: clampedX, y: display.minY + yOffset)
            CGWarpMouseCursorPosition(point)
            CGEvent(mouseEventSource: eventSource, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(30))
        }
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(80))
            if let live = try? row(), let sample = live.last, sample.frame.minY >= display.minY - 2 {
                return live
            }
        }
        return nil
    }

    /// Compute the exact seam coordinate of `placement.anchor` in the right-aligned
    /// menu bar once `id` has been lifted out of the row.
    static func compactedSeamX(moving id: CGWindowID, to placement: Placement, in row: [BarWindow]) -> CGFloat? {
        guard let rightEdge = row.last?.frame.maxX else { return nil }
        let peers = row.filter { $0.id != id }
        var x = rightEdge
        for peer in peers.reversed() {
            let maxX = x
            let minX = x - peer.frame.width
            x = minX
            if peer.id == placement.anchor {
                return placement.before ? minX : maxX
            }
        }
        return nil
    }

    /// Compute the exact final horizontal center of `id` in the right-aligned
    /// menu bar after placing it before/after `placement.anchor`.
    static func targetMidX(moving id: CGWindowID, to placement: Placement, in row: [BarWindow]) -> CGFloat? {
        guard let origin = row.first(where: { $0.id == id }),
              let rightEdge = row.last?.frame.maxX else { return nil }
        var target = row.filter { $0.id != id }
        guard let anchorIndex = target.firstIndex(where: { $0.id == placement.anchor }) else { return nil }
        target.insert(origin, at: placement.before ? anchorIndex : anchorIndex + 1)
        var x = rightEdge
        for item in target.reversed() {
            x -= item.frame.width
            if item.id == id { return x + item.frame.width / 2 }
        }
        return nil
    }

    static func dropPoint(for anchor: CGRect, before: Bool, inset: CGFloat = 0) -> CGPoint {
        let clamped = min(inset, anchor.width * 0.25)
        return CGPoint(x: before ? anchor.minX + clamped : anchor.maxX - clamped, y: anchor.midY)
    }

    static func primaryDropPlacement(drop: GridInsertion, split: CGWindowID,
                                     targetHidden: Bool, wasCollapsed: Bool) -> (placement: Placement, adjacent: Bool) {
        if wasCollapsed && targetHidden && drop.following == nil {
            return (Placement(anchor: split, before: true), true)
        }
        if wasCollapsed && !targetHidden && drop.preceding == nil {
            return (Placement(anchor: split, before: false), true)
        }
        return (drop.placement ?? Placement(anchor: split, before: targetHidden), drop.placement != nil)
    }

    static func alternateDropPlacement(drop: GridInsertion, split: CGWindowID,
                                       targetHidden: Bool, wasCollapsed: Bool) -> Placement? {
        if wasCollapsed && targetHidden && drop.following == nil, let previous = drop.preceding {
            return Placement(anchor: previous, before: false)
        }
        if wasCollapsed && !targetHidden && drop.preceding == nil, let next = drop.following {
            return Placement(anchor: next, before: true)
        }
        if let previous = drop.preceding, drop.following != nil {
            return Placement(anchor: previous, before: false)
        }
        if drop.preceding == nil && !targetHidden && wasCollapsed {
            return Placement(anchor: split, before: false)
        }
        if drop.following == nil && targetHidden {
            return Placement(anchor: split, before: true)
        }
        return nil
    }

    private static let moveLog = Logger(subsystem: "cn.melonkid.shed", category: "move")

    private func permitAllEvents(on source: CGEventSource) {
        let mask: CGEventFilterMask = [.permitLocalMouseEvents, .permitLocalKeyboardEvents, .permitSystemDefinedEvents]
        source.setLocalEventsFilterDuringSuppressionState(mask, state: .eventSuppressionStateRemoteMouseDrag)
        source.setLocalEventsFilterDuringSuppressionState(mask, state: .eventSuppressionStateSuppressionInterval)
        source.localEventsSuppressionInterval = 0
    }

    private func makeMenuBarEvent(type: CGEventType, point: CGPoint, window: CGWindowID,
                                  owner: pid_t, flags: CGEventFlags, source: CGEventSource) throws -> CGEvent {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: point, mouseButton: .left) else {
            throw ShedError("无法创建菜单栏拖动事件。")
        }
        event.flags = flags
        let userData = Int64(truncatingIfNeeded: Int(bitPattern: ObjectIdentifier(event)))
        event.setIntegerValueField(.eventSourceUserData, value: userData)
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(owner))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window))
        if let field = CGEventField(rawValue: 0x33) { event.setIntegerValueField(field, value: Int64(window)) }
        return event
    }

    /// Synchronize event delivery through `.cgSessionEventTap` and `postToPid(owner)`
    /// using short-lived event taps (same handshake as Ice), falling back to timed posts.
    private func deliverMenuBarEvent(_ event: CGEvent, owner: pid_t) async {
        let targetData = event.getIntegerValueField(.eventSourceUserData)
        let targetWin = event.getIntegerValueField(.mouseEventWindowUnderMousePointer)
        guard let nullEvent = CGEvent(source: nil) else {
            event.post(tap: .cgSessionEventTap)
            try? await Task.sleep(for: .milliseconds(20))
            event.postToPid(owner)
            return
        }
        let nullTag = Int64.random(in: 1...Int64.max)
        nullEvent.setIntegerValueField(.eventSourceUserData, value: nullTag)

        let delivered = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            var completed = false
            var tap1: SingleShotTap?
            var tap2: SingleShotTap?
            @MainActor func finish(_ ok: Bool) {
                guard !completed else { return }
                completed = true
                tap1?.stop()
                tap2?.stop()
                continuation.resume(returning: ok)
            }
            tap1 = SingleShotTap(pid: owner, tap: nil, options: .defaultTap, eventType: .null) { _, received in
                guard received.getIntegerValueField(.eventSourceUserData) == nullTag else { return false }
                tap1?.stop()
                event.post(tap: .cgSessionEventTap)
                return false
            }
            tap2 = SingleShotTap(pid: nil, tap: .cgSessionEventTap, options: .listenOnly, eventType: event.type) { _, received in
                guard received.getIntegerValueField(.eventSourceUserData) == targetData,
                      received.getIntegerValueField(.mouseEventWindowUnderMousePointer) == targetWin else {
                    return true
                }
                tap2?.stop()
                event.postToPid(owner)
                finish(true)
                return true
            }
            guard tap1 != nil, tap2 != nil else {
                finish(false)
                return
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(65))
                finish(false)
            }
            nullEvent.postToPid(owner)
        }

        if !delivered {
            event.post(tap: .cgSessionEventTap)
            try? await Task.sleep(for: .milliseconds(20))
            event.postToPid(owner)
        }
    }

    private enum DropAim {
        case liveAnchorInset(CGFloat)
        case targetCenter
        case compactedSeam
    }

    private func postMoveGesture(origin: BarWindow, anchor: BarWindow,
                                 to placement: Placement, adjacent: Bool,
                                 row initialRow: [BarWindow], aim: DropAim,
                                 eventSource: CGEventSource,
                                 customMatch: (@MainActor ([BarWindow]) -> Bool)? = nil) async throws -> Bool {
        guard let owner = origin.ownerPID else {
            throw ShedError("无法定位图标的菜单栏宿主。")
        }
        let gestureStart = ContinuousClock.now
        permitAllEvents(on: eventSource)
        let initialFrame = origin.frame
        // Keep `y` on the menu bar's horizontal midline! Using a large vertical `y` (like 20_000)
        // triggers macOS's drag-off-menubar poof removal on `.removalAllowed` status items!
        let outsideX = (NSScreen.screens.map { $0.frame.maxX }.max() ?? 2_000) + 2_000
        let startOut = CGPoint(x: outsideX, y: initialFrame.midY)
        let fallbackPoint = CGPoint(x: initialFrame.midX, y: initialFrame.midY)
        let downEvent = try makeMenuBarEvent(type: .leftMouseDown, point: startOut, window: origin.id,
                                             owner: owner, flags: .maskCommand, source: eventSource)

        await deliverMenuBarEvent(downEvent, owner: owner)
        // Give the status-item host one runloop frame to start Cmd-drag tracking, then read live anchor coordinates.
        try await Task.sleep(for: .milliseconds(12))
        let liveRow = (try? row()) ?? initialRow
        let liveOriginID = MenuWindows.resolveWindowID(origin.id, in: liveRow)
        let liveAnchorID = MenuWindows.resolveWindowID(placement.anchor, in: liveRow)
        let liveOrigin = liveRow.first(where: { $0.id == liveOriginID }) ?? origin
        let liveAnchor = liveRow.first(where: { $0.id == liveAnchorID }) ?? anchor
        let livePlacement = Placement(anchor: liveAnchor.id, before: placement.before)
        let fallbackUp = try makeMenuBarEvent(type: .leftMouseUp, point: fallbackPoint, window: liveOrigin.id,
                                              owner: owner, flags: [], source: eventSource)

        let end: CGPoint
        switch aim {
        case .liveAnchorInset(let inset):
            // `downEvent` at `outsideX` moves `origin` to the rightmost slot. If `origin` started
            // to the left of `anchor` and WindowServer hasn't published `anchor`'s leftward shift yet,
            // account for `anchor` shifting left by `origin.frame.width`.
            var effectiveAnchor = liveAnchor.frame
            if origin.frame.minX < anchor.frame.minX && abs(liveAnchor.frame.minX - anchor.frame.minX) <= 1 {
                effectiveAnchor = effectiveAnchor.offsetBy(dx: -origin.frame.width, dy: 0)
            }
            let isOuterEdge = (placement.before && liveRow.first?.id == liveAnchor.id) ||
                              (!placement.before && liveRow.last?.id == liveAnchor.id)
            let effectiveInset = isOuterEdge ? 0 : inset
            end = Self.dropPoint(for: effectiveAnchor, before: placement.before, inset: effectiveInset)
        case .targetCenter:
            if abs(liveOrigin.frame.minX) <= 5_000,
               let midX = Self.targetMidX(moving: liveOrigin.id, to: livePlacement, in: liveRow) {
                end = CGPoint(x: midX, y: liveAnchor.frame.midY)
            } else if let midX = Self.targetMidX(moving: origin.id, to: placement, in: initialRow) {
                end = CGPoint(x: midX, y: liveAnchor.frame.midY)
            } else {
                end = Self.dropPoint(for: liveAnchor.frame, before: placement.before)
            }
        case .compactedSeam:
            if abs(liveOrigin.frame.minX) > 5_000 {
                end = CGPoint(x: placement.before ? liveAnchor.frame.minX : liveAnchor.frame.maxX,
                              y: liveAnchor.frame.midY)
            } else if let seamX = Self.compactedSeamX(moving: liveOrigin.id, to: livePlacement, in: liveRow) {
                end = CGPoint(x: seamX, y: liveAnchor.frame.midY)
            } else if let seamX = Self.compactedSeamX(moving: origin.id, to: placement, in: initialRow) {
                end = CGPoint(x: seamX, y: liveAnchor.frame.midY)
            } else {
                end = Self.dropPoint(for: liveAnchor.frame, before: placement.before)
            }
        }

        let upEvent = try makeMenuBarEvent(type: .leftMouseUp, point: end, window: liveAnchor.id,
                                           owner: owner, flags: [], source: eventSource)
        let summary = "gesture aim=\(aim) origin=\(origin.id)->\(liveOrigin.id)@(\(Int(liveOrigin.frame.minX)),\(Int(liveOrigin.frame.minY)),w=\(Int(liveOrigin.frame.width))) anchor=\(anchor.id)->\(liveAnchor.id)@(\(Int(liveAnchor.frame.minX)),\(Int(liveAnchor.frame.minY)),w=\(Int(liveAnchor.frame.width))) before=\(placement.before) adj=\(adjacent) end=(\(String(format: "%.1f", end.x)),\(String(format: "%.1f", end.y)))"
        Self.moveLog.notice("\(summary, privacy: .public)")
        MoveDiagnosticLog.write(summary)

        await deliverMenuBarEvent(upEvent, owner: owner)

        for _ in 0..<15 {
            try await Task.sleep(for: .milliseconds(12))
            if let current = try? row() {
                let resolvedOriginID = MenuWindows.resolveWindowID(origin.id, in: current)
                let resolvedAnchorID = MenuWindows.resolveWindowID(placement.anchor, in: current)
                let resolvedPlacement = Placement(anchor: resolvedAnchorID, before: placement.before)
                let matched: Bool
                if let customMatch {
                    matched = customMatch(current)
                } else {
                    matched = resolvedPlacement.matches(resolvedOriginID, in: current, adjacent: adjacent)
                }
                if matched {
                    let ms = gestureStart.duration(to: .now).components
                    let elapsedMs = Double(ms.seconds) * 1000 + Double(ms.attoseconds) / 1e15
                    MoveDiagnosticLog.write(String(format: "  -> MATCHED in %.1fms origin=%u->%u anchor=%u->%u", elapsedMs, origin.id, resolvedOriginID, anchor.id, resolvedAnchorID))
                    return true
                }
            }
        }
        // Ensure `origin` is never left stranded off-screen if `upEvent` was dropped.
        if let current = try? row() {
            let resolvedOriginID = MenuWindows.resolveWindowID(origin.id, in: current)
            if let stranded = current.first(where: { $0.id == resolvedOriginID }),
               abs(stranded.frame.minX) > 8_000 {
                await deliverMenuBarEvent(fallbackUp, owner: owner)
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
        let afterDesc = (try? row().prefix(8).map { "\($0.id)@\(Int($0.frame.minX))" }.joined(separator: ",")) ?? ""
        MoveDiagnosticLog.write("  -> MISSED origin=\(origin.id) anchor=\(anchor.id) after=[\(afterDesc)]")
        Self.moveLog.notice("missed origin=\(origin.id) anchor=\(anchor.id)")
        return false
    }

    private func move(window rawID: CGWindowID, element: AXUIElement?, to rawPlacement: Placement, adjacent: Bool) async throws {
        var windows = try row()
        let id = MenuWindows.resolveWindowID(rawID, in: windows)
        let placement = Placement(anchor: MenuWindows.resolveWindowID(rawPlacement.anchor, in: windows),
                                  before: rawPlacement.before)
        if placement.matches(id, in: windows, adjacent: adjacent) { return }
        guard var origin = windows.first(where: { $0.id == id }),
              var anchor = windows.first(where: { $0.id == placement.anchor }) else {
            throw ShedError("菜单栏布局已变化，请刷新后重试。")
        }
        guard let eventSource = CGEventSource(stateID: .hidSystemState) else {
            throw ShedError("无法定位图标的菜单栏宿主。")
        }
        let cursor = CGEvent(source: nil)?.location
        // A session event or top-edge reveal can move the pointer. Always restore it.
        defer { if let cursor { CGWarpMouseCursorPosition(cursor) } }
        let display = displayInfo(for: windows).bounds
        // Attempt 1: drop directly into the target half of the live anchor frame.
        if try await postMoveGesture(origin: origin, anchor: anchor,
                                     to: placement, adjacent: adjacent,
                                     row: windows, aim: .liveAnchorInset(3), eventSource: eventSource) {
            return
        }
        // Attempt 2+: if retracted, reveal menu bar; then try edge, targetCenter, and compactedSeam fallbacks.
        let retracted = anchor.frame.minY < display.minY - 2
        if retracted, let revealed = await revealMenuBar(on: display, near: anchor.frame.midX) {
            windows = revealed
        } else {
            windows = try row()
        }
        var currentID = MenuWindows.resolveWindowID(rawID, in: windows)
        var currentPlacement = Placement(anchor: MenuWindows.resolveWindowID(rawPlacement.anchor, in: windows),
                                         before: rawPlacement.before)
        if currentPlacement.matches(currentID, in: windows, adjacent: adjacent) { return }
        for aim: DropAim in [.liveAnchorInset(1), .targetCenter, .compactedSeam] {
            currentID = MenuWindows.resolveWindowID(rawID, in: windows)
            currentPlacement = Placement(anchor: MenuWindows.resolveWindowID(rawPlacement.anchor, in: windows),
                                         before: rawPlacement.before)
            guard let nextOrigin = windows.first(where: { $0.id == currentID }),
                  let nextAnchor = windows.first(where: { $0.id == currentPlacement.anchor }) else { break }
            origin = nextOrigin
            anchor = nextAnchor
            if try await postMoveGesture(origin: origin, anchor: anchor,
                                         to: currentPlacement, adjacent: adjacent,
                                         row: windows, aim: aim, eventSource: eventSource) {
                return
            }
            windows = try row()
            currentID = MenuWindows.resolveWindowID(rawID, in: windows)
            currentPlacement = Placement(anchor: MenuWindows.resolveWindowID(rawPlacement.anchor, in: windows),
                                         before: rawPlacement.before)
            if currentPlacement.matches(currentID, in: windows, adjacent: adjacent) { return }
        }
        if retracted {
            throw ShedError("当前屏幕菜单栏处于自动隐藏状态，未能完成移动。请将指针移到当前屏幕顶边显示菜单栏后再试。")
        }
        throw ShedError("系统没有将图标移到目标位置，请检查当前菜单栏布局。")
    }

    /// Quartz screen coordinates. A whole status window must fit to the right
    /// of both the front app's menus and the display cutout.
    func presentationArea(for windows: [BarWindow]? = nil, frontPID: pid_t?) -> CGRect {
        let info = displayInfo(for: windows)
        let screen = info.bounds
        var left = screen.minX
        if let right = info.rightArea { left = max(left, right.minX) }
        if let pid = frontPID,
           let menu = attribute(AXUIElementCreateApplication(pid), kAXMenuBarAttribute),
           let children = attribute(menu as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] {
            for child in children {
                if let frame = axFrame(child), frame.intersects(screen) { left = max(left, frame.maxX) }
            }
        }
        return CGRect(x: left, y: screen.minY, width: max(0, screen.maxX - left), height: screen.height)
    }

    func revealIfRetracted(_ windows: [BarWindow]) async -> [BarWindow] {
        let display = displayInfo(for: windows).bounds
        guard let sample = windows.last, sample.frame.minY < display.minY - 2 else { return windows }
        let cursor = CGEvent(source: nil)?.location
        defer { if let cursor { CGWarpMouseCursorPosition(cursor) } }
        return await revealMenuBar(on: display, near: sample.frame.midX) ?? windows
    }

    static func canPresent(_ item: BarWindow, row: [BarWindow], area: CGRect) -> Bool {
        guard area.contains(item.frame) else { return false }
        return item.onScreen || !row.contains(where: { $0.onScreen })
    }

    func temporaryPlacement(for item: BarItem, windows: [BarWindow], area: CGRect) throws -> Placement {
        let startIndex: Int
        if divider.isVisible,
           let dividerID = try? ownID(divider, in: windows),
           let split = windows.firstIndex(where: { $0.id == dividerID }) {
            startIndex = split + 1
        } else {
            startIndex = 0
        }
        guard let anchor = windows.dropFirst(startIndex).first(where: {
            $0.id != item.id && Self.canPresent($0, row: windows, area: area) && $0.frame.minX - item.window.frame.width >= area.minX
        }) else { throw ShedError("顶部空间不足，无法临时显示这个图标。可以收起一个常驻项后再试。") }
        return Placement(anchor: anchor.id, before: true)
    }
}
