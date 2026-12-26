import Accelerate
import Foundation
import Vision

public enum VisualDetector {
    // Each run is a boundary between two contiguous bands of similar colour.
    // pos is an edge coordinate, end is exclusive.
    private struct Run {
        let pos: Int
        let start: Int
        let end: Int
        var length: Int { end - start }
        var center: Int { (start + end) / 2 }
    }

    private static func difference(_ a: UInt32, _ b: UInt32) -> Int {
        max(abs(Int(a & 255) - Int(b & 255)),
            abs(Int((a >> 8) & 255) - Int((b >> 8) & 255)),
            abs(Int((a >> 16) & 255) - Int((b >> 16) & 255)))
    }

    private static func runs(_ pixels: [UInt32], width: Int, height: Int,
                             threshold: Int, vertical: Bool) -> [Run] {
        let lines = vertical ? width : height
        let length = vertical ? height : width
        let along = vertical ? width : 1
        let across = vertical ? 1 : width
        var result: [Run] = []
        for pos in 1..<lines {
            if pos % 128 == 0 && Task.isCancelled { return [] }
            var start = -1
            var a: UInt32 = 0, b: UInt32 = 0
            var offset = pos * across
            for i in 0..<length {
                let p = pixels[offset - across], q = pixels[offset]
                offset += along
                let edge = difference(p, q) >= threshold
                if start >= 0 && (!edge || difference(a, p) > 22 || difference(b, q) > 22) {
                    if i - start >= 8 { result.append(Run(pos: pos, start: start, end: i)) }
                    start = -1
                }
                if edge && start < 0 { start = i; a = p; b = q }
            }
            if start >= 0 && length - start >= 8 {
                result.append(Run(pos: pos, start: start, end: length))
            }
        }
        return result
    }

    // Scale a native BGRA/RGBA screenshot directly when possible. Channel
    // order is immaterial for a max-channel difference, except for alpha.
    private static func scale(_ image: CGImage, into buffer: UnsafeMutableRawBufferPointer,
                              width: Int, height: Int) -> Bool {
        let order = image.bitmapInfo.intersection(.byteOrderMask)
        let bgra = order == .byteOrder32Little &&
            [.premultipliedFirst, .noneSkipFirst, .first].contains(image.alphaInfo)
        let rgba = order == .byteOrder32Big &&
            [.premultipliedLast, .noneSkipLast, .last].contains(image.alphaInfo)
        guard image.bitsPerPixel == 32, image.bitsPerComponent == 8, bgra || rgba,
              let data = image.dataProvider?.data, let base = CFDataGetBytePtr(data),
              CFDataGetLength(data) >= image.bytesPerRow * image.height else { return false }
        return withExtendedLifetime(data) {
            var input = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: base),
                                      height: vImagePixelCount(image.height), width: vImagePixelCount(image.width),
                                      rowBytes: image.bytesPerRow)
            var output = vImage_Buffer(data: buffer.baseAddress, height: vImagePixelCount(height),
                                       width: vImagePixelCount(width), rowBytes: width * 4)
            return vImageScale_ARGB8888(&input, &output, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError
        }
    }

    public static func shapes(in frame: Frame, sensitivity: Double) -> [Candidate] {
        let width = Int(frame.bounds.width.rounded()), height = Int(frame.bounds.height.rounded())
        guard width >= 10, height >= 10, width * height <= 40_000_000 else { return [] }
        // Normalize to one sample per logical point. RGBA byte order in memory
        // puts alpha outside the low three bytes of an arm64 UInt32.
        var pixels = [UInt32](repeating: 0, count: width * height)
        let rendered = pixels.withUnsafeMutableBytes { raw -> Bool in
            if scale(frame.image, into: raw, width: width, height: height) { return true }
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                              CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.interpolationQuality = .low
            context.draw(frame.image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return [] }
        let threshold = Int(24 - 21 * min(1, max(0, sensitivity)))
        let rows = runs(pixels, width: width, height: height, threshold: threshold, vertical: false)
        let columns = runs(pixels, width: width, height: height, threshold: threshold, vertical: true)
        var found: [Candidate] = []
        func add(_ x: Int, _ y: Int, _ w: Int, _ h: Int, score: Double) {
            guard w >= 12, h >= 10, found.count < 4096 else { return }
            let rect = CGRect(x: x, y: y, width: w, height: h)
                .offsetBy(dx: frame.bounds.minX, dy: frame.bounds.minY)
            found.append(Candidate(rect, .shape, score))
        }

        // Match opposing sides by their midpoint, then verify both orthogonal
        // edges. Rounded corners shorten runs without shifting their centers.
        let byX = Dictionary(grouping: columns, by: { $0.pos })
        func side(near x: Int, from top: Int, to bottom: Int, direction: Int) -> Int? {
            let tolerance = min(18, (bottom - top) / 3)
            for delta in 0...tolerance {
                let pos = x + delta * direction
                if pos == 0 || pos == width { return pos }
                if let list = byX[pos], list.contains(where: {
                    abs($0.start - top) <= tolerance && abs($0.end - bottom) <= tolerance
                        && $0.length * 2 >= bottom - top
                }) { return pos }
            }
            return nil
        }
        // Capsules have no long vertical side. Look for an outward edge
        // at the midpoint and verify the curve above and below it. Use both
        // horizontal runs as colour references to reject unrelated lines.
        func curvedSide(_ top: Run, _ bottom: Run, direction: Int) -> Int? {
            let h = bottom.pos - top.pos
            guard (12...100).contains(h), top.length >= h,
                  abs(top.start - bottom.start) <= 2, abs(top.end - bottom.end) <= 2 else { return nil }
            let x = direction < 0 ? min(top.start, bottom.start) : max(top.end, bottom.end)
            let color = pixels[top.pos * width + top.center]
            guard difference(color, pixels[(bottom.pos - 1) * width + bottom.center]) <= 18,
                  difference(color, pixels[(top.pos - 1) * width + top.center]) >= threshold else { return nil }
            let middle = (top.pos + bottom.pos) / 2
            let limit = min(50, h / 2 + 2)
            func edge(_ y: Int) -> Int? {
                for d in 0...limit {
                    let pos = x + d * direction
                    guard pos > 0 && pos < width else { return nil }
                    let inside = y * width + pos - (direction > 0 ? 1 : 0)
                    let outside = inside + direction
                    if difference(pixels[inside], color) <= 26,
                       difference(pixels[outside], color) >= threshold,
                       difference(pixels[inside], pixels[outside]) >= threshold { return pos }
                }
                return nil
            }
            guard let center = edge(middle), abs(center - x) >= 2,
                  let a = edge(middle - h / 5), let b = edge(middle + h / 5),
                  abs(a - b) <= 2, abs(a - center) <= h / 6, abs(b - center) <= h / 6 else { return nil }
            return center
        }
        var buckets: [Int: [Run]] = [:]
        for bottom in rows {
            if Task.isCancelled { return [] }
            for center in bottom.center - 2...bottom.center + 2 {
                guard let earlier = buckets[center] else { continue }
                for top in earlier.suffix(48).reversed() {
                    let h = bottom.pos - top.pos
                    guard h >= 10, abs(top.length - bottom.length) <= 8 else { continue }
                    if let left = side(near: min(top.start, bottom.start), from: top.pos,
                                       to: bottom.pos, direction: -1),
                       let right = side(near: max(top.end, bottom.end), from: top.pos,
                                        to: bottom.pos, direction: 1) {
                        add(left, top.pos, right - left, h, score: 0.86)
                    } else if let left = curvedSide(top, bottom, direction: -1),
                              let right = curvedSide(top, bottom, direction: 1),
                              abs((top.start - left) - (right - top.end)) <= 2 {
                        add(left, top.pos, right - left, h, score: 0.84)
                    } else { continue }
                    // A one-point stroke contributes both inner and outer
                    // runs. Only stop once like edges have met.
                    if top.length == bottom.length { break }
                }
            }
            buckets[bottom.center, default: []].append(bottom)
        }
        // Screen-aligned panes often have only a single visible separator.
        for line in columns where line.length >= height * 9 / 10 {
            add(0, 0, line.pos, height, score: 0.60)
            add(line.pos, 0, width - line.pos, height, score: 0.60)
        }
        for line in rows where line.length >= width * 9 / 10 {
            add(0, 0, width, line.pos, score: 0.60)
            add(0, line.pos, width, height - line.pos, score: 0.60)
        }
        return found
    }

    // Vision is a separate, optional pass. No OCR strings are extracted.
    public static func text(in frame: Frame) async -> [Candidate] {
        guard !Task.isCancelled else { return [] }
        let request = VNDetectTextRectanglesRequest()
        request.reportCharacterBoxes = false
        let handler = VNImageRequestHandler(cgImage: frame.image)
        do {
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                try handler.perform([request])
            } onCancel: { request.cancel() }
        } catch { return [] }
        guard !Task.isCancelled else { return [] }
        let b = frame.bounds
        let lines = (request.results ?? []).map { observation -> CGRect in
            let r = observation.boundingBox
            return CGRect(x: b.minX + r.minX * b.width, y: b.minY + (1 - r.maxY) * b.height,
                          width: r.width * b.width, height: r.height * b.height)
                .insetBy(dx: -2, dy: -2).integral.intersection(b)
        }.sorted { $0.minY < $1.minY }
        var blocks: [CGRect] = []
        var result: [Candidate] = []
        for line in lines {
            result.append(Candidate(line, .text, 0.65))
            if let i = blocks.indices.reversed().prefix(32).first(where: {
                abs(blocks[$0].minX - line.minX) < 10 &&
                    line.minY - blocks[$0].maxY < line.height * 0.75
            }) {
                blocks[i] = blocks[i].union(line)
            } else { blocks.append(line) }
        }
        for block in blocks where !lines.contains(block) {
            result.append(Candidate(block, .text, 0.68))
        }
        return result
    }
}
