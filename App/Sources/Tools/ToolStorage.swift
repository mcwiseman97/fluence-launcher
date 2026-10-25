import Foundation

/// Where the newer tools keep their data: `Application Support/Fluence Launcher/<tool>/`, readable only by the user.
/// `FLUENCE_TOOLS_DIR` moves the whole tree, which is how test copies stay away from real data.
enum ToolStorage {
    static func directory(_ tool: String) -> URL {
        let base: URL
        if let override = ProcessInfo.processInfo.environment["FLUENCE_TOOLS_DIR"], !override.isEmpty {
            base = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appending(path: "Fluence Launcher", directoryHint: .isDirectory)
        }
        let dir = base.appending(path: tool, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    static func load<T: Decodable>(_ type: T.Type, tool: String, file: String) -> T? {
        guard let data = try? Data(contentsOf: directory(tool).appending(path: file)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(T.self, from: data)
    }

    @discardableResult
    static func save<T: Encodable>(_ value: T, tool: String, file: String) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value) else { return false }
        let url = directory(tool).appending(path: file)
        do {
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch { return false }
    }
}

/// Runs a system program to completion without a shell and returns what it printed.
enum ToolProcess {
    struct Output: Sendable {
        var status: Int32
        var out: String
        var err: String
        var timedOut = false
        var ok: Bool { status == 0 && !timedOut }
    }

    private final class Buffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func append(_ more: Data) { lock.lock(); data.append(more); lock.unlock() }
        var string: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
    }
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.lock(); value = true; lock.unlock() }
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    }

    private final class Handle: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false
        func set(_ p: Process) { lock.lock(); process = p; let c = cancelled; lock.unlock(); if c { p.terminate() } }
        func cancel() { lock.lock(); cancelled = true; let p = process; lock.unlock(); if p?.isRunning == true { p?.terminate() } }
    }

    /// Cancelling the calling task stops the program.
    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval = 15) async -> Output {
        let handle = Handle()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let process = Process()
                process.executableURL = URL(filePath: path)
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                let out = Buffer(), err = Buffer()
                let outPipe = Pipe(), errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe
                outPipe.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; if !d.isEmpty { out.append(d) } }
                errPipe.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; if !d.isEmpty { err.append(d) } }
                let timedOut = Flag()
                process.terminationHandler = { p in
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    if let d = try? outPipe.fileHandleForReading.readToEnd() { out.append(d) }
                    if let d = try? errPipe.fileHandleForReading.readToEnd() { err.append(d) }
                    continuation.resume(returning: Output(status: p.terminationStatus, out: out.string, err: err.string, timedOut: timedOut.isSet))
                }
                do { try process.run() } catch {
                    continuation.resume(returning: Output(status: 127, out: "", err: error.localizedDescription))
                    return
                }
                handle.set(process)
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    if process.isRunning { timedOut.set(); process.terminate() }
                }
            }
        } onCancel: { handle.cancel() }
    }
}

/// Human-readable sizes and rates shared by the monitoring tools.
enum ToolFormat {
    private static func formatter() -> ByteCountFormatter {
        let f = ByteCountFormatter()
        f.countStyle = .memory
        f.allowsNonnumericFormatting = false      // "0 bytes", never "Zero KB"
        return f
    }
    static func bytes(_ value: UInt64) -> String { formatter().string(fromByteCount: Int64(min(value, UInt64(Int64.max)))) }
    static func bytes(_ value: Int64) -> String { formatter().string(fromByteCount: value) }
    static func rate(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond < 1 { return "0 B/s" }
        return formatter().string(fromByteCount: Int64(bytesPerSecond)) + "/s"
    }
}
