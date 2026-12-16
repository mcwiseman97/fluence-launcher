import FluenceFiles
import FluenceXPC
import Foundation

/// Talks to the sandboxed analysis helper. The connection is made on first use and dropped when the helper exits
/// (it quits after 30 idle seconds), so between batches nothing of it is in memory.
final class FRAnalysisClient: @unchecked Sendable {
    static let shared = FRAnalysisClient()
    private let lock = NSLock()
    private var connection: NSXPCConnection?

    private func proxy(_ onError: @escaping @Sendable (Error) -> Void) -> FolderRulesAnalyzerProtocol? {
        lock.lock(); defer { lock.unlock() }
        if connection == nil {
            let c = NSXPCConnection(serviceName: folderRulesAnalyzerServiceName)
            c.remoteObjectInterface = NSXPCInterface(with: FolderRulesAnalyzerProtocol.self)
            c.invalidationHandler = { [weak self] in self?.drop() }
            c.interruptionHandler = { [weak self] in self?.drop() }
            c.resume()
            connection = c
        }
        return connection?.remoteObjectProxyWithErrorHandler(onError) as? FolderRulesAnalyzerProtocol
    }

    private func drop() {
        lock.lock(); let c = connection; connection = nil; lock.unlock()
        c?.invalidate()
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }

    /// Reads one file's content. Nil when the helper failed, timed out or crashed; the caller then works from details.
    func analyze(path: String, kind: FRKind, size: Int64, wantPreview: Bool, wantVector: Bool = false, timeout: TimeInterval? = nil) async -> FRContent? {
        let timeout = timeout ?? (kind == .audio || kind == .video ? 180 : 60)
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        let request = FRAnalysisRequest(kind: kind.rawValue, fileName: (path as NSString).lastPathComponent, fileSize: size,
                                        wantText: true, wantLabels: kind == .image || kind == .screenshot, wantPreview: wantPreview, wantVector: wantVector)
        guard let body = try? JSONEncoder().encode(request) else { try? handle.close(); return nil }
        return await withCheckedContinuation { (continuation: CheckedContinuation<FRContent?, Never>) in
            let once = Once()
            let finish: @Sendable (FRContent?) -> Void = { value in
                if once.claim() { try? handle.close(); continuation.resume(returning: value) }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { [weak self] in
                if once.claim() { try? handle.close(); continuation.resume(returning: nil); self?.drop() }
            }
            guard let proxy = proxy({ _ in finish(nil) }) else { finish(nil); return }
            proxy.analyze(handle, request: body) { data, _ in
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                finish(data.flatMap { try? decoder.decode(FRContent.self, from: $0) })
            }
        }
    }

    /// The helper's process id, proving it runs apart from the launcher (used by the self-test).
    func helperPID() async -> Int32? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Int32?, Never>) in
            let once = Once()
            guard let proxy = proxy({ _ in if once.claim() { continuation.resume(returning: nil) } }) else { continuation.resume(returning: nil); return }
            proxy.processIdentifier { pid in if once.claim() { continuation.resume(returning: pid) } }
        }
    }
}
