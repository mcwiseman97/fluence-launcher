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
    static let innerRing: ClosedRange<CGFloat> = 44...124
    static let outerRing: ClosedRange<CGFloat> = 125...208

    /// `dx`, `dy` are the pointer's offset from the centre with y pointing up.
    static func hit(dx: CGFloat, dy: CGFloat, innerCount: Int, outerCount: Int) -> RadialHit? {
        let radius = hypot(dx, dy)
        guard radius >= hole else { return nil }
        let ring: Int
        let count: Int
        if radius <= (innerRing.upperBound + outerRing.lowerBound) / 2 {
            guard innerCount > 0 else { return nil }
            ring = 0; count = innerCount
        } else if radius <= outerRing.upperBound + 6 {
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

/// The two rings and the hub between them, cut out of the same frosted material the popups use. The pointer's
/// slice lifts and takes the accent.
struct RadialMenuView: View {
    let inner: [RadialAction]
    let outer: [RadialAction]
    var hover: RadialHit?
    /// Points per side. The ring is drawn at 440 and scaled, so a small preview matches the real thing.
    var size: CGFloat = RadialGeometry.canvas

    private static let gap = 1.2
    private static let lift: CGFloat = 6

    var body: some View {
        let scale = size / RadialGeometry.canvas
        ZStack {
            // One sheet of frosted glass, cut into slices and a hub.
            FrostedMaterial(cornerRadius: 0)
                .mask { shapes }
            ring(outer, index: 1, radii: RadialGeometry.outerRing)
            ring(inner, index: 0, radii: RadialGeometry.innerRing)
            hub
        }
        .frame(width: RadialGeometry.canvas, height: RadialGeometry.canvas)
        .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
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

    /// The silhouette of every slice and the hub, used to cut the frosted sheet.
    private var shapes: some View {
        ZStack {
            ForEach(Array(outer.enumerated()), id: \.element.id) { position, _ in
                sector(ringIndex: 1, position: position, count: outer.count, radii: RadialGeometry.outerRing)
            }
            ForEach(Array(inner.enumerated()), id: \.element.id) { position, _ in
                sector(ringIndex: 0, position: position, count: inner.count, radii: RadialGeometry.innerRing)
            }
            Circle().frame(width: RadialGeometry.hole * 2 - 8, height: RadialGeometry.hole * 2 - 8)
        }
    }

    private func sector(ringIndex: Int, position: Int, count: Int, radii: ClosedRange<CGFloat>) -> AnnularSector {
        let step = 360 / Double(max(count, 1))
        let center = Double(position) * step
        let lit = hover == RadialHit(ring: ringIndex, index: position)
        return AnnularSector(innerRadius: radii.lowerBound, outerRadius: radii.upperBound + (lit ? Self.lift : 0),
                             startDegrees: center - step / 2 + Self.gap / 2, endDegrees: center + step / 2 - Self.gap / 2)
    }

    private var hub: some View {
        ZStack {
            Circle().strokeBorder(.white.opacity(0.28), lineWidth: 1)
            if let hovered {
                VStack(spacing: 3) {
                    Image(systemName: hovered.symbol).font(.system(size: 18, weight: .medium))
                    Text(hovered.title).font(.system(size: 9, weight: .semibold)).lineLimit(2).multilineTextAlignment(.center)
                }
                .padding(6)
            } else {
                Image(systemName: "cursorarrow.motionlines").font(.system(size: 18)).foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.white)
        .frame(width: RadialGeometry.hole * 2 - 8, height: RadialGeometry.hole * 2 - 8)
        .accessibilityHidden(true)
    }

    private func ring(_ actions: [RadialAction], index ringIndex: Int, radii: ClosedRange<CGFloat>) -> some View {
        ZStack {
            ForEach(Array(actions.enumerated()), id: \.element.id) { position, action in
                let step = 360 / Double(max(actions.count, 1))
                let center = Double(position) * step
                let lit = hover == RadialHit(ring: ringIndex, index: position)
                let mid = (radii.lowerBound + radii.upperBound) / 2
                let radians = center * .pi / 180
                let shape = sector(ringIndex: ringIndex, position: position, count: actions.count, radii: radii)
                ZStack {
                    if lit { shape.fill(Color.accentColor.opacity(0.62)) }
                    shape.stroke(LinearGradient(colors: [.white.opacity(lit ? 0.6 : 0.34), .white.opacity(lit ? 0.3 : 0.1)],
                                                startPoint: .top, endPoint: .bottom), lineWidth: 1)
                    Image(systemName: action.symbol)
                        .font(.system(size: ringIndex == 0 ? 17 : 20, weight: .medium))
                        .foregroundStyle(.white.opacity(lit ? 1 : 0.9))
                        .offset(x: mid * CGFloat(sin(radians)), y: -mid * CGFloat(cos(radians)))
                }
                .animation(.easeOut(duration: 0.08), value: lit)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(action.title)
                .accessibilityIdentifier("radial-\(ringIndex)-\(position)")
            }
        }
    }
}
