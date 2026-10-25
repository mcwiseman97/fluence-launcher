import Foundation

/// Boards on disk: one JSON file per board plus a small index, all in one private folder under Application Support.
/// Nothing is kept in UserDefaults, and a file that can't be read is moved aside, never overwritten.
struct WBStore: Sendable {
    struct Index: Codable {
        var version = 1
        var last: UUID?
        var boards: [WBBoardInfo] = []
    }

    enum Loaded {
        case board(WBBoard)
        case missing
        /// The file was there but couldn't be used; it has been set aside under this name.
        case unreadable(movedTo: String?)
    }

    let root: URL
    private var boardsDir: URL { root.appending(path: "boards", directoryHint: .isDirectory) }
    private var indexURL: URL { root.appending(path: "index.json") }

    /// Test copies point `FLUENCE_WHITEBOARD_DIR` at a scratch folder so they never touch real boards.
    static var defaultRoot: URL {
        if let override = ProcessInfo.processInfo.environment["FLUENCE_WHITEBOARD_DIR"], !override.isEmpty {
            return URL(filePath: override, directoryHint: .isDirectory)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(filePath: NSHomeDirectory()).appending(path: "Library/Application Support")
        return base.appending(path: "Fluence Launcher/Whiteboard", directoryHint: .isDirectory)
    }

    init(root: URL = WBStore.defaultRoot) {
        self.root = root
        let fm = FileManager.default
        for dir in [root, boardsDir] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    private func url(for id: UUID) -> URL { boardsDir.appending(path: id.uuidString + ".json") }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    private func write(_ data: Data, to url: URL) -> Bool {
        do {
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            return false
        }
    }

    // MARK: Index

    func index() -> Index {
        if let data = readCapped(indexURL), var index = try? Self.decoder().decode(Index.self, from: data) {
            // Drop entries whose files are gone, so the list never offers a board that can't open.
            index.boards.removeAll { !FileManager.default.fileExists(atPath: url(for: $0.id).path) }
            return index
        }
        return rebuildIndex()
    }

    /// Walks the boards folder and rebuilds the list. Used when the index is missing or damaged.
    func rebuildIndex() -> Index {
        var index = Index()
        let files = (try? FileManager.default.contentsOfDirectory(at: boardsDir, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  case .board(let board) = load(id) else { continue }
            index.boards.append(WBBoardInfo(id: id, name: board.name, modified: board.modified, itemCount: board.items.count))
        }
        index.boards.sort { $0.modified > $1.modified }
        index.last = index.boards.first?.id
        _ = saveIndex(index)
        return index
    }

    @discardableResult
    func saveIndex(_ index: Index) -> Bool {
        guard let data = try? Self.encoder().encode(index) else { return false }
        return write(data, to: indexURL)
    }

    func setLast(_ id: UUID) {
        var i = index()
        i.last = id
        saveIndex(i)
    }

    // MARK: Boards

    private func readCapped(_ url: URL) -> Data? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= WBLimits.maxFileBytes else { return nil }
        return try? Data(contentsOf: url)
    }

    func load(_ id: UUID) -> Loaded {
        let url = url(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = readCapped(url),
              var board = try? Self.decoder().decode(WBBoard.self, from: data),
              board.version <= WBBoard.currentVersion else {
            return .unreadable(movedTo: setAside(url))
        }
        board.id = id
        board.sanitize()
        return .board(board)
    }

    private func setAside(_ url: URL) -> String? {
        let name = url.deletingPathExtension().lastPathComponent + ".unreadable-\(Int(Date().timeIntervalSince1970)).json"
        let target = url.deletingLastPathComponent().appending(path: name)
        do { try FileManager.default.moveItem(at: url, to: target); return name } catch { return nil }
    }

    @discardableResult
    func save(_ board: WBBoard) -> Bool {
        guard let data = try? Self.encoder().encode(board), data.count <= WBLimits.maxFileBytes else { return false }
        guard write(data, to: url(for: board.id)) else { return false }
        var i = index()
        let info = WBBoardInfo(id: board.id, name: board.name, modified: board.modified, itemCount: board.items.count)
        if let at = i.boards.firstIndex(where: { $0.id == board.id }) { i.boards[at] = info } else { i.boards.append(info) }
        saveIndex(i)
        return true
    }

    func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: url(for: id))
        var i = index()
        i.boards.removeAll { $0.id == id }
        if i.last == id { i.last = i.boards.first?.id }
        saveIndex(i)
    }
}
