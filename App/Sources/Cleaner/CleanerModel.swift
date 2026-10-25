import AppKit
import Observation

@MainActor
@Observable
final class CleanerModel {
    static let shared = CleanerModel()

    enum Stage { case idle, scanning, review, confirming, working, done }

    enum Schedule: String, CaseIterable, Identifiable {
        case off = "Off", daily = "Every day", weekly = "Every week", monthly = "Every month"
        var id: String { rawValue }
        var interval: TimeInterval? {
            switch self {
            case .off: nil
            case .daily: 86_400
            case .weekly: 7 * 86_400
            case .monthly: 30 * 86_400
            }
        }
    }

    static let screenshotChoices: [(label: String, days: Int?)] = [
        ("Never", nil), ("After 7 days", 7), ("After 30 days", 30), ("After 90 days", 90),
    ]

    private(set) var stage = Stage.idle
    private(set) var scan = CleanScan()
    var selected: Set<String> = []
    private(set) var outcome = CleanerEngine.Outcome()
    private(set) var lastAutomatic: String?

    var schedule: Schedule {
        didSet { UserDefaults.standard.set(schedule.rawValue, forKey: "cleanerSchedule"); syncSchedule() }
    }
    /// 0 means screenshots are not touched.
    var screenshotDays: Int {
        didSet { UserDefaults.standard.set(screenshotDays, forKey: "cleanerScreenshotDays") }
    }

    /// Also look at things used in the last few days (closed apps' caches, fresh build files, recent logs).
    var thorough: Bool {
        didSet { UserDefaults.standard.set(thorough, forKey: "cleanerThorough") }
    }

    @ObservationIgnored private var timer: Timer?

    private init() {
        let d = UserDefaults.standard
        schedule = Schedule(rawValue: d.string(forKey: "cleanerSchedule") ?? "") ?? .off
        screenshotDays = d.object(forKey: "cleanerScreenshotDays") as? Int ?? 30
        thorough = d.bool(forKey: "cleanerThorough")
        if let last = d.object(forKey: "cleanerLastAutomatic") as? Date {
            lastAutomatic = "Last cleaned " + last.formatted(date: .abbreviated, time: .shortened)
        }
    }

    private var options: CleanerEngine.Options {
        let days = screenshotDays > 0 ? screenshotDays : nil
        return thorough ? .thorough(screenshotDays: days) : CleanerEngine.Options(screenshotDays: days, includeTrash: true)
    }

    // MARK: Scanning and review

    func startScan() {
        stage = .scanning
        let options = options
        Task {
            let found = await Task.detached(priority: .utility) { CleanerEngine.scan(options: options) }.value
            scan = found
            // Only what is plainly safe is ticked; leftovers that might hold documents and the Trash are left to you.
            selected = Set(found.items.filter { [.cache, .developer, .log, .screenshot].contains($0.kind) && !$0.mayHoldUserData }.map(\.id))
            stage = .review
        }
    }

    var selectedItems: [CleanItem] { scan.items.filter { selected.contains($0.id) } }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.bytes } }
    var includesTrash: Bool { selectedItems.contains { $0.kind == .trash } }

    func toggle(_ item: CleanItem) {
        if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
    }

    func setAll(_ kind: CleanItem.Kind, on: Bool) {
        for item in scan.items where item.kind == kind {
            if on { selected.insert(item.id) } else { selected.remove(item.id) }
        }
    }

    func prepare() { if !selected.isEmpty { stage = .confirming } }
    func backToReview() { stage = .review }
    func reset() { stage = .idle; scan = CleanScan(); selected = []; outcome = .init() }

    func removeSelected() {
        let items = selectedItems
        stage = .working
        Task {
            let result = await Task.detached(priority: .userInitiated) { CleanerEngine.remove(items) }.value
            outcome = result
            stage = .done
        }
    }

    // MARK: Automatic cleanup

    /// Starts or stops the checks that run the safe part on its own when it is due.
    func syncSchedule() {
        timer?.invalidate()
        timer = nil
        guard schedule != .off else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { _ in
            MainActor.assumeIsolated { CleanerModel.shared.runAutomaticIfDue() }
        }
        timer?.tolerance = 120
        runAutomaticIfDue()
    }

    private func runAutomaticIfDue() {
        guard let interval = schedule.interval, stage != .working else { return }
        let last = UserDefaults.standard.object(forKey: "cleanerLastAutomatic") as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) >= interval else { return }
        let options = options
        Task {
            let result = await Task.detached(priority: .background) { () -> CleanerEngine.Outcome in
                // Automatic runs always use the careful rules, whatever the manual scan is set to.
                let found = CleanerEngine.scan(options: .init(screenshotDays: options.screenshotDays, includeTrash: false))
                // Only caches, logs and old screenshots: never app data, never the Trash.
                let safe = found.items.filter { [.cache, .developer, .log, .screenshot].contains($0.kind) && !$0.mayHoldUserData }
                return CleanerEngine.remove(safe)
            }.value
            UserDefaults.standard.set(Date(), forKey: "cleanerLastAutomatic")
            lastAutomatic = "Last cleaned " + Date().formatted(date: .abbreviated, time: .shortened)
                + (result.movedItems > 0 ? " · \(ByteCountFormatter.string(fromByteCount: result.movedBytes, countStyle: .file)) to the Trash" : "")
        }
    }
}
