import CoreGraphics
import Foundation
import ShotCore

private func raster(_ bounds: CGRect, scale: Int = 1, background: Int,
                    shapes: [(CGRect, Int)] = []) throws -> Frame {
    let c = try require(CGContext(data: nil, width: Int(bounds.width) * scale,
                                 height: Int(bounds.height) * scale, bitsPerComponent: 8,
                                 bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    c.translateBy(x: 0, y: CGFloat(c.height))
    c.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
    for (rect, gray) in [(CGRect(origin: .zero, size: bounds.size), background)] + shapes {
        let v = CGFloat(gray) / 255
        c.setFillColor(red: v, green: v, blue: v, alpha: 1)
        c.fill(rect)
    }
    return Frame(bounds: bounds, image: try require(c.makeImage()))
}

private let card = CGRect(x: 21, y: 29, width: 310, height: 190)
private let button = CGRect(x: 40, y: 55, width: 112, height: 30)
private let canvas = CGRect(x: -430, y: -100, width: 430, height: 300)

func lightAndDark(dark: Bool) throws {
    let frame = try raster(canvas, scale: 2, background: dark ? 14 : 225,
                           shapes: [(card, dark ? 40 : 255), (button, 110)])
    let shapes = VisualDetector.shapes(in: frame, sensitivity: 0.6).map(\.rect)
    try expect(shapes.contains(card.offsetBy(dx: -430, dy: -100)))
    try expect(shapes.contains(button.offsetBy(dx: -430, dy: -100)))
}

func lowContrastAndEmpty() throws {
    let frame = try raster(canvas, background: 244, shapes: [(card, 250)])
    try expect(VisualDetector.shapes(in: frame, sensitivity: 0.2).isEmpty)
    try expect(VisualDetector.shapes(in: frame, sensitivity: 1).first?.rect.size == card.size)
    let empty = try raster(canvas, background: 18)
    try expect(VisualDetector.shapes(in: empty, sensitivity: 1).isEmpty)
}

func outlineAndSeparator() throws {
    let border = card.insetBy(dx: 1, dy: 1)
    let pane = CGRect(x: 380, y: 0, width: 50, height: 300)
    let frame = try raster(canvas, background: 18, shapes: [(card, 130), (border, 18), (pane, 45)])
    let shapes = VisualDetector.shapes(in: frame, sensitivity: 0.5).map(\.rect)
    try expect(shapes.contains(card.offsetBy(dx: -430, dy: -100)))
    try expect(shapes.contains(pane.offsetBy(dx: -430, dy: -100)))
    var selected = Selection()
    selected.update(at: CGPoint(x: -350, y: -20), in: canvas,
                    candidates: VisualDetector.shapes(in: frame, sensitivity: 0.5))
    try expect(selected.current?.rect == card.offsetBy(dx: -430, dy: -100))
}

func mixedDisplays() throws {
    let primary = try raster(CGRect(x: 0, y: 0, width: 400, height: 300),
                             scale: 2, background: 255, shapes: [(button, 0)])
    let left = try raster(canvas, background: 100)
    let desktop = Desktop([left, primary])
    try expect(left.pixels(CGRect(x: -400, y: -90, width: 32, height: 24)) ==
            CGRect(x: 30, y: 10, width: 32, height: 24))
    try expect(primary.pixels(CGRect(x: 0.5, y: 3, width: 10.5, height: 5)) ==
            CGRect(x: 1, y: 6, width: 21, height: 10))
    let selected = try require(desktop.crop(button))
    try expect(selected.width == 224 && selected.height == 60)
    let area = CGRect(x: -45, y: 30, width: 225, height: 90)
    let stitched = try require(desktop.crop(area))
    try expect(stitched.width == 450 && stitched.height == 180)
    let inside = VisualDetector.shapes(in: Frame(bounds: area, image: stitched), sensitivity: 0.5)
    try expect(inside.contains { $0.rect == button })
    try expect(desktop.crop(CGRect(x: 20, y: -50, width: 10, height: 10)) == nil)
}

func fractionalScale() throws {
    let image = try raster(CGRect(x: 0, y: 0, width: 150, height: 150), background: 120).image
    let frame = Frame(bounds: CGRect(x: 0, y: -100, width: 100, height: 100), image: image)
    let rect = CGRect(x: 2, y: -88, width: 20, height: 28)
    try expect(frame.pixels(rect) == CGRect(x: 3, y: 18, width: 30, height: 42))
}

func benchmark() throws {
    let area = CGRect(x: 0, y: 0, width: 1512, height: 982)
    var elements = [(CGRect, Int)]()
    for i in 0..<72 {
        let box = CGRect(x: 28 + (i % 8) * 182, y: 28 + (i / 8) * 104, width: 160, height: 86)
        elements.append((box, 234))
        elements.append((box.insetBy(dx: 30, dy: 27), 57))
    }
    let frame = try raster(area, scale: 2, background: 255, shapes: elements)
    var samples = [Double]()
    var items = [Candidate]()
    for _ in 0..<11 {
        let start = ProcessInfo.processInfo.systemUptime
        items = VisualDetector.shapes(in: frame, sensitivity: 0.7)
        samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
    }
    try expect(items.count >= 144)
    let start = ProcessInfo.processInfo.systemUptime
    var selection = Selection()
    var hits = 0
    for i in 0..<10000 {
        selection.update(at: CGPoint(x: i % 1512, y: i % 982), in: area, candidates: items)
        if selection.current != nil { hits += 1 }
    }
    let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000 / 10000
    print(String(format: "3024×1964, %d candidates. Contours median %.2f ms. Selection mean %.4f ms (%d hits)",
                 items.count, samples.sorted()[5], ms, hits))
}

func roundedControlsAndTitle() throws {
    let ctx = try require(CGContext(data: nil, width: 860, height: 600, bitsPerComponent: 8,
                                   bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.translateBy(x: 0, y: 600)
    ctx.scaleBy(x: 2, y: -2)
    ctx.setFillColor(red: 0.94, green: 0.94, blue: 0.94, alpha: 1)
    ctx.fill(CGRect(origin: .zero, size: canvas.size))
    ctx.setFillColor(red: 0.07, green: 0.23, blue: 0.94, alpha: 1)
    ctx.addPath(CGPath(roundedRect: button, cornerWidth: 9, cornerHeight: 9, transform: nil))
    ctx.fillPath()
    let frame = Frame(bounds: CGRect(origin: .zero, size: canvas.size), image: try require(ctx.makeImage()))
    let items = VisualDetector.shapes(in: frame, sensitivity: 0.7)
    try expect(items.contains { $0.rect == button })
}

func pillShapedControl() throws {
    let c = try require(CGContext(data: nil, width: 430, height: 300, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    c.translateBy(x: 0, y: 300)
    c.scaleBy(x: 1, y: -1)
    c.setFillColor(red: 0.1, green: 0.11, blue: 0.15, alpha: 1)
    c.fill(CGRect(origin: .zero, size: canvas.size))
    c.setFillColor(red: 0.96, green: 0.5, blue: 0, alpha: 1)
    c.addPath(CGPath(roundedRect: button, cornerWidth: 15, cornerHeight: 15, transform: nil))
    c.fillPath()
    let frame = Frame(bounds: CGRect(origin: .zero, size: canvas.size), image: try require(c.makeImage()))
    let items = VisualDetector.shapes(in: frame, sensitivity: 0.7)
    try expect(items.contains { $0.rect == button })
}
