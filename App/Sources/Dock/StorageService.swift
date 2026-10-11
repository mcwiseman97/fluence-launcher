import AppKit
import Foundation
import Observation

/// Mounted and unmounted volumes, with eject and mount.
@MainActor
@Observable
final class StorageService {
    static let shared = StorageService()

    struct Volume: Identifiable {
        let id: String
        let url: URL
        let name: String
        let total: Int64
        let available: Int64
        let isInternal: Bool
        let isEjectable: Bool
        var used: Int64 { max(0, total - available) }
        var fraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
    }

    struct Unmounted: Identifiable {
        let id: String   // BSD identifier, e.g. disk4s1
        let name: String
        let size: Int64
    }

    private(set) var volumes: [Volume] = []
    private(set) var unmounted: [Unmounted] = []
    private(set) var message: String?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    init() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        refresh()
    }

    func refresh() {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
                                      .volumeIsInternalKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsBrowsableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        volumes = urls.compactMap { url -> Volume? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.volumeIsBrowsable != false else { return nil }
            return Volume(
                id: url.path, url: url, name: values.volumeName ?? url.lastPathComponent,
                total: Int64(values.volumeTotalCapacity ?? 0),
                available: values.volumeAvailableCapacityForImportantUsage ?? 0,
                isInternal: values.volumeIsInternal ?? true,
                isEjectable: (values.volumeIsEjectable ?? false) || (values.volumeIsRemovable ?? false) || values.volumeIsInternal == false
            )
        }
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            let found = await Task.detached { Self.findUnmounted() }.value
            guard !Task.isCancelled else { return }
            self?.unmounted = found
        }
    }

    func eject(_ volume: Volume) {
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: volume.url)
            message = "Ejected \(volume.name)."
        } catch {
            message = "Couldn't eject \(volume.name): \(error.localizedDescription)"
        }
        refresh()
    }

    func mount(_ disk: Unmounted) {
        Task {
            let result = await Task.detached { Self.run("/usr/sbin/diskutil", ["mount", disk.id]) }.value
            message = result.ok ? "Mounted \(disk.name)." : "Couldn't mount \(disk.name): " + result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            refresh()
        }
    }

    // MARK: diskutil

    private nonisolated static func run(_ path: String, _ arguments: [String]) -> (ok: Bool, output: String) {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        guard (try? process.run()) != nil else { return (false, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus == 0, String(decoding: data, as: UTF8.self))
    }

    /// External partitions that are present but not mounted.
    private nonisolated static func findUnmounted() -> [Unmounted] {
        let result = run("/usr/sbin/diskutil", ["list", "-plist", "external", "physical"])
        guard result.ok, let data = result.output.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let disks = plist["AllDisksAndPartitions"] as? [[String: Any]] else { return [] }
        var found: [Unmounted] = []
        let skipContent: Set<String> = ["EFI", "Apple_APFS_ISC", "Apple_APFS_Recovery", "Apple_Boot", "Apple_partition_map", "Apple_Free"]
        for disk in disks {
            for partition in (disk["Partitions"] as? [[String: Any]] ?? []) {
                guard partition["MountPoint"] == nil, let id = partition["DeviceIdentifier"] as? String,
                      let content = partition["Content"] as? String, !skipContent.contains(content),
                      content != "Apple_APFS" else { continue }
                found.append(Unmounted(id: id, name: partition["VolumeName"] as? String ?? id,
                                       size: (partition["Size"] as? NSNumber)?.int64Value ?? 0))
            }
            // An APFS container's volumes: listed under APFSVolumes.
            for volume in (disk["APFSVolumes"] as? [[String: Any]] ?? []) where volume["MountPoint"] == nil {
                if let id = volume["DeviceIdentifier"] as? String {
                    found.append(Unmounted(id: id, name: volume["VolumeName"] as? String ?? id,
                                           size: (volume["CapacityInUse"] as? NSNumber)?.int64Value ?? 0))
                }
            }
        }
        return found
    }
}
