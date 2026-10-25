import AppKit
import SwiftUI

/// Which slice of which ring the pointer is over.
struct RadialHit: Equatable {
    var ring: Int   // 0 inner, 1 outer, 2 the sub-ring opened from an outer slice
    var index: Int
}

/// The rings' measurements, in points on a 440-point canvas, and the maths from a pointer position to a slice.
enum RadialGeometry {
    static let canvas: CGFloat = 440
    static let hole: CGFloat = 42
    static let innerRing: ClosedRange<CGFloat> = 44...124
    static let outerRing: ClosedRange<CGFloat> = 125...208
    /// The ring that opens outside the outer one from a slice that holds a sub-ring.
    static let childRing: ClosedRange<CGFloat> = 214...296
    /// The window that holds the rings when a sub-ring can open.
    static let extendedCanvas: CGFloat = 612

    /// A sub-ring is a fan centred on the slice that opened it: each child is at most this wide, and the whole fan never
    /// wider than `maxFan`, so moving straight out from the slice always lands on its middle child.
    static let childStep: Double = 34
    static let maxFan: Double = 240

    static func childSpan(count: Int) -> Double { min(childStep, maxFan / Double(max(count, 1))) }

    /// Degrees clockwise from straight up for child `position` of `count`, around a parent at `parentAngle`.
    static func childCenter(position: Int, count: Int, parentAngle: Double) -> Double {
        parentAngle + (Double(position) - Double(count - 1) / 2) * childSpan(count: count)
    }

    /// `dx`, `dy` are the pointer's offset from the centre with y pointing up.
    static func hit(dx: CGFloat, dy: CGFloat, innerCount: Int, outerCount: Int, childCount: Int = 0, parentAngle: Double = 0) -> RadialHit? {
        let radius = hypot(dx, dy)
        guard radius >= hole else { return nil }
        let ring: Int
        let count: Int
        if radius <= (innerRing.upperBound + outerRing.lowerBound) / 2 {
            guard innerCount > 0 else { return nil }
            ring = 0; count = innerCount
        } else if radius <= outerRing.upperBound + 3 {
            guard outerCount > 0 else { return nil }
            ring = 1; count = outerCount
        } else if childCount > 0, radius <= childRing.upperBound + 6 {
            // The fan: which child is nearest in angle to the pointer, if it is within the fan at all.
            var angle = atan2(dx, dy) * 180 / .pi
            if angle < 0 { angle += 360 }
            let span = childSpan(count: childCount)
            for position in 0..<childCount {
                var difference = abs(angle - childCenter(position: position, count: childCount, parentAngle: parentAngle)).truncatingRemainder(dividingBy: 360)
                if difference > 180 { difference = 360 - difference }
                if difference <= span / 2 { return RadialHit(ring: 2, index: position) }
            }
            return nil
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
    /// The sub-ring that is open, and the outer slice it opened from.
    var child: [RadialAction] = []
    var openParent: Int?
    /// The sub-ring is pinned open by a click: it stays until a slice is chosen or the slice is clicked again.
    var pinned = false
    var hover: RadialHit?
    var live: [String: RadialLive] = [:]
    /// Points per side. The ring is drawn at 440 and scaled, so a small preview matches the real thing.
    var size: CGFloat = RadialGeometry.canvas
    /// The drawing area before scaling: 440 for the two rings, larger when a sub-ring can open.
    var extent: CGFloat = RadialGeometry.canvas

    private static let gap = 1.2
    private static let lift: CGFloat = 6

    var body: some View {
        let scale = size / extent
        ZStack {
            // One sheet of frosted glass, cut into slices and a hub.
            FrostedMaterial(cornerRadius: 0)
                .mask { shapes }
            if !child.isEmpty { ring(child, index: 2, radii: RadialGeometry.childRing) }
            ring(outer, index: 1, radii: RadialGeometry.outerRing)
            ring(inner, index: 0, radii: RadialGeometry.innerRing)
            hub
        }
        .frame(width: extent, height: extent)
        .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
        .scaleEffect(scale)
        .frame(width: size, height: size)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Radial menu")
    }

    private var hovered: RadialAction? {
        guard let hover else { return nil }
        let list = hover.ring == 0 ? inner : (hover.ring == 1 ? outer : child)
        return list.indices.contains(hover.index) ? list[hover.index] : nil
    }

    /// The silhouette of every slice and the hub, used to cut the frosted sheet.
    private var shapes: some View {
        ZStack {
            ForEach(Array(child.enumerated()), id: \.element.id) { position, _ in
                sector(ringIndex: 2, position: position, count: child.count, radii: RadialGeometry.childRing)
            }
            ForEach(Array(outer.enumerated()), id: \.element.id) { position, _ in
                sector(ringIndex: 1, position: position, count: outer.count, radii: RadialGeometry.outerRing)
            }
            ForEach(Array(inner.enumerated()), id: \.element.id) { position, _ in
                sector(ringIndex: 0, position: position, count: inner.count, radii: RadialGeometry.innerRing)
            }
            Circle().frame(width: RadialGeometry.hole * 2 - 8, height: RadialGeometry.hole * 2 - 8)
        }
    }

    /// Where a slice sits: the centre and width in degrees. The sub-ring is a fan around the slice that opened it.
    private func placement(ringIndex: Int, position: Int, count: Int) -> (center: Double, step: Double) {
        if ringIndex == 2 {
            let parent = Double(openParent ?? 0) * 360 / Double(max(outer.count, 1))
            return (RadialGeometry.childCenter(position: position, count: count, parentAngle: parent), RadialGeometry.childSpan(count: count))
        }
        let step = 360 / Double(max(count, 1))
        return (Double(position) * step, step)
    }

    private func sector(ringIndex: Int, position: Int, count: Int, radii: ClosedRange<CGFloat>) -> AnnularSector {
        let (center, step) = placement(ringIndex: ringIndex, position: position, count: count)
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
            } else if pinned, let parent = openParent, outer.indices.contains(parent) {
                VStack(spacing: 3) {
                    Image(systemName: "pin.fill").font(.system(size: 15, weight: .medium))
                    Text("\(outer[parent].title)\nclick it to close").font(.system(size: 8, weight: .semibold)).multilineTextAlignment(.center).opacity(0.8)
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
                let (center, _) = placement(ringIndex: ringIndex, position: position, count: actions.count)
                let pointed = hover == RadialHit(ring: ringIndex, index: position)
                let parent = ringIndex == 1 && openParent == position
                let lit = pointed || parent
                let state = live[action.id]
                let on = state?.isOn == true
                let mid = (radii.lowerBound + radii.upperBound) / 2
                let radians = center * .pi / 180
                let shape = sector(ringIndex: ringIndex, position: position, count: actions.count, radii: radii)
                ZStack {
                    if lit { shape.fill(Color.accentColor.opacity(pointed ? 0.62 : (pinned ? 0.55 : 0.34))) }
                    else if on { shape.fill(Color.accentColor.opacity(0.2)) }
                    shape.stroke(LinearGradient(colors: [.white.opacity(lit ? 0.6 : 0.34), .white.opacity(lit ? 0.3 : 0.1)],
                                                startPoint: .top, endPoint: .bottom), lineWidth: 1)
                    glyph(action, ringIndex: ringIndex, lit: lit, on: on)
                        .offset(x: mid * CGFloat(sin(radians)), y: -mid * CGFloat(cos(radians)))
                    if action.isGroup {
                        // A small arrow on the outer edge says this slice opens another ring.
                        Image(systemName: parent && pinned ? "pin.fill" : "chevron.compact.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white.opacity(lit ? 0.95 : 0.6))
                            .rotationEffect(.degrees(parent && pinned ? 0 : center - 90))
                            .offset(x: (radii.upperBound - 8) * CGFloat(sin(radians)), y: -(radii.upperBound - 8) * CGFloat(cos(radians)))
                    }
                    if let badge = state?.badge {
                        Text(badge)
                            .font(.system(size: 9, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor))
                            .offset(x: (mid + 15) * CGFloat(sin(radians)) + 10, y: -(mid + 15) * CGFloat(cos(radians)) - 10)
                    }
                    if on {
                        Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                            .overlay(Circle().stroke(.white.opacity(0.9), lineWidth: 1))
                            .offset(x: (mid + 16) * CGFloat(sin(radians)) + 12, y: -(mid + 16) * CGFloat(cos(radians)) - 12)
                    }
                }
                .animation(FluenceMotion.press, value: lit)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(action.title)
                .accessibilityValue(on ? "On" : (state?.isOn == false ? "Off" : (state?.badge ?? "")))
                .accessibilityIdentifier("radial-\(ringIndex)-\(position)")
            }
        }
    }

    @ViewBuilder
    private func glyph(_ action: RadialAction, ringIndex: Int, lit: Bool, on: Bool) -> some View {
        if action.id.hasPrefix("app:") {
            Image(nsImage: RadialIcons.icon(forAppAt: String(action.id.dropFirst(4))))
                .resizable().frame(width: ringIndex == 0 ? 22 : 26, height: ringIndex == 0 ? 22 : 26)
        } else {
            Image(systemName: action.symbol)
                .font(.system(size: ringIndex == 0 ? 17 : 20, weight: .medium))
                .foregroundStyle(on && !lit ? Color.accentColor : .white.opacity(lit ? 1 : 0.9))
        }
    }
}

/// App icons for slices, looked up once per app.
@MainActor
enum RadialIcons {
    private static let cache = NSCache<NSString, NSImage>()
    static func clear() { cache.removeAllObjects() }

    static func icon(forAppAt path: String) -> NSImage {
        IdleOffloader.shared.touch("radialIcons")
        if let cached = cache.object(forKey: path as NSString) { return cached }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 32, height: 32)
        cache.setObject(icon, forKey: path as NSString)
        return icon
    }
}
