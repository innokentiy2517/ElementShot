import AppKit
import ShotCore
import QuartzCore

// Keep the full-resolution image on a single layer. Drawing it through
// NSImageView needlessly rasterized a second backing store at first display.
private final class FrozenView: NSView {
    var image: CGImage? { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.contents = image
        layer?.contentsGravity = .resize
        layer?.contentsScale = window?.backingScaleFactor ?? 1
    }
}

@MainActor
final class OverlayPanel: NSPanel {
    weak var session: CaptureSession?
    private let overlay: OverlayView
    private let frozen: FrozenView
    let displayBounds: CGRect
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(screen: Display, preferences: Preferences) {
        displayBounds = screen.bounds
        let local = CGRect(origin: .zero, size: screen.bounds.size)
        frozen = FrozenView(frame: local)
        overlay = OverlayView(frame: local, preferences: preferences)
        super.init(contentRect: screen.cocoaFrame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        hasShadow = false
        isOpaque = true
        hidesOnDeactivate = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        isMovable = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        frozen.wantsLayer = true
        frozen.layerContentsRedrawPolicy = .onSetNeedsDisplay
        frozen.addSubview(overlay)
        contentView = frozen
        setFrame(screen.cocoaFrame, display: false)
        setAccessibilityElement(false)
    }

    func prepareForDisplay() {
        render(rect: nil, label: nil, point: .zero)
        displayIfNeeded()
    }

    func attach(_ frame: Frame, to session: CaptureSession) {
        self.session = session
        frozen.image = frame.image
        frozen.updateLayer()
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func sendEvent(_ event: NSEvent) {
        // Use event coordinates for presses and drags (including cross-screen
        // drags). Hover reads the current global pointer, even for queued events.
        let local = event.locationInWindow
        let point = CGPoint(x: displayBounds.minX + local.x, y: displayBounds.maxY - local.y)
        switch event.type {
        case .mouseMoved, .mouseEntered: session?.syncPointer()
        case .leftMouseDown: session?.press(point)
        case .leftMouseDragged: session?.drag(point)
        case .leftMouseUp: session?.release(point)
        case .rightMouseDown, .otherMouseDown: break
        case .rightMouseUp, .otherMouseUp: session?.cancel()
        case .scrollWheel: session?.scroll(event)
        case .keyDown: session?.key(event)
        case .keyUp: break
        default: super.sendEvent(event)
        }
    }

    func render(rect: CGRect?, label: String?, point: CGPoint) {
        let local = rect?.offsetBy(dx: -displayBounds.minX, dy: -displayBounds.minY)
        overlay.render(rect: local, label: label,
                       pointer: CGPoint(x: point.x - displayBounds.minX, y: point.y - displayBounds.minY))
    }
}

private final class OverlayView: NSView {
    override var isFlipped: Bool { true }
    private let shade = CAShapeLayer()
    private let border = CAShapeLayer()
    private let pill = NSView()
    private let text = NSTextField(labelWithString: "")
    private var lastRect: CGRect?
    private var lastLabel: String?
    private var initialized = false

    init(frame: CGRect, preferences: Preferences) {
        super.init(frame: frame)
        wantsLayer = true
        shade.frame = bounds
        shade.fillRule = .evenOdd
        shade.fillColor = NSColor.black.withAlphaComponent(preferences.dim).cgColor
        border.frame = bounds
        border.lineWidth = preferences.line
        border.strokeColor = preferences.color.cgColor
        border.fillColor = nil
        border.shadowColor = NSColor.black.cgColor
        border.shadowOffset = .zero
        border.shadowRadius = 1.5
        border.shadowOpacity = 0.9
        layer?.addSublayer(shade)
        layer?.addSublayer(border)
        pill.wantsLayer = true
        pill.layer?.backgroundColor = NSColor(white: 0.07, alpha: 0.92).cgColor
        pill.layer?.cornerRadius = 8
        text.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        text.textColor = .white
        text.lineBreakMode = .byTruncatingTail
        pill.addSubview(text)
        addSubview(pill)
    }

    required init?(coder: NSCoder) { nil }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways,
                                                             .mouseMoved, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }

    func render(rect: CGRect?, label: String?, pointer: CGPoint) {
        if initialized && lastRect == rect && lastLabel == label &&
            (pill.isHidden || !pill.frame.insetBy(dx: -4, dy: -4).contains(pointer)) { return }
        initialized = true
        lastRect = rect
        lastLabel = label
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let mask = CGMutablePath()
        mask.addRect(bounds)
        if let rect, rect.intersects(bounds) {
            mask.addRect(rect)
            let inset = min(border.lineWidth / 2, min(rect.width, rect.height) / 2)
            border.path = CGPath(rect: rect.insetBy(dx: inset, dy: inset), transform: nil)
        } else { border.path = nil }
        shade.path = mask
        pill.isHidden = label == nil
        guard let label else { return }
        text.stringValue = label
        text.sizeToFit()
        let w = min(bounds.width - 16, text.frame.width + 22)
        let h = text.frame.height + 12
        let target = rect?.intersection(bounds) ?? bounds
        let top = bounds.minY + 45
        let bottom = bounds.maxY - h - 24
        let x = max(8, min(target.midX - w / 2, bounds.maxX - w - 8))
        var y = target.maxY + 10
        if y > bottom { y = target.minY - h - 10 }
        if y < top { y = bottom }
        if CGRect(x: x, y: y, width: w, height: h).insetBy(dx: -4, dy: -4).contains(pointer) {
            y = pointer.y < bounds.midY ? bottom : top
        }
        pill.frame = CGRect(x: x, y: y, width: w, height: h).integral
        text.frame = CGRect(x: 11, y: 6, width: w - 22, height: text.frame.height)
    }
}
