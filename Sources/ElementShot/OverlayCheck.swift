import AppKit
import Carbon
import ShotCore
import ImageIO
import QuartzCore

/// One-shot diagnostics. Only --check-capture reads real pixels. Never
/// change user preferences, request permissions or use the general pasteboard.
@MainActor
final class OverlayCheck: NSObject {
    private var session: CaptureSession?
    private var failure: String?
    private let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
    private var frameTimes: [Double] = []
    private var hoverTimes: [Double] = []
    private var sampleArea = CGRect.zero

    @objc private func sample(_ link: CADisplayLink) {
        let t = Metrics.now
        let n = CGFloat(frameTimes.count)
        let point = CGPoint(x: sampleArea.midX + min(130, sampleArea.width / 3) * sin(n / 6),
                            y: sampleArea.midY + min(40, sampleArea.height / 3) * cos(n / 4))
        session?.hover(point)
        frameTimes.append(t)
        hoverTimes.append((Metrics.now - t) * 1000)
    }

    private func measureFrames(_ panel: OverlayPanel, in area: CGRect) async throws {
        sampleArea = area
        let link = panel.displayLink(target: self, selector: #selector(sample(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        defer { link.invalidate() }
        try await Task.sleep(for: .seconds(1))
        guard let first = frameTimes.first, let last = frameTimes.last, last > first else {
            throw ShotError("No visible display-link callbacks")
        }
        let hz = Double(frameTimes.count - 1) / (last - first)
        let p95 = hoverTimes.sorted()[Int(Double(hoverTimes.count - 1) * 0.95)]
        print(String(format: "Display link %.1f Hz, synchronous hover p95 %.3f ms, %d ticks",
                     hz, p95, frameTimes.count))
    }

    private func fixture(_ screens: [Display]) -> Snapshot {
        let frames = screens.compactMap { display -> Frame? in
            let bounds = display.bounds
            guard let context = CGContext(data: nil, width: Int(bounds.width), height: Int(bounds.height),
                                          bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            let center = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
            context.setFillColor(red: 0.09, green: 0.12, blue: 0.18, alpha: 1)
            context.fill(CGRect(origin: .zero, size: bounds.size))
            context.setFillColor(red: 0.2, green: 0.27, blue: 0.36, alpha: 1)
            context.fill(CGRect(x: center.x - 180, y: center.y - 90, width: 360, height: 180))
            context.setFillColor(red: 0.12, green: 0.65, blue: 0.94, alpha: 1)
            context.fill(CGRect(x: center.x - 60, y: center.y - 22, width: 120, height: 44))
            guard let image = context.makeImage() else { return nil }
            return Frame(bounds: bounds, image: image)
        }
        return Snapshot(desktop: Desktop(frames), windows: [])
    }

    func run(_ preparation: CapturePreparation?) {
        let start = preparation?.started ?? Metrics.now
        Task { [self] in
            do {
                if let preparation {
                    let (snapshot, panels, preferences) = try await preparation.finish()
                    try await check(snapshot, preparation.screens, start, true, panels, preferences)
                } else {
                    let screens = Display.connected()
                    try await check(fixture(screens), screens, start, false, nil, Preferences())
                }
                exit(0)
            } catch CapturePreparation.Failure.screenAccess {
                print("Screen recording permission missing")
                exit(1)
            } catch {
                session?.cancel()
                print(error.localizedDescription)
                exit(1)
            }
        }
    }

    // Include dyld and AppKit startup in a separate metric. The normal shortcut
    // operates in a running agent, so report request-to-visible independently.
    private func processAgeMS() -> Int? {
        var info = proc_bsdinfo()
        let bytes = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(getpid(), PROC_PIDTBSDINFO, 0, &info, bytes) == bytes else { return nil }
        let birth = Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1e6
        return Int(((Date().timeIntervalSince1970 - birth) * 1000).rounded(.up))
    }

    private func checkTarget(_ window: WindowInfo, in snapshot: Snapshot) async throws {
        let desktop = snapshot.desktop
        guard let session else { throw ShotError("Missing session") }
        var unique = [CGRect]()
        var fixedHits = 0
        var windowMatch = false
        let space = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: 0, context: nil, characters: " ", charactersIgnoringModifiers: " ",
                                     isARepeat: false, keyCode: UInt16(kVK_Space))!
        let area = window.rect.intersection(desktop.bounds)
        let probes = [(0.5, 0.5), (0.15, 0.5), (0.85, 0.5), (0.1, 0.07), (0.5, 0.12)]
        var points = probes.map { x, y in
            CGPoint(x: area.minX + x * area.width, y: area.minY + y * area.height)
        }
        // Sparse windows (e.g. an empty editor) can have no control at
        // any fixed grid point. Exercise real visual candidates as well.
        let candidates = session.visualItems.map(\.rect).filter { area.contains($0) && $0.width >= 12 }
        for r in candidates.prefix(6) { points.append(CGPoint(x: r.midX, y: r.midY)) }
        for (i, point) in points.enumerated() {
            guard snapshot.windows.first(where: { $0.rect.contains(point) }) == window else { continue }
            session.hover(point)
            try await Task.sleep(for: .milliseconds(60))
            if let r = session.rect, r.contains(point), r != area, area.contains(r), desktop.crop(r) != nil {
                if !unique.contains(r) { unique.append(r) }
                if i < probes.count { fixedHits += 1 }
            }
            session.key(space)
            if session.rect == area { windowMatch = true }
            session.key(space)
        }
        print("targetPID=\(window.pid) windowMatch=\(windowMatch) fixedHits=\(fixedHits) distinctCrops=\(unique.count)")
        guard windowMatch, !unique.isEmpty else { throw ShotError("Target selection check failed") }
    }

    private func check(_ snapshot: Snapshot, _ screens: [Display], _ start: Double, _ live: Bool,
                       _ prepared: [OverlayPanel]?, _ preferences: Preferences) async throws {
        let target = snapshot.windows.filter { $0.pid == foreground }.max {
            $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height
        }
        let front = target?.rect
        func area(on screen: Display) -> CGFloat {
            guard let front else { return 0 }
            let r = screen.bounds.intersection(front)
            return r.isEmpty ? 0 : r.width * r.height
        }
        guard let display = screens.max(by: { area(on: $0) < area(on: $1) }) else { throw ShotError("No displays") }
        session = CaptureSession(snapshot: snapshot, preferences: preferences, mode: .smart) {
            [weak self] _, error in self?.failure = error
        }
        session?.show(on: screens, started: start, prepared: prepared)
        let requestMS = Metrics.ms(start)
        let panels = NSApp.windows.compactMap { $0 as? OverlayPanel }
        let deadline = Metrics.now + 0.7
        func ready() -> Bool {
            !panels.isEmpty && panels.count == screens.count &&
                panels.allSatisfy { $0.isVisible && $0.isOnActiveSpace && $0.occlusionState.contains(.visible) }
        }
        while !ready() && Metrics.now < deadline {
            try await Task.sleep(for: .milliseconds(4))
        }
        guard ready() else { throw ShotError("Panels did not become visible") }
        let visibleMS = Int(((Metrics.now - start) * 1000).rounded(.up))
        if let age = processAgeMS() { print("processToVisible=\(age)ms") }
        try await Task.sleep(for: .milliseconds(520))
        let visible = panels.filter { $0.occlusionState.contains(.visible) && $0.isOnActiveSpace }
        let key = visible.contains(where: \.isKeyWindow)
        let overlap = front.map { display.bounds.intersection($0) } ?? .zero
        let sample = overlap.width >= 121 && overlap.height >= 55 ? overlap : display.bounds
        if CommandLine.arguments.contains("--benchmark"), let panel = visible.first(where: { $0.displayBounds == display.bounds }) {
            try await measureFrames(panel, in: sample)
        }
        let center = CGPoint(x: floor(sample.midX - 60), y: floor(sample.midY - 27))
        session?.hover(CGPoint(x: sample.midX, y: sample.midY))
        try await Task.sleep(for: .milliseconds(100))
        let smart = session?.rect != nil
        let shapes = session?.detectedShapes ?? 0
        let text = session?.detectedText ?? 0
        if live, let flag = CommandLine.arguments.firstIndex(of: "--expect-pid") {
            guard let target, CommandLine.arguments.indices.contains(flag + 1),
                  Int32(CommandLine.arguments[flag + 1]) == target.pid else {
                throw ShotError("Expected foreground window unavailable")
            }
            try await checkTarget(target, in: snapshot)
        }
        session?.press(center)
        session?.drag(CGPoint(x: center.x + 121, y: center.y + 55))
        let selected = session?.rect
        session?.cancel()
        let preserved = foreground == NSWorkspace.shared.frontmostApplication?.processIdentifier
        let closed = panels.allSatisfy { !$0.isVisible }
        print("displays=\(screens.count), visible=\(visible.count), key=\(key), " +
              "foregroundPreserved=\(preserved), closed=\(closed), order=\(requestMS)ms, visible=\(visibleMS)ms")
        print("contours=\(shapes), text=\(text), smartAtCenter=\(smart)")
        guard failure == nil, visible.count == screens.count, key, preserved, closed,
              let selected, selected == CGRect(origin: center, size: CGSize(width: 121, height: 55))
        else { throw ShotError(failure ?? "Overlay or manual selection check failed") }
        if live {
            print("AX trusted=\(AXIsProcessTrusted())")
            if AXIsProcessTrusted(), let window = target {
                let app = AXUIElementCreateApplication(window.pid)
                AXUIElementSetMessagingTimeout(app, 0.1)
                var focused: CFTypeRef?
                var fullScreen: CFTypeRef?
                if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focused) == .success,
                   let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() {
                    AXUIElementCopyAttributeValue(focused as! AXUIElement, "AXFullScreen" as CFString, &fullScreen)
                }
                let ax = AccessibilityDetector()
                var hits = 0
                for fraction in [0.15, 0.5, 0.85] {
                    let point = CGPoint(x: window.rect.minX + window.rect.width * fraction, y: window.rect.midY)
                    hits += await ax.elements(at: point, window: window).count
                }
                let full = (fullScreen as? Bool).map { String($0) } ?? "unknown"
                print("fullScreen=\(full), AX candidates at three points=\(hits)")
            }
        }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let exportStart = Metrics.now
        try await Output(clipboard: true, folder: nil).export(desktop: snapshot.desktop, rect: selected,
                                                            pasteboard: board.name)
        let elapsed = Metrics.ms(exportStart)
        let expected = snapshot.desktop.outputSize(selected)
        guard let data = board.data(forType: .png),
              let decoder = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(decoder, 0, nil),
              image.width == Int(expected.width), image.height == Int(expected.height)
        else { throw ShotError("PNG pasteboard round-trip failed") }
        print("private pasteboard PNG=\(image.width)x\(image.height), export=\(elapsed)ms")
    }
}
