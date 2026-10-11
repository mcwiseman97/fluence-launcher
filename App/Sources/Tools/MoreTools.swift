import AppKit
import FluenceTools
import Observation
import SwiftUI
import UserNotifications
import Vision

// MARK: Process manager

@MainActor
enum ProcessActions {
    static let protectedNames: Set<String> = ["launchd", "kernel_task", "WindowServer", "loginwindow", "Finder", "Dock", "SystemUIServer"]

    static func snapshot() -> [ProcessInfoRow] {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/ps")
        process.arguments = ["-axo", "pid=,pcpu=,rss=,comm="]
        let pipe = Pipe()
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return ProcessParser.parse(String(decoding: data, as: UTF8.self))
    }

    /// Quits politely (apps get a normal quit request, other processes SIGTERM),
    /// or kills outright. Returns a message if it was refused or failed.
    static func end(_ row: ProcessInfoRow, force: Bool) -> String? {
        if row.pid <= 1 || row.pid == ProcessInfo.processInfo.processIdentifier { return "That process can't be quit from here." }
        if protectedNames.contains(row.name) { return "\(row.name) is part of macOS and is left alone." }
        if !force, let app = NSRunningApplication(processIdentifier: row.pid) {
            return app.terminate() ? nil : "\(row.name) did not accept the quit request."
        }
        if force, let app = NSRunningApplication(processIdentifier: row.pid) { return app.forceTerminate() ? nil : "Could not force quit \(row.name)." }
        return kill(row.pid, force ? SIGKILL : SIGTERM) == 0 ? nil : "Not allowed to end \(row.name) (it belongs to the system or another user)."
    }
}

struct ProcessesScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation
    @AppStorage("processAppsOnly") private var appsOnly = false
    @AppStorage("processRefreshSeconds") private var refreshSeconds = 3
    @State private var rows: [ProcessInfoRow] = []
    private enum Sort: String, CaseIterable { case memory = "Memory", cpu = "CPU", name = "Name" }
    @State private var sort = Sort.memory
    @State private var selectedPID: Int32?

    var body: some View {
        ItemListScreen(
            prompt: "Search running apps and processes", empty: "No process matches",
            footer: [AnyView(Label("Force Quit", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "↩"))),
                     AnyView(Label("Sort: \(sort.rawValue)", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "S")))],
            leading: "↩ quits", refresh: .seconds(refreshSeconds),
            onSelect: { id in selectedPID = id.flatMap { $0.hasPrefix("pid-") ? Int32($0.dropFirst(4)) : nil } }
        ) { query in
            let needle = query.trimmingCharacters(in: .whitespaces)
            var list = rows.filter { needle.isEmpty || $0.name.localizedCaseInsensitiveContains(needle) || String($0.pid) == needle }
            if appsOnly { list = list.filter { NSRunningApplication(processIdentifier: $0.pid)?.activationPolicy == .regular } }
            switch sort {
            case .memory: list.sort { $0.rssKB > $1.rssKB }
            case .cpu: list.sort { $0.cpu != $1.cpu ? $0.cpu > $1.cpu : $0.rssKB > $1.rssKB }
            case .name: list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
            return list.prefix(80).map { row in
                let icon = NSRunningApplication(processIdentifier: row.pid)?.icon.map { RowIcon.image($0) } ?? .symbol("gearshape.2")
                return ToolItem(id: "pid-\(row.pid)", title: row.name,
                                subtitle: "PID \(row.pid) · \(String(format: "%.1f", row.cpu))% CPU · \(row.memory)", icon: icon) {
                    if let problem = ProcessActions.end(row, force: false) { navigation.show(problem) } else { dismiss() }
                }
            }
        }
        .task {
            // Reads `ps` off the main thread; the list keeps its rows between refreshes.
            while !Task.isCancelled {
                let fresh = await Task.detached { await ProcessActions.snapshot() }.value
                rows = fresh
                try? await Task.sleep(for: .seconds(refreshSeconds))
            }
        }
        .background {
            Group {
                Button("Cycle Sort") { sort = Sort.allCases[(Sort.allCases.firstIndex(of: sort)! + 1) % Sort.allCases.count] }
                    .keyboardShortcut("s", modifiers: .command)
                Button("Force Quit") { forceQuitSelected() }.keyboardShortcut(.return, modifiers: .command)
            }
            .disabled(navigation.hasOverlay)
            .opacity(0).accessibilityHidden(true)
        }
    }

    private func forceQuitSelected() {
        guard let pid = selectedPID, let row = rows.first(where: { $0.pid == pid }) else { return }
        if let problem = ProcessActions.end(row, force: true) { navigation.show(problem) } else { dismiss() }
    }
}

struct ProcessesOptions: View {
    @AppStorage("processAppsOnly") private var appsOnly = false
    @AppStorage("processRefreshSeconds") private var refreshSeconds = 3
    var body: some View {
        Section {
            Toggle("Show only apps", isOn: $appsOnly).accessibilityIdentifier("process-apps-only")
            Picker("Refresh the list every", selection: $refreshSeconds) {
                ForEach([1, 3, 5, 10], id: \.self) { Text($0 == 1 ? "1 second" : "\($0) seconds").tag($0) }
            }
            .accessibilityIdentifier("process-refresh")
        } header: { Text("List") } footer: {
            Text("Return quits the highlighted process politely. ⌘Return force quits it. macOS's own core processes are never touched.")
        }
    }
}

extension LauncherTool {
    @MainActor static let processes = LauncherTool(
        id: "processes", title: "Process Manager", summary: "See what is running and quit apps or processes",
        symbol: "chart.bar.doc.horizontal", tint: .gray,
        keywords: ["process", "processes", "quit app", "kill", "force quit", "activity monitor", "task manager", "running apps", "cpu", "memory"],
        screen: { dismiss in AnyView(ProcessesScreen(dismiss: dismiss)) },
        options: { AnyView(ProcessesOptions()) }
    )
}

// MARK: Timers and Pomodoro

@MainActor
@Observable
final class TimerService {
    static let shared = TimerService()

    struct Running: Identifiable {
        let id = UUID()
        var label: String
        var end: Date
        var isFocus: Bool
    }

    private(set) var timers: [Running] = []
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]

    var autoBreak: Bool {
        get { UserDefaults.standard.object(forKey: "timerAutoBreak") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "timerAutoBreak") }
    }

    func start(seconds: TimeInterval, label: String, isFocus: Bool = false) {
        requestNotificationsIfNeeded()
        let timer = Running(label: label, end: Date().addingTimeInterval(seconds), isFocus: isFocus)
        timers.append(timer)
        tasks[timer.id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.finish(timer)
        }
    }

    func cancel(_ id: UUID) {
        tasks[id]?.cancel()
        tasks[id] = nil
        timers.removeAll { $0.id == id }
    }

    private func finish(_ timer: Running) {
        timers.removeAll { $0.id == timer.id }
        tasks[timer.id] = nil
        NSSound(named: "Glass")?.play()
        notify(title: timer.label + " is done", body: timer.isFocus && autoBreak ? "A 5-minute break has started." : "Time's up.")
        if timer.isFocus && autoBreak { start(seconds: 300, label: "Break") }
    }

    private func requestNotificationsIfNeeded() {
        guard !CommandLine.arguments.contains("--skip-notification-prompt") else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notify(title: String, body: String) {
        guard !CommandLine.arguments.contains("--skip-notification-prompt") else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

struct TimersScreen: View {
    let dismiss: () -> Void
    private let service = TimerService.shared

    var body: some View {
        ItemListScreen(prompt: "Start a timer: 25, 90s, 1h30m, 1:30, or “pomodoro”", empty: "", refresh: .seconds(1)) { query in
            var rows: [ToolItem] = service.timers.map { timer in
                let left = DurationParser.clock(timer.end.timeIntervalSinceNow)
                return ToolItem(id: "running-" + timer.id.uuidString, title: timer.label + " · " + left, subtitle: "Running · ↩ cancels",
                                icon: .symbol(timer.isFocus ? "brain.head.profile" : "timer")) { service.cancel(timer.id) }
            }
            if let seconds = DurationParser.seconds(from: query) {
                let name = query.lowercased() == "pomodoro" ? "Pomodoro" : "Timer"
                rows.append(ToolItem(id: "start-typed", title: "Start \(name): \(DurationParser.clock(seconds))", subtitle: "From “\(query)”",
                                     icon: .symbol("play.circle.fill")) {
                    service.start(seconds: seconds, label: name, isFocus: name == "Pomodoro"); dismiss()
                })
            }
            let presets: [(String, String, TimeInterval, Bool)] = [("Pomodoro (25 min focus)", "brain.head.profile", 1500, true), ("5 minutes", "timer", 300, false),
                                                                    ("10 minutes", "timer", 600, false), ("15 minutes", "timer", 900, false),
                                                                    ("30 minutes", "timer", 1800, false), ("1 hour", "timer", 3600, false)]
            for (title, symbol, seconds, focus) in presets where query.isEmpty || title.localizedCaseInsensitiveContains(query) {
                rows.append(ToolItem(id: "preset-" + title, title: title, subtitle: focus && service.autoBreak ? "Then a 5-minute break" : nil, icon: .symbol(symbol)) {
                    service.start(seconds: seconds, label: focus ? "Pomodoro" : title, isFocus: focus); dismiss()
                })
            }
            return rows
        }
    }
}

struct TimersOptions: View {
    @State private var service = TimerService.shared
    var body: some View {
        Section {
            Toggle("Start a 5-minute break after a Pomodoro", isOn: Binding(get: { service.autoBreak }, set: { service.autoBreak = $0 }))
                .accessibilityIdentifier("timers-auto-break")
        } header: { Text("Pomodoro") } footer: {
            Text("Timers keep running while the launcher is closed and notify you when they finish. macOS asks for permission to show notifications the first time you start one.")
        }
    }
}

extension LauncherTool {
    @MainActor static let timers = LauncherTool(
        id: "timers", title: "Timers & Pomodoro", summary: "Countdown timers and a 25-minute focus timer with breaks",
        symbol: "timer", tint: .orange, keywords: ["timer", "timers", "pomodoro", "countdown", "focus", "stopwatch", "alarm", "remind me"],
        screen: { dismiss in AnyView(TimersScreen(dismiss: dismiss)) },
        options: { AnyView(TimersOptions()) }
    )
}

// MARK: Network

enum NetworkInfo {
    static func addresses() -> [(interface: String, family: String, address: String)] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var result: [(String, String, String)] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let addr = entry.ifa_addr, Int32(entry.ifa_flags) & IFF_UP != 0, Int32(entry.ifa_flags) & IFF_LOOPBACK == 0 else { continue }
            let family = addr.pointee.sa_family
            guard family == UInt8(AF_INET) || family == UInt8(AF_INET6) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            if family == UInt8(AF_INET6), text.hasPrefix("fe80") { continue }   // link-local noise
            result.append((String(cString: entry.ifa_name), family == UInt8(AF_INET) ? "IPv4" : "IPv6", text))
        }
        // IPv4 first: it is the address people usually want.
        return result.sorted { ($0.1 == "IPv4") != ($1.1 == "IPv4") ? $0.1 == "IPv4" : false }
    }
}

@MainActor
@Observable
final class PublicIP {
    static let shared = PublicIP()
    private(set) var value: String?
    private(set) var isLoading = false

    func lookup() {
        guard !isLoading, let url = URL(string: "https://api.ipify.org") else { return }
        isLoading = true
        Task {
            defer { isLoading = false }
            if let (data, _) = try? await URLSession.shared.data(from: url) { value = String(decoding: data, as: UTF8.self) }
        }
    }
}

struct NetworkScreen: View {
    let dismiss: () -> Void
    @AppStorage("networkPublicIP") private var allowPublic = false
    private let publicIP = PublicIP.shared

    var body: some View {
        ItemListScreen(prompt: "Network addresses", empty: "No network connection", leading: "↩ copies the value") { query in
            var rows: [ToolItem] = [
                ToolItem(id: "host", title: ProcessInfo.processInfo.hostName, subtitle: "Hostname", icon: .symbol("desktopcomputer")) { copyToPasteboard(ProcessInfo.processInfo.hostName); dismiss() }
            ]
            for entry in NetworkInfo.addresses() {
                rows.append(ToolItem(id: "\(entry.interface)-\(entry.address)", title: entry.address, subtitle: "\(entry.family) · \(entry.interface)",
                                     icon: .symbol(entry.interface.hasPrefix("en") ? "wifi" : "network")) { copyToPasteboard(entry.address); dismiss() })
            }
            if allowPublic {
                if let ip = publicIP.value {
                    rows.append(ToolItem(id: "public", title: ip, subtitle: "Public IP · ↩ copies", icon: .symbol("globe")) { copyToPasteboard(ip); dismiss() })
                } else {
                    rows.append(ToolItem(id: "public", title: publicIP.isLoading ? "Looking up…" : "Look up public IP",
                                         subtitle: "Asks api.ipify.org", icon: .symbol("globe")) { publicIP.lookup() })
                }
            } else {
                rows.append(ToolItem(id: "public-off", title: "Public IP lookup is off", subtitle: "Turn it on in Settings → Network Info; it contacts a web service",
                                     icon: .symbol("globe")) {})
            }
            return rows.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || ($0.subtitle ?? "").localizedCaseInsensitiveContains(query) }
        }
    }
}

struct NetworkOptions: View {
    @AppStorage("networkPublicIP") private var allowPublic = false
    var body: some View {
        Section {
            Toggle("Allow looking up my public IP", isOn: $allowPublic).accessibilityIdentifier("network-public")
        } header: { Text("Privacy") } footer: {
            Text("Local addresses are read from your Mac. The public address needs one request to api.ipify.org, made only when you choose it here and press Return on the row.")
        }
    }
}

extension LauncherTool {
    @MainActor static let network = LauncherTool(
        id: "network", title: "Network Info", summary: "Hostname and IP addresses, ready to copy",
        symbol: "network", tint: .blue, keywords: ["network", "ip", "ip address", "wifi", "hostname", "local ip", "public ip"],
        screen: { dismiss in AnyView(NetworkScreen(dismiss: dismiss)) },
        options: { AnyView(NetworkOptions()) }
    )
}

// MARK: Text grab (OCR)

@MainActor
@Observable
final class TextGrab {
    static let shared = TextGrab()
    private(set) var lastText: String?
    private(set) var status: String?

    static func recognize(_ image: NSImage) async -> String? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return await Task.detached {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            guard (try? VNImageRequestHandler(cgImage: cg).perform([request])) != nil else { return nil }
            let lines = request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        }.value
    }

    func recognizeClipboard() async {
        guard let image = NSImage(pasteboard: .general) else { status = "There is no image on the clipboard."; return }
        status = "Reading…"
        if let text = await Self.recognize(image) {
            lastText = text
            status = "Found \(text.split(whereSeparator: \.isNewline).count) line(s)"
        } else {
            status = "No text found in that image."
        }
    }

    /// Lets the user drag out a region of the screen, then reads it. Needs Screen Recording permission.
    func captureAndRecognize() async {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-c"]
        guard (try? process.run()) != nil else { status = "Could not start the screen capture."; return }
        await Task.detached { process.waitUntilExit() }.value
        await recognizeClipboard()
        if let text = lastText {
            copyToPasteboard(text)
            NSSound(named: "Glass")?.play()
        } else if status != nil {
            NSSound.beep()
        }
    }
}

struct TextGrabScreen: View {
    let dismiss: () -> Void
    private let grab = TextGrab.shared

    var body: some View {
        ItemListScreen(prompt: "Grab text from the screen", empty: "", leading: grab.status, refresh: .seconds(1)) { _ in
            var rows: [ToolItem] = [
                ToolItem(id: "capture", title: "Capture Text from Screen", subtitle: "Drag a region; its text is copied. macOS asks for Screen Recording access the first time.",
                         icon: .symbol("text.viewfinder")) {
                    dismiss()
                    Task { await grab.captureAndRecognize() }
                },
            ]
            if let text = grab.lastText {
                rows.append(ToolItem(id: "result", title: text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text,
                                     subtitle: "Last result · ↩ copies all \(text.count) characters", icon: .symbol("doc.plaintext")) {
                    copyToPasteboard(text); dismiss()
                })
            }
            return rows
        }
    }
}

extension LauncherTool {
    @MainActor static let textGrab = LauncherTool(
        id: "text-grab", title: "Text Grab (OCR)", summary: "Drag a region of the screen and its text is copied",
        symbol: "text.viewfinder", tint: .purple, keywords: ["ocr", "text grab", "screenshot", "capture text", "scan text", "extract text", "read text"],
        screen: { dismiss in AnyView(TextGrabScreen(dismiss: dismiss)) },
        directAction: { Task { await TextGrab.shared.captureAndRecognize() } }
    )
}

// MARK: Emoji and symbols

/// How often each emoji or symbol has been chosen, so the ones you use most are on top.
enum EmojiUsage {
    private static let countsKey = "emojiUseCounts"
    private static let recentsKey = "recentEmoji"

    static var counts: [String: Int] {
        var stored = UserDefaults.standard.dictionary(forKey: countsKey) as? [String: Int] ?? [:]
        // Before counts existed only the last few were remembered; they start with one use each.
        if stored.isEmpty {
            for character in UserDefaults.standard.stringArray(forKey: recentsKey) ?? [] { stored[character] = 1 }
        }
        return stored
    }

    static var recents: [String] { UserDefaults.standard.stringArray(forKey: recentsKey) ?? [] }

    static func record(_ character: String) {
        var counts = Self.counts
        counts[character, default: 0] += 1
        UserDefaults.standard.set(counts, forKey: countsKey)
        var list = recents.filter { $0 != character }
        list.insert(character, at: 0)
        UserDefaults.standard.set(Array(list.prefix(48)), forKey: recentsKey)
    }

    /// The most used of `candidates`: highest count first, the most recently used winning ties.
    static func mostUsed(in candidates: [EmojiItem], limit: Int) -> [EmojiItem] {
        let counts = Self.counts
        let order = recents
        return candidates
            .filter { counts[$0.character, default: 0] > 0 }
            .sorted { left, right in
                let a = counts[left.character, default: 0], b = counts[right.character, default: 0]
                if a != b { return a > b }
                let ra = order.firstIndex(of: left.character) ?? Int.max
                let rb = order.firstIndex(of: right.character) ?? Int.max
                return ra < rb
            }
            .prefix(limit)
            .map { $0 }
    }
}

struct EmojiScreen: View {
    let dismiss: () -> Void

    @Environment(LauncherNavigation.self) private var navigation
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var symbols = false
    @State private var selection: String?
    private let columns = 9
    private static let mostUsedCount = 18

    private var base: [EmojiItem] { symbols ? EmojiCatalog.symbols : EmojiCatalog.emoji }

    /// The ones used most, shown first when nothing is typed.
    private var frequent: [EmojiItem] {
        query.isEmpty ? EmojiUsage.mostUsed(in: base, limit: Self.mostUsedCount) : []
    }

    private var rest: [EmojiItem] {
        let found = EmojiCatalog.search(query, in: base, limit: 360)
        if query.isEmpty {
            let used = Set(frequent.map(\.id))
            return found.filter { !used.contains($0.id) }
        }
        // Searching: among the matches, the ones you use come first.
        let counts = EmojiUsage.counts
        return found.enumerated().sorted { left, right in
            let a = counts[left.element.character, default: 0], b = counts[right.element.character, default: 0]
            if a != b { return a > b }
            return left.offset < right.offset
        }.map(\.element)
    }

    /// Every item in reading order.
    private var items: [EmojiItem] { frequent + rest }

    /// The grid as rows, each group starting on a new row, so arrow keys follow what is on screen.
    private func rows(of list: [EmojiItem]) -> [[EmojiItem]] {
        stride(from: 0, to: list.count, by: columns).map { Array(list[$0..<min($0 + columns, list.count)]) }
    }

    private var gridRows: [[EmojiItem]] { rows(of: frequent) + rows(of: rest) }

    var body: some View {
        let list = items

        VStack(spacing: 12) {
            HStack(spacing: 10) {
                BackButton()
                SearchField(prompt: symbols ? "Search symbols" : "Search emoji", text: $query)
                    .focused($focused)
                    .onSubmit { if let item = (self.items.first { $0.id == selection } ?? self.items.first) { choose(item) } }
                    .onKeyPress(.leftArrow) { move(horizontal: -1) }
                    .onKeyPress(.rightArrow) { move(horizontal: 1) }
                    .onKeyPress(.downArrow) { move(vertical: 1) }
                    .onKeyPress(.upArrow) { move(vertical: -1) }
                Button { symbols.toggle() } label: {
                    Image(systemName: symbols ? "face.smiling" : "number").font(.title3).frame(width: 48, height: 48)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel(symbols ? "Show emoji" : "Show symbols")
                .accessibilityIdentifier("emoji-toggle")
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if !frequent.isEmpty {
                            sectionTitle("MOST USED", id: "emoji-most-used")
                            grid(frequent)
                            sectionTitle(symbols ? "ALL SYMBOLS" : "ALL EMOJI", id: "emoji-all")
                        }
                        grid(rest)
                    }
                    .padding(.horizontal, 6)
                }
                .scrollIndicators(.never)
                .onChange(of: selection) { _, id in if let id { proxy.scrollTo(id) } }
                .frame(maxWidth: .infinity)
                .overlay { if list.isEmpty { Text("No match").foregroundStyle(.secondary) } }
            }
            .transaction { $0.animation = nil }

            HStack(spacing: 16) {
                if let selection, let item = list.first(where: { $0.id == selection }) { Text(item.name.capitalized) }
                Spacer()
                Text(hint).accessibilityIdentifier("emoji-hint")
            }
            .hintBar()
        }
        .toolbar(.hidden)
        .onAppear { focused = true }
        .onChange(of: navigation.focusRequest) { focused = true }
        .onChange(of: list.map(\.id), initial: true) { _, ids in
            if !ids.contains(where: { $0 == selection }) { selection = ids.first }
        }
    }

    private func sectionTitle(_ text: String, id: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 4).padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(id)
    }

    private func grid(_ list: [EmojiItem]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns), spacing: 4) {
            ForEach(list) { item in
                Button { choose(item) } label: {
                    Text(item.character).font(.system(size: 28)).frame(maxWidth: .infinity, minHeight: 44)
                        .background { if item.id == selection { SelectionHighlight(cornerRadius: 12) } }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.name)
                .accessibilityAddTraits(item.id == selection ? .isSelected : [])
                .accessibilityIdentifier("emoji:" + item.character)
                .id(item.id)
            }
        }
    }

    /// What Return will do right now, judged from where your cursor is.
    private var hint: String {
        if !TextInsertion.pastingEnabled { return "↩ copies" }
        if !TextInsertion.isTrusted { return "↩ copies · allow Accessibility in Settings to paste" }
        return TextInsertion.currentPlan == .paste ? "↩ pastes into the text field" : "↩ copies (no text field has the cursor)"
    }

    private func choose(_ item: EmojiItem) {
        EmojiUsage.record(item.character)
        // Pasted if a text field has the cursor in the app in front, otherwise copied.
        TextInsertion.deliver(item.character, dismiss: dismiss)
    }

    private func position(of id: String?) -> (row: Int, column: Int)? {
        for (r, row) in gridRows.enumerated() {
            if let c = row.firstIndex(where: { $0.id == id }) { return (r, c) }
        }
        return nil
    }

    private func move(horizontal offset: Int) -> KeyPress.Result {
        let ids = items.map(\.id)
        guard let index = ids.firstIndex(where: { $0 == selection }) else { return .ignored }
        let target = index + offset
        if ids.indices.contains(target) { selection = ids[target] }
        return .handled
    }

    private func move(vertical offset: Int) -> KeyPress.Result {
        let table = gridRows
        guard let here = position(of: selection) else { return .ignored }
        let row = here.row + offset
        guard table.indices.contains(row) else { return .handled }
        selection = table[row][min(here.column, table[row].count - 1)].id
        return .handled
    }
}

extension LauncherTool {
    @MainActor static let emoji = LauncherTool(
        id: "emoji", title: "Emoji & Symbols", summary: "Search emoji and symbols, copy with Return",
        symbol: "face.smiling", tint: .yellow, keywords: ["emoji", "emoticon", "symbol", "symbols", "smiley", "unicode", "arrow symbol"],
        screen: { dismiss in AnyView(EmojiScreen(dismiss: dismiss)) },
        options: { AnyView(EmojiOptions()) }
    )
}


struct EmojiOptions: View {
    @AppStorage(TextInsertion.defaultsKey) private var paste = true
    @AppStorage(TypingAssist.emojiKey) private var colonSearch = true

    var body: some View {
        Section {
            Toggle("Search emoji by typing a colon", isOn: $colonSearch)
                .onChange(of: colonSearch) { _, _ in TypingAssist.shared.sync() }
                .accessibilityIdentifier("emoji-colon")
        } header: { Text("In any text field") } footer: {
            Text("Type : followed by a word, such as :smile, in any text field. Matching emoji appear next to the cursor: ↑ ↓ to choose, Return or Tab to insert, Esc to dismiss. The ones you use most come first. It only starts at the beginning of a word, so times and web addresses are left alone.")
        }
        Section {
            Toggle("Paste into the text field in front", isOn: $paste)
                .accessibilityIdentifier("emoji-paste")
            LabeledContent("Accessibility access") {
                Text(TextInsertion.isTrusted ? "Allowed" : "Not allowed yet").foregroundStyle(.secondary)
                    .accessibilityIdentifier("emoji-access")
            }
            if !TextInsertion.isTrusted {
                Button("Allow Pasting…") { TextInsertion.requestAccess() }
            }
        } header: { Text("Choosing an emoji") } footer: {
            Text("When the cursor is in a text field of the app you were using, the emoji is pasted there and your clipboard is put back. If no text field has the cursor, it is copied instead. Password fields are never pasted into. Pasting needs Accessibility access, which macOS asks you to allow once.")
        }
    }
}
