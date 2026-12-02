import AppKit
import ImageIO
import SwiftUI

actor ImageDecoder {
    private struct Key: Hashable {
        let asset: UUID
        let pixels: Int
        let index: Int
        let animated: Bool
    }

    private struct Entry {
        let image: CGImage
        let cost: Int
        var access: UInt64
    }

    private var cache: [Key: Entry] = [:]
    private var access: UInt64 = 0
    private var budget = 24 * 1024 * 1024

    func reduceCache(_ reduced: Bool) {
        budget = (reduced ? 8 : 24) * 1024 * 1024
        evict(animated: false)
        evict(animated: true)
    }

    func clear() { cache.removeAll() }

    private func evict(animated: Bool) {
        let group = cache.filter { $0.key.animated == animated }.sorted { $0.value.access < $1.value.access }
        var cost = group.reduce(0) { $0 + $1.value.cost }
        for (key, entry) in group where cost > budget {
            cache.removeValue(forKey: key)
            cost -= entry.cost
        }
    }

    func decode(asset: Asset, directory: URL, pixels: Int, index: Int) throws -> CGImage {
        try Task.checkCancellation()
        let key = Key(asset: asset.id, pixels: pixels, index: index, animated: asset.animated)
        access &+= 1
        if var entry = cache[key] {
            entry.access = access
            cache[key] = entry
            return entry.image
        }
        let image = try autoreleasepool {
            let url = directory.appendingPathComponent(asset.filename)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let result = CGImageSourceCreateThumbnailAtIndex(source, index, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: pixels,
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary) else { throw PicgetError.invalidImage }
            return result
        }
        try Task.checkCancellation()
        let (cost, overflow) = image.bytesPerRow.multipliedReportingOverflow(by: image.height)
        if !overflow, cost <= budget {
            cache[key] = Entry(image: image, cost: cost, access: access)
            if asset.animated {
                let recent = cache.filter { $0.key.asset == asset.id && $0.key.animated }
                    .sorted { $0.value.access > $1.value.access }
                for entry in recent.dropFirst(3) { cache.removeValue(forKey: entry.key) }
            }
            evict(animated: asset.animated)
        }
        return image
    }
}

@MainActor
final class DesktopWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(canvas: WidgetCanvas) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = Self.levelForEditing(false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        // Keep the widget in place during Show Desktop.
        collectionBehavior = [.stationary, .ignoresCycle, .fullScreenNone]
        contentView = canvas
    }

    static func levelForEditing(_ editing: Bool) -> NSWindow.Level {
        if editing { return .normal }
        return NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
    }

    func orderForEditing(_ editing: Bool) {
        let target = Self.levelForEditing(editing)
        guard level != target || !isVisible else { return }
        level = target
        if editing { orderFrontRegardless() }
        else { orderBack(nil) }
    }
}

@MainActor
private final class IndicatorOverlayView: NSView {
    let shape = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        shape.fillColor = nil
        shape.strokeColor = NSColor.white.withAlphaComponent(0.92).cgColor
        shape.lineWidth = 3.5
        shape.lineCap = .round
        shape.lineJoin = .round
        shape.shadowColor = NSColor.black.cgColor
        shape.shadowOpacity = 0.65
        shape.shadowRadius = 2.5
        shape.shadowOffset = .zero
        shape.opacity = 0
        layer?.addSublayer(shape)
    }

    required init?(coder: NSCoder) { return nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        shape.frame = bounds
    }
}

@MainActor
private final class NonHitVisualEffectView: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class PassthroughLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class SlideStepButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
private final class WidgetHostingView: NSHostingView<DesktopWidgetContent> {
    var allowInteraction = false
    weak var canvas: WidgetCanvas?
    private var downLocation: CGPoint?
    private var draggingCanvas = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard allowInteraction else { return nil }
        if let canvas, !canvas.handle(at: convert(point, to: canvas)).isEmpty {
            return nil
        }
        return super.hitTest(point)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        canvas?.menu(for: event)
    }

    override func mouseDown(with event: NSEvent) {
        downLocation = NSEvent.mouseLocation
        draggingCanvas = false
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let downLocation, let canvas else {
            super.mouseDragged(with: event)
            return
        }
        let delta = NSEvent.mouseLocation - downLocation
        if !draggingCanvas, hypot(delta.x, delta.y) >= WidgetCanvas.dragThreshold {
            if canvas.editing || !canvas.settings.locked {
                draggingCanvas = true
                canvas.beginExternalMove(at: downLocation)
            }
        }
        if draggingCanvas {
            canvas.continueExternalMove()
        } else {
            super.mouseDragged(with: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            downLocation = nil
            draggingCanvas = false
        }
        if draggingCanvas, let canvas {
            canvas.endExternalMove(with: event)
            return
        }
        super.mouseUp(with: event)
        if event.clickCount == 2 {
            canvas?.onDoubleClick?()
        }
    }
}

@MainActor
final class WidgetCanvas: NSView {
    static let dragThreshold: CGFloat = 4

    private let backdropContainer = NSView()
    private let glassView = NonHitVisualEffectView()
    private let colorLayer = CALayer()
    private let picture = CALayer()
    private let scrimLayer = CALayer()
    private let emptyLabel = PassthroughLabel(labelWithString: "")
    private let prevButton = SlideStepButton()
    private let nextButton = SlideStepButton()
    private let overlay = IndicatorOverlayView()
    private var hostingView: WidgetHostingView?
    private var imageSize = CGSize.zero
    private var pointerInside = false
    private var lastRenderDate = Date()
    private var lastReduced = false

    func present(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = image
        imageSize = image.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
        layoutPicture()
        CATransaction.commit()
    }

    var settings: Widget
    var editing = false
    var geometryChanged: ((CGRect) -> Void)?
    var snapMove: ((CGRect) -> CGRect)?
    var dropped: (([URL]) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onStepSlideshow: ((Int) -> Void)?
    var onToggleChecklistItem: ((UUID) -> Void)?
    var onToggleLock: (() -> Void)?
    var onDuplicate: (() -> Void)?
    var onHide: (() -> Void)?
    var onRequestDelete: (() -> Void)?

    private struct DragAnchor {
        let location: CGPoint
        let frame: CGRect
        let handle: ResizeEdge
        var moved: Bool
    }

    private var anchor: DragAnchor?
    private var hoveredHandle: ResizeEdge = []
    private var trackingArea: NSTrackingArea?

    private static let nwseCursor: NSCursor = {
        let sel = Selector(("_windowResizeNorthWestSouthEastCursor"))
        if NSCursor.responds(to: sel),
           let cursor = NSCursor.perform(sel)?.takeUnretainedValue() as? NSCursor {
            return cursor
        }
        return .arrow
    }()

    private static let neswCursor: NSCursor = {
        let sel = Selector(("_windowResizeNorthEastSouthWestCursor"))
        if NSCursor.responds(to: sel),
           let cursor = NSCursor.perform(sel)?.takeUnretainedValue() as? NSCursor {
            return cursor
        }
        return .arrow
    }()

    init(settings: Widget) {
        self.settings = settings
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous

        glassView.material = .hudWindow
        glassView.blendingMode = .behindWindow
        glassView.state = .active
        glassView.isHidden = true
        addSubview(glassView)

        backdropContainer.wantsLayer = true
        backdropContainer.layer?.addSublayer(colorLayer)
        picture.contentsGravity = .resize
        backdropContainer.layer?.addSublayer(picture)
        scrimLayer.backgroundColor = NSColor.black.withAlphaComponent(0.28).cgColor
        scrimLayer.isHidden = true
        backdropContainer.layer?.addSublayer(scrimLayer)
        addSubview(backdropContainer)

        emptyLabel.alignment = .center
        emptyLabel.font = .systemFont(ofSize: 13, weight: .medium)
        emptyLabel.textColor = NSColor.labelColor.withAlphaComponent(0.75)
        emptyLabel.isHidden = true
        addSubview(emptyLabel)

        configureStepButton(prevButton, symbol: "chevron.left", action: #selector(stepBackward))
        configureStepButton(nextButton, symbol: "chevron.right", action: #selector(stepForward))
        addSubview(prevButton)
        addSubview(nextButton)

        addSubview(overlay)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { return nil }

    private func configureStepButton(_ button: NSButton, symbol: String, action: Selector) {
        button.bezelStyle = .regularSquare
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.45).cgColor
        button.layer?.cornerRadius = 14
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.contentTintColor = .white
        button.target = self
        button.action = action
        button.isHidden = true
    }

    @objc private func stepBackward() { onStepSlideshow?(-1) }
    @objc private func stepForward() { onStepSlideshow?(1) }
    @objc private func contextEdit() { onDoubleClick?() }
    @objc private func contextToggleLock() { onToggleLock?() }
    @objc private func contextDuplicate() { onDuplicate?() }
    @objc private func contextHide() { onHide?() }
    @objc private func contextDelete() { onRequestDelete?() }

    override func menu(for event: NSEvent) -> NSMenu? {
        let language = InterfaceLanguage(rawValue: UserDefaults.standard.string(forKey: "interfaceLanguage") ?? "") ?? .english
        let tr: (String) -> String = { language.text($0) }

        let menu = NSMenu()
        let editItem = menu.addItem(withTitle: tr("Edit Widget…"), action: #selector(contextEdit), keyEquivalent: "")
        editItem.target = self

        if case .slideshow(let slideshow) = settings.kind, slideshow.assets.count > 1 {
            menu.addItem(.separator())
            let nextItem = menu.addItem(withTitle: tr("Next Image"), action: #selector(stepForward), keyEquivalent: "")
            nextItem.target = self
            let prevItem = menu.addItem(withTitle: tr("Previous Image"), action: #selector(stepBackward), keyEquivalent: "")
            prevItem.target = self
        }

        menu.addItem(.separator())
        let lockTitle = settings.locked ? tr("Unlock Position") : tr("Lock Position")
        let lockItem = menu.addItem(withTitle: lockTitle, action: #selector(contextToggleLock), keyEquivalent: "")
        lockItem.target = self

        let dupItem = menu.addItem(withTitle: tr("Duplicate Widget"), action: #selector(contextDuplicate), keyEquivalent: "")
        dupItem.target = self

        let hideItem = menu.addItem(withTitle: tr("Hide Widget"), action: #selector(contextHide), keyEquivalent: "")
        hideItem.target = self

        menu.addItem(.separator())
        let deleteItem = menu.addItem(withTitle: tr("Delete Widget…"), action: #selector(contextDelete), keyEquivalent: "")
        deleteItem.target = self
        return menu
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func layout() {
        super.layout()
        layoutPicture()
    }

    private var resizeZones: [(rect: CGRect, edge: ResizeEdge)] {
        let w = bounds.width
        let h = bounds.height
        let minSide = min(w, h)
        let edge = min(14, max(6, minSide / 4))
        let radius = settings.effectiveRadius(in: bounds.size)
        let corner = min(max(18, radius), minSide * 0.3)
        guard w > corner * 2, h > corner * 2 else { return [] }
        return [
            (CGRect(x: 0, y: 0, width: corner, height: corner), .bottomLeft),
            (CGRect(x: w - corner, y: 0, width: corner, height: corner), .bottomRight),
            (CGRect(x: 0, y: h - corner, width: corner, height: corner), .topLeft),
            (CGRect(x: w - corner, y: h - corner, width: corner, height: corner), .topRight),
            (CGRect(x: corner, y: 0, width: w - corner * 2, height: edge), .bottom),
            (CGRect(x: corner, y: h - edge, width: w - corner * 2, height: edge), .top),
            (CGRect(x: 0, y: corner, width: edge, height: h - corner * 2), .left),
            (CGRect(x: w - edge, y: corner, width: edge, height: h - corner * 2), .right)
        ]
    }

    func handle(at point: CGPoint) -> ResizeEdge {
        resizeZones.first(where: { $0.rect.contains(point) })?.edge ?? []
    }

    private func cursor(for handle: ResizeEdge) -> NSCursor? {
        guard !handle.isEmpty else { return nil }
        if #available(macOS 15.0, *) {
            switch handle {
            case .topLeft:     return .frameResize(position: .topLeft, directions: .all)
            case .topRight:    return .frameResize(position: .topRight, directions: .all)
            case .bottomLeft:  return .frameResize(position: .bottomLeft, directions: .all)
            case .bottomRight: return .frameResize(position: .bottomRight, directions: .all)
            case .left:        return .frameResize(position: .left, directions: .all)
            case .right:       return .frameResize(position: .right, directions: .all)
            case .top:         return .frameResize(position: .top, directions: .all)
            case .bottom:      return .frameResize(position: .bottom, directions: .all)
            default:           break
            }
        }
        switch handle {
        case .topLeft, .bottomRight: return Self.nwseCursor
        case .topRight, .bottomLeft: return Self.neswCursor
        case .left, .right:          return .resizeLeftRight
        case .top, .bottom:          return .resizeUpDown
        default:                     return nil
        }
    }

    private func updateIndicator() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let active = anchor?.handle ?? hoveredHandle
        guard (editing || !settings.locked), !active.isEmpty, bounds.width > 24, bounds.height > 24 else {
            overlay.shape.opacity = 0
            overlay.shape.path = nil
            return
        }

        let w = bounds.width
        let h = bounds.height
        let inset: CGFloat = 5
        let path = CGMutablePath()

        if active.isCorner {
            let maxReach = min(w, h) * 0.4 - inset
            let r = min(max(4, settings.effectiveRadius(in: bounds.size) - inset), maxReach)
            let reach = min(maxReach, r + min(12, min(w, h) * 0.1))

            switch active {
            case .bottomLeft:
                path.move(to: CGPoint(x: inset, y: inset + reach))
                path.addArc(tangent1End: CGPoint(x: inset, y: inset),
                            tangent2End: CGPoint(x: inset + reach, y: inset), radius: r)
                path.addLine(to: CGPoint(x: inset + reach, y: inset))
            case .bottomRight:
                path.move(to: CGPoint(x: w - inset - reach, y: inset))
                path.addArc(tangent1End: CGPoint(x: w - inset, y: inset),
                            tangent2End: CGPoint(x: w - inset, y: inset + reach), radius: r)
                path.addLine(to: CGPoint(x: w - inset, y: inset + reach))
            case .topLeft:
                path.move(to: CGPoint(x: inset, y: h - inset - reach))
                path.addArc(tangent1End: CGPoint(x: inset, y: h - inset),
                            tangent2End: CGPoint(x: inset + reach, y: h - inset), radius: r)
                path.addLine(to: CGPoint(x: inset + reach, y: h - inset))
            case .topRight:
                path.move(to: CGPoint(x: w - inset - reach, y: h - inset))
                path.addArc(tangent1End: CGPoint(x: w - inset, y: h - inset),
                            tangent2End: CGPoint(x: w - inset, y: h - inset - reach), radius: r)
                path.addLine(to: CGPoint(x: w - inset, y: h - inset - reach))
            default:
                break
            }
        } else {
            switch active {
            case .left, .right:
                let x = active == .left ? inset : w - inset
                let span = min(56, max(16, h * 0.35))
                let half = span / 2
                path.move(to: CGPoint(x: x, y: h / 2 - half))
                path.addLine(to: CGPoint(x: x, y: h / 2 + half))
            case .bottom, .top:
                let y = active == .bottom ? inset : h - inset
                let span = min(56, max(16, w * 0.35))
                let half = span / 2
                path.move(to: CGPoint(x: w / 2 - half, y: y))
                path.addLine(to: CGPoint(x: w / 2 + half, y: y))
            default:
                break
            }
        }

        overlay.frame = bounds
        overlay.shape.frame = bounds
        overlay.shape.path = path
        overlay.shape.opacity = 1
    }

    private func updateSlideshowControls() {
        let showStep: Bool
        if case .slideshow(let slideshow) = settings.kind, slideshow.assets.count > 1,
           pointerInside, anchor == nil, bounds.width >= 96, bounds.height >= 64,
           (!settings.clickThrough || editing) {
            showStep = true
        } else {
            showStep = false
        }
        prevButton.isHidden = !showStep
        nextButton.isHidden = !showStep
        if showStep {
            let buttonSize: CGFloat = 28
            let inset: CGFloat = 14
            let y = (bounds.height - buttonSize) / 2
            prevButton.frame = CGRect(x: inset, y: y, width: buttonSize, height: buttonSize)
            nextButton.frame = CGRect(x: bounds.width - inset - buttonSize, y: y, width: buttonSize, height: buttonSize)
        }
    }

    func refreshLiveContent(now: Date = Date(), reduced: Bool = false) {
        lastRenderDate = now
        lastReduced = reduced
        if settings.isMediaKind {
            if let hostingView {
                hostingView.removeFromSuperview()
                self.hostingView = nil
            }
            return
        }

        let language = InterfaceLanguage(rawValue: UserDefaults.standard.string(forKey: "interfaceLanguage") ?? "") ?? .english
        let root = DesktopWidgetContent(
            widget: settings,
            now: now,
            reduced: reduced,
            language: language,
            onToggleChecklistItem: { [weak self] itemID in self?.onToggleChecklistItem?(itemID) }
        )

        let interactiveChecklist: Bool
        if case .note(let note) = settings.kind, note.style == .checklist {
            interactiveChecklist = true
        } else {
            interactiveChecklist = false
        }

        if let hostingView {
            hostingView.rootView = root
            hostingView.allowInteraction = interactiveChecklist
            hostingView.frame = bounds
        } else {
            let view = WidgetHostingView(rootView: root)
            view.canvas = self
            view.allowInteraction = interactiveChecklist
            view.frame = bounds
            addSubview(view, positioned: .below, relativeTo: overlay)
            hostingView = view
        }
    }

    private func updateCursor(for event: NSEvent) {
        if let anchor {
            (cursor(for: anchor.handle) ?? .arrow).set()
            return
        }
        guard editing || !settings.locked else {
            hoveredHandle = []
            updateIndicator()
            NSCursor.arrow.set()
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let matched = handle(at: point)
        if hoveredHandle != matched {
            hoveredHandle = matched
            updateIndicator()
        }
        (cursor(for: matched) ?? .arrow).set()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard editing || !settings.locked else { return }

        for (rect, edge) in resizeZones {
            if let cursor = cursor(for: edge) {
                addCursorRect(rect, cursor: cursor)
            }
        }
    }

    func layoutPicture() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let interactive = !settings.clickThrough || editing
        // Non-zero alpha lets WindowServer deliver hover/drag events on transparent Fit margins.
        layer?.backgroundColor = interactive ? CGColor(gray: 0, alpha: 0.004) : nil
        layer?.cornerRadius = settings.effectiveRadius(in: bounds.size)
        window?.invalidateCursorRects(for: self)

        glassView.frame = bounds
        backdropContainer.frame = bounds
        colorLayer.frame = bounds
        scrimLayer.frame = bounds
        overlay.frame = bounds
        hostingView?.frame = bounds

        let emptySlideshow: Bool
        if case .slideshow(let slideshow) = settings.kind, slideshow.assets.isEmpty {
            emptySlideshow = true
        } else {
            emptySlideshow = false
        }

        if settings.isMediaKind {
            glassView.isHidden = !emptySlideshow
            colorLayer.isHidden = true
            scrimLayer.isHidden = true
            if emptySlideshow {
                let language = InterfaceLanguage(rawValue: UserDefaults.standard.string(forKey: "interfaceLanguage") ?? "") ?? .english
                emptyLabel.stringValue = language.text("Empty Slideshow")
                emptyLabel.isHidden = false
                emptyLabel.sizeToFit()
                let size = emptyLabel.frame.size
                emptyLabel.frame = CGRect(
                    x: (bounds.width - size.width) / 2,
                    y: (bounds.height - size.height) / 2,
                    width: size.width,
                    height: size.height
                )
            } else {
                emptyLabel.isHidden = true
            }
        } else {
            emptyLabel.isHidden = true
            switch settings.backdrop.style {
            case .clear:
                glassView.isHidden = true
                colorLayer.isHidden = true
                scrimLayer.isHidden = true
            case .glass:
                glassView.isHidden = false
                colorLayer.isHidden = true
                scrimLayer.isHidden = true
            case .color:
                glassView.isHidden = true
                colorLayer.isHidden = false
                colorLayer.backgroundColor = (NSColor(hex: settings.backdrop.colorHex) ?? NSColor.windowBackgroundColor).cgColor
                scrimLayer.isHidden = true
            case .image:
                let hasImage = imageSize.width > 0 && imageSize.height > 0
                glassView.isHidden = hasImage
                colorLayer.isHidden = true
                scrimLayer.isHidden = !hasImage
            }
        }

        updateIndicator()
        updateSlideshowControls()

        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            picture.isHidden = true
            return
        }
        picture.isHidden = false
        if !settings.isMediaKind {
            // Backdrop images fill cleanly behind non-media widgets.
            let scale = max(bounds.width / imageSize.width, bounds.height / imageSize.height)
            let width = imageSize.width * scale
            let height = imageSize.height * scale
            picture.frame = CGRect(x: (bounds.width - width) / 2, y: (bounds.height - height) / 2,
                                   width: width, height: height)
            return
        }
        if settings.mode == .stretch {
            picture.frame = bounds
            return
        }
        let horizontal = bounds.width / imageSize.width
        let vertical = bounds.height / imageSize.height
        let scale = settings.mode == .fit ? min(horizontal, vertical) : max(horizontal, vertical)
        let zoom = settings.mode == .crop ? settings.zoom : 1
        let width = imageSize.width * scale * zoom
        let height = imageSize.height * scale * zoom
        let x = settings.mode == .crop ? settings.cropX : 0
        let y = settings.mode == .crop ? settings.cropY : 0
        picture.frame = CGRect(x: (bounds.width - width) * (1 + x) / 2,
                               y: (bounds.height - height) * (1 + y) / 2, width: width, height: height)
    }

    var isDragging: Bool { anchor?.moved == true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { !settings.clickThrough || editing }

    override func mouseEntered(with event: NSEvent) {
        pointerInside = true
        updateSlideshowControls()
        updateCursor(for: event)
    }

    override func mouseMoved(with event: NSEvent) {
        if !pointerInside {
            pointerInside = true
            updateSlideshowControls()
        }
        updateCursor(for: event)
    }

    override func cursorUpdate(with event: NSEvent) {
        updateCursor(for: event)
    }

    override func mouseExited(with event: NSEvent) {
        pointerInside = false
        updateSlideshowControls()
        guard anchor == nil else { return }
        hoveredHandle = []
        updateIndicator()
        NSCursor.arrow.set()
    }

    func beginExternalMove(at screenLocation: CGPoint) {
        guard editing || !settings.locked, let window else { return }
        anchor = DragAnchor(location: screenLocation, frame: window.frame, handle: [], moved: true)
    }

    func continueExternalMove() {
        guard let anchor, let window else { return }
        let delta = NSEvent.mouseLocation - anchor.location
        let frame = Widget.draggedFrame(from: anchor.frame, delta: delta, edges: [], freeCorner: false)
        let proposed = snapMove?(frame) ?? frame
        window.setFrame(proposed, display: true)
    }

    func endExternalMove(with event: NSEvent) {
        guard let current = anchor, let window else { return }
        anchor = nil
        updateCursor(for: event)
        updateIndicator()
        if current.moved {
            geometryChanged?(window.frame)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let point = convert(event.locationInWindow, from: nil)
        let matchedHandle = (editing || !settings.locked) ? handle(at: point) : []
        if editing || !settings.locked {
            anchor = DragAnchor(location: NSEvent.mouseLocation, frame: window.frame, handle: matchedHandle, moved: !matchedHandle.isEmpty)
            hoveredHandle = matchedHandle
            updateIndicator()
            updateSlideshowControls()
            if !matchedHandle.isEmpty {
                NSApplication.shared.activate(ignoringOtherApps: true)
                if let cursor = cursor(for: matchedHandle) { cursor.set() }
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard var current = anchor, let window else { return }
        let delta = NSEvent.mouseLocation - current.location
        if !current.moved {
            guard hypot(delta.x, delta.y) >= Self.dragThreshold else { return }
            current.moved = true
            anchor = current
        }
        let frame = Widget.draggedFrame(
            from: current.frame,
            delta: delta,
            edges: current.handle,
            freeCorner: event.modifierFlags.contains(.shift)
        )
        if let cursor = cursor(for: current.handle) { cursor.set() }
        let proposed = current.handle.isEmpty ? snapMove?(frame) ?? frame : frame
        window.setFrame(proposed, display: true)
    }

    override func mouseUp(with event: NSEvent) {
        let current = anchor
        anchor = nil
        updateCursor(for: event)
        updateIndicator()
        updateSlideshowControls()
        if let current, current.moved, let window {
            geometryChanged?(window.frame)
            return
        }
        if event.clickCount == 2, current?.handle.isEmpty ?? true {
            onDoubleClick?()
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return false }
        dropped?(urls)
        return true
    }
}

private extension CGPoint {
    static func - (left: CGPoint, right: CGPoint) -> CGPoint {
        CGPoint(x: left.x - right.x, y: left.y - right.y)
    }
}

@MainActor
enum Displays {
    static func id(_ screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    static func screen(for frame: CGRect) -> NSScreen? {
        NSScreen.screens.max {
            let first = $0.frame.intersection(frame)
            let second = $1.frame.intersection(frame)
            return first.width * first.height < second.width * second.height
        }.flatMap { $0.frame.intersects(frame) ? $0 : nil } ?? NSScreen.main
    }

    static func position(_ widget: Widget) -> CGRect {
        let preferred = widget.display.flatMap { value in NSScreen.screens.first { id($0) == value } }
        guard let screen = preferred ?? (widget.display == nil ? self.screen(for: widget.frame) : NSScreen.main) else {
            return widget.frame
        }
        let bounds = screen.visibleFrame
        var frame = widget.frame
        if preferred != nil, let relative = widget.relativeOrigin {
            frame.origin = CGPoint(x: bounds.minX + relative.x * bounds.width,
                                   y: bounds.minY + relative.y * bounds.height)
        }
        frame.size.width = min(frame.width, bounds.width)
        frame.size.height = min(frame.height, bounds.height)
        frame.origin.x = min(bounds.maxX - frame.width, max(bounds.minX, frame.minX))
        frame.origin.y = min(bounds.maxY - frame.height, max(bounds.minY, frame.minY))
        return frame
    }
}
