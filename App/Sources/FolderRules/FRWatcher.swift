import CoreServices
import Foundation

/// One FSEvents stream for every watched folder. It reports paths only; deciding what they mean is the engine's job.
/// Fluence's own files (a screenshot it saved, an image it generated) are reported like anyone else's; Folder Rules'
/// own renames and moves are recognised by the engine, which remembers every file it handled by its inode. The last
/// event id is kept so files that arrived while Fluence was closed are caught up at the next launch.
final class FRWatcher: @unchecked Sendable {
    struct Event: Sendable {
        var path: String
        var isDirectory: Bool
        /// FSEvents lost track (too many changes, or history unavailable): the folder needs a rescan.
        var mustRescan: Bool
        var removed: Bool
    }

    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "folder-rules-watcher", qos: .utility)
    private let onEvents: @Sendable ([Event]) -> Void
    private(set) var roots: [String] = []

    init(onEvents: @escaping @Sendable ([Event]) -> Void) { self.onEvents = onEvents }

    deinit { stop() }

    /// Watches these folders, starting from `since` (an FSEvents id) when given.
    func start(roots newRoots: [String], since: FSEventStreamEventId?) {
        stop()
        roots = newRoots
        guard !newRoots.isEmpty else { return }
        let box = Unmanaged.passRetained(CallbackBox(onEvents))
        var context = FSEventStreamContext(version: 0, info: box.toOpaque(), retain: nil,
                                           release: { info in if let info { Unmanaged<CallbackBox>.fromOpaque(info).release() } },
                                           copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let box = Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue()
            guard let array = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
            var events: [Event] = []
            events.reserveCapacity(count)
            for i in 0..<count {
                let f = Int(flags[i])
                func has(_ flag: Int) -> Bool { f & flag != 0 }
                let rescan = has(kFSEventStreamEventFlagMustScanSubDirs) || has(kFSEventStreamEventFlagUserDropped) || has(kFSEventStreamEventFlagKernelDropped)
                // Attribute-only changes (tags, our own xattrs) are not new files.
                let onlyAttributes = has(kFSEventStreamEventFlagItemXattrMod) && !has(kFSEventStreamEventFlagItemCreated)
                    && !has(kFSEventStreamEventFlagItemRenamed) && !has(kFSEventStreamEventFlagItemModified)
                if onlyAttributes && !rescan { continue }
                if has(kFSEventStreamEventFlagHistoryDone) { continue }
                events.append(Event(path: array[i], isDirectory: has(kFSEventStreamEventFlagItemIsDir), mustRescan: rescan,
                                    removed: has(kFSEventStreamEventFlagItemRemoved)))
            }
            if !events.isEmpty { box.handler(events) }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                                             | kFSEventStreamCreateFlagWatchRoot)
        guard let created = FSEventStreamCreate(nil, callback, &context, newRoots as CFArray,
                                                since ?? FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0, flags) else {
            box.release(); return
        }
        FSEventStreamSetDispatchQueue(created, queue)
        FSEventStreamStart(created)
        stream = created
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    /// The id to resume from next time.
    var latestEventID: FSEventStreamEventId { FSEventsGetCurrentEventId() }

    private final class CallbackBox: @unchecked Sendable {
        let handler: @Sendable ([Event]) -> Void
        init(_ handler: @escaping @Sendable ([Event]) -> Void) { self.handler = handler }
    }
}
