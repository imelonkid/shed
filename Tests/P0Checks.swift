import AppKit
import SwiftUI

@main
struct P0Checks {
    @MainActor private static func checkPanelSize(controls: MenuControl) {
        let model = PanelModel(controls: controls)
        let columns = min(6, max(2, model.iconsPerRow))
        func size(hidden: Int, shown: Int, fixed: Int = 0) -> CGSize {
            let fixedSource = ItemSource(pid: getpid(), bundle: "com.apple.controlcenter", name: "Clock",
                                         element: AXUIElementCreateApplication(getpid()), frame: .zero)
            var items = (0..<(hidden + shown)).map { index in
                BarItem(window: BarWindow(id: CGWindowID(index + 1), frame: .zero, title: "Fixture", onScreen: true), source: nil)
            }
            for offset in 0..<fixed {
                items.append(BarItem(window: BarWindow(id: CGWindowID(1000 + offset), frame: .zero, title: "Clock", onScreen: true),
                                     source: fixedSource))
            }
            model.items = items
            model.hidden = Set(model.items.prefix(hidden).map(\.id))
            let view = ShedPanel(model: model, fitWindow: { _ in }, quit: {})
            return NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 1000, height: 1000))
        }
        let empty = size(hidden: 0, shown: 0)
        let one = size(hidden: columns, shown: columns)
        let two = size(hidden: columns + 1, shown: columns)
        precondition(empty.height == one.height && empty.width == one.width)
        precondition(two.width == one.width && two.height - one.height == IconGrid.rowHeight)
        let withFixed = size(hidden: 1, shown: columns, fixed: 2)
        precondition(withFixed.width == one.width && withFixed.height > one.height && withFixed.height < two.height + 20)
        let five = size(hidden: 1, shown: 5 * columns)
        let six = size(hidden: 1, shown: 6 * columns)
        precondition(five == six && five.height - one.height == 4 * IconGrid.rowHeight)
        print("PASS: panel keeps symmetric column widths, places fixed items inside shown side and caps scroll height")
    }

    @MainActor private static func checkIconCacheAndPlaceholder(controls: MenuControl) throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("shed-icon-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let ctx = CGContext(data: nil, width: 68, height: 60, bitsPerComponent: 8, bytesPerRow: 68 * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.clear(CGRect(x: 0, y: 0, width: 68, height: 60))
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 16, y: 14, width: 36, height: 32))
        let icon = NSImage(cgImage: ctx.makeImage()!, size: NSSize(width: 34, height: 30))

        let wechatSource = ItemSource(pid: getpid(), bundle: "com.tencent.xinWeChat", name: "微信",
                                      element: AXUIElementCreateApplication(getpid()), frame: CGRect(x: 0, y: 0, width: 34, height: 30))
        let wechat = BarItem(window: BarWindow(id: 9001, frame: wechatSource.frame, title: "Item-0", onScreen: true, ownerPID: 500),
                             source: wechatSource)
        let ccWifiSource = ItemSource(pid: 600, bundle: "com.apple.controlcenter", name: "Wi-Fi",
                                      element: AXUIElementCreateApplication(getpid()), frame: CGRect(x: 34, y: 0, width: 34, height: 30))
        let ccWifi = BarItem(window: BarWindow(id: 9002, frame: ccWifiSource.frame, title: "WiFi", onScreen: true, ownerPID: 600),
                             source: ccWifiSource)

        let cache = IconCache(directory: tempDir)
        cache.storeBatch([(icon, wechat), (icon, ccWifi)], in: [wechat, ccWifi])

        // Survives window title change when hidden for the same window ID.
        let wechatUpdatedTitle = BarItem(window: BarWindow(id: 9001, frame: wechatSource.frame, title: "Item-1", onScreen: false, ownerPID: 500),
                                         source: wechatSource)
        precondition(cache.image(for: wechatUpdatedTitle, in: [wechatUpdatedTitle, ccWifi]) != nil)

        // Rejects window ID reuse by another owner or different ControlCenter item.
        let recycledOwner = BarItem(window: BarWindow(id: 9001, frame: wechatSource.frame, title: "Item-0", onScreen: false, ownerPID: 999),
                                    source: nil)
        precondition(cache.image(for: recycledOwner, in: [recycledOwner]) == nil)
        let ccBluetooth = BarItem(window: BarWindow(id: 9002, frame: ccWifiSource.frame, title: "Bluetooth", onScreen: false, ownerPID: 600),
                                  source: ccWifiSource)
        precondition(cache.image(for: ccBluetooth, in: [ccBluetooth]) == nil)

        // Persists across IconCache instances (app restarts) and recovers via stableKey when windowID changes.
        let reloaded = IconCache(directory: tempDir)
        let hitSameWindow = reloaded.image(for: wechatUpdatedTitle, in: [wechatUpdatedTitle, ccWifi])
        precondition(hitSameWindow != nil && hitSameWindow?.size == NSSize(width: 34, height: 30))
        let wechatRestarted = BarItem(window: BarWindow(id: 9555, frame: wechatSource.frame, title: "Item-0", onScreen: false, ownerPID: 501),
                                      source: ItemSource(pid: 501, bundle: "com.tencent.xinWeChat", name: "微信 (3)",
                                                         element: AXUIElementCreateApplication(getpid()), frame: wechatSource.frame))
        precondition(reloaded.image(for: wechatRestarted, in: [wechatRestarted, ccWifi]) != nil)

        // Multi-item third-party app with identical title must not collide via stableKey.
        let dupA = BarItem(window: BarWindow(id: 9101, frame: wechatSource.frame, title: "Item-0", onScreen: true, ownerPID: 700),
                           source: ItemSource(pid: 700, bundle: "com.example.multi", name: "Multi",
                                              element: AXUIElementCreateApplication(getpid()), frame: wechatSource.frame))
        let dupB = BarItem(window: BarWindow(id: 9102, frame: wechatSource.frame, title: "Item-0", onScreen: true, ownerPID: 700),
                           source: ItemSource(pid: 700, bundle: "com.example.multi", name: "Multi",
                                              element: AXUIElementCreateApplication(getpid()), frame: wechatSource.frame))
        precondition(IconCache.stableKey(for: dupA, in: [dupA, dupB]) == nil)

        // PanelModel restores cached images only when screen capture permission is granted.
        let model = PanelModel(controls: controls, iconCache: reloaded)
        model.capture = true
        precondition(model.restoreCachedImages(for: [wechatUpdatedTitle])[wechatUpdatedTitle.id] != nil)
        model.capture = false
        precondition(model.restoreCachedImages(for: [wechatUpdatedTitle]).isEmpty)

        // IconGrid shows placeholder + hint when unread (never Dock/app icon), and real cached image when present.
        let grid = IconGrid.Grid()
        grid.configure([wechat], columns: 1, section: .hidden, model: model)
        let button = grid.subviews.compactMap { $0 as? NSButton }.first!
        precondition(button.image?.isTemplate == true)
        precondition(button.toolTip?.contains("暂未读取菜单栏图标") == true)

        model.capture = true
        model.images[wechat.id] = icon
        grid.configure([wechat], columns: 1, section: .hidden, model: model)
        precondition(button.image?.isTemplate == false)
        precondition(button.toolTip?.contains("暂未读取菜单栏图标") == false)

        // Removing an item compacts remaining button frames immediately without leaving a gap.
        grid.frame = NSRect(x: 0, y: 0, width: 160, height: 78)
        let third = BarItem(window: BarWindow(id: 9003, frame: wechatSource.frame, title: "Item-0", onScreen: true, ownerPID: 500),
                            source: wechatSource)
        grid.configure([wechat, ccWifi, third], columns: 4, section: .shown, model: model)
        grid.configure([wechat, third], columns: 4, section: .shown, model: model)
        let frames = grid.subviews.compactMap { $0 as? NSButton }.map(\.frame).sorted { $0.minX < $1.minX }
        precondition(frames.count == 2 && abs(frames[0].minX - 1) < 0.5 && abs(frames[1].minX - 41) < 0.5)

        // Dark monochrome icon adapts to bright pixels for dark panel; bright and colored icons stay intact.
        let darkCtx = CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 80,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        darkCtx.clear(CGRect(x: 0, y: 0, width: 20, height: 20))
        darkCtx.setFillColor(red: 0.08, green: 0.08, blue: 0.08, alpha: 1)
        darkCtx.fill(CGRect(x: 4, y: 4, width: 12, height: 12))
        let darkIcon = NSImage(cgImage: darkCtx.makeImage()!, size: NSSize(width: 20, height: 20))
        let adapted = ItemCatalog.adaptForDarkPanel(darkIcon)
        let adaptedRep = NSBitmapImageRep(cgImage: adapted.cgImage(forProposedRect: nil, context: nil, hints: nil)!)
        let pixel = adaptedRep.colorAt(x: 10, y: 10)!.usingColorSpace(.sRGB)!
        precondition(pixel.redComponent > 0.85 && pixel.greenComponent > 0.85 && pixel.blueComponent > 0.85)
        print("PASS: menu bar icon cache persists, grid compacts on move, dark icons adapt and unread items use placeholder")
    }

    @MainActor private static func checkCrossDividerDropResolution() {
        let hiddenRect = CGRect(x: 18, y: 180, width: 160, height: 156)
        let shownRect = CGRect(x: 190, y: 232, width: 160, height: 104)
        // splitX = (178 + 190) / 2 = 184

        // 1. Inside hiddenGrid or shownGrid uses exact slot index.
        let inHidden = IconGrid.resolveDropTarget(
            pointInWindow: CGPoint(x: 60, y: 260), sourceSection: .shown,
            hiddenRectInWindow: hiddenRect, hiddenCount: 3, hiddenInsideIndex: { 1 },
            shownRectInWindow: shownRect, shownCount: 9, shownInsideIndex: { 4 }, overTrash: false)
        precondition(inHidden == .init(section: .hidden, index: 1))

        let inShown = IconGrid.resolveDropTarget(
            pointInWindow: CGPoint(x: 240, y: 260), sourceSection: .hidden,
            hiddenRectInWindow: hiddenRect, hiddenCount: 3, hiddenInsideIndex: { 1 },
            shownRectInWindow: shownRect, shownCount: 9, shownInsideIndex: { 4 }, overTrash: false)
        precondition(inShown == .init(section: .shown, index: 4))

        // 2. Shown icon dragged across splitX anywhere outside hiddenGrid (left outside panel, above, below, divider left half) -> appends to Hidden.
        for point in [CGPoint(x: -240, y: 260), CGPoint(x: 80, y: -90), CGPoint(x: 100, y: 520), CGPoint(x: 183, y: 100)] {
            let outLeft = IconGrid.resolveDropTarget(
                pointInWindow: point, sourceSection: .shown,
                hiddenRectInWindow: hiddenRect, hiddenCount: 3, hiddenInsideIndex: { 0 },
                shownRectInWindow: shownRect, shownCount: 9, shownInsideIndex: { 0 }, overTrash: false)
            precondition(outLeft == .init(section: .hidden, index: 3))
        }

        // 3. Hidden icon dragged across splitX anywhere outside shownGrid (right outside panel, fixed area, controls, divider right half) -> appends to Shown.
        for point in [CGPoint(x: 540, y: 260), CGPoint(x: 250, y: 195), CGPoint(x: 260, y: -40), CGPoint(x: 184, y: 100)] {
            let outRight = IconGrid.resolveDropTarget(
                pointInWindow: point, sourceSection: .hidden,
                hiddenRectInWindow: hiddenRect, hiddenCount: 3, hiddenInsideIndex: { 0 },
                shownRectInWindow: shownRect, shownCount: 9, shownInsideIndex: { 0 }, overTrash: false)
            precondition(outRight == .init(section: .shown, index: 9))
        }

        // 4. Dragging outside the grid on the SAME side without crossing splitX cancels cleanly (nil).
        let sameRight = IconGrid.resolveDropTarget(
            pointInWindow: CGPoint(x: 500, y: 260), sourceSection: .shown,
            hiddenRectInWindow: hiddenRect, hiddenCount: 3, hiddenInsideIndex: { 0 },
            shownRectInWindow: shownRect, shownCount: 9, shownInsideIndex: { 0 }, overTrash: false)
        precondition(sameRight == nil)

        let sameLeft = IconGrid.resolveDropTarget(
            pointInWindow: CGPoint(x: -150, y: 260), sourceSection: .hidden,
            hiddenRectInWindow: hiddenRect, hiddenCount: 3, hiddenInsideIndex: { 0 },
            shownRectInWindow: shownRect, shownCount: 9, shownInsideIndex: { 0 }, overTrash: false)
        precondition(sameLeft == nil)

        // 5. Hovering over Trash always yields nil so Trash removal wins.
        let trashHover = IconGrid.resolveDropTarget(
            pointInWindow: CGPoint(x: 340, y: 400), sourceSection: .hidden,
            hiddenRectInWindow: hiddenRect, hiddenCount: 3, hiddenInsideIndex: { 0 },
            shownRectInWindow: shownRect, shownCount: 9, shownInsideIndex: { 0 }, overTrash: true)
        precondition(trashHover == nil)
        print("PASS: cross-divider drop resolves anywhere past splitX including outside panel")
    }

    @MainActor static func main() throws {
        let windows = (1...3).map { index in
            BarWindow(id: UInt32(index), frame: CGRect(x: index * 30, y: 0, width: 26, height: 24),
                      title: "Item-\(index)", onScreen: true)
        }
        for window in windows {
            let place = try Placement.original(of: window.id, in: windows)
            precondition(place.matches(window.id, in: windows))
            precondition(!place.matches(window.id, in: Array(windows.reversed())))
        }
        precondition((try? Placement.original(of: 9, in: windows)) == nil)
        precondition((try? Placement.original(of: 1, in: [windows[0]])) == nil)
        let firstHide = FirstHideLayout(target: 1, divider: 2)
        precondition(firstHide.ready(windows))
        precondition(!firstHide.ready([windows[0], windows[2], windows[1]]))
        precondition(!firstHide.ready([windows[2], windows[0], windows[1]]))
        let leftOfLast = Placement(anchor: 3, before: true)
        precondition(leftOfLast.matches(1, in: windows, adjacent: false))
        precondition(!leftOfLast.matches(1, in: windows))
        let raw = CGContext(data: nil, width: 24, height: 12, bitsPerComponent: 8, bytesPerRow: 96,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let size = CGSize(width: 24, height: 12)
        raw.clear(CGRect(origin: .zero, size: size))
        precondition(ItemCatalog.statusImage(raw.makeImage()!, size: size) == nil)
        raw.setFillColor(gray: 1, alpha: 1)
        raw.fill(CGRect(x: 3, y: 3, width: 8, height: 8))
        precondition(ItemCatalog.statusImage(raw.makeImage()!, size: size) != nil)
        let source = ItemSource(pid: getpid(), bundle: "com.apple.controlcenter", name: "Clock",
                                element: AXUIElementCreateApplication(getpid()), frame: windows[0].frame)
        for title in ["Clock", "BentoBox-0", "AudioVideoModule", "FaceTime", ""] {
            let system = BarWindow(id: 44, frame: source.frame, title: title, onScreen: true)
            precondition(!BarItem(window: system, source: source).movable)
        }
        precondition(!BarItem(window: windows[0], source: nil).movable)
        print("PASS: original placement, changed order, missing anchor and restricted items")

        let order: [CGWindowID] = [1, 2, 3]
        for index in [1, 2] {
            precondition(GridInsertion(source: 2, destination: order, index: index).unchanged)
        }
        let forward = GridInsertion(source: 1, destination: order, index: 3)
        precondition(!forward.unchanged && forward.placement?.anchor == 3 && forward.placement?.before == false)
        let backward = GridInsertion(source: 3, destination: order, index: 0)
        precondition(backward.placement?.anchor == 1 && backward.placement?.before == true)
        let empty = GridInsertion(source: 4, destination: [], index: 0)
        precondition(!empty.unchanged && empty.placement == nil)
        let between = GridInsertion(source: 4, destination: order, index: 1)
        precondition(between.placement?.anchor == 2 && between.placement?.before == true)
        precondition(forward.index == 2 && forward.expected == [2, 3, 1])
        precondition(backward.index == 0 && backward.expected == [3, 1, 2])
        precondition(between.index == 1 && between.expected == [1, 4, 2, 3])
        precondition(empty.index == 0 && empty.expected == [4])
        let splitID: CGWindowID = 99
        let appendHidden = GridInsertion(source: 126, destination: [5020], index: 1)
        let appendPlan = MenuControl.primaryDropPlacement(drop: appendHidden, split: splitID, targetHidden: true, wasCollapsed: true)
        precondition(appendPlan.placement.anchor == splitID && appendPlan.placement.before && appendPlan.adjacent)
        let appendAlt = MenuControl.alternateDropPlacement(drop: appendHidden, split: splitID, targetHidden: true, wasCollapsed: true)
        precondition(appendAlt?.anchor == 5020 && appendAlt?.before == false)
        let prependShown = GridInsertion(source: 5020, destination: [126, 116], index: 0)
        let prependPlan = MenuControl.primaryDropPlacement(drop: prependShown, split: splitID, targetHidden: false, wasCollapsed: true)
        precondition(prependPlan.placement.anchor == splitID && !prependPlan.placement.before && prependPlan.adjacent)
        let splitRect = CGRect(x: -640, y: -201, width: 26, height: 30)
        let leftEdge = MenuControl.dropPoint(for: splitRect, before: true)
        let rightEdge = MenuControl.dropPoint(for: splitRect, before: false)
        precondition(leftEdge.x == splitRect.minX && rightEdge.x == splitRect.maxX)
        let leftHalf = MenuControl.dropPoint(for: splitRect, before: true, inset: 4)
        let rightHalf = MenuControl.dropPoint(for: splitRect, before: false, inset: 4)
        precondition(leftHalf.x > splitRect.minX && leftHalf.x < splitRect.midX)
        precondition(rightHalf.x > splitRect.midX && rightHalf.x < splitRect.maxX)
        let sampleRow = [
            BarWindow(id: 10, frame: CGRect(x: 673, y: 0, width: 93, height: 33), title: "Wide", onScreen: true),
            BarWindow(id: 20, frame: CGRect(x: 766, y: 0, width: 26, height: 33), title: "Split", onScreen: true),
            BarWindow(id: 30, frame: CGRect(x: 792, y: 0, width: 68, height: 33), title: "Next", onScreen: true),
        ]
        // Moving wide (93) to right of narrow split (26) places wide at [699, 792] -> midX = 745.5.
        let wideAfterSplit = MenuControl.targetMidX(moving: 10, to: Placement(anchor: 20, before: false), in: sampleRow)
        precondition(wideAfterSplit == 745.5)
        // Moving next (68) to left of split (26) places next at [766, 834] -> midX = 800.
        let nextBeforeSplit = MenuControl.targetMidX(moving: 30, to: Placement(anchor: 20, before: true), in: sampleRow)
        precondition(nextBeforeSplit == 800.0)
        // Compacted seam after lifting wide (93): split (26) stays at [766, 792] -> after split = 792.
        let seamAfterSplit = MenuControl.compactedSeamX(moving: 10, to: Placement(anchor: 20, before: false), in: sampleRow)
        precondition(seamAfterSplit == 792.0)
        // Compacted seam after lifting next (68): split (26) shifts right to [834, 860] -> before split = 834.
        let seamBeforeSplit = MenuControl.compactedSeamX(moving: 30, to: Placement(anchor: 20, before: true), in: sampleRow)
        precondition(seamBeforeSplit == 834.0)
        print("PASS: same-column reorder, boundary divider placements, compactedSeamX/targetMidX and empty destination")

        let screen = CGRect(x: -1920, y: -139, width: 1920, height: 1080)
        func retracted(_ x: CGFloat) -> BarWindow {
            BarWindow(id: 1, frame: CGRect(x: x, y: -201, width: 40, height: 30), title: "", onScreen: false)
        }
        let retractedRow = [retracted(-1910), retracted(-1960)]
        for item in retractedRow {
            precondition(!MenuControl.canPresent(item, row: retractedRow, area: screen))
        }
        let builtIn = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let builtInRight = CGRect(x: 848, y: 0, width: 664, height: 33)
        let displays: [(bounds: CGRect, rightArea: CGRect?)] = [(builtIn, builtInRight), (screen, nil)]
        let retractedExternal = CGRect(x: -149, y: -201, width: 44, height: 30)
        let matchedExternal = MenuControl.matchDisplay(anchor: retractedExternal, displays: displays)
        precondition(matchedExternal?.bounds == screen && matchedExternal?.rightArea == nil)
        let visibleBuiltIn = CGRect(x: 1365, y: 0, width: 44, height: 33)
        let matchedBuiltIn = MenuControl.matchDisplay(anchor: visibleBuiltIn, displays: displays)
        precondition(matchedBuiltIn?.bounds == builtIn && matchedBuiltIn?.rightArea == builtInRight)
        let extRow = DisplaySpaceRow(spaceID: 62, displayID: 2, displayBounds: screen, hasPermanentMenuBar: false,
                                     isActiveSpace: true, windows: retractedRow)
        let builtInWin = [BarWindow(id: 99, frame: visibleBuiltIn, title: "ShedEntry", onScreen: true)]
        let mainRow = DisplaySpaceRow(spaceID: 184, displayID: 1, displayBounds: builtIn, hasPermanentMenuBar: true,
                                      isActiveSpace: false, windows: builtInWin)
        let selected = try MenuWindows.selectRow(from: [extRow, mainRow], preferredDisplay: 2)
        precondition(selected.map(\.id) == [99])
        let usable = CGRect(x: 848, y: 0, width: 664, height: 982)
        func hosted(_ x: CGFloat, onScreen: Bool = false) -> BarWindow {
            BarWindow(id: 2, frame: CGRect(x: x, y: 0, width: 40, height: 33), title: "", onScreen: onScreen)
        }
        let row = [hosted(665), hosted(834), hosted(848), hosted(1468)]
        precondition(!MenuControl.canPresent(row[0], row: row, area: usable))
        precondition(!MenuControl.canPresent(row[1], row: row, area: usable))
        precondition(MenuControl.canPresent(row[2], row: row, area: usable))
        precondition(MenuControl.canPresent(row[3], row: row, area: usable))
        precondition(!MenuControl.canPresent(row[3], row: row + [hosted(910, onScreen: true)], area: usable))
        print("PASS: retracted external row, cutout, and hosted windows at the visible display edge")

        // Register our own two temporary controls and exercise the exact lookup
        // used by the panel. No third-party status item is moved or clicked.
        NSApplication.shared.setActivationPolicy(.accessory)
        let controls = MenuControl()
        defer {
            NSStatusBar.system.removeStatusItem(controls.divider)
            NSStatusBar.system.removeStatusItem(controls.entry)
        }
        precondition(controls.divider.button?.title == "")
        controls.divider.isVisible = true
        let deadline = Date().addingTimeInterval(4)
        var located = false
        repeat {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            if let row = try? controls.row(),
               let entry = try? controls.ownID(controls.entry, in: row),
               let divider = try? controls.ownID(controls.divider, in: row) {
                located = entry != divider
            }
        } while !located && Date() < deadline
        guard located else {
            print("FAIL: controls not resolved after registration. AppKit frames:",
                  controls.entry.button?.window?.frame as Any, controls.divider.button?.window?.frame as Any)
            exit(1)
        }
        controls.setCollapsed(false)
        precondition(!controls.divider.isVisible)
        print("PASS: resolved both hosted control windows and verified invisible spacer hides when uncollapsed")
        let entryIcon = MenuControl.entryIcon()
        precondition(entryIcon.isTemplate && entryIcon.cgImage(forProposedRect: nil, context: nil, hints: nil) != nil)
        checkPanelSize(controls: controls)
        try checkIconCacheAndPlaceholder(controls: controls)
        checkCrossDividerDropResolution()

        // Neither synthetic window exists. The move must fail before posting any mouse event.
        let model = PanelModel(controls: controls)
        let fixtures = [CGWindowID.max - 1, CGWindowID.max].map { id in
            BarItem(window: BarWindow(id: id, frame: source.frame, title: "Fixture-\(id)", onScreen: true),
                    source: source)
        }
        model.accessible = true
        let fixed = BarItem(window: BarWindow(id: 44, frame: source.frame, title: "Clock", onScreen: true), source: source)
        let unidentified = BarItem(window: windows[0], source: nil)
        model.items = [fixed, fixtures[0], unidentified, fixtures[1]]
        let dragged = fixtures[1]
        model.hidden = [dragged.id, fixed.id]
        precondition(model.group(.fixed).map(\.id) == [fixed.id])
        precondition(model.group(.hidden).map(\.id) == [dragged.id])
        precondition(model.group(.shown).map(\.id) == [fixtures[0].id, unidentified.id])
        model.drop(fixed, hidden: false, at: 0)
        precondition(!model.busy && model.group(.fixed).map(\.id) == [fixed.id])
        print("PASS: fixed items use their own row and unresolved items keep their reorder slot")

        // Instantaneous zero-lag Hidden -> Hidden reorder without touching WindowServer or setting `busy`.
        model.items = [fixed, fixtures[0], unidentified, fixtures[1]]
        model.hidden = [fixtures[0].id, fixtures[1].id, fixed.id]
        model.hiddenOrder = [fixtures[0].id, fixtures[1].id]
        precondition(model.group(.hidden).map(\.id) == [fixtures[0].id, fixtures[1].id])
        model.drop(fixtures[1], hidden: true, at: 0)
        precondition(!model.busy && model.group(.hidden).map(\.id) == [fixtures[1].id, fixtures[0].id])
        print("PASS: hidden-to-hidden reorder updates synchronously with zero WindowServer lag")

        model.items = [fixed, fixtures[0], unidentified, fixtures[1]]
        model.hidden = [dragged.id, fixed.id]
        model.hiddenOrder = [dragged.id]
        var rolledBack = false
        let observation = model.$message.sink { error in
            if !error.isEmpty { rolledBack = model.group(.hidden).map(\.id) == [dragged.id] }
        }
        model.drop(dragged, hidden: false, at: 0)
        precondition(model.busy && model.group(.hidden).isEmpty)
        precondition(model.group(.shown).map(\.id) == [dragged.id, fixtures[0].id, unidentified.id])
        let moveDeadline = Date().addingTimeInterval(5)
        while model.busy && Date() < moveDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        precondition(!model.busy && rolledBack && !model.message.isEmpty)
        observation.cancel()
        print("PASS: cross-column drop appears synchronously and rolls back when the system move fails")

        // Read-only integration check. No capture, AX requests or event posting.
        let live = try MenuWindows.list()
        if live.isEmpty && ProcessInfo.processInfo.environment["CI"] != nil {
            print("SKIP: headless CI has no active Space menu windows")
        } else {
            precondition(!live.isEmpty, "WindowServer returned no menu extras in the active Space")
            precondition(Set(live.map(\.id)).count == live.count)
            print("PASS: active Space returned \(live.count) distinct menu windows")
        }
    }
}
