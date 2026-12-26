import AppKit
import ScreenCaptureKit
import ShotCore
import ImageIO
import UniformTypeIdentifiers

struct Display: Equatable {
    let id: CGDirectDisplayID
    let cocoaFrame: CGRect
    let bounds: CGRect
    let scale: CGFloat

    @MainActor static func connected() -> [Display] {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return [] }
        return screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { return nil }
            let f = screen.frame
            let topLeft = CGRect(x: f.minX, y: primary.frame.maxY - f.maxY,
                                 width: f.width, height: f.height)
            return Display(id: id.uint32Value, cocoaFrame: f, bounds: topLeft,
                           scale: screen.backingScaleFactor)
        }
    }
}

struct WindowInfo: Equatable {
    let pid: pid_t
    let rect: CGRect
    var number: CGWindowID = 0

    static func frontToBack() -> [WindowInfo] {
        let entries = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                 kCGNullWindowID) as? [[String: Any]] ?? []
        return entries.compactMap { entry in
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let pid = entry[kCGWindowOwnerPID as String] as? Int32,
                  let dictionary = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dictionary),
                  rect.width >= 10, rect.height >= 10 else { return nil }
            return WindowInfo(pid: pid, rect: rect, number: entry[kCGWindowNumber as String] as? CGWindowID ?? 0)
        }
    }
}

struct Snapshot {
    let desktop: Desktop
    let windows: [WindowInfo]

    static func freeze(_ screens: [Display]) async throws -> Snapshot {
        guard !screens.isEmpty else { throw ShotError("Нет доступных экранов.") }
        // Window enumeration and pixel capture are independent until the
        // overlay is shown. Avoid serializing them on the hotkey path.
        async let windows = WindowInfo.frontToBack()
        let content: SCShareableContent?
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            content = nil
        } else {
            content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        }
        #else
        content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        #endif

        let frames = try await withThrowingTaskGroup(of: (Int, Frame).self) { group in
            for (index, screen) in screens.enumerated() {
                let display = content?.displays.first { $0.displayID == screen.id }
                group.addTask {
                    try Task.checkCancellation()
                    let image = try await capture(screen, display: display)
                    return (index, Frame(bounds: screen.bounds, image: image))
                }
            }
            var frames = [(Int, Frame)]()
            for try await frame in group { frames.append(frame) }
            return frames.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
        try Task.checkCancellation()
        return await Snapshot(desktop: Desktop(frames), windows: windows)
    }

    private static func capture(_ screen: Display, display: SCDisplay?) async throws -> CGImage {
        let width = Int((screen.bounds.width * screen.scale).rounded())
        let height = Int((screen.bounds.height * screen.scale).rounded())
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            let config = SCScreenshotConfiguration()
            config.width = width
            config.height = height
            config.showsCursor = false
            config.dynamicRange = .sdr
            let result = try await SCScreenshotManager.captureScreenshot(rect: screen.bounds, configuration: config)
            guard let image = result.sdrImage else { throw ShotError("Нет изображения экрана.") }
            return image
        }
        #endif
        guard let display else { throw ShotError("Изменился состав экранов. Повторите захват.") }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.showsCursor = false
        config.capturesAudio = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}

struct ShotError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Output {
    let clipboard: Bool
    let folder: URL?

    func export(desktop: Desktop, rect: CGRect, pasteboard: NSPasteboard.Name? = nil) async throws {
        guard clipboard || folder != nil else { throw ShotError("Выберите способ сохранения.") }
        guard let image = desktop.crop(rect), let data = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString,
                                                                 1, nil) else {
            throw ShotError("Не удалось вырезать выбранную область.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ShotError("Ошибка кодирования PNG.") }
        let png = data as Data
        var copied = false
        if clipboard {
            copied = await MainActor.run {
                let board = pasteboard.map { NSPasteboard(name: $0) } ?? NSPasteboard.general
                board.clearContents()
                return board.setData(png, forType: .png)
            }
        }
        if let folder {
            let time = Date.now.ISO8601Format().replacingOccurrences(of: ":", with: "-")
            let name = "ElementShot \(time) \(UUID().uuidString.prefix(6)).png"
            do { try png.write(to: folder.appendingPathComponent(name), options: .withoutOverwriting) }
            catch {
                let prefix = copied ? "Снимок в буфере обмена. " : ""
                throw ShotError(prefix + "Запись в \(folder.path) не удалась. " + error.localizedDescription)
            }
        }
        if clipboard && !copied {
            throw ShotError(folder == nil ? "Буфер обмена недоступен." : "PNG сохранён. Буфер обмена недоступен.")
        }
    }
}
