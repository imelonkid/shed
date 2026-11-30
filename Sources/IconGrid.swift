import AppKit
import SwiftUI

@MainActor
private final class IconButton: NSButton {
    var item: BarItem!
    weak var model: PanelModel?
    var cachedSourceImage: NSImage?
    var hasPlaceholder = false
    private var tracking: NSTrackingArea?

    init() {
        super.init(frame: .zero)
        title = ""
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 7
        target = self
        action = #selector(choose)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { layer?.backgroundColor = NSColor.white.withAlphaComponent(0.09).cgColor }
    override func mouseExited(with event: NSEvent) { layer?.backgroundColor = nil }

    @objc private func choose() {
        guard let model, !model.busy, !model.pendingReturn else { return }
        if model.deleteMode { model.remove(item) } else { model.activate(item) }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Both destinations live in this panel. Track the pointer through release
    // so the same gesture cannot also activate the source status item.
    override func mouseDown(with event: NSEvent) {
        guard let window, let content = window.contentView, let model, !model.pendingReturn else { return }
        let source = item!
        let start = event.locationInWindow
        var grids = [IconGrid.Grid]()
        var trash: RemoveTarget.Target?
        func collect(_ view: NSView) {
            if let grid = view as? IconGrid.Grid {
                if grid.section != .fixed && !source.isFixed { grids.append(grid) }
                return
            }
            if let target = view as? RemoveTarget.Target { trash = target; return }
            for child in view.subviews { collect(child) }
        }
        collect(content)
        let sourceSection: PanelSection = model.hidden.contains(source.id) ? .hidden : .shown
        let hiddenGrid = grids.first { $0.section == .hidden }
        let shownGrid = grids.first { $0.section == .shown }
        let preview = NSImageView(frame: NSRect(x: 0, y: 0, width: 34, height: 27))
        preview.image = image
        preview.contentTintColor = contentTintColor
        preview.alphaValue = 0.8
        var dragging = false
        defer {
            preview.removeFromSuperview()
            grids.forEach { $0.insertion = nil }
            trash?.highlight(false)
            model.dragging = false
        }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .keyDown],
                                          until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            if next.type == .keyDown {
                if next.keyCode == 53 { return }
                continue
            }
            let point = next.locationInWindow
            if !dragging && hypot(point.x - start.x, point.y - start.y) >= 3 {
                dragging = true
                model.dragging = true
                content.addSubview(preview)
            }
            if dragging {
                let location = content.convert(point, from: nil)
                preview.setFrameOrigin(NSPoint(x: location.x - 17, y: location.y - 13))
                let overTrash = trash.map { target in
                    let local = target.convert(point, from: nil)
                    return target.bounds.contains(local) && target.visibleRect.contains(local)
                } == true
                trash?.highlight(overTrash)
                let hiddenRect = hiddenGrid.map { $0.convert($0.visibleRect.intersection($0.bounds), to: nil) } ?? .zero
                let shownRect = shownGrid.map { $0.convert($0.visibleRect.intersection($0.bounds), to: nil) } ?? .zero
                let resolved = IconGrid.resolveDropTarget(
                    pointInWindow: point,
                    sourceSection: sourceSection,
                    hiddenRectInWindow: hiddenRect,
                    hiddenCount: hiddenGrid?.itemCount ?? 0,
                    hiddenInsideIndex: { hiddenGrid.map { $0.index(at: $0.convert(point, from: nil)) } ?? 0 },
                    shownRectInWindow: shownRect,
                    shownCount: shownGrid?.itemCount ?? 0,
                    shownInsideIndex: { shownGrid.map { $0.index(at: $0.convert(point, from: nil)) } ?? 0 },
                    overTrash: overTrash
                )
                for grid in grids {
                    let local = grid.convert(point, from: nil)
                    let inside = grid.bounds.contains(local) && grid.visibleRect.contains(local) && !overTrash
                    grid.insertion = (resolved?.section == grid.section) ? resolved?.index : nil
                    if inside && next.type == .leftMouseDragged { _ = grid.autoscroll(with: next) }
                }
                if next.type == .leftMouseUp {
                    if overTrash {
                        model.remove(source)
                    } else if let resolved {
                        model.drop(source, hidden: resolved.section == .hidden, at: resolved.index)
                    }
                }
            } else if next.type == .leftMouseUp && bounds.contains(convert(point, from: nil)) {
                choose()
            }
            if next.type == .leftMouseUp { return }
        }
    }

}

struct IconGrid: NSViewRepresentable {
    struct DropTargetResolution: Equatable {
        let section: PanelSection
        let index: Int
    }

    static func resolveDropTarget(
        pointInWindow point: CGPoint,
        sourceSection: PanelSection,
        hiddenRectInWindow: CGRect,
        hiddenCount: Int,
        hiddenInsideIndex: () -> Int,
        shownRectInWindow: CGRect,
        shownCount: Int,
        shownInsideIndex: () -> Int,
        overTrash: Bool
    ) -> DropTargetResolution? {
        if overTrash { return nil }
        if !hiddenRectInWindow.isEmpty && hiddenRectInWindow.contains(point) {
            return DropTargetResolution(section: .hidden, index: hiddenInsideIndex())
        }
        if !shownRectInWindow.isEmpty && shownRectInWindow.contains(point) {
            return DropTargetResolution(section: .shown, index: shownInsideIndex())
        }
        guard !hiddenRectInWindow.isEmpty || !shownRectInWindow.isEmpty else { return nil }
        let splitX: CGFloat
        if !hiddenRectInWindow.isEmpty && !shownRectInWindow.isEmpty {
            splitX = (hiddenRectInWindow.maxX + shownRectInWindow.minX) / 2
        } else if !hiddenRectInWindow.isEmpty {
            splitX = hiddenRectInWindow.maxX
        } else {
            splitX = shownRectInWindow.minX
        }
        if sourceSection != .hidden && point.x < splitX {
            return DropTargetResolution(section: .hidden, index: hiddenCount)
        }
        if sourceSection != .shown && point.x >= splitX {
            return DropTargetResolution(section: .shown, index: shownCount)
        }
        return nil
    }

    static let rowHeight: CGFloat = 39
    let items: [BarItem]
    let section: PanelSection
    let columns: Int
    @ObservedObject var model: PanelModel

    func makeNSView(context: Context) -> Grid { Grid() }

    func updateNSView(_ grid: Grid, context: Context) {
        grid.configure(items, columns: columns, section: section, model: model)
    }

    final class Grid: NSView {
        private var buttons = [IconButton]()
        private var columns = 4
        fileprivate private(set) var section = PanelSection.shown
        private weak var model: PanelModel?
        fileprivate var insertion: Int? { didSet { needsDisplay = true } }
        fileprivate var itemCount: Int { buttons.count }
        override var isFlipped: Bool { true }

        init() {
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }

        func configure(_ items: [BarItem], columns: Int, section: PanelSection, model: PanelModel) {
            self.model = model
            self.columns = columns
            self.section = section
            var old = Dictionary(uniqueKeysWithValues: buttons.map { ($0.item.id, $0) })
            buttons = items.map { item in
                let button = old.removeValue(forKey: item.id) ?? IconButton()
                if button.superview == nil { addSubview(button) }
                button.item = item
                button.model = model
                let captured = model.images[item.id]
                if let source = captured {
                    if button.cachedSourceImage !== source {
                        button.cachedSourceImage = source
                        button.hasPlaceholder = false
                        if let icon = ItemCatalog.adaptForDarkPanel(source).copy() as? NSImage,
                           icon.size.height > 0, icon.size.width > 0 {
                            let scale = min(26 / icon.size.height, 34 / icon.size.width)
                            icon.size = NSSize(width: icon.size.width * scale, height: icon.size.height * scale)
                            button.image = icon
                            button.contentTintColor = nil
                        }
                    }
                } else if !button.hasPlaceholder {
                    button.cachedSourceImage = nil
                    button.hasPlaceholder = true
                    let placeholder = NSImage(systemSymbolName: "menubar.rectangle", accessibilityDescription: "暂未读取菜单栏图标")?
                        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .regular))
                    placeholder?.isTemplate = true
                    button.image = placeholder
                    button.contentTintColor = NSColor(white: 0.68, alpha: 0.85)
                }
                button.setAccessibilityLabel(item.name)
                var details = [item.name, section.rawValue]
                if captured == nil { details.append("暂未读取菜单栏图标") }
                if model.overflow.contains(item.id) { details.append("顶部未显示") }
                if item.source == nil { details.append("来源待识别") }
                button.toolTip = details.joined(separator: " · ")
                button.isEnabled = !model.pendingReturn
                return button
            }
            for button in old.values { button.removeFromSuperview() }
            layoutButtons()
            needsLayout = true
            needsDisplay = true
        }

        private func cell(_ index: Int) -> NSRect {
            let width = bounds.width / CGFloat(max(1, columns))
            return NSRect(x: CGFloat(index % columns) * width, y: CGFloat(index / columns) * IconGrid.rowHeight,
                          width: width, height: IconGrid.rowHeight)
        }

        private func layoutButtons() {
            guard bounds.width > 0, columns > 0 else { return }
            for (i, button) in buttons.enumerated() {
                button.frame = cell(i).insetBy(dx: 1, dy: 2)
            }
        }

        override func layout() {
            super.layout()
            layoutButtons()
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            guard let insertion else { return }
            NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
            NSBezierPath(roundedRect: visibleRect.intersection(bounds), xRadius: 8, yRadius: 8).fill()
            let afterFullRow = insertion == buttons.count && insertion > 0 && insertion.isMultiple(of: columns)
            let rect = cell(afterFullRow ? insertion - 1 : insertion)
            let x = afterFullRow ? rect.maxX - 4 : rect.minX + 1
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: CGRect(x: x, y: rect.minY + 5, width: 3, height: rect.height - 10), xRadius: 1.5, yRadius: 1.5).fill()
        }

        fileprivate func index(at p: NSPoint) -> Int {
            let row = Int(max(0, p.y) / IconGrid.rowHeight)
            let col = min(columns, Int(max(0, p.x) / max(1, bounds.width / CGFloat(columns)) + 0.5))
            return min(buttons.count, row * columns + col)
        }

        fileprivate func drop(_ item: BarItem, at point: NSPoint) {
            model?.drop(item, hidden: section == .hidden, at: index(at: point))
        }
    }
}

struct RemoveTarget: NSViewRepresentable {
    @ObservedObject var model: PanelModel
    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ button: Target, context: Context) {
        button.model = model
        button.contentTintColor = model.deleteMode ? .systemOrange : .secondaryLabelColor
    }

    final class Target: NSButton {
        weak var model: PanelModel?
        init() {
            super.init(frame: .zero)
            title = ""
            isBordered = false
            image = NSImage(systemSymbolName: "trash", accessibilityDescription: "移除图标")
            imagePosition = .imageOnly
            setAccessibilityLabel("移除图标")
            toolTip = "拖入图标以移除，或点此后选择图标"
            target = self
            action = #selector(toggleRemoval)
        }
        required init?(coder: NSCoder) { fatalError() }
        @objc private func toggleRemoval() { model?.deleteMode.toggle() }
    }
}
