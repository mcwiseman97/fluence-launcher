import Foundation

/// How often and how recently an item was used, as one decaying number: each
/// launch adds one, and the total halves every ten days, so old habits fade.
public struct Frecency: Codable, Equatable, Sendable {
    public static let halfLife: TimeInterval = 10 * 24 * 60 * 60
    static let maximumBoost = 300

    public private(set) var value: Double
    public private(set) var updated: Date

    private enum CodingKeys: String, CodingKey { case value = "v", updated = "t" }

    public init(value: Double, updated: Date) {
        self.value = value
        self.updated = updated
    }

    public func value(at now: Date) -> Double {
        value * pow(0.5, max(0, now.timeIntervalSince(updated)) / Self.halfLife)
    }

    mutating func recordUse(at now: Date) {
        value = value(at: now) + 1
        updated = now
    }

    /// Score added while searching. Logarithmic, so heavy use cannot bury a better match.
    func boost(at now: Date) -> Int {
        min(Self.maximumBoost, Int((100 * log2(1 + value(at: now))).rounded()))
    }
}
