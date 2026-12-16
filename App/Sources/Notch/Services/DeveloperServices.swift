import AppKit
import FluenceAI
import Foundation
import Observation

// MARK: - Bluetooth

/// The Bluetooth radio's power, through the same IOBluetooth calls the Control Center switch uses. Fluence declares
/// Bluetooth use, so reading needs no prompt beyond the one Peripheral Matrix already asked for.
@MainActor
@Observable
final class BluetoothPower {
    static let shared = BluetoothPower()

    private typealias Getter = @convention(c) () -> Int32
    private typealias Setter = @convention(c) (Int32) -> Void
    @ObservationIgnored private let getter: Getter?
    @ObservationIgnored private let setter: Setter?

    private(set) var isOn: Bool?

    private init() {
        let handle = dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_NOW)
        getter = dlsym(handle, "IOBluetoothPreferenceGetControllerPowerState").map { unsafeBitCast($0, to: Getter.self) }
        setter = dlsym(handle, "IOBluetoothPreferenceSetControllerPowerState").map { unsafeBitCast($0, to: Setter.self) }
    }

    var isAvailable: Bool { getter != nil && setter != nil }

    func refresh() {
        // Test copies set this so a fresh bundle id never waits on the Bluetooth permission prompt.
        guard ProcessInfo.processInfo.environment["FLUENCE_TEST_NO_BLUETOOTH"] == nil, let getter else { isOn = nil; return }
        isOn = getter() != 0
    }

    func set(_ on: Bool) {
        guard let setter else { return }
        setter(on ? 1 : 0)
        // The controller takes a moment to change state.
        Task {
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(300))
                refresh()
                if isOn == on { break }
            }
        }
    }
}

// MARK: - Git

struct GitRepositoryStatus: Identifiable, Equatable, Sendable {
    var path: String
    var name: String
    var branch: String
    var ahead: Int
    var behind: Int
    var changed: Int
    var untracked: Int
    var lastCommit: String
    var lastCommitAge: String
    var problem: String?
    var id: String { path }
}

/// Local repositories the user added: branch, changes, ahead/behind, last commit, with fetch and fast-forward pull.
/// Git runs non-interactively (no credential prompts can appear) and is given a time limit.
@MainActor
@Observable
final class GitMonitor {
    static let shared = GitMonitor()

    private(set) var statuses: [GitRepositoryStatus] = []
    private(set) var busy: Set<String> = []
    private(set) var message: String?

    func refresh() {
        let paths = NotchPreferences.shared.data.gitRepositories
        Task {
            var results: [GitRepositoryStatus] = []
            for path in paths { results.append(await Self.status(of: path)) }
            statuses = results
        }
    }

    func add(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard FileManager.default.fileExists(atPath: path + "/.git") || FileManager.default.fileExists(atPath: path + "/HEAD") else {
            message = String(localized: "“\(url.lastPathComponent)” isn't a Git repository.")
            return
        }
        guard !NotchPreferences.shared.data.gitRepositories.contains(path) else { return }
        NotchPreferences.shared.data.gitRepositories.append(path)
        message = nil
        refresh()
    }

    func remove(_ path: String) {
        NotchPreferences.shared.data.gitRepositories.removeAll { $0 == path }
        statuses.removeAll { $0.path == path }
    }

    func fetch(_ path: String) { run(path, ["fetch", "--quiet", "--prune"], done: String(localized: "Fetched")) }
    func pull(_ path: String) { run(path, ["pull", "--ff-only", "--quiet"], done: String(localized: "Pulled")) }

    private func run(_ path: String, _ arguments: [String], done: String) {
        guard !busy.contains(path) else { return }
        busy.insert(path)
        Task {
            let result = await Self.git(arguments, in: path, timeout: 60)
            busy.remove(path)
            let name = URL(fileURLWithPath: path).lastPathComponent
            message = result.ok ? "\(done) \(name)." : "\(name): \(result.error.isEmpty ? String(localized: "Git failed.") : result.error)"
            if let index = statuses.firstIndex(where: { $0.path == path }) { statuses[index] = await Self.status(of: path) }
        }
    }

    nonisolated static func status(of path: String) async -> GitRepositoryStatus {
        let name = URL(fileURLWithPath: path).lastPathComponent
        var status = GitRepositoryStatus(path: path, name: name, branch: "", ahead: 0, behind: 0, changed: 0, untracked: 0,
                                         lastCommit: "", lastCommitAge: "")
        let porcelain = await git(["status", "--porcelain=v2", "--branch"], in: path, timeout: 15)
        guard porcelain.ok else {
            status.problem = porcelain.error.isEmpty ? String(localized: "Not readable") : porcelain.error
            return status
        }
        for line in porcelain.output.split(separator: "\n") {
            if line.hasPrefix("# branch.head ") { status.branch = String(line.dropFirst(14)) }
            else if line.hasPrefix("# branch.ab ") {
                let parts = line.dropFirst(12).split(separator: " ")
                status.ahead = Int(parts.first?.dropFirst() ?? "") ?? 0
                status.behind = Int(parts.last?.dropFirst() ?? "") ?? 0
            } else if line.hasPrefix("? ") { status.untracked += 1 }
            else if line.hasPrefix("1 ") || line.hasPrefix("2 ") || line.hasPrefix("u ") { status.changed += 1 }
        }
        let log = await git(["log", "-1", "--format=%s%x1f%cr"], in: path, timeout: 10)
        if log.ok {
            let parts = log.output.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\u{1f}")
            status.lastCommit = parts.first ?? ""
            status.lastCommitAge = parts.count > 1 ? parts[1] : ""
        }
        return status
    }

    nonisolated static func git(_ arguments: [String], in path: String, timeout: TimeInterval) async -> (ok: Bool, output: String, error: String) {
        await Task.detached(priority: .utility) { () -> (Bool, String, String) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", path] + arguments
            process.environment = ["GIT_TERMINAL_PROMPT": "0", "GIT_ASKPASS": "/usr/bin/false", "SSH_ASKPASS": "/usr/bin/false",
                                   "GIT_SSH_COMMAND": "ssh -oBatchMode=yes", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                                   "HOME": FileManager.default.homeDirectoryForCurrentUser.path, "LANG": "en_US.UTF-8"]
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch { return (false, "", error.localizedDescription) }
            let deadline = DispatchTime.now() + timeout
            DispatchQueue.global().asyncAfter(deadline: deadline) { if process.isRunning { process.terminate() } }
            let output = out.fileHandleForReading.readDataToEndOfFile()
            let error = err.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let message = String(decoding: error, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return (process.terminationStatus == 0, String(decoding: output, as: UTF8.self), String(message.prefix(300)))
        }.value
    }
}

// MARK: - Bitbucket

struct BitbucketPullRequest: Identifiable, Equatable, Sendable {
    var id: String
    var title: String
    var repository: String
    var author: String
    var state: String
    var updated: Date?
    var url: URL?
    var comments: Int
    var isReviewRequest: Bool
}

/// Bitbucket Cloud pull requests: the ones you opened, and the ones waiting for your review. The API token lives in
/// the Keychain; only the workspace and username are kept in settings.
@MainActor
@Observable
final class BitbucketClient {
    static let shared = BitbucketClient()
    static let tokenAccount = "bitbucket-api-token"

    private(set) var pullRequests: [BitbucketPullRequest] = []
    private(set) var loading = false
    private(set) var problem: String?
    private(set) var tokenRevision = 0

    @ObservationIgnored let secrets = KeychainSecretStore(service: "com.mcwiseman.FluenceLauncher.notch")

    var hasToken: Bool { _ = tokenRevision; return secrets.hasSecret(for: Self.tokenAccount) }

    var isConfigured: Bool {
        let prefs = NotchPreferences.shared.data
        return !prefs.bitbucketWorkspace.isEmpty && !prefs.bitbucketUsername.isEmpty && hasToken
    }

    func setToken(_ token: String?) throws {
        try secrets.setSecret(token?.trimmingCharacters(in: .whitespacesAndNewlines), for: Self.tokenAccount)
        tokenRevision += 1
    }

    func refresh() {
        guard isConfigured, !loading, let token = secrets.secret(for: Self.tokenAccount) else { return }
        let prefs = NotchPreferences.shared.data
        let workspace = prefs.bitbucketWorkspace, username = prefs.bitbucketUsername
        guard workspace.range(of: #"^[A-Za-z0-9_.-]{1,64}$"#, options: .regularExpression) != nil else {
            problem = String(localized: "The workspace name has characters Bitbucket doesn't use.")
            return
        }
        loading = true
        Task {
            defer { loading = false }
            do {
                pullRequests = try await Self.load(workspace: workspace, username: username, token: token)
                problem = nil
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private struct APIError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    nonisolated private static func request(_ path: String, username: String, token: String) async throws -> [String: Any] {
        guard let url = URL(string: path.hasPrefix("https://") ? path : "https://api.bitbucket.org/2.0/" + path),
              url.host == "api.bitbucket.org" else { throw APIError(message: "Bad Bitbucket address.") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        let credentials = Data("\(username):\(token)".utf8).base64EncodedString()
        request.setValue("Basic " + credentials, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200: break
        case 401, 403: throw APIError(message: String(localized: "Bitbucket refused the token (\(status)). Check the username and that the token can read pull requests."))
        case 404: throw APIError(message: String(localized: "Bitbucket doesn't know that workspace (404)."))
        default: throw APIError(message: String(localized: "Bitbucket returned an error (\(status))."))
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw APIError(message: "Unreadable reply.") }
        return json
    }

    nonisolated private static func load(workspace: String, username: String, token: String) async throws -> [BitbucketPullRequest] {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func parse(_ values: [[String: Any]], review: Bool) -> [BitbucketPullRequest] {
            values.compactMap { value in
                guard let id = (value["id"] as? NSNumber)?.intValue, let title = value["title"] as? String else { return nil }
                let destination = (value["destination"] as? [String: Any])?["repository"] as? [String: Any]
                let repository = destination?["full_name"] as? String ?? ""
                let link = ((value["links"] as? [String: Any])?["html"] as? [String: Any])?["href"] as? String
                let updated = (value["updated_on"] as? String).flatMap { formatter.date(from: $0) }
                return BitbucketPullRequest(id: "\(repository)#\(id)", title: title, repository: repository,
                                            author: ((value["author"] as? [String: Any])?["display_name"] as? String) ?? "",
                                            state: value["state"] as? String ?? "", updated: updated,
                                            url: link.flatMap(URL.init(string:)).flatMap { $0.host?.hasSuffix("bitbucket.org") == true ? $0 : nil },
                                            comments: (value["comment_count"] as? NSNumber)?.intValue ?? 0, isReviewRequest: review)
            }
        }
        let user = try await request("user", username: username, token: token)
        let uuid = user["uuid"] as? String ?? ""
        let mine = try await request("workspaces/\(workspace)/pullrequests/\(uuid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? uuid)?state=OPEN&pagelen=25",
                                     username: username, token: token)
        var results = parse(mine["values"] as? [[String: Any]] ?? [], review: false)
        // Review requests: the recently active repositories, asked which open pull requests list you as a reviewer.
        let repositories = try await request("repositories/\(workspace)?role=member&sort=-updated_on&pagelen=10", username: username, token: token)
        for repository in (repositories["values"] as? [[String: Any]] ?? []).prefix(10) {
            guard let slug = repository["slug"] as? String, !uuid.isEmpty else { continue }
            let query = "state=\"OPEN\" AND reviewers.uuid=\"\(uuid)\"".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            if let reviews = try? await request("repositories/\(workspace)/\(slug)/pullrequests?q=\(query)&pagelen=10", username: username, token: token) {
                results += parse(reviews["values"] as? [[String: Any]] ?? [], review: true).filter { item in !results.contains { $0.id == item.id } }
            }
        }
        return results.sorted { ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }
    }
}

// MARK: - AI coding

/// A one-shot coding assistant in the notch, using the provider set up for Ask AI.
@MainActor
@Observable
final class NotchCodeAssistant {
    static let shared = NotchCodeAssistant()

    enum Mode: String, CaseIterable, Identifiable {
        case explain, fix, write, review
        var id: String { rawValue }
        var title: String {
            switch self {
            case .explain: String(localized: "Explain")
            case .fix: String(localized: "Fix")
            case .write: String(localized: "Write")
            case .review: String(localized: "Review")
            }
        }
        var instruction: String {
            switch self {
            case .explain: "Explain what this code does, briefly, then point out anything surprising."
            case .fix: "Find the bug or problem and return the corrected code, with one sentence on what changed."
            case .write: "Write the code requested. Return only the code in one fenced block, then at most two sentences."
            case .review: "Review this code like a senior engineer: correctness first, then clarity. Short bullet points."
            }
        }
    }

    private(set) var answer = ""
    private(set) var running = false
    private(set) var problem: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    func ask(_ request: String, code: String, mode: Mode) {
        let trimmed = request.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !source.isEmpty else { return }
        task?.cancel()
        answer = ""
        problem = nil
        running = true
        var prompt = mode.instruction
        if !trimmed.isEmpty { prompt += "\n\nRequest: " + trimmed }
        if !source.isEmpty { prompt += "\n\nCode:\n```\n" + String(source.prefix(40_000)) + "\n```" }
        let system = "You are a precise senior software engineer helping inside a macOS menu bar tool. Be concise. Use fenced code blocks for code."
        let stream = NotchController.shared.services.ai.notchAsk(prompt, system: system)
        task = Task {
            do {
                for try await piece in stream { answer += piece }
            } catch is CancellationError {
            } catch {
                problem = error.localizedDescription
            }
            running = false
        }
    }

    func stop() {
        task?.cancel()
        running = false
    }

    /// The first fenced code block of the answer, or the whole answer.
    var codeInAnswer: String {
        guard let start = answer.range(of: "```") else { return answer }
        let afterFence = answer[start.upperBound...]
        let body = afterFence.drop { $0 != "\n" }.dropFirst()
        guard let end = body.range(of: "```") else { return String(body) }
        return String(body[..<end.lowerBound])
    }
}
