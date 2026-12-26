import AppKit
import ScreenCaptureKit
import ImageIO

// Integration assertion on the utility's own rendered panels. Only report
// geometry. Nothing is written to the pasteboard and no images are stored.
@main
struct BorderTest {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        guard CGPreflightScreenCaptureAccess() else { print("No capture permission"); exit(2) }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let targets = content.windows.filter { $0.owningApplication?.bundleIdentifier == "local.elementshot.app" &&
            $0.windowLayer == NSWindow.Level.screenSaver.rawValue }
        print("Visible panels:", targets.count)
        for panel in targets {
            let frame = panel.frame
            let filter = SCContentFilter(desktopIndependentWindow: panel)
            let config = SCStreamConfiguration()
            let scale = CGFloat(filter.pointPixelScale)
            config.width = Int(frame.width * scale)
            config.height = Int(frame.height * scale)
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let w = img.width, h = img.height
            var pixels = [UInt8](repeating: 0, count: w*h*4)
            pixels.withUnsafeMutableBytes { base in
                let c = CGContext(data: base.baseAddress, width: w, height: h, bitsPerComponent: 8,
                    bytesPerRow: w*4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
                c.draw(img,in:CGRect(x:0,y:0,width:w,height:h))
            }
            var xs = [Int](repeating: 0,count: w)
            var ys = [Int](repeating: 0,count: h)
            for y in 0..<h {
                for x in 0..<w {
                    let i = (y*w+x)*4
                    if pixels[i] < 142 && pixels[i+1] >= 175 && pixels[i+2] >= 225 &&
                        Int(pixels[i+2]) - Int(pixels[i+1]) >= 18 {
                        xs[x] += 1
                        ys[y] += 1
                    }
                }
            }
            let mx = xs.max()!, my = ys.max()!
            guard mx >= 12, my >= 12,
                let x1 = xs.firstIndex(where: { $0 >= max(10, mx * 8 / 10) }),
                let x2 = xs.lastIndex(where: { $0 >= max(10, mx * 8 / 10) }),
                let y1 = ys.firstIndex(where: { $0 >= max(10, my * 8 / 10) }),
                let y2 = ys.lastIndex(where: { $0 >= max(10, my * 8 / 10) }) else {
                print("no cyan frame on",frame)
                continue
            }
            let border = CGRect(x: frame.minX + CGFloat(x1)/scale, y: frame.minY + CGFloat(y1)/scale,
                                width: CGFloat(x2-x1+1)/scale, height: CGFloat(y2-y1+1)/scale)
            let coverage = min(Double(mx)/Double(y2-y1+1), Double(my)/Double(x2-x1+1))
            print("Panel",frame,"scale",scale,"border in points",border,"pixels",x2-x1+1,y2-y1+1,"side coverage",coverage)
        }
    }
}
