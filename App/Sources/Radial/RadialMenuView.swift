import SwiftUI

/// Which slice of which ring the pointer is over.
struct RadialHit: Equatable {
    var ring: Int   // 0 inner, 1 outer
    var index: Int
}

/// The rings' measurements, in points on a 440-point canvas, and the maths from a pointer position to a slice.
enum RadialGeometry {
    static let canvas: CGFloat = 440
    static let hole: CGFloat = 42
    static let innerRing: ClosedRange<CGFloat> = 46...122
    static let outerRing: ClosedRange<CGFloat> = 128...208

    /// `dx`, `dy` are the pointer's offset from the centre with y pointing up.
    static func hit(dx: CGFloat, dy: CGFloat, innerCount: Int, outerCount: Int) -> RadialHit? {
        let radius = hypot(dx, dy)
        guard radius >= hole else { return nil }
        let ring: Int
        let count: Int
        if radius <= innerRing.upperBound + 3 {
            guard innerCount > 0 else { return nil }
            ring = 0; count = innerCount
        } else if radius >= outerRing.lowerBound - 3, radius <= outerRing.upperBound + 6 {
            guard outerCount > 0 else { return nil }
            ring = 1; count = outerCount
        } else {
            return nil
        }
        // Degrees clockwise from straight up; slice 0 is centred there.
        var degrees = atan2(dx, dy) * 180 / .pi
        if degrees < 0 { degrees += 360 }
        let step = 360 / Double(count)
        let index = Int(((degrees + step / 2).truncatingRemainder(dividingBy: 360)) / step)
        return RadialHit(ring: ring, index: min(index, count - 1))
    }
}

/// A slice of a ring: the band between two radii, between two angles measured clockwise from straight up.
/// Corners are rounded by drawing an inset slice and stroking it with a round join (see `RadialSliceFill`).
private struct AnnularSector: Shape {
    var innerRadius: CGFloat
    var outerRadius: CGFloat
    var startDegrees: Double
    var endDegrees: Double

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        func point(_ radius: CGFloat, _ degrees: Double) -> CGPoint {
            let radians = degrees * .pi / 180
            return CGPoint(x: center.x + radius * CGFloat(sin(radians)), y: center.y - radius * CGFloat(cos(radians)))
        }
        var path = Path()
        let steps = max(2, Int((endDegrees - startDegrees) / 2))
        path.move(to: point(outerRadius, startDegrees))
        for step in 1...steps {
            path.addLine(to: point(outerRadius, startDegrees + (endDegrees - startDegrees) * Double(step) / Double(steps)))
        }
        for step in (0...steps).reversed() {
            path.addLine(to: point(innerRadius, startDegrees + (endDegrees - startDegrees) * Double(step) / Double(steps)))
        }
        path.closeSubpath()
        return path
    }
}

/// One slice drawn with rounded corners: the slice is pulled in by `corner` on every side, then filled and stroked
/// in the same colour with a round line join, which grows it back out with soft corners.
private struct RadialSlice: View {
    let innerRadius: CGFloat
    let outerRadius: CGFloat
    let centerDegrees: Double
    let stepDegrees: Double
    let fill: Color
    let opacity: Double

    private static let corner: CGFloat = 11
    private static let gap: CGFloat = 5

    var body: some View {
        let corner = Self.corner
        let inset = corner + Self.gap / 2
        let innerR = innerRadius + inset
        let outerR = outerRadius - inset
        // Angular inset at each edge so the gap between slices is the same width at every radius.
        let startInner = centerDegrees - stepDegrees / 2 + Double(inset / innerR) * 180 / .pi
        let endInner = centerDegrees + stepDegrees / 2 - Double(inset / innerR) * 180 / .pi
        let shape = AnnularSector(innerRadius: innerR, outerRadius: outerR,
                                  startDegrees: startInner, endDegrees: max(endInner, startInner + 1))
        // Fill and stroke overlap, so they are drawn opaque and made translucent as one piece; otherwise the
        // overlap would read as a darker band.
        ZStack {
            shape.fill(fill)
            shape.stroke(fill, style: StrokeStyle(lineWidth: corner * 2, lineJoin: .round))
        }
        .compositingGroup()
        .opacity(opacity)
    }
}

/// The two rings and the hub between them, drawn as dark, slightly blue glass. The pointer's slice takes the accent.
struct RadialMenuView: View {
    let inner: [RadialAction]
    let outer: [RadialAction]
    var hover: RadialHit?
    /// Points per side. The ring is drawn at 440 and scaled, so a small preview matches the real thing.
    var size: CGFloat = RadialGeometry.canvas

    private static let base = Color(red: 0.13, green: 0.17, blue: 0.27)
    private static let lit = Color(red: 0.22, green: 0.42, blue: 0.86)

    var body: some View {
        let scale = size / RadialGeometry.canvas
        ZStack {
            ring(outer, index: 1, radii: RadialGeometry.outerRing)
            ring(inner, index: 0, radii: RadialGeometry.innerRing)
            hub
        }
        .frame(width: RadialGeometry.canvas, height: RadialGeometry.canvas)
        .scaleEffect(scale)
        .frame(width: size, height: size)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Radial menu")
    }

    private var hovered: RadialAction? {
        guard let hover else { return nil }
        let list = hover.ring == 0 ? inner : outer
        return list.indices.contains(hover.index) ? list[hover.index] : nil
    }

    private var hub: some View {
        ZStack {
            Circle().fill(Color.black.opacity(0.78))
            Circle().strokeBorder(.white.opacity(0.14), lineWidth: 1)
            Circle().strokeBorder(.white.opacity(0.22), lineWidth: 1).padding(9)
            if let hovered {
                VStack(spacing: 3) {
                    Image(systemName: hovered.symbol).font(.system(size: 17, weight: .medium))
                    Text(hovered.title).font(.system(size: 9, weight: .semibold)).lineLimit(2).multilineTextAlignment(.center)
                }
                .padding(12)
            } else {
                Image(systemName: "xmark").font(.system(size: 20, weight: .medium)).foregroundStyle(.white.opacity(0.8))
            }
        }
        .foregroundStyle(.white)
        .frame(width: RadialGeometry.hole * 2 - 2, height: RadialGeometry.hole * 2 - 2)
        .accessibilityHidden(true)
    }

    private func ring(_ actions: [RadialAction], index ringIndex: Int, radii: ClosedRange<CGFloat>) -> some View {
        let count = max(actions.count, 1)
        let step = 360 / Double(count)
        return ZStack {
            ForEach(Array(actions.enumerated()), id: \.element.id) { position, action in
                let center = Double(position) * step
                let isLit = hover == RadialHit(ring: ringIndex, index: position)
                let mid = (radii.lowerBound + radii.upperBound) / 2
                let radians = center * .pi / 180
                let bump: CGFloat = isLit ? 5 : 0
                ZStack {
                    RadialSlice(innerRadius: radii.lowerBound, outerRadius: radii.upperBound + bump,
                                centerDegrees: center, stepDegrees: step,
                                fill: isLit ? Self.lit : Self.base,
                                opacity: isLit ? 0.86 : 0.90)
                        .shadow(color: isLit ? Self.lit.opacity(0.55) : .clear, radius: 10)
                    Circle()
                        .fill(.white.opacity(isLit ? 0.16 : 0.07))
                        .frame(width: ringIndex == 0 ? 36 : 44, height: ringIndex == 0 ? 36 : 44)
                        .offset(x: (mid + bump / 2) * CGFloat(sin(radians)), y: -(mid + bump / 2) * CGFloat(cos(radians)))
                    Image(systemName: action.symbol)
                        .font(.system(size: ringIndex == 0 ? 16 : 19, weight: .medium))
                        .foregroundStyle(.white.opacity(isLit ? 1 : 0.78))
                        .offset(x: (mid + bump / 2) * CGFloat(sin(radians)), y: -(mid + bump / 2) * CGFloat(cos(radians)))
                }
                .animation(.easeOut(duration: 0.09), value: isLit)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(action.title)
                .accessibilityIdentifier("radial-\(ringIndex)-\(position)")
            }
        }
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}
