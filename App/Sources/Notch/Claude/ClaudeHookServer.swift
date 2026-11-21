import Darwin
import Foundation

/// One hook call that is waiting on an answer from the notch. The server thread sleeps in `poll` on the pipe; a button
/// in the notch writes the answer into it, so the reply is instant and nothing polls.
final class ClaudeHookResponder: @unchecked Sendable {
    private let lock = NSLock()
    private var readEnd: Int32 = -1
    private var writeEnd: Int32 = -1
    private var answer: String?
    private var closed = false

    init() {
        var fds: [Int32] = [0, 0]
        if pipe(&fds) == 0 { readEnd = fds[0]; writeEnd = fds[1] }
    }

    fileprivate var waitFD: Int32 { readEnd }

    /// Hands the hook its answer. Only the first call counts.
    func respond(_ json: String) {
        lock.lock()
        defer { lock.unlock() }
        guard answer == nil, !closed, writeEnd >= 0 else { return }
        answer = json
        var byte: UInt8 = 1
        _ = write(writeEnd, &byte, 1)
    }

    /// Lets the hook go with no answer, so Claude Code asks in its own window as usual.
    func release() { respond("") }

    fileprivate var pendingAnswer: String? {
        lock.lock()
        defer { lock.unlock() }
        return answer
    }

    fileprivate func close() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        if readEnd >= 0 { Darwin.close(readEnd) }
        if writeEnd >= 0 { Darwin.close(writeEnd) }
        readEnd = -1
        writeEnd = -1
    }
}

/// The local channel Claude Code's hooks talk to: a Unix socket in Fluence's support folder. The folder is private to
/// the user (0700), the socket is 0600, and every connection is checked to come from the same user. Nothing listens on
/// the network. When Fluence is not running there is no socket, so the hook script exits at once and Claude carries on.
final class ClaudeHookServer: @unchecked Sendable {
    static let shared = ClaudeHookServer()

    /// Runs on the main actor with the parsed hook payload. Returns the responder to hold the connection open for, or nil
    /// when the event needs no answer.
    typealias Handler = @MainActor (_ payload: [String: Any], _ responder: ClaudeHookResponder) -> Bool

    private let queue = DispatchQueue(label: "fluence.claude-hooks.accept")
    private let workers = DispatchQueue(label: "fluence.claude-hooks.workers", qos: .userInitiated, attributes: .concurrent)
    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?
    private var handler: Handler?
    /// Held connections stop waiting after this long, comfortably under the hook's own timeout.
    static let holdLimit: TimeInterval = 540

    static var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Fluence Launcher/ClaudeNotch", isDirectory: true)
    }
    static var socketURL: URL { supportDirectory.appendingPathComponent("hook.sock") }
    var isRunning: Bool { queue.sync { listenFD >= 0 } }

    /// Starts listening. Returns false when the socket cannot be made (a path too long, or another copy owns it).
    @discardableResult
    func start(handler: @escaping Handler) -> Bool {
        queue.sync {
            if listenFD >= 0 { self.handler = handler; return true }
            let directory = Self.supportDirectory
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            } catch { return false }
            let path = Self.socketURL.path
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let capacity = MemoryLayout.size(ofValue: address.sun_path)
            guard path.utf8.count < capacity else { return false }
            // Another running Fluence already answers on this socket: leave it alone. Otherwise the file is a leftover.
            if Self.canConnect(path) { return false }
            unlink(path)
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return false }
            withUnsafeMutableBytes(of: &address.sun_path) { buffer in
                path.withCString { source in _ = strlcpy(buffer.baseAddress!.assumingMemoryBound(to: CChar.self), source, capacity) }
            }
            let bound = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard bound == 0 else { Darwin.close(fd); return false }
            chmod(path, 0o600)
            guard listen(fd, 16) == 0 else { Darwin.close(fd); unlink(path); return false }
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            listenFD = fd
            self.handler = handler
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.acceptPending() }
            source.resume()
            self.source = source
            return true
        }
    }

    func stop() {
        queue.sync {
            source?.cancel()
            source = nil
            if listenFD >= 0 { Darwin.close(listenFD); unlink(Self.socketURL.path) }
            listenFD = -1
            handler = nil
        }
    }

    private static func canConnect(_ path: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            path.withCString { source in _ = strlcpy(buffer.baseAddress!.assumingMemoryBound(to: CChar.self), source, capacity) }
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        return result == 0
    }

    // MARK: Connections

    private func acceptPending() {
        while true {
            let client = accept(listenFD, nil, nil)
            if client < 0 { return }
            workers.async { [weak self] in self?.serve(client) }
        }
    }

    private func serve(_ fd: Int32) {
        defer { Darwin.close(fd) }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
        // Only this user's own processes may talk to the notch.
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { return }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        // One line of JSON, ended by a newline or by the sender closing.
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        readLoop: while data.count < 2_000_000 {
            let count = recv(fd, &chunk, chunk.count, 0)
            if count <= 0 { break }
            for index in 0..<count where chunk[index] == 0x0A {
                data.append(contentsOf: chunk[0..<index])
                break readLoop
            }
            data.append(contentsOf: chunk[0..<count])
        }
        guard let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }

        let responder = ClaudeHookResponder()
        defer { responder.close() }
        let holds: Bool = DispatchQueue.main.sync {
            guard let handler = ClaudeHookServer.shared.currentHandler else { return false }
            return MainActor.assumeIsolated { handler(payload, responder) }
        }
        guard holds else { return }

        // Wait for the notch's answer or the limit. The hook closes its sending side as soon as the event is written, and
        // macOS reports that as a hang-up, so a client that left cannot be told from one that is waiting; the center
        // clears a request when Claude moves on, and the limit bounds the rest.
        let deadline = Date().addingTimeInterval(Self.holdLimit)
        while true {
            var fds = [pollfd(fd: responder.waitFD, events: Int16(POLLIN), revents: 0)]
            let remaining = Int32(max(deadline.timeIntervalSinceNow, 0) * 1000)
            if remaining == 0 { break }
            let ready = poll(&fds, 1, min(remaining, 60_000))
            if ready < 0 && errno != EINTR { break }
            if fds[0].revents & Int16(POLLIN) != 0 {
                if let answer = responder.pendingAnswer, !answer.isEmpty {
                    let bytes = Array(answer.utf8)
                    var sent = 0
                    while sent < bytes.count {
                        let written = bytes.withUnsafeBufferPointer { send(fd, $0.baseAddress! + sent, bytes.count - sent, 0) }
                        if written <= 0 { break }
                        sent += written
                    }
                }
                break
            }
        }
        // Whoever is still showing this request drops it: it was answered elsewhere, timed out, or got an answer already.
        let finished = responder
        DispatchQueue.main.async { MainActor.assumeIsolated { ClaudeAgentCenter.shared.responderFinished(finished) } }
    }

    private var currentHandler: Handler? { queue.sync { handler } }
}
