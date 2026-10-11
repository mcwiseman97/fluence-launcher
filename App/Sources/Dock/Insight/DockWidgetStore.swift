import Foundation

/// Where the built-in widgets keep their small JSON files: one folder per widget under Application Support.
/// Files are written atomically and readable only by the user.
enum DockWidgetStore {
    private static func url(widget: String, file: String) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fluence Launcher/DockWidgetData/\(widget)", isDirectory: true)
            .appendingPathComponent(file)
    }

    static func load<T: Decodable>(_ type: T.Type, widget: String, file: String) -> T? {
        guard let data = try? Data(contentsOf: url(widget: widget, file: file)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func save<T: Encodable>(_ value: T, widget: String, file: String) {
        let target = url(widget: widget, file: file)
        let directory = target.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: target, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }
}
