import AppKit
import ApplicationServices
import Observation

/// One alert gathered by the notch: a macOS notification banner seen on screen, or something Fluence itself reported.
struct NotchNotification: Identifiable, Equatable {
    enum Source: Equatable { case system, fluence }

    let id: String
    var app: String
    var title: String
    var subtitle: String
    var body: String
    var date: Date
    var source: Source
    var symbol: String?
    /// The banner on screen, while it is still there. Lets the notch close it or reply through it.
    var element: AXUIElement?
    var actions: [String]

    var canReply: Bool { element != nil && actions.contains { $0.localizedCaseInsensitiveContains("reply") } }
    var isLive: Bool { element != nil }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.body == rhs.body && lhs.isLive == rhs.isLive && lhs.actions == rhs.actions
    }
}

/// Gathers notifications into the notch. macOS has no public API for other apps' notifications, so this reads the
/// banners Notification Center puts on screen through Accessibility (which Fluence already has for the Dock bar):
/// their app, title and text, and the actions they offer (Close, Reply, Show). Nothing is written to disk; the list
/// lives only while Fluence runs.
@MainActor
@Observable
final class NotificationHub {
    static let shared = NotificationHub()
    static let notificationCenterBundle = "com.apple.notificationcenterui"

    private(set) var items: [NotchNotification] = []
    private(set) var unread = 0
    private(set) var needsAccessibility = false
    private(set) var replyStatus: String?

    @ObservationIgnored private var observer: AXObserver?
    @ObservationIgnored private var observedPID: pid_t = 0
    @ObservationIgnored private var poll: Timer?
    @ObservationIgnored private var seen: Set<String> = []

    /// The notch and the Fluence Dock's notifications tile read the same hub; it scans while either wants it.
    @ObservationIgnored private var notchWants = false
    @ObservationIgnored private var dockWants = false

    func start() {
        notchWants = true
        begin()
    }

    func stop() {
        notchWants = false
        if !dockWants || !NotchPreferences.shared.data.captureSystemNotifications { end() }
    }

    /// The dock holds the hub open while a notifications tile is on a dock.
    func setDockLease(_ on: Bool) {
        guard dockWants != on else { return }
        dockWants = on
        if on { begin() } else if !notchWants { end() }
    }

    private func begin() {
        guard poll == nil else { return }
        guard NotchPreferences.shared.data.captureSystemNotifications else { return }
        needsAccessibility = !AXIsProcessTrusted()
        attachObserver()
        let poll = Timer(timeInterval: 10, repeats: true) { _ in
            FeatureMeter.shared.time(.notchNotifications) { MainActor.assumeIsolated { NotificationHub.shared.scan() } }
        }
        poll.tolerance = 3
        RunLoop.main.add(poll, forMode: .common)
        self.poll = poll
        scan()
    }

    private func end() {
        poll?.invalidate()
        poll = nil
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode) }
        observer = nil
        observedPID = 0
        for index in items.indices { items[index].element = nil }
    }

    func markRead() { unread = 0 }

    // MARK: Fluence's own alerts

    func post(app: String = "Fluence", title: String, body: String, symbol: String) {
        let item = NotchNotification(id: "fluence-" + UUID().uuidString, app: app, title: title, subtitle: "", body: body,
                                     date: Date(), source: .fluence, symbol: symbol, element: nil, actions: [])
        insert(item)
    }

    // MARK: Reading banners

    private var notificationCenterApp: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.notificationCenterBundle).first
    }

    private func attachObserver() {
        guard AXIsProcessTrusted(), let app = notificationCenterApp, app.processIdentifier != observedPID else { return }
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, _, _ in
            DispatchQueue.main.async { FeatureMeter.shared.time(.notchNotifications) { MainActor.assumeIsolated { NotificationHub.shared.scan() } } }
        }
        guard AXObserverCreate(app.processIdentifier, callback, &created) == .success, let created else { return }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        for name in [kAXWindowCreatedNotification, kAXCreatedNotification, kAXUIElementDestroyedNotification] {
            AXObserverAddNotification(created, root, name as CFString, nil)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
        observer = created
        observedPID = app.processIdentifier
    }

    private func scan() {
        needsAccessibility = !AXIsProcessTrusted()
        guard !needsAccessibility, let app = notificationCenterApp else { return }
        if app.processIdentifier != observedPID { attachObserver() }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.3)
        var banners: [AXUIElement] = []
        for window in AX.children(root, attribute: kAXWindowsAttribute) {
            collectBanners(in: window, depth: 0, into: &banners)
        }
        var liveIDs = Set<String>()
        for banner in banners {
            guard let item = read(banner) else { continue }
            liveIDs.insert(item.id)
            if let index = items.firstIndex(where: { $0.id == item.id }) {
                if items[index] != item || items[index].element == nil { items[index].element = banner; items[index].actions = item.actions }
            } else if !seen.contains(item.id) {
                seen.insert(item.id)
                insert(item)
            }
        }
        // Banners that left the screen stay in the list, without their live controls.
        for index in items.indices where items[index].element != nil && !liveIDs.contains(items[index].id) {
            items[index].element = nil
            items[index].actions = []
        }
        if seen.count > 2000 { seen = Set(items.map(\.id)) }
        updateCall()
    }

    // MARK: Calls

    private static let callApps: Set<String> = ["FaceTime", "Phone", "WhatsApp", "Zoom", "zoom.us", "Microsoft Teams", "Slack", "Discord", "Signal", "Telegram", "Skype"]
    private static let answerWords = ["Accept", "Answer"]
    private static let declineWords = ["Decline", "Reject"]

    /// A banner still on screen that offers to answer is a ringing call.
    private func updateCall() {
        let ringing = items.first { item in
            item.isLive && item.actions.contains { action in Self.answerWords.contains { action.localizedCaseInsensitiveContains($0) } }
                && (Self.callApps.contains(item.app) || item.actions.contains { action in Self.declineWords.contains { action.localizedCaseInsensitiveContains($0) } })
        }
        NotchActivityCenter.shared.setCall(ringing.map { NotchCall(id: $0.id, caller: $0.title.isEmpty ? $0.body : $0.title, app: $0.app) })
    }

    /// Answers or declines the ringing call through its banner.
    func respondToCall(accept: Bool) {
        guard let call = NotchActivityCenter.shared.call else { return }
        guard let item = items.first(where: { $0.id == call.id }), let element = item.element else {
            NotchActivityCenter.shared.setCall(nil)
            return
        }
        let words = accept ? Self.answerWords : Self.declineWords
        _ = words.first { perform($0, on: element) }
        NotchActivityCenter.shared.setCall(nil)
    }

    private func collectBanners(in element: AXUIElement, depth: Int, into banners: inout [AXUIElement]) {
        guard depth < 7 else { return }
        let subrole = AX.string(element, kAXSubroleAttribute) ?? ""
        if subrole.hasPrefix("AXNotificationCenter"), subrole != "AXNotificationCenterBannerStack" || AX.children(element).isEmpty {
            if AX.children(element).contains(where: { AX.string($0, kAXIdentifierAttribute) == "title" || AX.string($0, kAXIdentifierAttribute) == "body" }) {
                banners.append(element)
                return
            }
        }
        // Widgets live in their own windows; skip them.
        if let identifier = AX.string(element, kAXIdentifierAttribute), identifier.hasPrefix("widget") { return }
        for child in AX.children(element) { collectBanners(in: child, depth: depth + 1, into: &banners) }
    }

    private func read(_ banner: AXUIElement) -> NotchNotification? {
        var title = "", subtitle = "", body = ""
        for child in AX.children(banner) {
            let value = AX.string(child, kAXValueAttribute) ?? ""
            switch AX.string(child, kAXIdentifierAttribute) {
            case "title": title = value
            case "subtitle": subtitle = value
            case "body": body = value
            default: break
            }
        }
        guard !(title.isEmpty && body.isEmpty) else { return nil }
        let description = AX.string(banner, kAXDescriptionAttribute) ?? ""
        let tail = [title, subtitle, body].filter { !$0.isEmpty }.joined(separator: ", ")
        var app = description.hasSuffix(tail) ? String(description.dropLast(tail.count)) : (description.components(separatedBy: ", ").first ?? "")
        app = app.trimmingCharacters(in: CharacterSet(charactersIn: ", ").union(.whitespaces))
        let identifier = AX.string(banner, kAXIdentifierAttribute) ?? ""
        let key = identifier.isEmpty ? "\(app)|\(title)|\(subtitle)|\(body)" : identifier + "|" + title + "|" + body
        let actions = AX.actionNames(banner).map(AX.actionTitle)
        return NotchNotification(id: key, app: app.isEmpty ? String(localized: "Notification") : app, title: title, subtitle: subtitle,
                                 body: body, date: Date(), source: .system, symbol: nil, element: banner, actions: actions)
    }

    private func insert(_ item: NotchNotification) {
        items.insert(item, at: 0)
        let limit = NotchPreferences.shared.data.notificationHistoryLimit
        if items.count > limit { items.removeLast(items.count - limit) }
        unread += 1
    }

    // MARK: Acting

    func appIcon(for item: NotchNotification) -> NSImage? {
        if item.source == .fluence { return NSApp.applicationIconImage }
        if let running = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == item.app }) { return running.icon }
        for folder in ["/Applications", "/System/Applications", "/Applications/Utilities", "/System/Applications/Utilities"] {
            let path = folder + "/" + item.app + ".app"
            if FileManager.default.fileExists(atPath: path) { return NSWorkspace.shared.icon(forFile: path) }
        }
        return nil
    }

    /// Opens what the notification is about: the banner's own click when it is still showing, otherwise its app.
    func open(_ item: NotchNotification) {
        if let element = item.element, AXUIElementPerformAction(element, kAXPressAction as CFString) == .success { return }
        if let running = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == item.app }) {
            running.activate()
        }
    }

    func clear(_ item: NotchNotification) {
        if let element = item.element { perform("Close", on: element) }
        items.removeAll { $0.id == item.id }
    }

    func clearAll() {
        for item in items where item.element != nil { perform("Close", on: item.element!) }
        items.removeAll()
        unread = 0
    }

    /// Replies through the banner's own Reply action, the way clicking Reply on it would.
    func reply(to item: NotchNotification, text: String) async -> Bool {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, let element = item.element, perform("Reply", on: element) else {
            replyStatus = String(localized: "That notification can no longer be answered here.")
            return false
        }
        // The banner swaps in a text field; wait for it.
        for _ in 0..<15 {
            try? await Task.sleep(for: .milliseconds(100))
            if let field = AX.firstDescendant(of: element, roles: [kAXTextFieldRole, kAXTextAreaRole]) {
                AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, message as CFString)
                if let send = AX.firstDescendant(of: element, roles: [kAXButtonRole], titled: ["Send", String(localized: "Send")]) {
                    AXUIElementPerformAction(send, kAXPressAction as CFString)
                } else {
                    AXUIElementPerformAction(field, kAXConfirmAction as CFString)
                }
                replyStatus = String(localized: "Replied to \(item.app).")
                items.removeAll { $0.id == item.id }
                return true
            }
        }
        replyStatus = String(localized: "\(item.app) didn't open a reply field.")
        return false
    }

    @discardableResult
    private func perform(_ name: String, on element: AXUIElement) -> Bool {
        guard let action = AX.actionNames(element).first(where: { AX.actionTitle($0).localizedCaseInsensitiveContains(name) }) else { return false }
        return AXUIElementPerformAction(element, action as CFString) == .success
    }
}

/// Small Accessibility helpers.
enum AX {
    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    static func children(_ element: AXUIElement, attribute: String = kAXChildrenAttribute) -> [AXUIElement] {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    static func actionNames(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return names as? [String] ?? []
    }

    /// "Name:Close\nTarget:…" → "Close"; plain action names stay as they are.
    static func actionTitle(_ raw: String) -> String {
        let first = raw.components(separatedBy: "\n").first ?? raw
        return first.hasPrefix("Name:") ? String(first.dropFirst(5)) : first
    }

    static func firstDescendant(of element: AXUIElement, roles: [String], titled titles: [String]? = nil, depth: Int = 0) -> AXUIElement? {
        guard depth < 8 else { return nil }
        for child in children(element) {
            if let role = string(child, kAXRoleAttribute), roles.contains(role) {
                if let titles {
                    let label = string(child, kAXTitleAttribute) ?? string(child, kAXDescriptionAttribute) ?? ""
                    if titles.contains(where: { label.localizedCaseInsensitiveContains($0) }) { return child }
                } else {
                    return child
                }
            }
            if let found = firstDescendant(of: child, roles: roles, titled: titles, depth: depth + 1) { return found }
        }
        return nil
    }
}
