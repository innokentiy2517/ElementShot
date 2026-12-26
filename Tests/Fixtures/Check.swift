import AppKit
import ShotCore
import ImageIO

// Load selection.html in a full-screen window at 100% first. Search every
// display, since the one with the menu bar may not contain the browser.
@main
struct FixtureCheck {
    @MainActor static func main() async throws {
        guard CGPreflightScreenCaptureAccess() else {
            throw ShotError("Запустите проверку из терминала с доступом к записи экрана.")
        }
        let snapshot = try await Snapshot.freeze(Display.connected())
        for frame in snapshot.desktop.frames {
            let b = frame.bounds
            let items = VisualDetector.shapes(in: frame, sensitivity: 0.7)
            let point = CGPoint(x: b.midX, y: b.midY)
            var selection = Selection()
            selection.update(at: point, in: b, candidates: items)
            print("Display \(b.size), scale \(frame.scale), contours \(items.count), center \(selection.chain.map { $0.rect.size })")
            guard let button = selection.current?.rect, matches(button, 280, 120) else { continue }
            selection.cycle(1)
            guard let card = selection.current?.rect, matches(card, 520, 360) else { continue }
            selection.cycle(-1)
            guard selection.current?.rect == button, card.contains(button),
                  let crop = snapshot.desktop.crop(button),
                  crop.width == Int(button.width * frame.scale),
                  crop.height == Int(button.height * frame.scale) else { continue }
            print("PASS  Button → card → button, crop \(crop.width) × \(crop.height) px")
            return
        }
        throw ShotError("Не найдена контрольная кнопка с родительской карточкой.")
    }

    static func matches(_ r: CGRect, _ w: CGFloat, _ h: CGFloat) -> Bool {
        abs(r.width - w) <= 2 && abs(r.height - h) <= 2
    }
}
