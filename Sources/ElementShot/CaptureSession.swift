import AppKit
import Carbon
import OSLog
import QuartzCore
import ShotCore

enum Metrics {
    static let log = Logger(subsystem: "local.elementshot.app", category: "capture")
    static var now: Double { ProcessInfo.processInfo.systemUptime }
    static func ms(_ start: Double) -> Int { Int((now - start) * 1000) }
}

/// One explicit capture. No stream or previously captured frame is kept
/// while the menu bar agent is idle. Window creation stays on MainActor.
@MainActor
final class CapturePreparation {
    enum Failure: Error { case screenAccess }
    let started: Double
    let screens: [Display]
    private let grab: Task<Snapshot, Error>

    convenience init() {
        self.init { screens in
            guard CGPreflightScreenCaptureAccess() else { throw Failure.screenAccess }
            try Task.checkCancellation()
            return try await Snapshot.freeze(screens)
        }
    }

    init(freeze: @escaping @Sendable ([Display]) async throws -> Snapshot) {
        started = Metrics.now
        let connected = Display.connected()
        screens = connected
        grab = Task.detached(priority: .userInitiated) { try await freeze(connected) }
    }

    func finish() async throws -> (Snapshot, [OverlayPanel], Preferences) {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let preferences = Preferences()
            let panels = screens.map { OverlayPanel(screen: $0, preferences: preferences) }
            for panel in panels { panel.prepareForDisplay() }
            CATransaction.flush()
            let snapshot = try await grab.value
            try Task.checkCancellation()
            guard screens == Display.connected() else { throw ShotError("Изменился состав экранов.") }
            return (snapshot, panels, preferences)
        } onCancel: { [grab] in grab.cancel() }
    }

    deinit { grab.cancel() }
}

@MainActor
final class CaptureSession {
    private let snapshot: Snapshot
    private let preferences: Preferences
    private let onEnd: (CGRect?, String?) -> Void
    private var panels: [OverlayPanel] = []
    private var watchdog: Timer?
    private var cursorTimer: Timer?
    private var lastCursor: CGPoint?
    private var primaryTop: CGFloat = 0
    private var captureKeys: [HotKey] = []
    private var workers: [Task<Void, Never>] = []
    private let ax = AccessibilityDetector()
    private var lookup: Task<Void, Never>?
    private(set) var visualItems: [Candidate] = []
    private var nativeItems: [Candidate] = []
    private var lastWindow: WindowInfo?
    private var selection = Selection()
    private var mode: Mode
    private var point = CGPoint.zero
    private var down: CGPoint?
    private var overrideRect: CGRect?
    private var dragging = false
    private var finished = false
    private var lastInput = Metrics.now
    private var scrollDelta: CGFloat = 0
    private var lastScroll = 0.0
    private var lastLookup = 0.0
    private var overlayMS = 0
    private var axMS: Int?
    private var visualMS: Int?
    private var visibleScreen: CGRect? {
        snapshot.desktop.frames.first(where: { $0.bounds.contains(point) })?.bounds
    }
    private var window: WindowInfo? { snapshot.windows.first { $0.rect.contains(point) } }
    var detectedShapes: Int { visualItems.filter { $0.source == .shape }.count }
    var detectedText: Int { visualItems.filter { $0.source == .text }.count }
    var rect: CGRect? {
        if let overrideRect { return overrideRect }
        switch mode {
        case .smart: return selection.current?.rect
        case .manual: return nil
        case .window: return window?.rect.intersection(snapshot.desktop.bounds)
        case .screen: return visibleScreen
        }
    }

    init(snapshot: Snapshot, preferences: Preferences, mode: Mode,
         onEnd: @escaping (CGRect?, String?) -> Void) {
        self.snapshot = snapshot
        self.preferences = preferences
        self.mode = mode
        self.onEnd = onEnd
    }

    func show(on screens: [Display], started: Double, prepared: [OverlayPanel]? = nil) {
        guard !finished, panels.isEmpty else { return }
        panels = prepared ?? screens.map { OverlayPanel(screen: $0, preferences: preferences) }
        guard panels.count == screens.count else { return finish(nil, "Изменился состав экранов.") }
        for panel in panels {
            guard let frame = snapshot.desktop.frames.first(where: { $0.bounds == panel.displayBounds }) else {
                return finish(nil, "Экран отключён. Повторите захват.")
            }
            panel.attach(frame, to: self)
        }
        primaryTop = screens.first?.cocoaFrame.maxY ?? 0
        let cursor = cursorPosition
        guard let active = panels.first(where: { $0.displayBounds.contains(cursor) }) ?? panels.first else {
            return finish(nil, "Нет активного дисплея.")
        }
        lastCursor = cursor
        point = cursor
        render()
        for panel in panels { panel.orderFrontRegardless() }
        active.makeKey()
        for panel in panels { panel.displayIfNeeded() }
        // Submit the real frozen surfaces before Vision competes for the GPU.
        CATransaction.flush()
        startInput()
        overlayMS = Metrics.ms(started)
        if preferences.diagnostics { Metrics.log.notice("Overlay requested in \(self.overlayMS) ms") }
        hover(cursor)
        if preferences.visual || preferences.diagnostics {
            // Let WindowServer present the panels before Vision uses the GPU.
            // AX and interaction are already live. Bound the wait on occluded Spaces.
            workers.append(Task { [weak self] in
                for _ in 0..<12 {
                    guard let self, !self.finished, !Task.isCancelled else { return }
                    if self.panels.allSatisfy({ $0.isVisible && $0.isOnActiveSpace && $0.occlusionState.contains(.visible) }) {
                        if self.preferences.diagnostics {
                            Metrics.log.notice("Panels visible in \(Metrics.ms(started)) ms")
                        }
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(5))
                }
                guard let self, !self.finished, !Task.isCancelled else { return }
                if self.preferences.visual { self.analyze() }
            })
        }

        // If a system Space refuses the overlay, remove all input surfaces.
        // Also release them after inactivity, on display/Space changes or Esc.
        watchdog = .scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPanels() }
        }
    }

    private var cursorPosition: CGPoint {
        let p = NSEvent.mouseLocation
        return CGPoint(x: p.x, y: primaryTop - p.y)
    }

    private func startInput() {
        // A nonactivating panel in another app's Space may receive no mouseMoved
        // events. Sample only during capture. Both paths use the same cursor
        // position, so a delayed event can't rewind the selection or restart AX.
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncPointer() }
        }
        cursorTimer = timer
        RunLoop.main.add(timer, forMode: .common)

        captureKeys = HotKey.captureControls { [weak self] code, shift in
            self?.handleKey(code, shift: shift, option: false)
        }
    }

    func syncPointer() {
        guard !finished, down == nil, cursorTimer != nil else { return }
        let location = cursorPosition
        guard location != lastCursor else { return }
        lastCursor = location
        hover(location)
    }

    private func checkPanels() {
        guard panels.contains(where: \.isKeyWindow),
              panels.allSatisfy({ $0.isVisible && $0.isOnActiveSpace && $0.occlusionState.contains(.visible) })
        else {
            finish(nil, "Оверлей потерял фокус или недоступен в этом пространстве. Захват отменён.")
            return
        }
        if Metrics.now - lastInput > 90 { cancel() }
    }

    private func analyze() {
        let sensitivity = preferences.sensitivity
        for frame in snapshot.desktop.frames {
            let job = Task.detached(priority: .userInitiated) { [weak self] in
                let time = Metrics.now
                let shapes = VisualDetector.shapes(in: frame, sensitivity: sensitivity)
                guard !Task.isCancelled else { return }
                await self?.receive(shapes, elapsed: Metrics.ms(time))
                guard !Task.isCancelled else { return }
                let lines = await VisualDetector.text(in: frame)
                if !Task.isCancelled { await self?.receive(lines, elapsed: nil) }
            }
            workers.append(job)
        }
    }

    private func receive(_ items: [Candidate], elapsed: Int?) {
        guard !finished else { return }
        if let elapsed {
            visualMS = elapsed
            if preferences.diagnostics { Metrics.log.notice("Contours in \(elapsed) ms") }
        }
        visualItems.append(contentsOf: items)
        if down == nil { refresh() }
    }

    func hover(_ location: CGPoint) {
        guard !finished, down == nil else { return }
        lastInput = Metrics.now
        if let overrideRect, overrideRect.contains(location) {
            point = location
            render()
            return
        }
        overrideRect = nil
        point = location
        lookup?.cancel()
        let hit = window
        if lastWindow != hit { nativeItems = []; selection = Selection() }
        lastWindow = hit
        refresh()
        guard mode == .smart, preferences.ax, let hit else { return }
        let delay = max(0, 0.016 - (Metrics.now - lastLookup))
        lookup = Task { [weak self, ax] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            let start = Metrics.now
            self?.lastLookup = start
            let result = await ax.elements(at: location, window: hit)
            guard !Task.isCancelled, let self, !finished, down == nil, point == location else { return }
            axMS = Metrics.ms(start)
            nativeItems = result
            refresh()
        }
    }

    private func refresh() {
        if mode == .smart {
            let b = window?.rect.intersection(snapshot.desktop.bounds) ?? visibleScreen ?? snapshot.desktop.bounds
            // Avoid copying all contours and text on both screens on every move.
            var matches = visualItems.filter { $0.rect.contains(point) }
            matches.append(contentsOf: nativeItems)
            selection.update(at: point, in: b, candidates: matches)
        }
        render()
    }

    func press(_ location: CGPoint) {
        guard !finished, down == nil else { return }
        lastInput = Metrics.now
        if hypot(location.x - point.x, location.y - point.y) > 1 { hover(location) }
        lookup?.cancel()
        down = location
        dragging = false
    }

    func drag(_ location: CGPoint) {
        guard !finished, let start = down else { return }
        lastInput = Metrics.now
        guard dragging || hypot(location.x - start.x, location.y - start.y) >= 3 else { return }
        dragging = true
        point = location
        let area = CGRect(x: min(location.x, start.x), y: min(location.y, start.y),
                          width: max(1, abs(location.x - start.x)), height: max(1, abs(location.y - start.y)))
        overrideRect = area.intersection(snapshot.desktop.bounds)
        render()
    }

    func release(_ location: CGPoint) {
        guard !finished, down != nil else { return }
        drag(location)
        down = nil
        if let rect, !rect.isEmpty { finish(rect) }
        else { hover(location) }
    }

    private func cycle(_ step: Int) {
        guard mode == .smart, down == nil else { return }
        overrideRect = nil
        selection.cycle(step)
        render()
    }

    func scroll(_ event: NSEvent) {
        guard !finished, down == nil, mode == .smart, event.momentumPhase.isEmpty else { return }
        if !event.phase.intersection([.began, .ended, .cancelled]).isEmpty {
            scrollDelta = 0
        }
        if event.phase.contains(.cancelled) { return }
        let delta = event.scrollingDeltaY
        guard delta != 0 else { return }
        lastInput = Metrics.now
        syncPointer()
        if event.hasPreciseScrollingDeltas {
            if delta * scrollDelta < 0 { scrollDelta = 0 }
            scrollDelta += delta
            guard abs(scrollDelta) >= 16, lastInput - lastScroll > 0.14 else { return }
            scrollDelta = 0
        }
        lastScroll = lastInput
        cycle(delta > 0 ? 1 : -1)
    }

    func key(_ event: NSEvent) {
        if event.isARepeat, event.keyCode == kVK_Space { return }
        handleKey(Int(event.keyCode), shift: event.modifierFlags.contains(.shift),
                  option: event.modifierFlags.contains(.option))
    }

    private func handleKey(_ code: Int, shift: Bool, option: Bool) {
        guard !finished else { return }
        lastInput = Metrics.now
        if code == kVK_Escape { cancel(); return }
        guard down == nil else { return }
        syncPointer()
        switch code {
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if let rect, !rect.isEmpty { finish(rect) }
        case kVK_Tab: cycle(shift ? -1 : 1)
        case kVK_Space: setMode(mode == .window ? .smart : .window)
        case kVK_ANSI_1: setMode(.smart)
        case kVK_ANSI_2: setMode(.manual)
        case kVK_ANSI_3: setMode(.window)
        case kVK_ANSI_4: setMode(.screen)
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
            guard let rect else { return }
            let edge: Edge = code == kVK_LeftArrow ? .left : code == kVK_RightArrow ? .right :
                code == kVK_UpArrow ? .top : .bottom
            let amount: CGFloat = option ? 10 : 1
            overrideRect = adjusted(rect, within: snapshot.desktop.bounds, edge: edge, by: shift ? -amount : amount)
            render()
        default: break
        }
    }

    private func setMode(_ mode: Mode) {
        self.mode = mode
        overrideRect = nil
        hover(point)
    }

    private func render() {
        let r = rect
        var hint: String
        if let r, !r.isEmpty {
            let size = snapshot.desktop.outputSize(r)
            let label = overrideRect == nil ? mode.rawValue : Mode.manual.rawValue
            hint = "\(label)   \(Int(size.width)) × \(Int(size.height)) px"
            if mode == .smart, selection.chain.count > 1, overrideRect == nil {
                hint += "    Tab  \(selection.index + 1)/\(selection.chain.count)"
            }
            if preferences.diagnostics, let c = selection.current, mode == .smart {
                hint += "    \(c.source.rawValue) \(Int(c.confidence * 100))%"
            }
        } else {
            switch mode {
            case .window: hint = "Нет окна под курсором    Пробел  Элементы    Esc  Отмена"
            case .manual: hint = "Потяните для выделения    1  Элементы    Esc  Отмена"
            default: hint = "Потяните для выделения    Пробел  Окно    4  Экран    Esc  Отмена"
            }
        }
        if preferences.diagnostics {
            hint += "    Старт \(overlayMS) мс"
            if let visualMS { hint += "    Контуры \(visualMS) мс" }
            if let axMS { hint += "    AX \(axMS) мс" }
        }
        for panel in panels {
            panel.render(rect: r, label: panel.displayBounds.contains(point) ? hint : nil, point: point)
        }
    }

    func cancel() { finish(nil) }

    private func finish(_ selection: CGRect?, _ error: String? = nil) {
        guard !finished else { return }
        finished = true
        down = nil
        cursorTimer?.invalidate()
        cursorTimer = nil
        captureKeys.removeAll()
        watchdog?.invalidate()
        workers.forEach { $0.cancel() }
        lookup?.cancel()
        for panel in panels {
            panel.session = nil
            panel.orderOut(nil)
            panel.close()
        }
        panels = []
        onEnd(selection, error)
    }
}
