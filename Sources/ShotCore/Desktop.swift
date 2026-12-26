import Foundation
import CoreGraphics

// All model coordinates are in points, measured down from the primary display's
// top left. Only the view and the image rasterizer need to flip an axis.
public struct Frame: Sendable {
    public let bounds: CGRect
    public let image: CGImage

    public init(bounds: CGRect, image: CGImage) {
        self.bounds = bounds
        self.image = image
    }

    public var scale: CGFloat { CGFloat(image.width) / bounds.width }

    public func pixels(_ rect: CGRect) -> CGRect {
        let local = rect.intersection(bounds)
        guard !local.isEmpty else { return .zero }
        let sy = CGFloat(image.height) / bounds.height
        let x = ((local.minX - bounds.minX) * scale).rounded()
        let y = ((local.minY - bounds.minY) * sy).rounded()
        return CGRect(x: x, y: y,
                      width: ((local.maxX - bounds.minX) * scale).rounded() - x,
                      height: ((local.maxY - bounds.minY) * sy).rounded() - y)
    }
}

public struct Desktop: Sendable {
    public let frames: [Frame]
    public let bounds: CGRect

    public init(_ frames: [Frame]) {
        self.frames = frames
        bounds = frames.reduce(.null) { $0.union($1.bounds) }
    }

    public func outputSize(_ selection: CGRect) -> CGSize {
        let parts = frames.filter { !$0.bounds.intersection(selection).isEmpty }
        if parts.count == 1, let frame = parts.first { return frame.pixels(selection).size }
        guard let scale = parts.map(\.scale).max() else { return .zero }
        let rect = bounds.intersection(selection)
        return CGSize(width: (rect.width * scale).rounded(), height: (rect.height * scale).rounded())
    }

    public func crop(_ selection: CGRect) -> CGImage? {
        let rect = selection.intersection(bounds)
        let parts = frames.filter { !$0.bounds.intersection(rect).isEmpty }
        if parts.count == 1, let frame = parts.first {
            let pixels = frame.pixels(rect)
            guard !pixels.isEmpty else { return nil }
            return frame.image.cropping(to: pixels)
        }

        // A selection spanning screens is rendered at the largest backing scale.
        // Leave any space between staggered displays transparent.
        let size = outputSize(rect)
        guard let scale = parts.map(\.scale).max(), size.width * size.height <= 100_000_000,
              let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.clear(CGRect(origin: .zero, size: size))
        for frame in parts {
            let area = rect.intersection(frame.bounds)
            guard let cut = frame.image.cropping(to: frame.pixels(area)) else { return nil }
            let left = ((area.minX - rect.minX) * scale).rounded()
            let top = ((area.minY - rect.minY) * scale).rounded()
            let right = ((area.maxX - rect.minX) * scale).rounded()
            let bottom = ((area.maxY - rect.minY) * scale).rounded()
            context.draw(cut, in: CGRect(x: left, y: size.height - bottom,
                                         width: right - left, height: bottom - top))
        }
        return context.makeImage()
    }
}
