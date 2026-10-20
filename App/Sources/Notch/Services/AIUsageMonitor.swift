import AppKit
import CoreServices
import Observation

/// What the coding assistants on this Mac have used, read from the session files they already keep on disk:
/// - Claude Code writes every reply (with its token counts) to `~/.claude/projects/**/*.jsonl`.
/// - The ChatGPT Codex CLI writes its sessions to `~/.codex/sessions/**/*.jsonl`, including your plan's real usage
///   percentages and when they reset.
///
/// Nothing is sent anywhere and no account or key is read. The ChatGPT and Claude desktop apps and websites keep no
/// usage on this Mac, so only coding sessions are counted — which is the point: the notch shows this while you build.
@MainActor
@Observable
final class AIUsageMonitor {
    static let shared = AIUsageMonitor()

    struct Provider: Equatable {
        /// Seconds since the assistant last wrote to a session file; nil when it never has (within the window).
        var lastActivity: Date?
        var tokensToday = 0
        var requestsToday = 0
        /// The current 5-hour block, as Claude's plan limits are counted.
        var blockTokens = 0
        var blockRequests = 0
        var blockEnds: Date?
        /// True when the block's end comes from a sync with Claude's panel rather than from counting messages.
        var blockEndsExact = false
        var weekTokens = 0
        var weekEnds: Date?
        /// Tokens per day for the last seven days, oldest first.
        var days: [Int] = Array(repeating: 0, count: 7)
        var model = ""
        /// Plan usage reported by the assistant itself (Codex): percent used and when it resets.
        var shortWindowPercent: Double?
        var shortWindowResets: Date?
        var longWindowPercent: Double?
        var longWindowResets: Date?
        var plan = ""

        func isBuilding(now: Date = Date()) -> Bool {
            guard let lastActivity else { return false }
            return now.timeIntervalSince(lastActivity) < AIUsageMonitor.activeWindow
        }
    }

    /// A session file touched this recently means the assistant is working right now.
    nonisolated static let activeWindow: TimeInterval = 120

    private(set) var claude = Provider()
    private(set) var codex = Provider()
    private(set) var scanning = false

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var claudeEvents: [Event] = []
    @ObservationIgnored private var codexEvents: [Event] = []
    @ObservationIgnored private var offsets: [String: UInt64] = [:]
    @ObservationIgnored private var seenIDs: Set<String> = []
    @ObservationIgnored private var codexTotals: [String: Int] = [:]
    @ObservationIgnored private var codexRates: (stamp: Date, short: (Double, Date?), long: (Double, Date?), plan: String)?
    @ObservationIgnored private var lastClaudeModel = ""
    @ObservationIgnored private var lastClaudeFile: Date?
    @ObservationIgnored private var lastCodexFile: Date?
    @ObservationIgnored private var cachedCodexModel = ""
    @ObservationIgnored private var limitHits: [(date: Date, weekly: Bool)] = []

    struct Event {
        var date: Date
        var tokens: Int
    }

    var isBuilding: Bool { claude.isBuilding() || codex.isBuilding() }

    var building: [(name: String, symbol: String, provider: Provider)] {
        var result: [(String, String, Provider)] = []
        if claude.isBuilding() { result.append(("Claude", "sparkle", claude)) }
        if codex.isBuilding() { result.append(("ChatGPT", "bubbles.and.sparkles", codex)) }
        return result
    }

    /// Tokens Claude allowed in a 5-hour block and in a week, as measured the last time you hit each limit. Claude
    /// doesn't report plan usage on this Mac, so this is the closest honest yardstick; the budgets in Settings win.
    private(set) var calibratedBlock = 0
    private(set) var calibratedWeek = 0

    var claudeBlockBudget: Int {
        let set = NotchPreferences.shared.data.claudeBlockBudget
        return set > 0 ? set : calibratedBlock
    }

    var claudeWeekBudget: Int {
        let set = NotchPreferences.shared.data.claudeWeekBudget
        return set > 0 ? set : calibratedWeek
    }

    /// Whether the budgets in use came from a past limit rather than from Settings.
    var claudeBudgetsAreEstimates: Bool {
        NotchPreferences.shared.data.claudeBlockBudget == 0 && calibratedBlock > 0
    }

    /// 0…1 used of the current window (Claude's 5 hours, ChatGPT's 5 hours), or nil when there's no yardstick.
    func fraction(for name: String) -> Double? {
        if name == "ChatGPT" { return codex.shortWindowPercent.map { $0 / 100 } }
        let budget = claudeBlockBudget
        guard budget > 0 else { return nil }
        return Double(claude.blockTokens) / Double(budget)
    }

    /// 0…1 used of the week, or nil when there's no yardstick.
    func weekFraction(for name: String) -> Double? {
        if name == "ChatGPT" { return codex.longWindowPercent.map { $0 / 100 } }
        let budget = claudeWeekBudget
        guard budget > 0 else { return nil }
        return Double(claude.weekTokens) / Double(budget)
    }

    // MARK: Lifecycle

    // MARK: Cache

    /// What has been counted so far, so a relaunch reads only what was added since instead of every transcript again.
    private struct Cache: Codable {
        var offsets: [String: UInt64] = [:]
        var claude: [[Double]] = []
        var codex: [[Double]] = []
        var ids: [String] = []
        var totals: [String: Int] = [:]
        var rates: [Double]?
        var plan = ""
        var claudeModel = ""
        var codexModel = ""
        var claudeLatest: Double?
        var codexLatest: Double?
        var limitHits: [[Double]] = []   // [time, 0 = five hour / 1 = seven day]
        var calibratedBlock = 0
        var calibratedWeek = 0
    }

    private static var cacheURL: URL {
        let home = getpwuid(getuid()).map { URL(fileURLWithPath: String(cString: $0.pointee.pw_dir)) } ?? FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library/Application Support/Fluence Launcher/ai-usage-cache.json")
    }

    private func loadCache() {
        guard let data = try? Data(contentsOf: Self.cacheURL), let cache = try? JSONDecoder().decode(Cache.self, from: data) else { return }
        offsets = cache.offsets
        claudeEvents = cache.claude.compactMap { $0.count == 2 ? Event(date: Date(timeIntervalSince1970: $0[0]), tokens: Int($0[1])) : nil }
        codexEvents = cache.codex.compactMap { $0.count == 2 ? Event(date: Date(timeIntervalSince1970: $0[0]), tokens: Int($0[1])) : nil }
        seenIDs = Set(cache.ids)
        codexTotals = cache.totals
        lastClaudeModel = cache.claudeModel
        cachedCodexModel = cache.codexModel
        limitHits = cache.limitHits.compactMap { $0.count == 2 ? (Date(timeIntervalSince1970: $0[0]), $0[1] == 1) : nil }
        calibratedBlock = cache.calibratedBlock
        calibratedWeek = cache.calibratedWeek
        if let rates = cache.rates, rates.count == 5 {
            codexRates = (Date(timeIntervalSince1970: rates[0]),
                          (rates[1], rates[2] > 0 ? Date(timeIntervalSince1970: rates[2]) : nil),
                          (rates[3], rates[4] > 0 ? Date(timeIntervalSince1970: rates[4]) : nil), cache.plan)
        }
    }

    private func saveCache() {
        var cache = Cache()
        cache.offsets = offsets
        cache.claude = claudeEvents.map { [$0.date.timeIntervalSince1970, Double($0.tokens)] }
        cache.codex = codexEvents.map { [$0.date.timeIntervalSince1970, Double($0.tokens)] }
        cache.ids = Array(seenIDs.prefix(60_000))
        cache.totals = codexTotals
        cache.claudeModel = lastClaudeModel
        cache.limitHits = limitHits.map { [$0.date.timeIntervalSince1970, $0.weekly ? 1 : 0] }
        cache.calibratedBlock = calibratedBlock
        cache.calibratedWeek = calibratedWeek
        cache.codexModel = codex.model
        if let rates = codexRates {
            cache.rates = [rates.stamp.timeIntervalSince1970, rates.short.0, rates.short.1?.timeIntervalSince1970 ?? 0,
                           rates.long.0, rates.long.1?.timeIntervalSince1970 ?? 0]
            cache.plan = rates.plan
        }
        guard let data = try? JSONEncoder().encode(cache) else { return }
        let url = Self.cacheURL
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    func start() {
        guard timer == nil else { return }
        loadCache()
        apply(ScanResult())
        scan()
        // The session folders are watched for writes (batched to one scan every few seconds); the timer is a slow net.
        let timer = Timer(timeInterval: 120, repeats: true) { _ in
            FeatureMeter.shared.time(.notchAIUsage) { MainActor.assumeIsolated { AIUsageMonitor.shared.scan() } }
        }
        timer.tolerance = 30
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        startWatching()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
    }

    @ObservationIgnored private var stream: FSEventStreamRef?

    private func startWatching() {
        let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        let paths = [home + "/.claude/projects", home + "/.codex/sessions"].filter { FileManager.default.fileExists(atPath: $0) }
        guard !paths.isEmpty else { return }
        var context = FSEventStreamContext()
        let callback: FSEventStreamCallback = { _, _, _, _, _, _ in
            DispatchQueue.main.async { FeatureMeter.shared.time(.notchAIUsage) { MainActor.assumeIsolated { AIUsageMonitor.shared.scan() } } }
        }
        guard let created = FSEventStreamCreate(nil, callback, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                                4.0, FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)) else { return }
        FSEventStreamSetDispatchQueue(created, DispatchQueue.main)
        FSEventStreamStart(created)
        stream = created
    }

    // MARK: Scanning

    private struct FileInfo {
        var path: String
        var size: UInt64
        var modified: Date
    }

    private func scan() {
        guard !scanning else { return }
        scanning = true
        let known = offsets
        let weekAgo = Date().addingTimeInterval(-15 * 86_400)
        Task {
            let result = await Task.detached(priority: .utility) { Self.read(known: known, since: weekAgo) }.value
            apply(result)
            scanning = false
        }
    }

    private struct ScanResult {
        var offsets: [String: UInt64] = [:]
        var claudeEvents: [(id: String, date: Date, tokens: Int, model: String)] = []
        var codexTokenSteps: [(file: String, date: Date, total: Int, model: String)] = []
        var codexRates: (stamp: Date, short: (Double, Date?), long: (Double, Date?), plan: String)?
        var claudeLatest: Date?
        var codexLatest: Date?
        var limitHits: [(date: Date, weekly: Bool)] = []
    }

    nonisolated private static func read(known: [String: UInt64], since: Date) -> ScanResult {
        var result = ScanResult()
        // The real home folder, from the account database (not an overridden $HOME).
        let home = getpwuid(getuid()).map { URL(fileURLWithPath: String(cString: $0.pointee.pw_dir)) } ?? FileManager.default.homeDirectoryForCurrentUser
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()

        func files(in root: URL, depth: Int) -> [FileInfo] {
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey],
                                                                  options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
            var found: [FileInfo] = []
            for case let url as URL in enumerator {
                if enumerator.level > depth { enumerator.skipDescendants(); continue }
                guard url.pathExtension == "jsonl",
                      let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]),
                      values.isRegularFile == true, let modified = values.contentModificationDate, modified >= since else { continue }
                found.append(FileInfo(path: url.path, size: UInt64(values.fileSize ?? 0), modified: modified))
            }
            return found
        }

        /// True when `needle` occurs in the bytes.
        func has(_ bytes: UnsafeRawBufferPointer, _ needle: StaticString) -> Bool {
            needle.withUTF8Buffer { pointer in
                memmem(bytes.baseAddress, bytes.count, pointer.baseAddress, pointer.count) != nil
            }
        }

        /// Reads `file` from `offset`, handing each line `accept` approves to `handle` as Data. Lines are found in the
        /// raw bytes and only the ones wanted are decoded, so a transcript of hundreds of megabytes costs little.
        func lines(of file: FileInfo, from offset: UInt64, accept: (UnsafeRawBufferPointer) -> Bool, _ handle: (Data) -> Void) -> UInt64 {
            guard let reader = FileHandle(forReadingAtPath: file.path) else { return offset }
            defer { try? reader.close() }
            var start = offset
            if file.size < start { start = 0 }   // the file was replaced
            if start == file.size { return start }
            try? reader.seek(toOffset: start)
            var position = start
            var carry = Data()

            /// Reads and scans one chunk; false at the end of the file.
            func step() -> Bool {
                guard let chunk = try? reader.read(upToCount: 4 << 20), !chunk.isEmpty else { return false }
                var data: Data = carry.isEmpty ? chunk : carry + chunk
                carry = Data()
                guard let lastNewline = data.lastIndex(of: 0x0A) else { carry = data; return true }
                if lastNewline < data.endIndex - 1 {
                    carry = Data(data[(lastNewline + 1)...])
                    data = Data(data[...lastNewline])
                }
                position += UInt64(data.count)
                data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    guard let base = raw.baseAddress else { return }
                    var lineStart = 0
                    let count = raw.count
                    while lineStart < count {
                        let remaining = count - lineStart
                        let lineBase = base + lineStart
                        var length = remaining
                        if let found = memchr(lineBase, 0x0A, remaining) {
                            length = UnsafeRawPointer(found) - lineBase
                        }
                        let line = UnsafeRawBufferPointer(start: lineBase, count: length)
                        if length > 2, accept(line) { handle(Data(line)) }
                        lineStart += length + 1
                    }
                }
                return true
            }
            while autoreleasepool(invoking: step) {}
            return position
        }

        // Claude Code
        let claudeRoot = home.appendingPathComponent(".claude/projects")
        for file in files(in: claudeRoot, depth: 4) {
            result.claudeLatest = max(result.claudeLatest ?? .distantPast, file.modified)
            let from = known[file.path] ?? 0
            let end = lines(of: file, from: from, accept: { (has($0, "\"usage\"") && has($0, "\"assistant\"")) || has($0, "usage_limit_reached") }) { data in
                if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   (object["apiError"] as? String) == "usage_limit_reached",
                   let info = (object["apiErrorParams"] as? [String: Any])?["rate_limit_info"] as? [String: Any],
                   let stamp = object["timestamp"] as? String, let date = formatter.date(from: stamp) ?? plain.date(from: stamp) {
                    result.limitHits.append((date, (info["rateLimitType"] as? String) == "seven_day"))
                    return
                }
                guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      (object["type"] as? String) == "assistant", let message = object["message"] as? [String: Any],
                      let usage = message["usage"] as? [String: Any], let stamp = object["timestamp"] as? String,
                      let date = formatter.date(from: stamp) ?? plain.date(from: stamp) else { return }
                func number(_ key: String) -> Int { (usage[key] as? NSNumber)?.intValue ?? 0 }
                let tokens = number("input_tokens") + number("output_tokens") + number("cache_creation_input_tokens")
                let id = (message["id"] as? String ?? "") + ":" + (object["requestId"] as? String ?? "")
                result.claudeEvents.append((id, date, tokens, message["model"] as? String ?? ""))
            }
            result.offsets[file.path] = end
        }

        // ChatGPT Codex CLI
        let codexRoot = home.appendingPathComponent(".codex/sessions")
        for file in files(in: codexRoot, depth: 5) {
            result.codexLatest = max(result.codexLatest ?? .distantPast, file.modified)
            let from = known[file.path] ?? 0
            var model = ""
            let end = lines(of: file, from: from, accept: { has($0, "\"turn_context\"") || has($0, "\"token_count\"") }) { data in
                guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
                if (object["type"] as? String) == "turn_context", let payload = object["payload"] as? [String: Any],
                   let name = payload["model"] as? String { model = name }
                guard (object["type"] as? String) == "event_msg",
                      let stamp = object["timestamp"] as? String, let date = formatter.date(from: stamp) ?? plain.date(from: stamp),
                      let payload = object["payload"] as? [String: Any], (payload["type"] as? String) == "token_count" else { return }
                if let info = payload["info"] as? [String: Any], let total = info["total_token_usage"] as? [String: Any],
                   let value = (total["total_tokens"] as? NSNumber)?.intValue {
                    result.codexTokenSteps.append((file.path, date, value, model))
                }
                if let limits = payload["rate_limits"] as? [String: Any],
                   let primary = limits["primary"] as? [String: Any], let used = (primary["used_percent"] as? NSNumber)?.doubleValue {
                    let secondary = limits["secondary"] as? [String: Any]
                    func reset(_ object: [String: Any]?) -> Date? {
                        (object?["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
                    }
                    if result.codexRates == nil || date >= result.codexRates!.stamp {
                        result.codexRates = (date, (used, reset(primary)),
                                             ((secondary?["used_percent"] as? NSNumber)?.doubleValue ?? 0, reset(secondary)),
                                             limits["plan_type"] as? String ?? "")
                    }
                }
            }
            result.offsets[file.path] = end
        }
        return result
    }

    private func apply(_ result: ScanResult) {
        for (path, offset) in result.offsets { offsets[path] = offset }
        for event in result.claudeEvents where seenIDs.insert(event.id).inserted {
            claudeEvents.append(Event(date: event.date, tokens: event.tokens))
            lastClaudeModel = event.model.isEmpty ? lastClaudeModel : event.model
        }
        var codexModel = codex.model.isEmpty ? cachedCodexModel : codex.model
        for step in result.codexTokenSteps {
            let previous = codexTotals[step.file] ?? 0
            // Totals only grow within a session; a drop means a new counter, so count it whole.
            let delta = step.total >= previous ? step.total - previous : step.total
            codexTotals[step.file] = step.total
            if delta > 0 { codexEvents.append(Event(date: step.date, tokens: delta)) }
            if !step.model.isEmpty { codexModel = step.model }
        }
        for hit in result.limitHits where !limitHits.contains(where: { abs($0.date.timeIntervalSince(hit.date)) < 600 && $0.weekly == hit.weekly }) {
            limitHits.append(hit)
        }
        if let rates = result.codexRates, rates.stamp >= (codexRates?.stamp ?? .distantPast) { codexRates = rates }
        if let latest = result.claudeLatest { lastClaudeFile = latest }
        if let latest = result.codexLatest { lastCodexFile = latest }

        let cutoff = Date().addingTimeInterval(-15 * 86_400)
        claudeEvents.removeAll { $0.date < cutoff }
        codexEvents.removeAll { $0.date < cutoff }
        if seenIDs.count > 200_000 { seenIDs.removeAll() }

        calibrate()
        claude = summarize(claudeEvents, latest: lastClaudeFile, model: lastClaudeModel, useAnchors: true)
        var summary = summarize(codexEvents, latest: lastCodexFile, model: codexModel)
        if let rates = codexRates {
            // A window that has already reset reads as unused until Codex reports again.
            let now = Date()
            summary.shortWindowPercent = (rates.short.1 ?? .distantFuture) > now ? rates.short.0 : 0
            summary.shortWindowResets = rates.short.1
            summary.longWindowPercent = (rates.long.1 ?? .distantFuture) > now ? rates.long.0 : 0
            summary.longWindowResets = rates.long.1
            summary.plan = rates.plan
        }
        codex = summary
        if !result.offsets.isEmpty || !result.limitHits.isEmpty { saveCache() }
    }

    /// Reads what a limit hit meant in tokens: the tokens in the 5-hour block (or the 7 days) up to the moment Claude
    /// said no. The newest hit of each kind that can still be measured wins, and is kept once it has been.
    private func calibrate() {
        let sorted = claudeEvents.sorted { $0.date < $1.date }
        for hit in limitHits.sorted(by: { $0.date > $1.date }) {
            if hit.weekly {
                let total = sorted.filter { $0.date <= hit.date && $0.date > hit.date.addingTimeInterval(-7 * 86_400) }.reduce(0) { $0 + $1.tokens }
                if total > 0 { calibratedWeek = total; break }
            }
        }
        for hit in limitHits.sorted(by: { $0.date > $1.date }) where !hit.weekly {
            if let block = Self.block(in: sorted, at: hit.date), block.tokens > 0 { calibratedBlock = block.tokens; break }
        }
    }

    /// The 5-hour block that is running at `moment`, the way the plan counts them: it opens with the first message after
    /// the previous block ended and runs five hours. Events before `floor` (a known reset) are ignored.
    nonisolated static func block(in sorted: [Event], at moment: Date, notBefore floor: Date? = nil) -> (start: Date, tokens: Int, requests: Int)? {
        var start: Date?
        var tokens = 0, requests = 0
        for event in sorted where event.date <= moment {
            if let floor, event.date < floor { continue }
            if let current = start, event.date < current.addingTimeInterval(5 * 3600) {
                tokens += event.tokens
                requests += 1
            } else {
                start = event.date
                tokens = event.tokens
                requests = 1
            }
        }
        guard let start else { return nil }
        return (start, tokens, requests)
    }

    /// Resets that were read off Claude's own usage panel (see `sync`), moved forward by whole weeks.
    private var anchors: (session: Date?, week: Date?) {
        let data = NotchPreferences.shared.data
        let now = Date()
        let session = data.claudeSessionResetsAt > 0 ? Date(timeIntervalSince1970: data.claudeSessionResetsAt) : nil
        var week = data.claudeWeekResetsAt > 0 ? Date(timeIntervalSince1970: data.claudeWeekResetsAt) : nil
        while let current = week, current <= now { week = current.addingTimeInterval(7 * 86_400) }
        return (session, week)
    }

    private func summarize(_ events: [Event], latest: Date?, model: String, useAnchors: Bool = false) -> Provider {
        var provider = Provider()
        provider.model = model
        provider.lastActivity = latest
        let calendar = Calendar.current
        let now = Date()
        let startOfToday = calendar.startOfDay(for: now)
        let anchor: (session: Date?, week: Date?) = useAnchors ? anchors : (session: nil, week: nil)
        // The week the plan counts: from its last reset, if known; else the last seven days.
        let weekFloor = anchor.week.map { $0.addingTimeInterval(-7 * 86_400) } ?? now.addingTimeInterval(-7 * 86_400)
        provider.weekEnds = anchor.week
        for event in events {
            if event.date >= startOfToday { provider.tokensToday += event.tokens; provider.requestsToday += 1 }
            let dayOffset = calendar.dateComponents([.day], from: calendar.startOfDay(for: event.date), to: startOfToday).day ?? 99
            if (0..<7).contains(dayOffset) { provider.days[6 - dayOffset] += event.tokens }
            if event.date >= weekFloor { provider.weekTokens += event.tokens }
        }
        let sorted = events.sorted { $0.date < $1.date }
        if let session = anchor.session, session > now {
            // The panel said when this window ends, so it started five hours before.
            let start = session.addingTimeInterval(-5 * 3600)
            let inside = sorted.filter { $0.date >= start }
            provider.blockTokens = inside.reduce(0) { $0 + $1.tokens }
            provider.blockRequests = inside.count
            provider.blockEnds = session
            provider.blockEndsExact = true
        } else if let block = Self.block(in: sorted, at: now, notBefore: anchor.session), block.start.addingTimeInterval(5 * 3600) > now {
            provider.blockTokens = block.tokens
            provider.blockRequests = block.requests
            provider.blockEnds = block.start.addingTimeInterval(5 * 3600)
        }
        return provider
    }

    // MARK: Sync

    /// Takes the numbers from Claude's own usage panel (Session limit and Weekly): when each resets and how much is
    /// used. From them it learns the window's exact edges and what a full window is in tokens, which is what makes
    /// the ring match the panel. Pass nil for a value that wasn't read.
    func sync(sessionPercent: Double?, sessionResetsIn: TimeInterval?, weekPercent: Double?, weekResetsIn: TimeInterval?) {
        let now = Date()
        var data = NotchPreferences.shared.data
        let sorted = claudeEvents.sorted { $0.date < $1.date }
        if let left = sessionResetsIn, left > 0 {
            let ends = now.addingTimeInterval(left)
            data.claudeSessionResetsAt = ends.timeIntervalSince1970
            if let percent = sessionPercent, percent > 0 {
                let start = ends.addingTimeInterval(-5 * 3600)
                let used = sorted.filter { $0.date >= start && $0.date <= now }.reduce(0) { $0 + $1.tokens }
                if used > 0 { data.claudeBlockBudget = Int((Double(used) / (percent / 100)).rounded()) }
            }
        }
        if let left = weekResetsIn, left > 0 {
            let ends = now.addingTimeInterval(left)
            data.claudeWeekResetsAt = ends.timeIntervalSince1970
            if let percent = weekPercent, percent > 0 {
                let start = ends.addingTimeInterval(-7 * 86_400)
                let used = sorted.filter { $0.date >= start && $0.date <= now }.reduce(0) { $0 + $1.tokens }
                if used > 0 { data.claudeWeekBudget = Int((Double(used) / (percent / 100)).rounded()) }
            }
        }
        NotchPreferences.shared.data = data
        apply(ScanResult())
    }

    /// Forgets what a sync learned, going back to estimates from past limit hits.
    func clearSync() {
        var data = NotchPreferences.shared.data
        data.claudeSessionResetsAt = 0
        data.claudeWeekResetsAt = 0
        data.claudeBlockBudget = 0
        data.claudeWeekBudget = 0
        NotchPreferences.shared.data = data
        apply(ScanResult())
    }
}

enum AIUsageFormat {
    /// 0…100, the same number everywhere (the ring, the cards, the strip). Over a full window it reads 100.
    static func percent(_ fraction: Double) -> Int { min(max(Int((fraction * 100).rounded()), 0), 100) }

    static func tokens(_ value: Int) -> String {
        switch value {
        case ..<1_000: "\(value)"
        case ..<1_000_000: String(format: value < 10_000 ? "%.1fk" : "%.0fk", Double(value) / 1_000)
        default: String(format: "%.1fM", Double(value) / 1_000_000)
        }
    }
}
