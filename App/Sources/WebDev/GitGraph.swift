import SwiftUI

// MARK: - Model

struct WDRef: Hashable, Sendable {
    enum Kind: Sendable { case head, branch, remote, tag }
    var name: String
    var kind: Kind
}

struct WDGraphCommit: Identifiable, Hashable, Sendable {
    var hash: String
    var parents: [String]
    var refs: [WDRef]
    var author: String
    var date: Date
    var subject: String
    var id: String { hash }
    var short: String { String(hash.prefix(7)) }
}

struct WDGraphRow: Identifiable, Sendable {
    var commit: WDGraphCommit
    /// The lane the commit's dot sits in.
    var col: Int
    /// Whether a line arrives at the dot from above / leaves it below.
    var hasTop: Bool
    var hasBottom: Bool
    /// Lanes that run straight through this row.
    var passing: [Int]
    /// Lanes that join the dot from above (other branches ending here).
    var merges: [Int]
    /// Lanes the dot reaches out to below (a merge commit's extra parents).
    var branches: [Int]
    var laneCount: Int
    var id: String { commit.hash }
}

enum WDGraph {
    /// `git log --format` used for the graph; `parse` reads it back.
    static let format = "%H%x1f%P%x1f%D%x1f%an%x1f%at%x1f%s"

    static func parse(_ text: String) -> [WDGraphCommit] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let p = line.split(separator: "\u{1f}", maxSplits: 5, omittingEmptySubsequences: false).map(String.init)
            guard p.count == 6, p[0].count >= 7 else { return nil }
            return WDGraphCommit(hash: p[0], parents: p[1].split(separator: " ").map(String.init), refs: parseRefs(p[2]),
                                 author: p[3], date: Date(timeIntervalSince1970: TimeInterval(p[4]) ?? 0), subject: p[5])
        }
    }

    /// `HEAD -> main, origin/main, tag: v1.0` as badges.
    static func parseRefs(_ decoration: String) -> [WDRef] {
        var refs: [WDRef] = []
        for raw in decoration.split(separator: ",") {
            let item = raw.trimmingCharacters(in: .whitespaces)
            if item.isEmpty { continue }
            if item.hasPrefix("HEAD -> ") {
                refs.append(WDRef(name: String(item.dropFirst(8)), kind: .head))
            } else if item == "HEAD" {
                refs.append(WDRef(name: "HEAD", kind: .head))
            } else if item.hasPrefix("tag: ") {
                refs.append(WDRef(name: String(item.dropFirst(5)), kind: .tag))
            } else if item.hasSuffix("/HEAD") {
                continue
            } else if item.contains("/") {
                refs.append(WDRef(name: item, kind: .remote))
            } else {
                refs.append(WDRef(name: item, kind: .branch))
            }
        }
        return refs
    }

    /// Assigns each commit (newest first, topologically ordered) a lane and the lines to draw around it.
    static func layout(_ commits: [WDGraphCommit]) -> [WDGraphRow] {
        var lanes: [String?] = []
        var rows: [WDGraphRow] = []
        rows.reserveCapacity(commits.count)
        func freeLane() -> Int {
            if let i = lanes.firstIndex(where: { $0 == nil }) { return i }
            lanes.append(nil)
            return lanes.count - 1
        }
        for commit in commits {
            let before = lanes
            let matches = lanes.indices.filter { lanes[$0] == commit.hash }
            let col = matches.first ?? freeLane()
            for m in matches { lanes[m] = nil }
            var branches: [Int] = []
            if let first = commit.parents.first { lanes[col] = first }
            for parent in commit.parents.dropFirst() {
                if let existing = lanes.firstIndex(of: parent) {
                    branches.append(existing)
                } else {
                    let lane = freeLane()
                    lanes[lane] = parent
                    branches.append(lane)
                }
            }
            while lanes.last == .some(nil) { lanes.removeLast() }
            var passing: [Int] = []
            for i in 0..<min(before.count, lanes.count) where i != col && !matches.contains(i) && before[i] != nil && lanes[i] != nil {
                passing.append(i)
            }
            rows.append(WDGraphRow(commit: commit, col: col, hasTop: matches.contains(col), hasBottom: col < lanes.count && lanes[col] != nil,
                                   passing: passing, merges: matches.filter { $0 != col }, branches: branches,
                                   laneCount: max(before.count, lanes.count, col + 1)))
        }
        return rows
    }
}

// MARK: - Drawing

enum WDGraphStyle {
    static let rowHeight: CGFloat = 26
    static let laneWidth: CGFloat = 14
    static let palette: [Color] = [
        Color(light: 0x2F6FEB, dark: 0x6EA0FF), Color(light: 0x1E8E3E, dark: 0x57D17A), Color(light: 0xC2410C, dark: 0xFF9A5C),
        Color(light: 0x9333EA, dark: 0xC08BFF), Color(light: 0xB86E00, dark: 0xFFC24D), Color(light: 0x0E7490, dark: 0x5CD0E8),
        Color(light: 0xBE185D, dark: 0xFF7DB4), Color(light: 0x4D7C0F, dark: 0xA3DB4E),
    ]
    static func color(_ lane: Int) -> Color { palette[lane % palette.count] }
}

/// The lines and dot for one row of the graph.
struct WDGraphCell: View {
    let row: WDGraphRow
    let width: CGFloat

    var body: some View {
        Canvas { context, size in
            let h = size.height, mid = h / 2, w = WDGraphStyle.laneWidth
            func x(_ lane: Int) -> CGFloat { w * CGFloat(lane) + w / 2 + 2 }
            func stroke(_ path: Path, _ lane: Int) {
                context.stroke(path, with: .color(WDGraphStyle.color(lane)), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            }
            for lane in row.passing {
                var p = Path(); p.move(to: CGPoint(x: x(lane), y: 0)); p.addLine(to: CGPoint(x: x(lane), y: h)); stroke(p, lane)
            }
            if row.hasTop {
                var p = Path(); p.move(to: CGPoint(x: x(row.col), y: 0)); p.addLine(to: CGPoint(x: x(row.col), y: mid)); stroke(p, row.col)
            }
            if row.hasBottom {
                var p = Path(); p.move(to: CGPoint(x: x(row.col), y: mid)); p.addLine(to: CGPoint(x: x(row.col), y: h)); stroke(p, row.col)
            }
            for lane in row.merges {
                var p = Path()
                p.move(to: CGPoint(x: x(lane), y: 0))
                p.addCurve(to: CGPoint(x: x(row.col), y: mid), control1: CGPoint(x: x(lane), y: mid * 0.9), control2: CGPoint(x: x(row.col), y: mid * 0.5))
                stroke(p, lane)
            }
            for lane in row.branches {
                var p = Path()
                p.move(to: CGPoint(x: x(row.col), y: mid))
                p.addCurve(to: CGPoint(x: x(lane), y: h), control1: CGPoint(x: x(row.col), y: mid + mid * 0.5), control2: CGPoint(x: x(lane), y: mid + mid * 0.1))
                stroke(p, lane)
            }
            let dot = CGRect(x: x(row.col) - 4.5, y: mid - 4.5, width: 9, height: 9)
            let merge = row.commit.parents.count > 1
            let color = WDGraphStyle.color(row.col)
            if merge {
                context.fill(Path(ellipseIn: dot), with: .color(Color(nsColor: .windowBackgroundColor)))
                context.stroke(Path(ellipseIn: dot.insetBy(dx: 0.5, dy: 0.5)), with: .color(color), lineWidth: 2)
            } else {
                context.fill(Path(ellipseIn: dot), with: .color(color))
            }
        }
        .frame(width: width, height: WDGraphStyle.rowHeight)
        .accessibilityHidden(true)
    }
}

struct WDRefBadge: View {
    let ref: WDRef
    var body: some View {
        let tint: Color = switch ref.kind {
        case .head: WDStyle.accent
        case .branch: WDStyle.good
        case .remote: WDStyle.warn
        case .tag: Color.purple
        }
        HStack(spacing: 3) {
            if ref.kind == .tag { Image(systemName: "tag.fill").font(.system(size: 8)) }
            Text(ref.name).lineLimit(1)
        }
        .font(.system(size: 10, weight: .semibold))
        .padding(.horizontal, 6).padding(.vertical, 1.5)
        .foregroundStyle(tint)
        .background(Capsule().fill(tint.opacity(0.15)))
        .overlay(Capsule().strokeBorder(tint.opacity(ref.kind == .head ? 0.7 : 0.25), lineWidth: 0.75))
    }
}

func wdRelative(_ date: Date) -> String {
    if abs(date.timeIntervalSinceNow) < 10 { return "just now" }
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .abbreviated
    return f.localizedString(for: date, relativeTo: .now)
}
