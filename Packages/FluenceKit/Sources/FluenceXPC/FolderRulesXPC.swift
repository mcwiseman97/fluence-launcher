import Foundation

/// The Mach service name of Folder Rules' analysis helper, which is also its bundle identifier.
public let folderRulesAnalyzerServiceName = "com.mcwiseman.FluenceLauncher.FolderRulesAnalyzer"

/// Folder Rules' analysis helper: a sandboxed process with no file or network access of its own. The launcher opens a
/// file read-only and hands over the open handle; the helper reads text, what Vision sees and a small preview, and
/// replies. A file that crashes a decoder crashes the helper, never the launcher. The helper exits when idle.
@objc public protocol FolderRulesAnalyzerProtocol {
    /// `request` is a JSON `FRAnalysisRequest`; the reply is a JSON `FRContent`, or nil and an error message.
    func analyze(_ file: FileHandle, request: Data, reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Replies with the helper's process id; used to prove it is a separate process.
    func processIdentifier(reply: @escaping @Sendable (Int32) -> Void)
}

/// What the launcher wants read from one file.
public struct FRAnalysisRequest: Codable, Sendable {
    /// `FRKind` raw value: decides which readers run.
    public var kind: String
    public var fileName: String
    public var fileSize: Int64
    public var wantText: Bool
    public var wantLabels: Bool
    public var wantPreview: Bool
    public var maxTextCharacters: Int
    public var wantVector: Bool

    public init(kind: String, fileName: String, fileSize: Int64, wantText: Bool = true, wantLabels: Bool = true,
                wantPreview: Bool = true, maxTextCharacters: Int = 4000, wantVector: Bool = false) {
        self.kind = kind; self.fileName = fileName; self.fileSize = fileSize; self.wantText = wantText
        self.wantLabels = wantLabels; self.wantPreview = wantPreview; self.maxTextCharacters = maxTextCharacters; self.wantVector = wantVector
    }

    /// Files bigger than this are described from their details only; they are never read into memory.
    public static let maxReadBytes: Int64 = 250 * 1024 * 1024
    /// Recordings and videos are streamed, so they may be bigger.
    public static let maxMediaBytes: Int64 = 2 * 1024 * 1024 * 1024
}
