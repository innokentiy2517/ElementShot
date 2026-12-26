import Foundation

public struct Candidate: Equatable, Sendable {
    public enum Source: String, Sendable {
        case control = "AX"
        case group = "AX Group"
        case text = "Текст"
        case shape = "Контур"
        case hybrid = "AX + контур"
    }
    public var rect: CGRect
    public var source: Source
    public var confidence: Double

    public init(_ rect: CGRect, _ source: Source, _ confidence: Double) {
        self.rect = rect
        self.source = source
        self.confidence = confidence
    }
}

extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }

    func resembles(_ other: CGRect) -> Bool {
        let overlap = intersection(other).area
        return overlap > 0 && overlap / (area + other.area - overlap) >= 0.87
            || max(abs(minX - other.minX), abs(maxX - other.maxX),
                   abs(minY - other.minY), abs(maxY - other.maxY)) <= 2
    }
}

public struct Selection {
    public private(set) var chain: [Candidate] = []
    public private(set) var index = 0
    // Keep an explicit level while the pointer is over the original target.
    // The chosen parent can cover many siblings, even most of the window.
    private var pinRegion: CGRect?
    private var anchor = CGPoint.zero
    public var current: Candidate? { chain.indices.contains(index) ? chain[index] : nil }
    public init() {}

    public mutating func cycle(_ step: Int) {
        guard chain.count > 1 else { return }
        if pinRegion == nil { pinRegion = current?.rect }
        index = (index + step % chain.count + chain.count) % chain.count
    }

    public mutating func update(at point: CGPoint, in bounds: CGRect, candidates: [Candidate]) {
        let old = current
        var ranked: [Candidate] = []
        var controls: [CGRect] = []
        for var c in candidates where (0.5...1).contains(c.confidence)
            && c.rect.size.width > 0 && c.rect.size.height > 0 && c.rect.contains(point) {
            let clipped = c.rect.intersection(bounds)
            guard clipped.width >= 8, clipped.height >= 8, clipped.area >= 0.8 * c.rect.area,
                  clipped.area < 0.985 * bounds.area else { continue }
            c.rect = clipped
            if c.source == .control { controls.append(clipped) }
            if let i = ranked.firstIndex(where: { $0.rect.resembles(clipped) }) {
                let previous = ranked[i]
                let ax: Set<Candidate.Source> = [.control, .group]
                let corroborated = ax.contains(c.source) != ax.contains(previous.source)
                    && previous.source != .hybrid
                let keepOuter = previous.source == .shape && c.source == .shape &&
                    previous.confidence == c.confidence
                let preferPrevious = keepOuter ? previous.rect.area >= c.rect.area : previous.confidence >= c.confidence
                var merged = preferPrevious ? previous : c
                if corroborated {
                    merged.source = .hybrid
                    merged.confidence = min(1, merged.confidence + 0.12)
                }
                ranked[i] = merged
            } else {
                ranked.append(c)
            }
        }
        ranked.sort {
            $0.confidence == $1.confidence ? $0.rect.area < $1.rect.area : $0.confidence > $1.confidence
        }
        // A whole content pane often has a strong outline and a matching AX
        // group. Keep it in the Tab chain without crowding out its controls.
        let local = ranked.filter { $0.rect.area < 0.8 * bounds.area }
        let targets = local.isEmpty ? ranked : local
        let best = targets.first?.confidence ?? 0
        guard var focus = targets.filter({ $0.confidence >= best - 0.18 })
            .min(by: { $0.rect.area < $1.rect.area }) else {
            chain = []
            index = 0
            pinRegion = nil
            return
        }
        // Prefer a compact control over its own label. A text editor or a
        // large canvas must still allow direct selection of individual lines.
        // Keep the label in the chain, including when Vision agrees with AX.
        if let control = controls.filter({ $0.height <= 88 && $0.contains(focus.rect) })
            .min(by: { $0.area < $1.area }),
           let button = targets.first(where: { $0.rect.resembles(control) }) {
            focus = button
        }
        // A late result from AX or Vision can add a child without a new
        // mouse event. Only stabilize comparable targets unless Tab was used.
        if let old, let same = ranked.first(where: { $0.rect.resembles(old.rect) }),
           pinRegion?.contains(point) ?? (hypot(point.x - anchor.x, point.y - anchor.y) < 3
                && same.confidence >= best - 0.04 && same.rect.area <= focus.rect.area * 1.25
                && same.rect.area >= focus.rect.area * 0.8) {
            focus = same
        } else {
            anchor = point
            pinRegion = nil
        }
        // Two crossing strips are not a parent and a child.
        var related = [focus]
        for c in ranked where c != focus {
            if related.allSatisfy({ item in
                let outer = item.rect.area > c.rect.area ? item.rect : c.rect
                let inner = item.rect.area > c.rect.area ? c.rect : item.rect
                return outer.insetBy(dx: -2, dy: -2).contains(inner)
            }) { related.append(c) }
        }
        chain = related.sorted { $0.rect.area < $1.rect.area }
        index = chain.firstIndex(of: focus) ?? 0
    }
}

public enum Edge { case left, right, top, bottom }

public func adjusted(_ rect: CGRect, within bounds: CGRect, edge: Edge, by amount: CGFloat) -> CGRect {
    var l = rect.minX, r = rect.maxX, t = rect.minY, b = rect.maxY
    switch edge {
    case .left: l = min(r - 1, max(bounds.minX, l - amount))
    case .right: r = max(l + 1, min(bounds.maxX, r + amount))
    case .top: t = min(b - 1, max(bounds.minY, t - amount))
    case .bottom: b = max(t + 1, min(bounds.maxY, b + amount))
    }
    return CGRect(x: l, y: t, width: r - l, height: b - t)
}
