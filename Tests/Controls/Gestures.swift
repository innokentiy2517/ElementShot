import AppKit
import Carbon
import ShotCore

// Route real NSEvent values through an isolated session over a synthetic
// display image. Nothing is posted to another process or the clipboard.
@main
@MainActor
struct Gestures {
    enum CheckError: Error { case noDisplay, setup, unexpectedSelection(String) }
    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        // Process actual window occlusion and key-window notifications. An
        // async CLI run loop alone does not dispatch AppKit window events.
        Task { @MainActor in
            do {
                try await run()
                exit(0)
            } catch {
                print("FAIL  \(error)")
                exit(1)
            }
        }
        application.run()
    }

    private static func run() async throws {
        guard let display = Display.connected().first else { throw CheckError.noDisplay }
        let b = display.bounds
        let outer = CGRect(x: b.midX - 160, y: b.midY - 100, width: 320, height: 200).integral
        let button = CGRect(x: outer.minX + 30, y: outer.minY + 40, width: 110, height: 44)
        let sibling = button.offsetBy(dx: 145, dy: 0)
        guard let bitmap = CGContext(data: nil, width: Int(b.width), height: Int(b.height),
                                     bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CheckError.setup }
        bitmap.translateBy(x: 0, y: b.height)
        bitmap.scaleBy(x: 1, y: -1)
        for (area, gray) in [(b, 0.05), (outer, 0.3), (button, 0.82), (sibling, 0.65)] {
            bitmap.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
            bitmap.fill(area)
        }
        guard let image = bitmap.makeImage() else { throw CheckError.setup }
        let scene = Snapshot(desktop: Desktop([Frame(bounds: b, image: image)]), windows: [])
        let defaults = UserDefaults(suiteName: "local.elementshot.gestures.\(UUID().uuidString)")!
        defaults.setVolatileDomain(["line": 2.0, "dim": 0.3, "sensitivity": 0.7,
                                    "ax": false, "visual": true], forName: UserDefaults.argumentDomain)
        // The real preparation must not order blank windows, even if a
        // cancelled service replies with a valid image after cancellation.
        let slow = CapturePreparation { _ in
            try? await Task.sleep(for: .seconds(2))
            return scene
        }
        let pending = Task { try await slow.finish() }
        try await Task.sleep(for: .milliseconds(50))
        func overlays() -> [OverlayPanel] { NSApp.windows.compactMap { $0 as? OverlayPanel } }
        guard !overlays().isEmpty, overlays().allSatisfy({ !$0.isVisible }) else { throw CheckError.setup }
        pending.cancel()
        do {
            _ = try await pending.value
            throw CheckError.unexpectedSelection("Late grab accepted")
        } catch is CancellationError {}
        guard overlays().allSatisfy({ !$0.isVisible }) else { throw CheckError.setup }
        print("PASS  Cancel hidden panels before a late snapshot")

        let denied = CapturePreparation { _ in throw CapturePreparation.Failure.screenAccess }
        do {
            _ = try await denied.finish()
            throw CheckError.unexpectedSelection("Denied capture succeeded")
        } catch CapturePreparation.Failure.screenAccess {}
        guard overlays().allSatisfy({ !$0.isVisible }) else { throw CheckError.setup }
        print("PASS  Denied capture never shows an empty panel")

        var cancelled = false
        var failure: String?
        let session = CaptureSession(snapshot: scene, preferences: Preferences(defaults), mode: .smart) {
            area, error in
            cancelled = area == nil && error == nil
            failure = error
        }
        session.show(on: [display], started: Metrics.now)
        defer { session.cancel() }
        for _ in 0..<80 where session.detectedShapes < 3 {
            try await Task.sleep(for: .milliseconds(10))
        }
        func verify(_ r: CGRect, _ name: String) throws {
            if let failure { throw ShotError(failure) }
            guard session.rect == r else {
                throw CheckError.unexpectedSelection("\(name): expected \(r), actual \(String(describing: session.rect))")
            }
            print("PASS  \(name)")
        }
        func key(_ code: Int, shift: Bool = false) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [],
                                         timestamp: 0, windowNumber: 0, context: nil, characters: "",
                                         charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))!
            session.key(event)
        }
        func scroll(_ delta: Int32, phase: Int64 = 0, inertia: Int64 = 0) throws {
            let precise = phase != 0 || inertia != 0
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                                  wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0)
            else { throw CheckError.setup }
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: precise ? 1 : 0)
            if precise {
                cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(delta))
                cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
                cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: inertia)
            }
            guard let event = NSEvent(cgEvent: cg) else { throw CheckError.setup }
            session.scroll(event)
        }
        session.hover(CGPoint(x: button.midX, y: button.midY))
        try verify(button, "Visual target without AX")
        key(kVK_Tab)
        try verify(outer, "Tab selects parent")
        key(kVK_Tab, shift: true)
        try verify(button, "Shift-Tab restores child")
        try scroll(1)
        try verify(outer, "Wheel up")
        try scroll(-1)
        try verify(button, "Wheel down")
        try await Task.sleep(for: .milliseconds(180))
        try scroll(11, phase: 1)
        try scroll(0, phase: 4)
        try scroll(0, phase: 1)
        try scroll(7, phase: 2)
        try verify(button, "Short gestures do not accumulate across gestures")
        try scroll(12, phase: 2)
        try verify(outer, "Trackpad crosses threshold")
        try await Task.sleep(for: .milliseconds(180))
        try scroll(30, inertia: 2)
        try verify(outer, "Momentum ignored")
        session.hover(CGPoint(x: sibling.midX, y: sibling.midY))
        try verify(sibling, "Pointer leaves the original button")
        key(kVK_Escape)
        guard cancelled && NSApp.windows.compactMap({$0 as? OverlayPanel}).allSatisfy({!$0.isVisible})
        else { throw CheckError.unexpectedSelection("Escape") }
        print("PASS  Escape closes session")
    }
}
