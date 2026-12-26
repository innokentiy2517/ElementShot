import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Draw the icon at each backing resolution. Coordinates use a 1024-unit square.
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
func ink(_ hex: Int, alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: rgb, components: [CGFloat(hex >> 16)/255, CGFloat((hex >> 8) & 255)/255,
                                        CGFloat(hex & 255)/255, alpha])!
}
func icon(_ pixels: Int, name: String) throws {
    let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                      space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: CGFloat(pixels)/1024, y: CGFloat(pixels)/1024)
    func rounded(_ rect: CGRect, _ r: CGFloat) -> CGPath {
        CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    }
    func gradient(_ path: CGPath, _ colors: [CGColor]) {
        c.saveGState()
        c.addPath(path)
        c.clip()
        let box = path.boundingBoxOfPath
        let paint = CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: nil)!
        c.drawLinearGradient(paint, start: CGPoint(x: box.midX - box.width*0.25, y: box.maxY),
                             end: CGPoint(x: box.midX + box.width*0.25, y: box.minY),
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
    }
    let base = rounded(CGRect(x: 100, y: 100, width: 824, height: 824), 188)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -19), blur: 30, color: ink(0x001436, alpha: 0.32))
    c.setFillColor(ink(0x111630))
    c.addPath(base)
    c.fillPath()
    c.restoreGState()
    gradient(base, [ink(0x405283), ink(0x192641), ink(0x101327)])
    c.setLineWidth(4)
    c.setStrokeColor(ink(0xffffff, alpha: 0.18))
    c.addPath(base)
    c.strokePath()
    let card = rounded(CGRect(x: 273, y: 328, width: 478, height: 368), 50)
    gradient(card, [ink(0x50e1ed), ink(0x3394ff), ink(0x5246ed)])
    c.saveGState()
    c.addPath(card)
    c.clip()
    c.setFillColor(ink(0xfff8ca))
    c.fillEllipse(in: CGRect(x: 581, y: 543, width: 94, height: 94))
    c.move(to: CGPoint(x: 249,y: 458))
    c.addLine(to: CGPoint(x: 411,y: 584))
    c.addLine(to: CGPoint(x: 558,y: 442))
    c.addLine(to: CGPoint(x: 624,y: 498))
    c.addLine(to: CGPoint(x: 800,y: 350))
    c.addLine(to: CGPoint(x: 800,y: 285))
    c.addLine(to: CGPoint(x: 249,y: 285))
    c.closePath()
    c.setFillColor(ink(0xd0fcff,alpha: 0.90))
    c.fillPath()
    c.move(to: CGPoint(x: 215, y: 405))
    c.addCurve(to: CGPoint(x: 810,y: 483), control1: CGPoint(x: 412,y: 326), control2: CGPoint(x: 645,y: 511))
    c.addLine(to: CGPoint(x: 810, y: 257))
    c.addLine(to: CGPoint(x: 215, y: 257))
    c.closePath()
    c.setFillColor(ink(0x49dcd8))
    c.fillPath()
    c.restoreGState()
    c.setStrokeColor(ink(0xf6fcff))
    c.setLineCap(.round)
    c.setLineWidth(pixels <= 32 ? 57 : 43)
    c.translateBy(x: 512, y: 512)
    for sx: CGFloat in [-1,1] {
        for sy: CGFloat in [-1,1] {
            c.saveGState()
            c.scaleBy(x: sx,y: sy)
            c.move(to: CGPoint(x: 181, y: 265))
            c.addArc(tangent1End: CGPoint(x: 318,y: 265), tangent2End: CGPoint(x: 318,y: 128), radius: 66)
            c.addLine(to: CGPoint(x: 318, y: 128))
            c.strokePath()
            c.restoreGState()
        }
    }
    let url = folder.appendingPathComponent(name)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, c.makeImage()!, nil)
    if !CGImageDestinationFinalize(dest) { throw CocoaError(.fileWriteUnknown) }
}
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try icon(size, name: "icon_\(size)x\(size).png")
    try icon(size * 2, name: "icon_\(size)x\(size)@2x.png")
}
