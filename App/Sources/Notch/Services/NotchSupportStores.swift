import AppKit
import Observation
import SwiftUI

// MARK: - To-do trash

/// Reminders deleted from the notch, kept for the number of days chosen in Settings so they can be put back. Reminders
/// itself has no undo for a deletion made by another app, so the notch keeps its own copy until the time runs out.
@MainActor
@Observable
final class NotchTodoTrash {
    static let shared = NotchTodoTrash()
    private static let storageKey = "notchTodoTrash"

    private(set) var items: [NotchTrashedReminder] = []

    private init() {
        items = UserDefaults.standard.data(forKey: Self.storageKey).flatMap { try? JSONDecoder().decode([NotchTrashedReminder].self, from: $0) } ?? []
        purge()
    }

    func add(_ item: NotchTrashedReminder) {
        items.insert(item, at: 0)
        items = Array(items.prefix(300))
        save()
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    func empty() {
        items.removeAll()
        save()
    }

    func purge() {
        let days = NotchPreferences.shared.data.todoTrashDays
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        let kept = items.filter { $0.deletedAt >= cutoff }
        if kept.count != items.count { items = kept; save() }
    }

    func expires(_ item: NotchTrashedReminder) -> Date {
        item.deletedAt.addingTimeInterval(Double(NotchPreferences.shared.data.todoTrashDays) * 86_400)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: Self.storageKey) }
    }
}

// MARK: - App categories for screen time

/// Sorts apps into the App Store categories their own Info.plist declares, cached per bundle id.
@MainActor
enum AppCategories {
    private static var cache: [String: String] = [:]

    static func category(for bundleID: String) -> String {
        if let cached = cache[bundleID] { return cached }
        var result = String(localized: "Other")
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
           let bundle = Bundle(url: url), let raw = bundle.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String {
            result = title(for: raw)
        } else if bundleID.hasPrefix("com.apple.") {
            result = String(localized: "Utilities")
        }
        cache[bundleID] = result
        return result
    }

    static func title(for uti: String) -> String {
        let key = uti.replacingOccurrences(of: "public.app-category.", with: "")
        switch key {
        case "developer-tools": return String(localized: "Developer Tools")
        case "productivity", "business": return String(localized: "Productivity")
        case "social-networking": return String(localized: "Social")
        case "entertainment", "video", "music", "photography": return String(localized: "Entertainment")
        case let games where games.hasSuffix("games"): return String(localized: "Games")
        case "education", "reference", "books": return String(localized: "Education")
        case "graphics-design": return String(localized: "Creativity")
        case "news", "weather", "lifestyle", "travel", "sports", "health-fitness", "medical", "food-and-drink": return String(localized: "Lifestyle")
        case "finance": return String(localized: "Finance")
        case "utilities": return String(localized: "Utilities")
        default: return String(localized: "Other")
        }
    }

    static func color(for category: String) -> Color {
        let palette: [Color] = [.blue, .purple, .pink, .orange, .green, .teal, .indigo, .yellow, .red, .mint, .cyan, .brown]
        let index = abs(category.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }) % palette.count
        return palette[index]
    }
}
