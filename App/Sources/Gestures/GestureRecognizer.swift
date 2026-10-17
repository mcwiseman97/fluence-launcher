import CoreGraphics
import Foundation

/// Compares drawn shapes. A shape is reduced to a fixed number of evenly spaced points, moved to a common centre
/// and scaled to a common size, so where and how large it was drawn don't matter; which way up it is, and the
/// direction it was drawn in, do (so "C" and "U", or a left and a right swipe, stay different).
enum GestureRecognizer {
    static let pointCount = 48
    /// A drawing shorter than this, in points on screen, is a twitch of the hand and not a shape.
    static let minimumLength: CGFloat = 140
    /// How alike two shapes must be to count as the same one.
    static let sensitivityKey = "gestureMatchScore"
    static let defaultMatchScore = 0.74
    static let matchScoreRange: ClosedRange<Double> = 0.62...0.86
    /// The score a drawing needs; lower is more forgiving. Set with the slider in Settings.
    static var matchScore: Double {
        let saved = UserDefaults.standard.object(forKey: sensitivityKey) as? Double ?? defaultMatchScore
        return saved.isFinite ? min(max(saved, matchScoreRange.lowerBound), matchScoreRange.upperBound) : defaultMatchScore
    }
    /// How alike a new shape may be to an existing gesture before the two would be confused.
    static let clashScore = 0.86

    static func length(_ points: [CGPoint]) -> CGFloat {
        zip(points, points.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    }

    /// The shape in its comparable form, or nil when there isn't enough of it.
    static func normalize(_ raw: [CGPoint]) -> [CGPoint]? {
        let total = length(raw)
        // Works on screen points and on shapes already scaled to about one unit across.
        guard raw.count >= 4, total > 0.0001 else { return nil }
        // Evenly spaced points along the path.
        let step = total / CGFloat(pointCount - 1)
        var result = [raw[0]]
        var carried: CGFloat = 0
        var previous = raw[0]
        for point in raw.dropFirst() {
            var segment = hypot(point.x - previous.x, point.y - previous.y)
            while carried + segment >= step, segment > 0, result.count < pointCount {
                let t = (step - carried) / segment
                let made = CGPoint(x: previous.x + t * (point.x - previous.x), y: previous.y + t * (point.y - previous.y))
                result.append(made)
                previous = made
                segment = hypot(point.x - previous.x, point.y - previous.y)
                carried = 0
            }
            carried += segment
            previous = point
        }
        while result.count < pointCount { result.append(raw[raw.count - 1]) }
        // Centred, and scaled by the longer side so a straight line keeps its shape instead of being stretched.
        let xs = result.map(\.x), ys = result.map(\.y)
        let size = max(xs.max()! - xs.min()!, ys.max()! - ys.min()!)
        guard size > 0.001 else { return nil }
        let centre = CGPoint(x: xs.reduce(0, +) / CGFloat(result.count), y: ys.reduce(0, +) / CGFloat(result.count))
        return result.map { CGPoint(x: ($0.x - centre.x) / size, y: ($0.y - centre.y) / size) }
    }

    /// 1 for identical shapes, falling towards 0 as they differ. Both must be normalized.
    ///
    /// The two are lined up elastically (each point may pair with one a few places along), so a shape drawn
    /// faster in one part, or with its corners in slightly different places, still lines up.
    static func score(_ a: [CGPoint], _ b: [CGPoint]) -> Double {
        let n = a.count
        guard n == b.count, n > 1 else { return 0 }
        let band = 5
        var previous = [CGFloat](repeating: .infinity, count: n)
        var current = previous
        for i in 0..<n {
            for j in 0..<n { current[j] = .infinity }
            for j in max(0, i - band)...min(n - 1, i + band) {
                let cost = hypot(a[i].x - b[j].x, a[i].y - b[j].y)
                let best: CGFloat = i == 0 && j == 0 ? 0
                    : min(i > 0 ? previous[j] : .infinity, j > 0 ? current[j - 1] : .infinity, i > 0 && j > 0 ? previous[j - 1] : .infinity)
                current[j] = cost + best
            }
            swap(&previous, &current)
        }
        // A path through the grid has between n and 2n steps; dividing by n keeps the scale of a plain average.
        return max(0, 1 - Double(previous[n - 1] / CGFloat(n)) / 0.5)
    }

    private static func rotated(_ points: [CGPoint], by degrees: CGFloat) -> [CGPoint] {
        let angle = degrees * .pi / 180, c = cos(angle), s = sin(angle)
        return points.map { CGPoint(x: $0.x * c - $0.y * s, y: $0.x * s + $0.y * c) }
    }

    /// The forms a hand-drawn shape is tried in: as drawn, tilted a little either way, and with a little cut off
    /// either end. In the open, ⌘ goes down a moment before the hand starts and comes up a moment after it
    /// stops, which leaves a short tail on one end or both that training drawings don't have.
    static func variants(of drawing: [CGPoint]) -> [[CGPoint]] {
        var trimmed: [[CGPoint]] = []
        for head in [0, 3, 6] {
            for tail in [0, 3, 6] {
                if head == 0, tail == 0 { trimmed.append(drawing); continue }
                if let cut = normalize(Array(drawing[head..<(drawing.count - tail)])) { trimmed.append(cut) }
            }
        }
        return trimmed.flatMap { shape in [-18, 0, 18].map { rotated(shape, by: $0) } }
    }

    /// How well a drawing matches a gesture: its best score, in any of its forms, against any of the samples.
    static func score(_ drawing: [CGPoint], against samples: [[CGPoint]]) -> Double {
        let forms = variants(of: drawing)
        return samples.map { sample in forms.map { score($0, sample) }.max() ?? 0 }.max() ?? 0
    }

    /// Every gesture with how well the drawing matches it, best first.
    static func ranked<ID>(_ drawing: [CGPoint], in gestures: [(id: ID, samples: [[CGPoint]])]) -> [(id: ID, score: Double)] {
        gestures.map { (id: $0.id, score: score(drawing, against: $0.samples)) }.sorted { $0.score > $1.score }
    }

    /// The gesture a drawing is, when one matches well and clearly better than any other.
    static func match<ID>(_ drawing: [CGPoint], in gestures: [(id: ID, samples: [[CGPoint]])]) -> (id: ID, score: Double)? {
        let ranked = ranked(drawing, in: gestures)
        guard let best = ranked.first, best.score >= matchScore else { return nil }
        if ranked.count > 1, best.score - ranked[1].score < 0.03 { return nil }
        return best
    }
}
