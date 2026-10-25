import AppKit
import Darwin
import Foundation

/// After something heavy has been let go (decoded GIFs, a big list), hands the freed pages back to macOS.
/// Without it the allocator keeps them mapped, and the app looks larger than what it actually holds.
enum MemoryRelief {
    private static let queue = DispatchQueue(label: "memory-relief", qos: .utility)
    nonisolated(unsafe) private static var pending = false

    /// After the launcher hides: trims again at 30 s, 90 s and 4 min (once the panel's content is gone and ARC has settled)
    /// and empties the shared URL cache, so an idle app settles back near its launch size. A newer hide restarts the run.
    @MainActor static func scheduleIdleTrim() {
        trimGeneration += 1
        let generation = trimGeneration
        for seconds in [30.0, 90.0, 240.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                guard generation == trimGeneration, !(NSApp.windows.contains { $0.isVisible && $0 is LauncherPanel }) else { return }
                URLCache.shared.removeAllCachedResponses()
                schedule(after: 0.5)
            }
        }
    }
    nonisolated(unsafe) private static var trimGeneration = 0

    /// Runs shortly from now on a background queue; several requests close together become one.
    static func schedule(after delay: TimeInterval = 1.5) {
        queue.async {
            guard !pending else { return }
            pending = true
            queue.asyncAfter(deadline: .now() + delay) {
                pending = false
                _ = malloc_zone_pressure_relief(nil, 0)
            }
        }
    }

    /// CoreGraphics keeps a bitmap for every glyph it draws, and its default 16 MB limit doesn't hold: opening the menu
    /// panel a dozen times left 150 MB of them behind. A small limit makes it evict, at the cost of re-drawing a glyph now and then.
    static func capGlyphCache(bytes: Int = 1_000_000) {
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
              let getCache = dlsym(handle, "CGFontCacheGetLocalCache"),
              let setMax = dlsym(handle, "CGFontCacheSetMaxSize") else { return }
        let cache = unsafeBitCast(getCache, to: (@convention(c) () -> UnsafeMutableRawPointer?).self)()
        guard let cache else { return }
        unsafeBitCast(setMax, to: (@convention(c) (UnsafeMutableRawPointer, Int) -> Void).self)(cache, bytes)
    }
}
import Foundation

/// The fallback that keeps the app lean: anything that holds memory only to be quick next time (image caches, decoded
/// previews) says when it was last used, and is let go after a minute without use. Nothing here runs while nothing is
/// loaded: the timer is armed by a use and stops once everything is offloaded.
final class IdleOffloader: @unchecked Sendable {
    static let shared = IdleOffloader()
    static let idleSeconds: TimeInterval = 60

    private struct Entry {
        var offload: () -> Void
        var lastUsed: Date?   // nil while offloaded
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var armed = false

    /// Registers what to do when `id` has gone unused. Call once, early.
    func register(_ id: String, offload: @escaping () -> Void) {
        lock.lock(); defer { lock.unlock() }
        entries[id] = Entry(offload: offload, lastUsed: nil)
    }

    /// Marks `id` as in use right now. Cheap enough to call on every cache hit.
    func touch(_ id: String) {
        lock.lock()
        entries[id]?.lastUsed = Date()
        let needsTimer = !armed
        armed = true
        lock.unlock()
        if needsTimer { schedule(after: Self.idleSeconds) }
    }

    private func schedule(after seconds: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in sweep() }
    }

    private func sweep() {
        let now = Date()
        var due: [() -> Void] = []
        var next: TimeInterval?
        lock.lock()
        for (id, entry) in entries {
            guard let used = entry.lastUsed else { continue }
            let remaining = Self.idleSeconds - now.timeIntervalSince(used)
            if remaining <= 0 {
                due.append(entry.offload)
                entries[id]?.lastUsed = nil
            } else {
                next = min(next ?? remaining, remaining)
            }
        }
        armed = next != nil
        lock.unlock()
        due.forEach { $0() }
        if !due.isEmpty { MemoryRelief.schedule(after: 1) }
        if let next { schedule(after: next + 1) }
    }
}
