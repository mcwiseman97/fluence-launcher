import AppKit
import ApplicationServices
import FluenceData
import FluenceTools
import Observation
import os
import SwiftData
import SwiftUI

/// Helps while you type in any app: a snippet's keyword (such as `;date`) turns into its text, and `:` followed by
/// letters offers matching emoji to pick.
///
/// It watches keystrokes through an event tap (the Accessibility access the other window and key features use).
/// Only a short buffer of the current word is kept, in memory, and it is cleared at once on a click, a shortcut, an
/// arrow key, a password field or when this app's own windows are in front. Nothing is stored or sent anywhere.
@MainActor
@Observable
final class TypingAssist {
    static let shared = TypingAssist()

    static let snippetsKey = "snippetExpansionEnabled"
    static let emojiKey = "emojiColonSearchEnabled"
    static let excludedKey = "typingAssistExcluded"

    /// Apps where typing help stays out of the way (terminals, editors with their own expansion, games).
    static var excluded: [String] { UserDefaults.standard.stringArray(forKey: excludedKey) ?? [] }
    static func addExcluded(_ id: String) {
        var list = excluded
        guard !list.contains(id) else { return }
        list.append(id)
        UserDefaults.standard.set(list, forKey: excludedKey)
        shared.frontExcluded = list.contains(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
    }
    static func removeExcluded(_ id: String) {
        UserDefaults.standard.set(excluded.filter { $0 != id }, forKey: excludedKey)
        shared.frontExcluded = excluded.contains(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
    }
    /// Whether the app in front is excluded; kept up to date on activation so a key press costs nothing.
    /// Read by the input router from its own thread: whether the app in front is excluded, and whether a word,
    /// suggestion or replacement is in progress (so clicks and shortcut keys still matter).
    @ObservationIgnored fileprivate let routing = OSAllocatedUnfairLock(initialState: (excluded: false, busy: false))
    @ObservationIgnored fileprivate var frontExcluded: Bool {
        get { routing.withLock { $0.excluded } }
        set { routing.withLock { $0.excluded = newValue } }
    }
    @ObservationIgnored private var routed = false
    private var tapRunning: Bool { routed || tap != nil }

    /// Stamped on the keys this feature types, so its own tap ignores them.
    private static let marker: Int64 = 0x5459_5041   // "TYPA"

    var snippetsEnabled: Bool { UserDefaults.standard.object(forKey: Self.snippetsKey) as? Bool ?? true }
    var emojiEnabled: Bool { UserDefaults.standard.object(forKey: Self.emojiKey) as? Bool ?? true }

    var gifsEnabled: Bool { GiphyClient.shared.autocompleteEnabled && GiphyClient.shared.hasKey }

    // GIF suggestions shown to the person (after `;` and a search word).
    private(set) var gifs: [GifItem] = []
    private(set) var gifSelection = 0
    @ObservationIgnored private var gifTask: Task<Void, Never>?
    @ObservationIgnored private var gifQuery = ""
    @ObservationIgnored private let gifPanel = GifSuggestionPanel()

    // Emoji suggestions shown to the person.
    private(set) var suggestions: [EmojiItem] = []
    private(set) var selection = 0

    @ObservationIgnored private var tap: CFMachPort?
    @ObservationIgnored private var tapSource: CFRunLoopSource?
    @ObservationIgnored private var buffer = ""
    @ObservationIgnored private var triggers: [(trigger: String, text: String, id: UUID)] = []
    @ObservationIgnored private var refreshTimer: Timer?
    @ObservationIgnored private var saveObserver: NSObjectProtocol?
    @ObservationIgnored private let panel = EmojiSuggestionPanel()
    @ObservationIgnored private var observer: NSObjectProtocol?
    /// While a replacement is being typed out, keys you press meanwhile are held and replayed after it, so they
    /// can't land in the middle of it.
    @ObservationIgnored private var isReplacing = false
    @ObservationIgnored private var held: [CGEvent] = []

    var isRunning: Bool { tapRunning }

    // MARK: Lifecycle

    func sync() {
        let wanted = snippetsEnabled || emojiEnabled || gifsEnabled || TextActionsSettings.autocorrect
        if wanted, !tapRunning { start() } else if !wanted, tapRunning { stop() }
    }

    private func start() {
        guard AXIsProcessTrusted() else { return }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
            | CGEventMask(1 << CGEventType.leftMouseDown.rawValue)
            | CGEventMask(1 << CGEventType.rightMouseDown.rawValue)
        if InputRouter.isEnabled {
            let state = routing
            let client = InputRouter.Client(
                id: "typing-assist", priority: 20,
                wants: { type, event in
                    let flags = event.flags
                    let snapshot = state.withLock { $0 }
                    if snapshot.excluded { return snapshot.busy }
                    switch type {
                    case .keyDown:
                        // Shortcut keys only matter while a word is being tracked (they end it).
                        return snapshot.busy || flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty
                    case .leftMouseDown, .rightMouseDown: return snapshot.busy
                    default: return false
                    }
                },
                handle: { type, event in
                    FeatureMeter.shared.time(.typingAssist) { TypingAssist.shared.handleRouted(type: type, event: event) }
                },
                tapWasDisabled: { FeatureMeter.shared.noteTapDisabled(.typingAssist) })
            guard InputRouter.shared.register(client) else { return }
            routed = true
            finishStart()
            return
        }
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let assist = Unmanaged<TypingAssist>.fromOpaque(info).takeUnretainedValue()
            let pass = FeatureMeter.shared.time(.typingAssist) { MainActor.assumeIsolated { assist.handle(type: type, event: event) } }
            return pass ? Unmanaged.passUnretained(event) : nil
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        tap = port
        tapSource = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), tapSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        finishStart()
    }

    private func handleRouted(type: CGEventType, event: CGEvent) -> Bool {
        let pass = handle(type: type, event: event)
        let busy = !buffer.isEmpty || !suggestions.isEmpty || !gifs.isEmpty || isReplacing
        routing.withLock { $0.busy = busy }
        return pass
    }

    private func finishStart() {
        refreshTriggers()
        // Triggers are rebuilt when a snippet is saved, not on a timer.
        saveObserver = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: .main) { note in
            let touched = [ModelContext.NotificationKey.insertedIdentifiers, .updatedIdentifiers, .deletedIdentifiers].flatMap {
                (note.userInfo?[$0.rawValue] as? [PersistentIdentifier]) ?? []
            }
            guard touched.isEmpty || touched.contains(where: { $0.entityName == "Snippet" }) else { return }
            MainActor.assumeIsolated { TypingAssist.shared.scheduleTriggerRefresh() }
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier ?? ""
            MainActor.assumeIsolated {
                TypingAssist.shared.frontExcluded = Self.excluded.contains(id)
                TypingAssist.shared.reset()
            }
        }
        frontExcluded = Self.excluded.contains(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
    }

    private func stop() {
        if routed { InputRouter.shared.unregister("typing-assist"); routed = false }
        routing.withLock { $0.busy = false }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        tapSource = nil
        tap = nil
        refreshTimer?.invalidate()
        refreshTimer = nil
        if let saveObserver { NotificationCenter.default.removeObserver(saveObserver) }
        saveObserver = nil
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        reset()
    }

    private func reset() {
        buffer = ""
        hideSuggestions()
        hideGifs()
    }

    // MARK: Snippets

    /// Coalesces a burst of saves into one rebuild.
    private func scheduleTriggerRefresh() {
        refreshTimer?.invalidate()
        let timer = Timer(timeInterval: 0.4, repeats: false) { _ in
            MainActor.assumeIsolated { TypingAssist.shared.refreshTriggers() }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    private func refreshTriggers() {
        guard let container = AppDelegate.shared?.dataContainer else { return }
        let context = ModelContext(container)
        let snippets = (try? context.fetch(FetchDescriptor<Snippet>())) ?? []
        var list: [(String, String, UUID)] = []
        for snippet in snippets {
            for raw in snippet.keyword.split(separator: ",") {
                let trigger = raw.trimmingCharacters(in: .whitespaces)
                if trigger.count >= 2 { list.append((trigger, snippet.text, snippet.id)) }
            }
        }
        // Longest first, so ";date2" wins over ";date".
        triggers = list.sorted { $0.0.count > $1.0.count }.map { (trigger: $0.0, text: $0.1, id: $0.2) }
    }

    private func noteUse(_ id: UUID) {
        guard let container = AppDelegate.shared?.dataContainer else { return }
        let context = ModelContext(container)
        var descriptor = FetchDescriptor<Snippet>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        if let snippet = try? context.fetch(descriptor).first { snippet.useCount += 1; try? context.save() }
    }

    private static func trace(_ line: String) {
        guard let index = CommandLine.arguments.firstIndex(of: "--typing-trace"), CommandLine.arguments.indices.contains(index + 1) else { return }
        let path = CommandLine.arguments[index + 1]
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(Data((line + "\n").utf8))
            try? handle.close()
        }
    }

    private static func isBoundary(_ character: Character?) -> Bool {
        guard let character else { return true }
        return !(character.isLetter || character.isNumber)
    }

    // MARK: Keys

    /// Returns true to pass the event on, false to swallow it.
    private func handle(type: CGEventType, event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            FeatureMeter.shared.noteTapDisabled(.typingAssist)
            return true
        case .leftMouseDown, .rightMouseDown:
            reset()
            return true
        case .keyDown:
            return handleKey(event)
        default:
            return true
        }
    }

    private func handleKey(_ event: CGEvent) -> Bool {
        if event.getIntegerValueField(.eventSourceUserData) == Self.marker { return true }
        if frontExcluded { if !buffer.isEmpty { reset() }; return true }
        if isReplacing {
            if let copy = event.copy() { held.append(copy) }
            return false
        }
        // This app's own windows (the launcher, Settings, the menu bar panel) edit text normally. The Dock widgets'
        // popups are the exception: a note or a chat message is typed text like any other.
        if let window = NSApp.keyWindow {
            guard let popup = window as? DockPopoverPanel, popup.allowsTypingAssist else { reset(); return true }
        }

        let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]
        if !event.flags.intersection(modifiers).isEmpty { reset(); return true }

        let key = event.getIntegerValueField(.keyboardEventKeycode)
        let showing = !suggestions.isEmpty
        let gifShowing = !gifs.isEmpty

        switch key {
        case 51:   // delete
            // Backspace right after an automatic correction puts back what was typed, and that word is left alone.
            if let last = lastCorrection, Date().timeIntervalSince(last.at) < 4 {
                lastCorrection = nil
                rememberIgnored(last.original)
                buffer = ""
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [self] in
                    beginReplace(deleting: last.replacement.count, with: last.original)
                }
                return true
            }
            if !buffer.isEmpty { buffer.removeLast() }
            updateSuggestions()
            return true
        case 36, 76, 48:   // return, enter, tab
            if showing { acceptSuggestion(); return false }
            if gifShowing { acceptGif(); return false }
            let delimiter: String = key == 48 ? "\t" : "\n"
            return !expandIfDelimiter(delimiter, keyCode: CGKeyCode(key))
        case 53:   // escape
            if showing { hideSuggestions(); buffer = ""; return false }
            if gifShowing { hideGifs(); buffer = ""; return false }
            reset()
            return true
        case 125, 126:   // down, up
            if showing {
                selection = (selection + (key == 125 ? 1 : suggestions.count - 1)) % suggestions.count
                return false
            }
            reset()
            return true
        case 123, 124, 115, 119, 116, 121:   // left, right, home, end, page up/down
            if gifShowing, key == 123 || key == 124 {
                gifSelection = (gifSelection + (key == 124 ? 1 : gifs.count - 1)) % gifs.count
                return false
            }
            reset()
            return true
        default:
            break
        }

        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        event.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &length, unicodeString: &characters)
        guard length > 0 else { return true }
        let typed = String(utf16CodeUnits: characters, count: length)
        guard typed.unicodeScalars.allSatisfy({ $0.properties.generalCategory != .control }) else { reset(); return true }

        if buffer.isEmpty, Self.isSecureFieldFocused() { return true }

        // A space (or punctuation) after a keyword finishes it, for keywords that start with a letter.
        if typed.count == 1, let character = typed.first, !(character.isLetter || character.isNumber), character != "_" {
            if snippetsEnabled, expandIfDelimiter(typed, keyCode: nil) { return false }
            if TextActionsSettings.autocorrect, " .,;:!?)".contains(character), let fix = autoCorrection() {
                lastCorrection = (fix.original, fix.fixed, Date())
                buffer = typed   // the delimiter just typed is what precedes the next word
                hideSuggestions()
                hideGifs()
                beginReplace(deleting: fix.original.count, with: fix.fixed, then: typed)
                return false
            }
        }
        lastCorrection = nil

        buffer.append(typed)
        if buffer.count > 40 { buffer.removeFirst(buffer.count - 40) }

        // Keywords that begin with a symbol (";date") expand the moment they are complete.
        if snippetsEnabled, let hit = immediateMatch() {
            let deletions = hit.trigger.count - 1   // the last character is being swallowed, so it was never typed
            let text = SnippetTemplate.expand(hit.text, clipboard: NSPasteboard.general.string(forType: .string) ?? "",
                                              formats: SnippetFormatSettings.formats)
            buffer = ""
            hideSuggestions()
            noteUse(hit.id)
            beginReplace(deleting: deletions, with: text)
            return false
        }
        updateSuggestions()
        return true
    }

    private func immediateMatch() -> (trigger: String, text: String, id: UUID)? {
        for item in triggers where buffer.hasSuffix(item.trigger) {
            guard let first = item.trigger.first, !(first.isLetter || first.isNumber) else { continue }
            let before = buffer.dropLast(item.trigger.count).last
            if Self.isBoundary(before) { return item }
        }
        return nil
    }

    /// If the word just typed is a snippet keyword (starting with a letter), replace it and re-type the delimiter.
    private func expandIfDelimiter(_ delimiter: String, keyCode: CGKeyCode?) -> Bool {
        Self.trace("delimiter \(delimiter.debugDescription) buffer=\(buffer.debugDescription) triggers=\(triggers.map(\.trigger))")
        guard snippetsEnabled, !buffer.isEmpty else { buffer = ""; hideSuggestions(); return false }
        defer { if keyCode != nil { buffer = ""; hideSuggestions() } }
        for item in triggers where buffer.hasSuffix(item.trigger) {
            guard let first = item.trigger.first, first.isLetter || first.isNumber else { continue }
            let before = buffer.dropLast(item.trigger.count).last
            guard Self.isBoundary(before) else { continue }
            let text = SnippetTemplate.expand(item.text, clipboard: NSPasteboard.general.string(forType: .string) ?? "",
                                              formats: SnippetFormatSettings.formats)
            buffer = ""
            hideSuggestions()
            noteUse(item.id)
            beginReplace(deleting: item.trigger.count, with: text, then: delimiter, keyCode: keyCode)
            return true
        }
        return false
    }

    // MARK: Emoji suggestions

    private func updateSuggestions() {
        Self.trace("update buffer=\(buffer.debugDescription) emoji=\(emojiEnabled)")
        updateGifs()
        guard emojiEnabled else { hideSuggestions(); return }
        // ":" at the start of a word, then at least two letters.
        guard let colon = buffer.lastIndex(of: ":") else { hideSuggestions(); return }
        let query = String(buffer[buffer.index(after: colon)...])
        let before = buffer[..<colon].last
        guard query.count >= 2, query.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "+" || $0 == "-" }),
              Self.isBoundary(before) || before == nil else { hideSuggestions(); return }
        let matches = EmojiCatalog.search(query.replacingOccurrences(of: "_", with: " "), in: EmojiCatalog.emoji, limit: 40)
        let used = EmojiUsage.mostUsed(in: matches, limit: 6)
        let rest = matches.filter { item in !used.contains(item) }
        let list = Array((used + rest).prefix(6))
        guard !list.isEmpty else { hideSuggestions(); return }
        suggestions = list
        selection = min(selection, list.count - 1)
        panel.show(near: Self.caretRect())
    }

    private func hideSuggestions() {
        guard !suggestions.isEmpty else { return }
        suggestions = []
        selection = 0
        panel.hide()
    }

    private func acceptSuggestion() {
        guard suggestions.indices.contains(selection), let colon = buffer.lastIndex(of: ":") else { hideSuggestions(); return }
        let item = suggestions[selection]
        let typedLength = buffer.distance(from: colon, to: buffer.endIndex)   // the colon and the letters after it
        buffer = ""
        hideSuggestions()
        EmojiUsage.record(item.character)
        beginReplace(deleting: typedLength, with: item.character)
    }

    // MARK: Automatic typo correction

    @ObservationIgnored private var lastCorrection: (original: String, replacement: String, at: Date)?
    @ObservationIgnored private var ignoredWords: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "autocorrectIgnored") ?? [])

    private func rememberIgnored(_ word: String) {
        ignoredWords.insert(word.lowercased())
        UserDefaults.standard.set(Array(ignoredWords.prefix(500)), forKey: "autocorrectIgnored")
    }

    /// The correction for the word just finished, if one is safe: whole word typed here, not part of a link,
    /// path or name, and one the system autocorrect is sure about.
    private func autoCorrection() -> (original: String, fixed: String)? {
        if let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, TextActionsSettings.excluded.contains(app) { return nil }
        let chars = Array(buffer)
        var start = chars.count
        while start > 0, chars[start - 1].isLetter || chars[start - 1] == "'" || chars[start - 1] == "\u{2019}" { start -= 1 }
        let word = String(chars[start...])
        guard word.count >= 3, word.count <= 24, start > 0 else { return nil }
        let before = chars[start - 1]
        guard before.isWhitespace || "([{\"\u{201C}\u{2018}-\u{2014}".contains(before) else { return nil }
        guard !ignoredWords.contains(word.lowercased()) else { return nil }
        // Capitalised in the middle of a sentence is a name; leave it.
        if let first = word.first, first.isUppercase {
            let preceding = String(chars[..<start]).trimmingCharacters(in: .whitespaces)
            let startsSentence = preceding.isEmpty || preceding.hasSuffix(".") || preceding.hasSuffix("!") || preceding.hasSuffix("?") || String(chars[..<start]).hasSuffix("\n")
            if !startsSentence { return nil }
        }
        let result = SpellFixer.fix(word, confidentOnly: true)
        guard result.fixes.count == 1, result.text != word, !result.text.contains("\n") else { return nil }
        return (word, result.text)
    }

    // MARK: GIF suggestions

    /// `;` at the start of a word, then at least two letters. Snippet keywords win, so a keyword being typed
    /// never opens the popup.
    private func updateGifs() {
        guard gifsEnabled, let semicolon = buffer.lastIndex(of: ";") else { hideGifs(); return }
        let query = String(buffer[buffer.index(after: semicolon)...])
        let before = buffer[..<semicolon].last
        let word = ";" + query
        guard query.count >= 2, query.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }),
              Self.isBoundary(before) || before == nil,
              !triggers.contains(where: { $0.trigger.lowercased().hasPrefix(word.lowercased()) }) else { hideGifs(); return }
        guard query != gifQuery else { return }
        gifQuery = query
        gifTask?.cancel()
        gifTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            guard let found = try? await GiphyClient.shared.search(query.replacingOccurrences(of: "_", with: " "), limit: 20),
                  !Task.isCancelled, self.gifQuery == query, !found.isEmpty else { return }
            self.gifs = found
            self.gifSelection = 0
            self.gifPanel.show(near: Self.caretRect())
        }
    }

    private func hideGifs() {
        gifTask?.cancel()
        gifQuery = ""
        guard !gifs.isEmpty else { return }
        gifs = []
        gifSelection = 0
        gifPanel.hide()
        GifImageCache.clear()
    }

    private func acceptGif() {
        guard gifs.indices.contains(gifSelection), let semicolon = buffer.lastIndex(of: ";") else { hideGifs(); return }
        let item = gifs[gifSelection]
        let typedLength = buffer.distance(from: semicolon, to: buffer.endIndex)
        buffer = ""
        hideGifs()
        // Take the typed ";search" out, then insert the GIF once that has settled.
        beginReplace(deleting: typedLength, with: "")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            MainActor.assumeIsolated { GifInsertion.insert(item, forcePaste: true) }
        }
    }

    func chooseGif(_ index: Int) {
        gifSelection = index
        acceptGif()
    }

    func choose(_ index: Int) {
        selection = index
        acceptSuggestion()
    }

    // MARK: Typing out

    /// Deletes `count` characters back, then types `text` (and a delimiter after it if one was swallowed).
    private func beginReplace(deleting count: Int, with text: String, then delimiter: String? = nil, keyCode: CGKeyCode? = nil) {
        isReplacing = true
        held = []
        DispatchQueue.main.async { [self] in
            let source = CGEventSource(stateID: .combinedSessionState)
            for _ in 0..<max(count, 0) {
                for down in [true, false] { Self.post(CGEvent(keyboardEventSource: source, virtualKey: 51, keyDown: down)) }
            }
            Self.typeText(text, source: source)
            if let delimiter {
                if let keyCode, keyCode == 36 || keyCode == 76 || keyCode == 48 {
                    for down in [true, false] { Self.post(CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down)) }
                } else {
                    Self.typeText(delimiter, source: source)
                }
            }
            // Give the app a moment to take it all in, then let the held keys through in order.
            let settle = 0.05 + 0.002 * Double(count + text.utf16.count)
            DispatchQueue.main.asyncAfter(deadline: .now() + settle) { [self] in
                isReplacing = false
                let replay = held
                held = []
                for event in replay { event.post(tap: .cghidEventTap) }
            }
        }
    }

    private static func typeText(_ text: String, source: CGEventSource?) {
        let units = Array(text.utf16)
        var index = 0
        while index < units.count {
            let end = min(index + 16, units.count)
            var chunk = Array(units[index..<end])
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                event?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                post(event)
            }
            index = end
        }
    }

    private static func post(_ event: CGEvent?) {
        event?.setIntegerValueField(.eventSourceUserData, value: marker)
        event?.post(tap: .cghidEventTap)
    }

    // MARK: Accessibility helpers

    private static func isSecureFieldFocused() -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.08)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused else { return false }
        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(element as! AXUIElement, kAXSubroleAttribute as CFString, &subrole)
        return (subrole as? String) == "AXSecureTextField"
    }

    /// Where the text cursor is, in screen coordinates (bottom-left origin), or the pointer when unknown.
    private static func caretRect() -> NSRect {
        let pointer = NSEvent.mouseLocation
        let fallback = NSRect(x: pointer.x, y: pointer.y, width: 1, height: 18)
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.08)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused else { return fallback }
        var rangeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element as! AXUIElement, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
              let rangeValue else { return fallback }
        var bounds: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element as! AXUIElement, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                         rangeValue, &bounds) == .success, let bounds else { return fallback }
        var rect = CGRect.zero
        guard AXValueGetValue(bounds as! AXValue, .cgRect, &rect), rect.width + rect.height > 0 else { return fallback }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: rect.minX, y: primaryHeight - rect.maxY, width: max(rect.width, 1), height: rect.height)
    }
}

// MARK: - Suggestion panel

@MainActor
private final class EmojiSuggestionPanel {
    private var window: NSPanel?

    func show(near caret: NSRect) {
        if window == nil {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = .popUpMenu
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: EmojiSuggestionView())
            host.sizingOptions = []
            panel.contentView = host
            window = panel
        }
        guard let window else { return }
        let rows = TypingAssist.shared.suggestions.count
        let size = CGSize(width: 270, height: CGFloat(rows) * 34 + 16)
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: caret.midX, y: caret.midY)) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        var origin = CGPoint(x: caret.minX, y: caret.minY - size.height - 6)
        if origin.y < visible.minY + 8 { origin.y = caret.maxY + 6 }
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        window.setFrame(NSRect(origin: origin, size: size), display: true)
        if !window.isVisible { window.orderFrontRegardless() }
    }

    func hide() { window?.orderOut(nil) }
}

private struct EmojiSuggestionView: View {
    @State private var assist = TypingAssist.shared

    var body: some View {
        VStack(spacing: 2) {
            ForEach(Array(assist.suggestions.enumerated()), id: \.element.id) { index, item in
                HStack(spacing: 10) {
                    Text(item.character).font(.system(size: 20))
                    Text(":" + item.name.replacingOccurrences(of: " ", with: "_") + ":")
                        .font(.system(size: 13)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(index == assist.selection ? Color.accentColor.opacity(0.85) : .clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .foregroundStyle(index == assist.selection ? Color.white : Color.primary)
                .accessibilityIdentifier("emoji-suggestion-\(index)")
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background { FrostedSurface(cornerRadius: 14) }
        .preferredColorScheme(.dark)
    }
}


// MARK: - GIF suggestion panel

@MainActor
private final class GifSuggestionPanel {
    private var window: NSPanel?

    func show(near caret: NSRect) {
        if window == nil {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = .popUpMenu
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: GifSuggestionView())
            host.sizingOptions = []
            panel.contentView = host
            window = panel
        }
        guard let window else { return }
        let count = min(TypingAssist.shared.gifs.count, 5)   // five show at once; the rest scroll
        let size = CGSize(width: CGFloat(count) * 108 + 16, height: 96 + 16)
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: caret.midX, y: caret.midY)) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        var origin = CGPoint(x: caret.minX, y: caret.minY - size.height - 6)
        if origin.y < visible.minY + 8 { origin.y = caret.maxY + 6 }
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        window.setFrame(NSRect(origin: origin, size: size), display: true)
        if !window.isVisible { window.orderFrontRegardless() }
    }

    func hide() { window?.orderOut(nil) }
}

private struct GifSuggestionView: View {
    @State private var assist = TypingAssist.shared

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView(.horizontal) {
        HStack(spacing: 8) {
            ForEach(Array(assist.gifs.enumerated()), id: \.element.id) { index, item in
                AnimatedGif(url: item.previewURL)
                    .frame(width: 100, height: 80)
                    .background(Color.white.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        if index == assist.gifSelection {
                            RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.9), lineWidth: 2)
                        }
                    }
                    .onTapGesture { assist.chooseGif(index) }
                    .accessibilityIdentifier("gif-suggestion-\(index)")
                    .id(index)
            }
        }
        .padding(8)
        }
        .scrollIndicators(.never)
        .onChange(of: assist.gifSelection) { _, index in withAnimation(FluenceMotion.hover) { proxy.scrollTo(index, anchor: .center) } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { FrostedSurface(cornerRadius: 14) }
        .preferredColorScheme(.dark)
    }
}
