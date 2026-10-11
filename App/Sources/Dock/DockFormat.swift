import Foundation

/// Number formatting for the widgets, and the arithmetic behind live rates.
///
/// Rates come from counters that can go backwards or restart when a network interface or disk appears or
/// disappears (taking the Mac off a Thunderbolt dock, for instance). Everything here tolerates that: a counter that
/// went backwards counts as no activity, and a value that isn't a sensible number formats as zero.
enum DockFormat {
    /// A byte count as text. Negative, infinite and not-a-number values show as zero rather than trapping.
    static func bytes(_ value: Double) -> String {
        ByteCountFormatter.string(fromByteCount: clampedCount(value), countStyle: .file)
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        bytes(bytesPerSecond) + "/s"
    }

    /// A whole number of bytes in 0...Int64.max/2 from any Double.
    static func clampedCount(_ value: Double) -> Int64 {
        guard value.isFinite, value > 0 else { return 0 }
        return Int64(min(value, Double(Int64.max / 2)))
    }

    /// Bytes per second between two readings of a counter. A reading lower than the one before it means the
    /// counter restarted, so that interval counts as zero.
    static func counterRate(new: UInt64, old: UInt64, seconds: TimeInterval) -> Double {
        guard seconds > 0, new >= old else { return 0 }
        return Double(new - old) / seconds
    }

    /// A percentage 0...100 from a 0...1 fraction that may be missing or out of range.
    static func percent(_ fraction: Double) -> Int {
        guard fraction.isFinite else { return 0 }
        return Int((min(max(fraction, 0), 1) * 100).rounded())
    }
}
