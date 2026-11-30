import AppKit
import ApplicationServices
import ScreenCaptureKit

// WindowServer identifies menu extras even when they lie outside the visible strip.
// Keep the private declarations here for the macOS 26 prototype.
@_silgen_name("CGSMainConnectionID") private func connection() -> Int32
@_silgen_name("CGSGetWindowCount") private func windowCount(_ c: Int32, _ target: Int32, _ count: inout Int32) -> CGError
@_silgen_name("CGSGetProcessMenuBarWindowList") private func extraWindows(_ c: Int32, _ target: Int32, _ capacity: Int32, _ buffer: UnsafeMutablePointer<CGWindowID>, _ count: inout Int32) -> CGError

@_silgen_name("CGSGetActiveSpace") private func activeSpace(_ c: Int32) -> UInt64
@_silgen_name("CGSCopySpacesForWindows") private func spacesForWindows(_ c: Int32, _ mask: UInt32, _ windows: CFArray) -> Unmanaged<CFArray>?
@_silgen_name("CGSCopyManagedDisplaySpaces") private func copyDisplaySpaces(_ c: Int32) -> Unmanaged<CFArray>?

struct ShedError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct BarWindow: Identifiable {
    let id: CGWindowID
    let frame: CGRect
    let title: String
    let onScreen: Bool
    var ownerPID: pid_t? = nil
}

struct DisplaySpaceRow {
    let spaceID: UInt64
    let displayID: CGDirectDisplayID?
    let displayBounds: CGRect?
    let hasPermanentMenuBar: Bool
    let isActiveSpace: Bool
    let windows: [BarWindow]

    var isVisibleOnScreen: Bool {
        guard let bounds = displayBounds, let sample = windows.last else { return false }
        return sample.frame.minY >= bounds.minY - 2 && sample.frame.maxY <= bounds.maxY + 2
    }
}

enum MenuWindows {
    static func visibleRows() throws -> [DisplaySpaceRow] {
        var capacity: Int32 = 0
        let client = connection()
        guard windowCount(client, 0, &capacity) == .success, capacity > 0 else {
            throw ShedError("未能读取当前桌面的窗口数量。")
        }
        var ids = Array(repeating: CGWindowID(0), count: Int(capacity))
        var count: Int32 = 0
        guard extraWindows(client, 0, capacity, &ids, &count) == .success,
              let all = CGWindowListCopyWindowInfo(.optionAll, 0) as? [[String: Any]] else {
            throw ShedError("系统未返回菜单栏窗口。")
        }
        let active = activeSpace(client)
        var currentSpaces = [UInt64]()
        if let managed = copyDisplaySpaces(client)?.takeRetainedValue() as? [[String: Any]] {
            for entry in managed {
                if let current = entry["Current Space"] as? [String: Any],
                   let sid = (current["ManagedSpaceID"] as? NSNumber)?.uint64Value ?? (current["id64"] as? NSNumber)?.uint64Value,
                   !currentSpaces.contains(sid) {
                    currentSpaces.append(sid)
                }
            }
        }
        if !currentSpaces.contains(active) { currentSpaces.insert(active, at: 0) }

        var windowSpaces = [CGWindowID: Set<UInt64>]()
        var spaceLessIDs = Set<CGWindowID>()
        for id in ids.prefix(Int(count)) {
            let list = spacesForWindows(client, 7, [id] as CFArray)?.takeRetainedValue() as? [UInt64] ?? []
            if list.isEmpty {
                spaceLessIDs.insert(id)
            } else {
                let matched = Set(list).intersection(currentSpaces)
                if !matched.isEmpty { windowSpaces[id] = matched }
            }
        }

        let barWindows = all.compactMap { row -> BarWindow? in
            guard let id = row[kCGWindowNumber as String] as? CGWindowID,
                  windowSpaces[id] != nil || spaceLessIDs.contains(id),
                  let level = row[kCGWindowLayer as String] as? Int,
                  level != CGWindowLevelForKey(.mainMenuWindow),
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), !frame.isEmpty else { return nil }
            return BarWindow(id: id, frame: frame, title: row[kCGWindowName as String] as? String ?? "",
                             onScreen: row[kCGWindowIsOnscreen as String] as? Bool ?? false,
                             ownerPID: (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value)
        }

        let screens: [(id: CGDirectDisplayID, bounds: CGRect, permanentBar: Bool)] = NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
            let permanent = screen.frame.maxY - screen.visibleFrame.maxY >= 18
            return (id, CGDisplayBounds(id), permanent)
        }

        return currentSpaces.compactMap { sid -> DisplaySpaceRow? in
            let assigned = barWindows.filter { windowSpaces[$0.id]?.contains(sid) == true }
                .sorted { $0.frame.minX < $1.frame.minX }
            guard let anchor = assigned.last else { return nil }
            let spaceLess = barWindows.filter {
                spaceLessIDs.contains($0.id) &&
                abs($0.frame.minY - anchor.frame.minY) <= 2 &&
                abs($0.frame.height - anchor.frame.height) <= 2
            }
            let rowWindows = (assigned + spaceLess).sorted { $0.frame.minX < $1.frame.minX }
            let mid = CGPoint(x: anchor.frame.midX, y: anchor.frame.midY)
            let matched = screens.first { $0.bounds.contains(mid) }
                ?? screens.filter { anchor.frame.midX >= $0.bounds.minX && anchor.frame.midX <= $0.bounds.maxX }
                    .min { abs(anchor.frame.minY - $0.bounds.minY) < abs(anchor.frame.minY - $1.bounds.minY) }
            return DisplaySpaceRow(spaceID: sid, displayID: matched?.id, displayBounds: matched?.bounds,
                                   hasPermanentMenuBar: matched?.permanentBar ?? false,
                                   isActiveSpace: sid == active, windows: rowWindows)
        }
    }

    static func selectRow(from rows: [DisplaySpaceRow], preferredDisplay: CGDirectDisplayID? = nil) throws -> [BarWindow] {
        // 1. Preferred display if its menu bar stays permanently visible (won't auto-retract mid-drag).
        if let preferredDisplay,
           let preferredPermanent = rows.first(where: { $0.displayID == preferredDisplay && $0.hasPermanentMenuBar && $0.isVisibleOnScreen }) {
            return preferredPermanent.windows
        }
        // 2. Any connected display with a permanently visible menu bar (e.g. notched MacBook while external is fullscreen).
        if let permanentVisible = rows.first(where: { $0.hasPermanentMenuBar && $0.isVisibleOnScreen }) {
            return permanentVisible.windows
        }
        // 3. Preferred or active display if currently visible on screen.
        if let preferredDisplay,
           let preferredVisible = rows.first(where: { $0.displayID == preferredDisplay && $0.isVisibleOnScreen }) {
            return preferredVisible.windows
        }
        if let activeVisible = rows.first(where: { $0.isActiveSpace && $0.isVisibleOnScreen }) {
            return activeVisible.windows
        }
        if let anyVisible = rows.first(where: { $0.isVisibleOnScreen }) {
            return anyVisible.windows
        }
        if let preferredDisplay,
           let preferred = rows.first(where: { $0.displayID == preferredDisplay }) {
            return preferred.windows
        }
        if let active = rows.first(where: { $0.isActiveSpace }) {
            return active.windows
        }
        guard let first = rows.first else { throw ShedError("系统未返回菜单栏窗口。") }
        return first.windows
    }

    /// Translate `id` to its twin window in `target` if `id` came from another display's mirror row.
    static func resolveWindowID(_ id: CGWindowID, in target: [BarWindow]) -> CGWindowID {
        if target.contains(where: { $0.id == id }) { return id }
        guard let rows = try? visibleRows() else { return id }
        func sig(_ w: BarWindow) -> String { "\(w.ownerPID ?? 0)|\(Int(w.frame.width.rounded()))" }
        for row in rows where row.windows.contains(where: { $0.id == id }) {
            guard let sourceWin = row.windows.first(where: { $0.id == id }) else { break }
            let key = sig(sourceWin)
            let sourceGroup = row.windows.filter { sig($0) == key }
            let targetGroup = target.filter { sig($0) == key }
            if let rank = sourceGroup.firstIndex(where: { $0.id == id }),
               sourceGroup.count == targetGroup.count {
                return targetGroup[rank].id
            }
        }
        return id
    }

    static func list(preferredDisplay: CGDirectDisplayID? = nil) throws -> [BarWindow] {
        let rows = try visibleRows()
        return try selectRow(from: rows, preferredDisplay: preferredDisplay)
    }
}

func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
    return value
}

func axFrame(_ element: AXUIElement) -> CGRect? {
    guard let position = attribute(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
          let size = attribute(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
    var origin = CGPoint.zero
    var dimensions = CGSize.zero
    guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
          AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return nil }
    return CGRect(origin: origin, size: dimensions)
}

struct ItemSource {
    let pid: pid_t
    let bundle: String
    let name: String
    let element: AXUIElement
    let frame: CGRect
}

struct BarItem: Identifiable {
    let window: BarWindow
    let source: ItemSource?
    var id: CGWindowID { window.id }
    var isFixed: Bool { source != nil && !movable }
    var name: String {
        if let source { return source.name }
        return window.title.isEmpty ? "状态项 #\(id)" : window.title
    }
    var movable: Bool {
        guard let source else { return false }
        if source.bundle == "com.apple.controlcenter" {
            return !["Clock", "BentoBox", "BentoBox-0", "FaceTime", "AudioVideoModule"].contains(window.title)
                && !window.title.isEmpty
        }
        return source.bundle.lowercased() != "com.apple.screencaptureui"
    }
}

enum ItemCatalog {
    // Match the source app's AX extras to WindowServer geometry. On Tahoe the
    // window's owner PID often points at Control Center even for third-party extras,
    // and AX frames may belong to another display's mirror menu bar row.
    static func read(preferredDisplay: CGDirectDisplayID? = nil) throws -> [BarItem] {
        let rows = try MenuWindows.visibleRows()
        let windows = try MenuWindows.selectRow(from: rows, preferredDisplay: preferredDisplay)
        var sources = [ItemSource]()
        for app in NSWorkspace.shared.runningApplications where app.isFinishedLaunching && !app.isTerminated {
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.15)
            guard let bar = attribute(element, kAXExtrasMenuBarAttribute),
                  let children = attribute(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] else { continue }
            for child in children {
                guard let frame = axFrame(child) else { continue }
                let label = [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute]
                    .compactMap { attribute(child, $0) as? String }.first { !$0.isEmpty }
                sources.append(ItemSource(pid: app.processIdentifier, bundle: app.bundleIdentifier ?? "",
                                          name: label ?? app.localizedName ?? "菜单栏项目", element: child, frame: frame))
            }
        }
        func directMatch(_ window: BarWindow) -> ItemSource? {
            let matches = sources.filter { abs($0.frame.midX - window.frame.midX) <= 2 && abs($0.frame.midY - window.frame.midY) <= 2 }
            return matches.count == 1 ? matches[0] : nil
        }
        var resolved = [CGWindowID: ItemSource]()
        var canonicalTitle = [CGWindowID: String]()
        for window in windows {
            if let source = directMatch(window) { resolved[window.id] = source }
        }
        // Map any unresolved items (and active-space Control Center titles) from mirror display rows.
        // Note: on macOS 26, inactive-space mirror windows set `title` to bundleID or `""` instead of
        // `"Item-0"` / `"Clock"`, so match twins by `(ownerPID, roundedWidth)` + left-to-right rank.
        func signature(_ w: BarWindow) -> String {
            "\(w.ownerPID ?? 0)|\(Int(w.frame.width.rounded()))"
        }
        var targetBuckets = [String: [BarWindow]]()
        for w in windows { targetBuckets[signature(w), default: []].append(w) }
        let targetIds = Set(windows.map(\.id))
        for other in rows where Set(other.windows.map(\.id)) != targetIds {
            var otherBuckets = [String: [BarWindow]]()
            for w in other.windows { otherBuckets[signature(w), default: []].append(w) }
            for (sig, otherGroup) in otherBuckets {
                guard let targetGroup = targetBuckets[sig], targetGroup.count == otherGroup.count else { continue }
                for (otherWin, targetWin) in zip(otherGroup, targetGroup) {
                    if resolved[targetWin.id] == nil, let source = directMatch(otherWin) {
                        resolved[targetWin.id] = source
                    }
                    if (targetWin.title.isEmpty || other.isActiveSpace) && !otherWin.title.isEmpty {
                        canonicalTitle[targetWin.id] = otherWin.title
                    }
                }
            }
        }
        return windows.map { w in
            let finalWindow: BarWindow
            if let title = canonicalTitle[w.id], title != w.title {
                finalWindow = BarWindow(id: w.id, frame: w.frame, title: title, onScreen: w.onScreen, ownerPID: w.ownerPID)
            } else {
                finalWindow = w
            }
            return BarItem(window: finalWindow, source: resolved[w.id])
        }
    }

    static func statusImage(_ image: CGImage, size: CGSize) -> NSImage? {
        // Retracted hosted windows can return an entirely transparent or flat image.
        let width = 24, height = 12
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let hasDetail = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            for i in 4..<buffer.count where abs(Int(buffer[i]) - Int(buffer[i % 4])) > 8 { return true }
            return false
        }
        return hasDetail ? NSImage(cgImage: image, size: size) : nil
    }

    static func icon(_ window: SCWindow) async throws -> NSImage? {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.width = max(1, Int(window.frame.width * CGFloat(filter.pointPixelScale)))
        config.height = max(1, Int(window.frame.height * CGFloat(filter.pointPixelScale)))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return statusImage(image, size: window.frame.size)
    }

    /// Dark monochrome status icons (e.g. black-ink glyphs) nearly disappear on Shed's dark panel.
    /// Invert luminance while preserving premultiplied alpha; leave bright and colored icons untouched.
    static func adaptForDarkPanel(_ image: NSImage) -> NSImage {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        let width = cg.width, height = cg.height
        guard width > 0, height > 0 else { return image }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: colorSpace, bitmapInfo: bitmapInfo) else { return false }
            ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return image }
        var lumSum = 0.0, chromaSum = 0.0, opaqueCount = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Int(pixels[i + 3])
            guard a > 51 else { continue }
            let r = min(1.0, Double(pixels[i]) / Double(a))
            let g = min(1.0, Double(pixels[i + 1]) / Double(a))
            let b = min(1.0, Double(pixels[i + 2]) / Double(a))
            lumSum += 0.299 * r + 0.587 * g + 0.114 * b
            chromaSum += max(r, g, b) - min(r, g, b)
            opaqueCount += 1
        }
        guard opaqueCount > 0 else { return image }
        let avgLum = lumSum / Double(opaqueCount)
        let avgChroma = chromaSum / Double(opaqueCount)
        guard avgLum < 0.32 && avgChroma < 0.10 else { return image }
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = pixels[i + 3]
            guard a > 0 else { continue }
            pixels[i] = a >= pixels[i] ? a - pixels[i] : 0
            pixels[i + 1] = a >= pixels[i + 1] ? a - pixels[i + 1] : 0
            pixels[i + 2] = a >= pixels[i + 2] ? a - pixels[i + 2] : 0
        }
        guard let inverted = pixels.withUnsafeMutableBytes({ buffer -> CGImage? in
            guard let ctx = CGContext(data: buffer.baseAddress, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: colorSpace, bitmapInfo: bitmapInfo) else { return nil }
            return ctx.makeImage()
        }) else { return image }
        return NSImage(cgImage: inverted, size: image.size)
    }
}
