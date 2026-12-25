import CoreGraphics

/// Fit a vertical column beside the endpoints. Subtract each portrait's
/// cumulative spacing, then pool out-of-order neighbors to minimize movement.
struct PortraitLayout {
    struct Target {
        let id: String
        let point: CGPoint
        let selected: Bool
    }

    static let span: CGFloat = 28
    let diameter: CGFloat
    let centers: [String: CGPoint]

    init(targets: [Target], plot: CGRect, size: CGFloat, border: CGFloat) {
        let sorted = targets.sorted {
            $0.point.y == $1.point.y ? $0.id < $1.id : $0.point.y < $1.point.y
        }
        guard !sorted.isEmpty else {
            diameter = size
            centers = [:]
            return
        }
        let scales: [CGFloat] = sorted.map { $0.selected ? 1.5 : 1 }
        let units = scales.reduce(0, +)
        let gap = min(8, max(0, plot.height / units - border - 24))
        let available = plot.height - gap * CGFloat(sorted.count - 1)
        let outer = min(size + border, available / units)
        diameter = max(1, outer - border)
        let left = (sorted.map(\.point.x).max() ?? plot.minX) + Self.span
        var offsets: [CGFloat] = []
        var blocks: [(mean: CGFloat, count: Int)] = []
        var used: CGFloat = 0
        for (target, scale) in zip(sorted, scales) {
            let offset = used + outer * scale / 2
            offsets.append(offset)
            used += outer * scale + gap
            var mean = target.point.y - offset
            var count = 1
            while let last = blocks.last, last.mean > mean {
                blocks.removeLast()
                mean = (last.mean * CGFloat(last.count) + mean * CGFloat(count)) / CGFloat(last.count + count)
                count += last.count
            }
            blocks.append((mean, count))
        }
        var positions: [String: CGPoint] = [:]
        var i = 0
        for block in blocks {
            let base = max(plot.minY, min(block.mean, plot.maxY - used + gap))
            for _ in 0..<block.count {
                positions[sorted[i].id] = CGPoint(x: left + outer * scales[i] / 2, y: base + offsets[i])
                i += 1
            }
        }
        centers = positions
    }
}
