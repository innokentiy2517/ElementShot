import AppKit
import Carbon
import ImageIO
import ShotCore

// Direct, in-process calls only. No UI events are posted to the system.
@main
@MainActor
struct Controls {
    private static func key(_ code: Int, _ flags: NSEvent.ModifierFlags = [], repeating: Bool = false) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                         windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                         isARepeat: repeating, keyCode: UInt16(code))!
    }

    private static func expect(_ condition: Bool, line: UInt = #line) throws {
        if !condition { throw ShotError("FAIL  Controls.swift, line \(line)") }
    }

    static func main() async throws {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        let left = bounds.offsetBy(dx: -800, dy: -100)
        let context = CGContext(data: nil, width: 800, height: 600, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 0.1, green: 0.3, blue: 0.6, alpha: 1)
        context.fill(bounds)
        let image = context.makeImage()!
        let desktop = Desktop([Frame(bounds: bounds, image: image), Frame(bounds: left, image: image)])
        let window = CGRect(x: 32, y: 32, width: 400, height: 280)
        let snapshot = Snapshot(desktop: desktop, windows: [WindowInfo(pid: getpid(), rect: window),
                                                           WindowInfo(pid: getpid(), rect: bounds)])
        Preferences.register()
        let settings = Preferences()
        let mouse = CGPoint(x: 120, y: 120)
        var events: [CGRect?] = []
        func start(_ mode: Mode) -> CaptureSession {
            let capture = CaptureSession(snapshot: snapshot, preferences: settings, mode: mode) { area, _ in
                events.append(area)
            }
            capture.hover(mouse)
            return capture
        }

        let click = start(.smart)
        try expect(click.rect == nil)
        click.key(key(kVK_Space))
        try expect(click.rect == window)
        click.press(mouse)
        click.release(mouse)
        click.cancel()
        try expect(events.count == 1 && events[0] == window)
        print("PASS  Space, topmost window, click, single completion")

        let arrows = start(.window)
        arrows.key(key(kVK_LeftArrow))
        arrows.key(key(kVK_DownArrow, [.shift, .option]))
        arrows.key(key(kVK_Return))
        try expect(events.count == 2 && events[1] == CGRect(x: 31, y: 32, width: 401, height: 270))
        print("PASS  Arrow, Shift + Option, Return")

        let drag = start(.screen)
        drag.press(mouse)
        drag.drag(CGPoint(x: -30, y: 64))
        drag.release(CGPoint(x: -30, y: 64))
        let wanted = CGRect(x: -30, y: 64, width: 150, height: 56)
        try expect(events.count == 3 && events[2] == wanted)
        print("PASS  Reverse drag spanning two screens")

        let modes = start(.manual)
        modes.key(key(kVK_ANSI_3))
        try expect(modes.rect == window)
        modes.key(key(kVK_ANSI_1))
        try expect(modes.rect == nil)
        modes.key(key(kVK_ANSI_4))
        modes.hover(CGPoint(x: -55, y: 100))
        try expect(modes.rect == left)
        modes.key(key(kVK_ANSI_2))
        modes.press(mouse)
        modes.drag(CGPoint(x: 290, y: 180))
        modes.key(key(kVK_Escape))
        modes.release(CGPoint(x: 290, y: 180))
        try expect(events.count == 4 && events[3] == nil)
        print("PASS  Modes 1–4, second display, Escape during drag")

        let repeatKey = start(.smart)
        repeatKey.key(key(kVK_Space))
        repeatKey.key(key(kVK_Space, repeating: true))
        try expect(repeatKey.rect == window)
        repeatKey.key(key(kVK_Space))
        try expect(repeatKey.rect == nil)
        repeatKey.cancel()
        print("PASS  Held Space does not oscillate between modes")

        let frozen = start(.window)
        frozen.cancel()
        frozen.press(mouse)
        frozen.drag(CGPoint(x: 156, y: 189))
        try expect(frozen.rect == window)
        try expect(events.count == 6)
        print("PASS  Closed sessions ignore delayed input")

        let testDefaults = UserDefaults(suiteName: "local.elementshot.checks.\(UUID().uuidString)")!
        testDefaults.setVolatileDomain(["line": 0.0, "dim": 3.0, "sensitivity": -1.0,
                                        "save": true, "path": ""], forName: UserDefaults.argumentDomain)
        let clamped = Preferences(testDefaults)
        try expect(clamped.line == 1 && clamped.dim == 0.8 && clamped.sensitivity == 0)
        try expect(clamped.output.folder?.path == Preferences.defaultPath)
        print("PASS  Invalid settings have safe values")

        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/output-checks/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let output = Output(clipboard: false, folder: folder)
        try await output.export(desktop: desktop, rect: wanted)
        try await output.export(desktop: desktop, rect: wanted)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        try expect(files.count == 2)
        for file in files {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let png = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { throw ShotError("Invalid PNG") }
            try expect(file.pathExtension == "png" && png.width == 150 && png.height == 56)
        }
        print("PASS  Two distinct PNG files decoded at 150 × 56")

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let noFolder = folder.appendingPathComponent("does-not-exist")
        let partial = Output(clipboard: true, folder: noFolder)
        do {
            try await partial.export(desktop: desktop, rect: wanted, pasteboard: board.name)
            throw Failure.expectedMissingFolder
        } catch let error as ShotError {
            try expect(error.message.contains("буфере обмена"))
            try expect(board.data(forType: .png) != nil)
        }
        print("PASS  Missing output folder preserves clipboard PNG")

        let revision = board.changeCount
        do {
            try await partial.export(desktop: desktop, rect: .zero, pasteboard: board.name)
            throw Failure.expectedEmptyCrop
        } catch is ShotError { try expect(board.changeCount == revision) }
        print("PASS  Invalid crop leaves clipboard untouched")

        if CommandLine.arguments.contains("--benchmark") {
            let frameBounds = CGRect(x: 0, y: 0, width: 1512, height: 982)
            let bitmap = CGContext(data: nil, width: 3024, height: 1964, bitsPerComponent: 8,
                                   bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            bitmap.scaleBy(x: 2, y: 2)
            bitmap.setFillColor(red: 0.95, green: 0.96, blue: 1, alpha: 1)
            bitmap.fill(frameBounds)
            for index in 0..<72 {
                let box = CGRect(x: 14 + (index % 8) * 186, y: 20 + (index / 8) * 106, width: 165, height: 88)
                bitmap.setFillColor(red: 0.2, green: 0.55, blue: 0.88, alpha: 1)
                bitmap.fill(box)
                bitmap.setFillColor(red: 0.95, green: 0.96, blue: 1, alpha: 1)
                bitmap.fill(box.insetBy(dx: 20, dy: 28))
            }
            let big = Desktop([Frame(bounds: frameBounds, image: bitmap.makeImage()!)])
            let copy = Output(clipboard: true, folder: nil)
            var times = [Int]()
            for _ in 0..<7 {
                let start = Metrics.now
                try await copy.export(desktop: big, rect: frameBounds, pasteboard: board.name)
                times.append(Metrics.ms(start))
            }
            guard let data = board.data(forType: .png),
                  let decoder = CGImageSourceCreateWithData(data as CFData, nil),
                  let result = CGImageSourceCreateImageAtIndex(decoder, 0, nil)
            else { throw ShotError("Invalid benchmark PNG") }
            try expect(result.width == 3024 && result.height == 1964)
            print("3024x1964 PNG private pasteboard, ms: \(times), median \(times.sorted()[3])")
        }
    }

    enum Failure: Error { case expectedMissingFolder, expectedEmptyCrop }
}
