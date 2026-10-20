import AppKit
import Contacts
import Observation
import SQLite3

/// A file attached to a text.
struct NotchAttachment: Equatable, Hashable {
    var path: String
    var name: String
    var mime: String

    var isImage: Bool {
        mime.hasPrefix("image/") || ["jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "tiff", "bmp"].contains((path as NSString).pathExtension.lowercased())
    }
}

/// One text in a conversation.
struct NotchTextMessage: Identifiable, Equatable {
    let id: Int64
    var text: String
    var date: Date
    var fromMe: Bool
    /// The sender's handle (phone number or email); empty for texts sent from this Mac.
    var handle: String
    var hasAttachment: Bool
    var attachments: [NotchAttachment] = []
    var guid = ""
    var replyToGUID = ""
    var reactions: [String] = []
    var delivered = false
    var readDate: Date?
    var edited = false
    var retracted = false
    /// A text sent from the notch that Messages hasn't written to its database yet.
    var pending = false
}

/// A conversation: one person or a group.
struct NotchConversation: Identifiable, Equatable {
    let id: Int64
    var guid: String
    var identifier: String
    var displayName: String
    var isGroup: Bool
    var participants: [String]
    var lastText: String
    var lastDate: Date
    var lastFromMe: Bool
    /// "iMessage", "SMS" or "RCS".
    var service = ""
}

/// Reads Messages' own database (read-only) and sends through the Messages app, so texts can be seen and answered in the
/// notch. Everything stays on this Mac: the database is opened read-only with parameterized queries, replies go to
/// Messages through an AppleScript that receives the text as an argument, and message content is never logged or saved.
@MainActor
@Observable
final class MessagesService {
    static let shared = MessagesService()

    enum Access: Equatable {
        case unknown
        case ready
        /// macOS keeps the database behind Full Disk Access.
        case needsFullDiskAccess
        case noDatabase
        case failed
    }

    private(set) var access = Access.unknown
    private(set) var conversations: [NotchConversation] = []
    private(set) var messages: [NotchTextMessage] = []
    /// Unread incoming texts per conversation, counted from when Fluence started watching.
    private(set) var unreadByChat: [Int64: Int] = [:]
    private(set) var selectedChatID: Int64?
    private(set) var sendStatus: String?
    private(set) var sending = false
    private(set) var contactsStatus = CNContactStore.authorizationStatus(for: .contacts)
    /// Bumped whenever a contact name resolves, so views re-read names.
    private(set) var namesVersion = 0
    /// Every contact with a number or email, for choosing a recipient.
    private(set) var directory: [(name: String, handle: String)] = []
    private(set) var pinned: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "notchMessagesPinned") ?? [])
    private(set) var muted: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "notchMessagesMuted") ?? [])

    var totalUnread: Int { unreadByChat.values.reduce(0, +) }

    @ObservationIgnored private var poll: Timer?
    @ObservationIgnored private var watchers: [String: DispatchSourceFileSystemObject] = [:]
    @ObservationIgnored private var tickPending = false
    @ObservationIgnored private var lastSignature = ""
    @ObservationIgnored private var baselineRowID: Int64 = -1
    @ObservationIgnored private var newestSeenRowID: Int64 = -1
    @ObservationIgnored private var pendingSends: [NotchTextMessage] = []
    @ObservationIgnored private var nameCache: [String: String] = [:]
    @ObservationIgnored private var contactsLoading = false
    @ObservationIgnored private var contactsLoaded = false
    @ObservationIgnored private let queue = DispatchQueue(label: "fluence.messages.read", qos: .utility)
    @ObservationIgnored private let contactStore = CNContactStore()

    nonisolated static var databaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db")
    }

    // MARK: Lifecycle

    func start() {
        guard poll == nil else { return }
        // Messages writes to the database's write-ahead log, so a file watch on it (and on the database) says when
        // something changed. The slow timer only catches a watch that lost its file (e.g. after a checkpoint).
        watchFiles()
        let timer = Timer(timeInterval: 30, repeats: true) { _ in
            FeatureMeter.shared.time(.notchMessages) {
                MainActor.assumeIsolated {
                    MessagesService.shared.watchFiles()
                    MessagesService.shared.tick()
                }
            }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        poll = timer
        refresh(force: true)
    }

    private func watchFiles() {
        let base = Self.databaseURL.path
        for suffix in ["-wal", ""] where watchers[suffix] == nil {
            let fd = open(base + suffix, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let events = source.data
                    if events.contains(.delete) || events.contains(.rename) {
                        source.cancel()
                        self.watchers[suffix] = nil
                        self.watchFiles()
                    }
                    self.scheduleTick()
                }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            watchers[suffix] = source
        }
    }

    /// A burst of writes becomes one read.
    private func scheduleTick() {
        guard tickPending == false else { return }
        tickPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            MainActor.assumeIsolated {
                self?.tickPending = false
                if self?.poll != nil { FeatureMeter.shared.time(.notchMessages) { self?.tick() } }
            }
        }
    }

    func stop() {
        poll?.invalidate()
        poll = nil
        watchers.values.forEach { $0.cancel() }
        watchers = [:]
        conversations = []
        messages = []
        unreadByChat = [:]
        selectedChatID = nil
        lastSignature = ""
        baselineRowID = -1
        newestSeenRowID = -1
        pendingSends = []
        access = .unknown
    }

    var isRunning: Bool { poll != nil }

    /// Reads again now, e.g. after the user granted Full Disk Access.
    func recheck() {
        lastSignature = ""
        refresh(force: true)
    }

    /// Cheap change detection: Messages writes to the database's write-ahead log, so its size and date move first.
    private func tick() {
        refresh(force: false)
    }

    private func signature() -> String {
        let base = Self.databaseURL.path
        var parts: [String] = []
        for suffix in ["", "-wal"] {
            if let attributes = try? FileManager.default.attributesOfItem(atPath: base + suffix) {
                let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                let date = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                parts.append("\(size):\(date)")
            } else {
                parts.append("-")
            }
        }
        return parts.joined(separator: "|")
    }

    private func refresh(force: Bool) {
        let signature = signature()
        if !force, signature == lastSignature, access == .ready { return }
        lastSignature = signature
        let chat = selectedChatID
        let baseline = baselineRowID
        queue.async { [weak self] in
            let snapshot = MessagesReader.read(selected: chat)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.apply(snapshot, baseline: baseline) }
            }
        }
    }

    // MARK: Applying a read

    private func apply(_ snapshot: MessagesReader.Snapshot, baseline: Int64) {
        guard poll != nil else { return }
        if access != snapshot.access { access = snapshot.access }
        guard snapshot.access == .ready else { return }
        // The first read only sets the line: texts that were already there aren't "new".
        if baselineRowID < 0 {
            baselineRowID = snapshot.newestRowID
            newestSeenRowID = snapshot.newestRowID
        }
        var arrivals: [(chat: Int64, message: NotchTextMessage)] = []
        for item in snapshot.recentIncoming where item.message.id > newestSeenRowID {
            arrivals.append((item.chat, item.message))
        }
        newestSeenRowID = max(newestSeenRowID, snapshot.newestRowID)

        let isViewing = NotchController.shared.presentation == .expanded && NotchController.shared.module == .messages
        for arrival in arrivals.sorted(by: { $0.message.id < $1.message.id }) {
            let viewing = isViewing && selectedChatID == arrival.chat
            let isMuted = snapshot.conversations.first { $0.id == arrival.chat }.map { muted.contains($0.guid) } ?? false
            if isMuted { continue }
            if !viewing { unreadByChat[arrival.chat, default: 0] += 1 }
            announce(arrival.message, chat: arrival.chat, snapshot: snapshot)
        }

        var updated = snapshot.conversations
        for index in updated.indices { updated[index].displayName = title(for: updated[index]) }
        if updated != conversations { conversations = updated }

        if let selected = snapshot.selectedMessages {
            var merged = selected
            // A text sent from here shows at once, and gives way to the real one when Messages records it.
            pendingSends.removeAll { pending in
                selected.contains { $0.fromMe && $0.id > baseline && $0.date >= pending.date.addingTimeInterval(-5)
                        && (pending.attachments.isEmpty ? $0.text == pending.text : $0.hasAttachment) }
                    || Date().timeIntervalSince(pending.date) > 90
            }
            merged += pendingSends
            if merged != messages { messages = merged }
        }
        resolveNames(for: updated)
    }

    private func announce(_ message: NotchTextMessage, chat: Int64, snapshot: MessagesReader.Snapshot) {
        guard NotchPreferences.shared.data.messagesLiveActivity else { return }
        let conversation = snapshot.conversations.first { $0.id == chat }
        let sender = conversation.map { name(forHandle: message.handle, conversation: $0) } ?? message.handle
        let snippet = message.text.isEmpty ? String(localized: "Attachment") : message.text.replacingOccurrences(of: "\n", with: " ")
        var line = sender + ": " + snippet
        if line.count > 34 { line = String(line.prefix(33)) + "…" }
        NotchActivityCenter.shared.flash(symbol: "message.fill", text: line, tint: .green, duration: 4.5)
    }

    // MARK: Selecting

    func select(_ chat: Int64?) {
        selectedChatID = chat
        sendStatus = nil
        if let chat { unreadByChat[chat] = nil }
        messages = []
        lastSignature = ""
        refresh(force: true)
    }

    /// Opens the conversation with the newest unread text, or the most recent one.
    func selectDefault() {
        if let unread = conversations.first(where: { (unreadByChat[$0.id] ?? 0) > 0 }) {
            select(unread.id)
        } else if selectedChatID == nil, let first = conversations.first {
            select(first.id)
        }
    }

    func markViewed() {
        if let chat = selectedChatID, unreadByChat[chat] != nil { unreadByChat[chat] = nil }
    }

    // MARK: Names

    func title(for conversation: NotchConversation) -> String {
        if conversation.isGroup {
            if !conversation.displayName.isEmpty, conversation.displayName != conversation.identifier { return conversation.displayName }
            let names = conversation.participants.map { shortName(forHandle: $0) }
            return names.isEmpty ? String(localized: "Group") : names.prefix(3).joined(separator: ", ") + (names.count > 3 ? "…" : "")
        }
        let handle = conversation.participants.first ?? conversation.identifier
        return name(forHandle: handle, conversation: conversation)
    }

    func name(forHandle handle: String, conversation: NotchConversation?) -> String {
        if handle.isEmpty { return String(localized: "Me") }
        if let cached = nameCache[Self.key(handle)] { return cached }
        return Self.pretty(handle)
    }

    func shortName(forHandle handle: String) -> String {
        let full = name(forHandle: handle, conversation: nil)
        return full.split(separator: " ").first.map(String.init) ?? full
    }

    func initials(for title: String) -> String {
        let parts = title.split(separator: " ").prefix(2)
        let letters = parts.compactMap { $0.first.map { String($0) } }.joined().uppercased()
        return letters.isEmpty || letters.contains { !$0.isLetter } ? "" : letters
    }

    private static func key(_ handle: String) -> String {
        if handle.contains("@") { return handle.lowercased() }
        return String(handle.filter(\.isNumber).suffix(10))
    }

    private static func pretty(_ handle: String) -> String {
        guard !handle.contains("@") else { return handle }
        let digits = handle.filter(\.isNumber)
        if handle.hasPrefix("+1"), digits.count == 11 {
            let n = Array(digits.dropFirst())
            return "(\(String(n[0..<3]))) \(String(n[3..<6]))-\(String(n[6..<10]))"
        }
        if digits.count == 10 {
            let n = Array(digits)
            return "(\(String(n[0..<3]))) \(String(n[3..<6]))-\(String(n[6..<10]))"
        }
        return handle
    }

    /// Asks for Contacts access once, so names replace numbers. Messages work without it.
    func requestContacts() {
        guard contactsStatus == .notDetermined else {
            if contactsStatus == .denied || contactsStatus == .restricted, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        contactStore.requestAccess(for: .contacts) { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.contactsStatus = CNContactStore.authorizationStatus(for: .contacts)
                    self.contactsLoaded = false
                    self.resolveNames(for: self.conversations)
                }
            }
        }
    }

    func requestContactsIfNeeded() {
        if contactsStatus == .notDetermined { requestContacts() }
    }

    private func resolveNames(for conversations: [NotchConversation]) {
        contactsStatus = CNContactStore.authorizationStatus(for: .contacts)
        guard contactsStatus == .authorized, !contactsLoading, !contactsLoaded else { return }
        contactsLoading = true
        let store = contactStore
        queue.async { [weak self] in
            var found: [String: String] = [:]
            var people: [(name: String, handle: String)] = []
            let keys: [CNKeyDescriptor] = [CNContactGivenNameKey as CNKeyDescriptor, CNContactFamilyNameKey as CNKeyDescriptor,
                                           CNContactNicknameKey as CNKeyDescriptor, CNContactOrganizationNameKey as CNKeyDescriptor,
                                           CNContactPhoneNumbersKey as CNKeyDescriptor, CNContactEmailAddressesKey as CNKeyDescriptor]
            let request = CNContactFetchRequest(keysToFetch: keys)
            try? store.enumerateContacts(with: request) { contact, _ in
                let full = [contact.givenName, contact.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                let name = full.isEmpty ? (contact.nickname.isEmpty ? contact.organizationName : contact.nickname) : full
                guard !name.isEmpty else { return }
                if let first = contact.phoneNumbers.first?.value.stringValue ?? contact.emailAddresses.first.map({ $0.value as String }) {
                    people.append((name, first))
                }
                for phone in contact.phoneNumbers {
                    let digits = phone.value.stringValue.filter(\.isNumber)
                    if digits.count >= 7 { found[String(digits.suffix(10))] = name }
                }
                for email in contact.emailAddresses { found[(email.value as String).lowercased()] = name }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.contactsLoading = false
                    self.contactsLoaded = true
                    self.nameCache = found
                    self.directory = people.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                    self.namesVersion += 1
                    var updated = self.conversations
                    for index in updated.indices { updated[index].displayName = self.title(for: updated[index]) }
                    self.conversations = updated
                }
            }
        }
    }

    // MARK: Sending

    /// Sends `text` to the conversation through the Messages app.
    func send(_ text: String, to conversationID: Int64) async -> Bool {
        await deliver(text: text, file: nil, to: conversationID)
    }

    /// Sends a file (an image or any other) to the conversation.
    func sendFile(_ url: URL, to conversationID: Int64) async -> Bool {
        await deliver(text: "", file: url, to: conversationID)
    }

    /// Image data from the pasteboard, kept briefly in Pictures where Messages can read it, then sent.
    static func stage(_ data: Data, ext: String) -> URL? {
        guard let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first else { return nil }
        let folder = pictures.appendingPathComponent("Fluence Outgoing", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            if let made = try? old.resourceValues(forKeys: [.creationDateKey]).creationDate, Date().timeIntervalSince(made) > 3600 {
                try? FileManager.default.removeItem(at: old)
            }
        }
        let url = folder.appendingPathComponent(UUID().uuidString + "." + ext)
        return (try? data.write(to: url)) != nil ? url : nil
    }

    /// Removes pasted images this app staged once they've been sent. Files the user picked are never touched.
    static func discardStaged(_ urls: [URL]) {
        for url in urls where url.path.contains("/Fluence Outgoing/") { try? FileManager.default.removeItem(at: url) }
    }

    private func deliver(text: String, file: URL?, to conversationID: Int64) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard file != nil || !trimmed.isEmpty, !sending, let conversation = conversations.first(where: { $0.id == conversationID }) else { return false }
        sending = true
        sendStatus = nil
        var pending = NotchTextMessage(id: Int64.max - Int64(pendingSends.count), text: trimmed, date: Date(), fromMe: true, handle: "",
                                       hasAttachment: file != nil, pending: true)
        if let file { pending.attachments = [NotchAttachment(path: file.path, name: file.lastPathComponent, mime: "")] }
        pendingSends.append(pending)
        messages.append(pending)
        let target = conversation.guid
        let fallback = conversation.isGroup ? "" : (conversation.participants.first ?? conversation.identifier)
        let result = await MessagesSender.send(text: trimmed, filePath: file?.path ?? "", chatGUID: target, buddy: fallback)
        sending = false
        switch result {
        case .sent:
            lastSignature = ""
            refresh(force: true)
            return true
        case .notAuthorized:
            fail(pending, String(localized: "Allow Fluence to control Messages: System Settings → Privacy & Security → Automation."))
        case .failed:
            fail(pending, String(localized: "Messages couldn't send that text."))
        }
        return false
    }

    private func fail(_ pending: NotchTextMessage, _ status: String) {
        pendingSends.removeAll { $0.id == pending.id }
        messages.removeAll { $0.id == pending.id }
        sendStatus = status
    }

    // MARK: Pinning and muting (kept on this Mac only)

    func togglePinned(_ conversation: NotchConversation) {
        if pinned.contains(conversation.guid) { pinned.remove(conversation.guid) } else { pinned.insert(conversation.guid) }
        UserDefaults.standard.set(Array(pinned), forKey: "notchMessagesPinned")
    }

    func toggleMuted(_ conversation: NotchConversation) {
        if muted.contains(conversation.guid) {
            muted.remove(conversation.guid)
        } else {
            muted.insert(conversation.guid)
            unreadByChat[conversation.id] = nil
        }
        UserDefaults.standard.set(Array(muted), forKey: "notchMessagesMuted")
    }

    // MARK: Writing to someone new

    /// Sends a text to a number or email that may have no conversation yet.
    func sendNew(_ text: String, to handle: String) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !target.isEmpty, !sending, target.count < 120 else { return false }
        sending = true
        sendStatus = nil
        let result = await MessagesSender.send(text: trimmed, filePath: "", chatGUID: "any;-;" + target, buddy: target)
        sending = false
        switch result {
        case .sent: lastSignature = ""; refresh(force: true); return true
        case .notAuthorized: sendStatus = String(localized: "Allow Fluence to control Messages: System Settings → Privacy & Security → Automation.")
        case .failed: sendStatus = String(localized: "Messages couldn't send that text.")
        }
        return false
    }

    // MARK: Permissions

    static func openFullDiskAccess() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(url) }
    }

    static func openAutomation() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") { NSWorkspace.shared.open(url) }
    }
}

// MARK: - Sending through Messages

enum MessagesSender {
    enum Result { case sent, notAuthorized, failed }

    /// The text and the destination travel as `argv`, never as part of the script, so nothing in a message can change
    /// what the script does.
    private static let script = """
    on run argv
        set theText to item 1 of argv
        set theGUID to item 2 of argv
        set theBuddy to item 3 of argv
        set thePath to item 4 of argv
        tell application "Messages"
            try
                if thePath is "" then
                    send theText to chat id theGUID
                else
                    send (POSIX file thePath) to chat id theGUID
                end if
            on error firstError number firstNumber
                if theBuddy is "" then error firstError number firstNumber
                set theService to 1st service whose service type = iMessage
                if thePath is "" then
                    send theText to buddy theBuddy of theService
                else
                    send (POSIX file thePath) to buddy theBuddy of theService
                end if
            end try
        end tell
    end run
    """

    private static let bundleID = "com.apple.MobileSMS"
    /// True while the running Messages is one Fluence started for a send, so Fluence closes it again afterwards.
    @MainActor private static var launchedByFluence = false
    @MainActor private static var closeTask: Task<Void, Never>?

    @MainActor
    private static var messagesApp: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    /// Sends through Messages. Reading texts never needs the app, but sending does: if it isn't running it's started
    /// hidden in the background, used, and closed again, so it never comes to the front.
    @MainActor
    static func send(text: String, filePath: String, chatGUID: String, buddy: String) async -> Result {
        closeTask?.cancel()
        if messagesApp == nil {
            guard await launchHidden() else { return .failed }
            launchedByFluence = true
        }
        let result: Result = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: run(text: text, filePath: filePath, chatGUID: chatGUID, buddy: buddy))
            }
        }
        if launchedByFluence {
            // A short pause lets Messages hand the text off before it quits; another send in the meantime cancels this.
            closeTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(6))
                guard !Task.isCancelled else { return }
                launchedByFluence = false
                // If you brought Messages forward yourself in the meantime, it stays open.
                if let app = messagesApp, !app.isActive { app.terminate() }
            }
        }
        return result
    }

    @MainActor
    private static func launchHidden() async -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        configuration.addsToRecentItems = false
        do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration) } catch { return false }
        // Wait (bounded) until it is up and answering Apple events.
        for _ in 0..<40 {
            if let app = messagesApp, app.isFinishedLaunching {
                try? await Task.sleep(for: .milliseconds(700))
                return true
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return messagesApp != nil
    }

    private static func run(text: String, filePath: String, chatGUID: String, buddy: String) -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script, "--", text, chatGUID, buddy, filePath]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = Pipe()
        do { try process.run() } catch { return .failed }
        let deadline = Date().addingTimeInterval(25)
        while process.isRunning {
            if Date() > deadline { process.terminate(); return .failed }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard process.terminationStatus != 0 else { return .sent }
        let message = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return message.contains("-1743") ? .notAuthorized : .failed
    }
}

// MARK: - Reading the database

enum MessagesReader {
    struct Incoming { var chat: Int64; var message: NotchTextMessage }

    struct Snapshot {
        var access = MessagesService.Access.failed
        var conversations: [NotchConversation] = []
        var selectedMessages: [NotchTextMessage]?
        var recentIncoming: [Incoming] = []
        var newestRowID: Int64 = 0
    }

    static func read(selected: Int64?) -> Snapshot {
        var snapshot = Snapshot()
        let path = MessagesService.databaseURL.path
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let db else {
            let permission = !FileManager.default.isReadableFile(atPath: path) && FileManager.default.fileExists(atPath: (path as NSString).deletingLastPathComponent)
            if let db { sqlite3_close(db) }
            snapshot.access = FileManager.default.fileExists(atPath: path) || permission ? .needsFullDiskAccess : .noDatabase
            return snapshot
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 800)

        // A protected database opens but refuses to be read until Full Disk Access is on.
        guard let newest = scalar(db, "SELECT COALESCE(MAX(ROWID), 0) FROM message", []) else {
            let code = sqlite3_errcode(db)
            snapshot.access = (code == SQLITE_AUTH || code == SQLITE_PERM || code == SQLITE_CANTOPEN) ? .needsFullDiskAccess : .failed
            return snapshot
        }
        snapshot.access = .ready
        snapshot.newestRowID = newest

        var chats: [NotchConversation] = []
        query(db, """
            SELECT c.ROWID, c.guid, c.chat_identifier, COALESCE(c.display_name, ''), c.style, MAX(m.date), COALESCE(c.service_name, '')
            FROM chat c JOIN chat_message_join j ON j.chat_id = c.ROWID JOIN message m ON m.ROWID = j.message_id
            GROUP BY c.ROWID ORDER BY MAX(m.date) DESC LIMIT 24
            """, []) { row in
            let style = sqlite3_column_int(row, 4)
            chats.append(NotchConversation(id: sqlite3_column_int64(row, 0), guid: text(row, 1), identifier: text(row, 2),
                                           displayName: text(row, 3), isGroup: style == 43, participants: [],
                                           lastText: "", lastDate: appleDate(sqlite3_column_int64(row, 5)), lastFromMe: false,
                                           service: text(row, 6)))
        }
        for index in chats.indices {
            let id = chats[index].id
            var people: [String] = []
            query(db, "SELECT h.id FROM chat_handle_join j JOIN handle h ON h.ROWID = j.handle_id WHERE j.chat_id = ? ORDER BY h.ROWID LIMIT 12",
                  [.int(id)]) { people.append(text($0, 0)) }
            if people.isEmpty, !chats[index].isGroup { people = [chats[index].identifier] }
            chats[index].participants = people
            if let last = messagesIn(db, chat: id, limit: 1).first {
                chats[index].lastText = last.text.isEmpty && last.hasAttachment ? String(localized: "Attachment") : last.text
                chats[index].lastDate = last.date
                chats[index].lastFromMe = last.fromMe
            }
        }
        snapshot.conversations = chats

        if let selected { snapshot.selectedMessages = Array(messagesIn(db, chat: selected, limit: 80).reversed()) }

        // Recent incoming texts across every conversation, for arrivals.
        query(db, """
            SELECT j.chat_id, m.ROWID, m.text, m.attributedBody, m.date, m.is_from_me, COALESCE(h.id, ''), m.cache_has_attachments,
                   COALESCE(m.guid, ''), COALESCE(m.thread_originator_guid, ''), m.is_delivered, m.date_read, m.date_edited, m.date_retracted
            FROM message m JOIN chat_message_join j ON j.message_id = m.ROWID LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE m.is_from_me = 0 AND m.item_type = 0 AND (m.associated_message_type IS NULL OR m.associated_message_type = 0)
            ORDER BY m.ROWID DESC LIMIT 20
            """, []) { row in
            snapshot.recentIncoming.append(Incoming(chat: sqlite3_column_int64(row, 0), message: message(row, offset: 1)))
        }
        return snapshot
    }

    private static func messagesIn(_ db: OpaquePointer, chat: Int64, limit: Int) -> [NotchTextMessage] {
        var result: [NotchTextMessage] = []
        query(db, """
            SELECT m.ROWID, m.text, m.attributedBody, m.date, m.is_from_me, COALESCE(h.id, ''), m.cache_has_attachments,
                   COALESCE(m.guid, ''), COALESCE(m.thread_originator_guid, ''), m.is_delivered, m.date_read, m.date_edited, m.date_retracted
            FROM message m JOIN chat_message_join j ON j.message_id = m.ROWID LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE j.chat_id = ? AND m.item_type = 0 AND (m.associated_message_type IS NULL OR m.associated_message_type = 0)
            ORDER BY m.date DESC, m.ROWID DESC LIMIT ?
            """, [.int(chat), .int(Int64(limit))]) { row in
            result.append(message(row, offset: 0))
        }
        if limit > 1 {
            var reactions: [String: [String: String]] = [:]
            let symbols: [Int64: String] = [2000: "❤️", 2001: "👍", 2002: "👎", 2003: "😂", 2004: "‼️", 2005: "❓"]
            query(db, """
                SELECT COALESCE(m.associated_message_guid, ''), m.associated_message_type, m.is_from_me, COALESCE(h.id, '')
                FROM message m JOIN chat_message_join j ON j.message_id = m.ROWID LEFT JOIN handle h ON h.ROWID = m.handle_id
                WHERE j.chat_id = ? AND m.associated_message_type BETWEEN 2000 AND 3005 ORDER BY m.date ASC LIMIT 600
                """, [.int(chat)]) { row in
                let raw = text(row, 0)
                let target = raw.contains("/") ? String(raw[raw.index(after: raw.lastIndex(of: "/")!)...]) : (raw.hasPrefix("bp:") ? String(raw.dropFirst(3)) : raw)
                let type = sqlite3_column_int64(row, 1)
                let who = sqlite3_column_int(row, 2) != 0 ? "me" : text(row, 3)
                if type >= 3000 { reactions[target]?[who] = nil } else if let symbol = symbols[type] { reactions[target, default: [:]][who] = symbol }
            }
            for index in result.indices {
                if let found = reactions[result[index].guid] { result[index].reactions = Array(found.values).sorted() }
            }
        }
        for index in result.indices where result[index].hasAttachment {
            query(db, """
                SELECT a.filename, COALESCE(a.mime_type, ''), COALESCE(a.transfer_name, '')
                FROM message_attachment_join j JOIN attachment a ON a.ROWID = j.attachment_id
                WHERE j.message_id = ? ORDER BY a.ROWID LIMIT 10
                """, [.int(result[index].id)]) { row in
                let raw = text(row, 0)
                guard !raw.isEmpty else { return }
                let expanded = raw.hasPrefix("~") ? NSHomeDirectory() + raw.dropFirst() : raw
                // Only files inside Messages' own Attachments folder are ever opened.
                let root = NSHomeDirectory() + "/Library/Messages/Attachments/"
                let path = URL(fileURLWithPath: expanded).resolvingSymlinksInPath().path
                guard path.hasPrefix(root) else { return }
                result[index].attachments.append(NotchAttachment(path: path, name: text(row, 2).isEmpty ? (path as NSString).lastPathComponent : text(row, 2),
                                                                 mime: text(row, 1)))
            }
        }
        return result
    }

    /// Columns from `offset`: ROWID, text, attributedBody, date, is_from_me, handle, cache_has_attachments.
    private static func message(_ row: OpaquePointer, offset: Int32) -> NotchTextMessage {
        var body = text(row, offset + 1)
        if body.isEmpty, let blob = sqlite3_column_blob(row, offset + 2) {
            let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(row, offset + 2)))
            body = decodeAttributedBody(data)
        }
        body = body.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        return NotchTextMessage(id: sqlite3_column_int64(row, offset), text: body, date: appleDate(sqlite3_column_int64(row, offset + 3)),
                                fromMe: sqlite3_column_int(row, offset + 4) != 0, handle: text(row, offset + 5),
                                hasAttachment: sqlite3_column_int(row, offset + 6) != 0,
                                guid: text(row, offset + 7), replyToGUID: text(row, offset + 8),
                                delivered: sqlite3_column_int(row, offset + 9) != 0,
                                readDate: sqlite3_column_int64(row, offset + 10) > 0 ? appleDate(sqlite3_column_int64(row, offset + 10)) : nil,
                                edited: sqlite3_column_int64(row, offset + 11) > 0, retracted: sqlite3_column_int64(row, offset + 12) > 0)
    }

    /// Newer macOS keeps a text's words only inside the `attributedBody` typedstream; its string follows the
    /// "NSString" class marker as a "+" and a length.
    static func decodeAttributedBody(_ data: Data) -> String {
        let bytes = [UInt8](data)
        let marker = Array("NSString".utf8)
        guard bytes.count > marker.count + 6,
              let start = (0...(bytes.count - marker.count)).first(where: { Array(bytes[$0..<$0 + marker.count]) == marker }) else { return "" }
        var index = start + marker.count
        let limit = min(index + 12, bytes.count)
        while index < limit, bytes[index] != 0x2B { index += 1 }
        guard index < limit else { return "" }
        index += 1
        guard index < bytes.count else { return "" }
        var length = 0
        switch bytes[index] {
        case 0x81:
            guard index + 2 < bytes.count else { return "" }
            length = Int(bytes[index + 1]) | Int(bytes[index + 2]) << 8
            index += 3
        case 0x82:
            guard index + 4 < bytes.count else { return "" }
            length = Int(bytes[index + 1]) | Int(bytes[index + 2]) << 8 | Int(bytes[index + 3]) << 16 | Int(bytes[index + 4]) << 24
            index += 5
        default:
            length = Int(bytes[index])
            index += 1
        }
        guard length > 0, index + length <= bytes.count else { return "" }
        return String(decoding: bytes[index..<index + length], as: UTF8.self)
    }

    /// Messages stores dates as nanoseconds (older systems, seconds) since 2001-01-01.
    private static func appleDate(_ value: Int64) -> Date {
        let seconds = value > 1_000_000_000_000 ? Double(value) / 1_000_000_000 : Double(value)
        return Date(timeIntervalSinceReferenceDate: seconds)
    }

    // MARK: SQLite helpers

    private enum Binding { case int(Int64) }

    private static func text(_ row: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(row, column).map { String(cString: $0) } ?? ""
    }

    private static func scalar(_ db: OpaquePointer, _ sql: String, _ bindings: [Binding]) -> Int64? {
        var value: Int64?
        query(db, sql, bindings) { value = sqlite3_column_int64($0, 0) }
        return value
    }

    @discardableResult
    private static func query(_ db: OpaquePointer, _ sql: String, _ bindings: [Binding], row: (OpaquePointer) -> Void) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return false }
        defer { sqlite3_finalize(statement) }
        for (index, binding) in bindings.enumerated() {
            switch binding {
            case .int(let value): sqlite3_bind_int64(statement, Int32(index + 1), value)
            }
        }
        while sqlite3_step(statement) == SQLITE_ROW { row(statement) }
        return true
    }
}
