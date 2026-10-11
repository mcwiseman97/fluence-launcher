import Darwin
import Foundation

/// After something heavy has been let go (decoded GIFs, a big list), hands the freed pages back to macOS.
/// Without it the allocator keeps them mapped, and the app looks larger than what it actually holds.
enum MemoryRelief {
    private static let queue = DispatchQueue(label: "memory-relief", qos: .utility)
    nonisolated(unsafe) private static var pending = false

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
}
