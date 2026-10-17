import Foundation

/// The physical key that becomes Hyper.
public enum HyperSource: String, CaseIterable, Identifiable, Sendable {
    case capsLock, rightCommand, rightOption
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .capsLock: "Caps Lock"
        case .rightCommand: "Right ⌘"
        case .rightOption: "Right ⌥"
        }
    }

    /// HID usage (page 7 << 32 | usage) of the key.
    public var hidUsage: Int {
        switch self {
        case .capsLock: 0x7_0000_0039
        case .rightCommand: 0x7_0000_00E7
        case .rightOption: 0x7_0000_00E6
        }
    }
}

/// What a quick tap of the Hyper key (without another key) does.
public enum HyperTapAction: String, CaseIterable, Identifiable, Sendable {
    case nothing, escape, launcher
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .nothing: "Nothing"
        case .escape: "Escape"
        case .launcher: "Open the launcher"
        }
    }
}

/// The macOS key remapping (`hidutil`) that turns the source key into an unused one, F18, which the app then watches.
public enum HIDKeyMapping {
    /// F18: a key almost no keyboard has, so nothing else uses it.
    public static let f18Usage = 0x7_0000_006D
    /// Virtual key code of F18.
    public static let f18KeyCode: Int64 = 79

    public struct Pair: Hashable, Sendable {
        public var source: Int
        public var destination: Int
        public init(source: Int, destination: Int) {
            self.source = source
            self.destination = destination
        }
    }

    /// Reads the output of `hidutil property --get UserKeyMapping`, an old-style property list.
    public static func parse(_ output: String) -> [Pair] {
        var pairs: [Pair] = []
        var destination: Int?
        var source: Int?
        for line in output.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            func value(after key: String) -> Int? {
                guard text.hasPrefix(key), let equals = text.firstIndex(of: "=") else { return nil }
                return Int(text[text.index(after: equals)...].trimmingCharacters(in: CharacterSet(charactersIn: " ;")))
            }
            if let v = value(after: "HIDKeyboardModifierMappingDst") { destination = v }
            if let v = value(after: "HIDKeyboardModifierMappingSrc") { source = v }
            if let d = destination, let s = source {
                // hidutil prints the mapping once per keyboard-like device; keep each pair once.
                let pair = Pair(source: s, destination: d)
                if !pairs.contains(pair) { pairs.append(pair) }
                destination = nil
                source = nil
            }
        }
        return pairs
    }

    /// The `--set` argument: every mapping, as JSON with decimal numbers.
    public static func json(for pairs: [Pair]) -> String {
        let items = pairs.map {
            "{\"HIDKeyboardModifierMappingSrc\":\($0.source),\"HIDKeyboardModifierMappingDst\":\($0.destination)}"
        }
        return "{\"UserKeyMapping\":[" + items.joined(separator: ",") + "]}"
    }

    /// `existing` with this app's Hyper mapping added (replacing any earlier one for the same key).
    public static func adding(_ source: HyperSource, to existing: [Pair]) -> [Pair] {
        removingHyper(from: existing) + [Pair(source: source.hidUsage, destination: f18Usage)]
    }

    /// `existing` without any mapping that sends a key to F18.
    public static func removingHyper(from existing: [Pair]) -> [Pair] {
        existing.filter { $0.destination != f18Usage }
    }
}

/// Decides what to do with each key event while Hyper is in use. Pure, so the timing rules are tested.
public struct HyperKeyMachine: Sendable {
    public enum Output: Equatable, Sendable {
        /// The event is the Hyper key itself: consume it.
        case swallow
        /// A key pressed while Hyper is held: let it through with ⌃⌥⇧⌘ added.
        case addHyper
        /// Not involved.
        case passThrough
        /// Hyper was released quickly without another key: do the tap action.
        case tap
    }

    public let triggerKeyCode: Int64
    /// A press shorter than this, with no other key, counts as a tap.
    public let tapThreshold: TimeInterval
    public private(set) var isHeld = false
    private var usedAsModifier = false
    private var pressedAt: TimeInterval = 0

    public init(triggerKeyCode: Int64 = HIDKeyMapping.f18KeyCode, tapThreshold: TimeInterval = 0.3) {
        self.triggerKeyCode = triggerKeyCode
        self.tapThreshold = tapThreshold
    }

    public mutating func handle(keyCode: Int64, isDown: Bool, time: TimeInterval) -> Output {
        if keyCode == triggerKeyCode {
            if isDown {
                // Auto-repeat sends more key-downs while held; ignore them.
                if !isHeld {
                    isHeld = true
                    usedAsModifier = false
                    pressedAt = time
                }
                return .swallow
            }
            let wasHeld = isHeld
            isHeld = false
            if wasHeld, !usedAsModifier, time - pressedAt <= tapThreshold { return .tap }
            return .swallow
        }
        guard isHeld else { return .passThrough }
        if isDown { usedAsModifier = true }
        return .addHyper
    }

    /// Clears a held state that has lasted implausibly long (its key-up was lost). Returns whether it did.
    public mutating func expireIfStale(now: TimeInterval, limit: TimeInterval = 20) -> Bool {
        guard isHeld, now - pressedAt > limit else { return false }
        reset()
        return true
    }

    /// Forgets any held state (for example when the tap is switched off).
    public mutating func reset() {
        isHeld = false
        usedAsModifier = false
    }
}
