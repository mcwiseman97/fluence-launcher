import SwiftUI

/// What the notch shows about Canvas. It only reads the copy already saved by the Canvas tool: no networking, no timers.
/// The strip re-reads it whenever the notch's own minute clock ticks or the saved data changes.
@MainActor
enum CanvasNotchSummary {
    /// Missing-work alerts older than this are not news any more.
    private static let missingWindow: TimeInterval = 12 * 3600
    private static var seenAt = Date.distantPast
    private static var dismissedDue = Set<Int>()

    /// A live activity for the resting strip: something due within the hour, or work that just went missing.
    static func activity() -> NotchActivity? {
        let store = CanvasStore.shared
        store.loadIfNeeded()
        guard store.connection != .notConfigured, store.connection != .expired else { return nil }
        let now = Date()
        if let item = store.dueSoon(within: 1).first(where: { $0.due.timeIntervalSince(now) <= 3600 && !dismissedDue.contains($0.id) }) {
            let tint = CanvasFormat.color(for: item.courseId)
            return NotchActivity(id: "canvas-due-\(item.id)", leading: .symbol("graduationcap.fill"), trailing: .countdown(item.due), tint: tint,
                                 module: .canvas, accessibilityText: "\(item.assignment.title) is due soon")
        }
        if let change = store.changes.first(where: { $0.kind == .missing && $0.date > seenAt && now.timeIntervalSince($0.date) < missingWindow }) {
            return NotchActivity(id: "canvas-missing-\(change.id.uuidString)", leading: .symbol("exclamationmark.triangle.fill"), trailing: .text("Missing"),
                                 tint: .red, module: .canvas, accessibilityText: "Missing: \(change.title)")
        }
        return nil
    }

    /// Looking at the page counts as seeing what the strip was pointing at.
    static func acknowledge() {
        seenAt = Date()
        let store = CanvasStore.shared
        dismissedDue.formUnion(store.dueSoon(within: 1).filter { $0.due.timeIntervalSinceNow <= 3600 }.map(\.id))
    }
}
