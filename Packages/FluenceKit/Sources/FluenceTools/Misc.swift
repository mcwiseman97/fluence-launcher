import CoreGraphics
import Foundation

// MARK: Colors

public enum ColorFormats {
    public static func hex(r: Double, g: Double, b: Double) -> String {
        String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }

    public static func rgb(r: Double, g: Double, b: Double) -> String {
        "rgb(\(byte(r)), \(byte(g)), \(byte(b)))"
    }

    public static func hsl(r: Double, g: Double, b: Double) -> String {
        let maxC = max(r, g, b), minC = min(r, g, b), l = (maxC + minC) / 2
        var h = 0.0, s = 0.0
        if maxC != minC {
            let d = maxC - minC
            s = l > 0.5 ? d / (2 - maxC - minC) : d / (maxC + minC)
            switch maxC {
            case r: h = (g - b) / d + (g < b ? 6 : 0)
            case g: h = (b - r) / d + 2
            default: h = (r - g) / d + 4
            }
            h *= 60
        }
        return "hsl(\(Int(h.rounded())), \(Int((s * 100).rounded()))%, \(Int((l * 100).rounded()))%)"
    }

    public static func parseHex(_ text: String) -> (r: Double, g: Double, b: Double)? {
        var s = text.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return (Double((v >> 16) & 255) / 255, Double((v >> 8) & 255) / 255, Double(v & 255) / 255)
    }

    private static func byte(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }

    /// Hue in degrees (0..<360), saturation and lightness in 0...1.
    public static func toHSL(r: Double, g: Double, b: Double) -> (h: Double, s: Double, l: Double) {
        let maxC = max(r, g, b), minC = min(r, g, b), l = (maxC + minC) / 2
        guard maxC != minC else { return (0, 0, l) }
        let d = maxC - minC
        let s = l > 0.5 ? d / (2 - maxC - minC) : d / (maxC + minC)
        var h: Double
        switch maxC {
        case r: h = (g - b) / d + (g < b ? 6 : 0)
        case g: h = (b - r) / d + 2
        default: h = (r - g) / d + 4
        }
        h *= 60
        return (h, s, l)
    }

    public static func fromHSL(h: Double, s: Double, l: Double) -> (r: Double, g: Double, b: Double) {
        let hue = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 360
        guard s > 0 else { return (l, l, l) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s, p = 2 * l - q
        func channel(_ t0: Double) -> Double {
            var t = t0
            if t < 0 { t += 1 }; if t > 1 { t -= 1 }
            if t < 1.0 / 6 { return p + (q - p) * 6 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
            return p
        }
        return (channel(hue + 1.0 / 3), channel(hue), channel(hue - 1.0 / 3))
    }
}

/// Color harmonies built by rotating a color's hue around the wheel.
public enum ColorPalettes {
    public struct Palette: Equatable, Sendable {
        public var name: String
        public var detail: String
        public var hexes: [String]
    }

    public static func palettes(forHex hex: String) -> [Palette]? {
        guard let c = ColorFormats.parseHex(hex) else { return nil }
        let hsl = ColorFormats.toHSL(r: c.r, g: c.g, b: c.b)
        func rotated(_ degrees: Double) -> String {
            let rgb = ColorFormats.fromHSL(h: hsl.h + degrees, s: hsl.s, l: hsl.l)
            return ColorFormats.hex(r: rgb.r, g: rgb.g, b: rgb.b)
        }
        let base = ColorFormats.hex(r: c.r, g: c.g, b: c.b)
        return [
            Palette(name: "Analogous", detail: "Neighbors on the wheel, ±30°", hexes: [rotated(-30), base, rotated(30)]),
            Palette(name: "Complementary", detail: "Opposite on the wheel, 180°", hexes: [base, rotated(180)]),
            Palette(name: "Triadic", detail: "Three evenly spaced, 120°", hexes: [base, rotated(120), rotated(240)]),
            Palette(name: "Compound", detail: "Split-complementary, 150° and 210°", hexes: [base, rotated(150), rotated(210)]),
        ]
    }
}

// MARK: Window layouts

public enum WindowLayout: String, CaseIterable, Identifiable, Sendable {
    case leftHalf = "Left Half", rightHalf = "Right Half", topHalf = "Top Half", bottomHalf = "Bottom Half"
    case maximize = "Maximize", center = "Center"
    case leftThird = "Left Third", centerThird = "Center Third", rightThird = "Right Third"
    case leftTwoThirds = "Left Two Thirds", rightTwoThirds = "Right Two Thirds"
    case almostMaximize = "Almost Maximize"
    case topLeft = "Top Left", topRight = "Top Right", bottomLeft = "Bottom Left", bottomRight = "Bottom Right"

    public var id: String { rawValue }

    public var symbol: String {
        switch self {
        case .leftHalf: "rectangle.lefthalf.filled"
        case .rightHalf: "rectangle.righthalf.filled"
        case .topHalf: "rectangle.tophalf.filled"
        case .bottomHalf: "rectangle.bottomhalf.filled"
        case .maximize: "rectangle.fill"
        case .center: "rectangle.center.inset.filled"
        case .leftThird: "rectangle.leadingthird.inset.filled"
        case .centerThird: "rectangle.center.inset.filled"
        case .rightThird: "rectangle.trailingthird.inset.filled"
        case .leftTwoThirds: "rectangle.leadingthird.inset.filled"
        case .rightTwoThirds: "rectangle.trailingthird.inset.filled"
        case .almostMaximize: "rectangle.inset.filled"
        case .topLeft: "rectangle.inset.topleading.filled"
        case .topRight: "rectangle.inset.toptrailing.filled"
        case .bottomLeft: "rectangle.inset.bottomleading.filled"
        case .bottomRight: "rectangle.inset.bottomtrailing.filled"
        }
    }

    /// The target frame inside `area`, with a top-left origin (as Accessibility uses).
    /// `current` is the window's present size, used only by `.center`.
    public func frame(in area: CGRect, current: CGSize = CGSize(width: 900, height: 600)) -> CGRect {
        let x = area.minX, y = area.minY, w = area.width, h = area.height
        switch self {
        case .leftHalf: return CGRect(x: x, y: y, width: w / 2, height: h)
        case .rightHalf: return CGRect(x: x + w / 2, y: y, width: w / 2, height: h)
        case .topHalf: return CGRect(x: x, y: y, width: w, height: h / 2)
        case .bottomHalf: return CGRect(x: x, y: y + h / 2, width: w, height: h / 2)
        case .maximize: return area
        case .center:
            let cw = min(current.width, w), ch = min(current.height, h)
            return CGRect(x: x + (w - cw) / 2, y: y + (h - ch) / 2, width: cw, height: ch)
        case .leftThird: return CGRect(x: x, y: y, width: w / 3, height: h)
        case .centerThird: return CGRect(x: x + w / 3, y: y, width: w / 3, height: h)
        case .rightThird: return CGRect(x: x + 2 * w / 3, y: y, width: w / 3, height: h)
        case .leftTwoThirds: return CGRect(x: x, y: y, width: 2 * w / 3, height: h)
        case .rightTwoThirds: return CGRect(x: x + w / 3, y: y, width: 2 * w / 3, height: h)
        case .almostMaximize: return CGRect(x: x + w * 0.05, y: y + h * 0.05, width: w * 0.9, height: h * 0.9)
        case .topLeft: return CGRect(x: x, y: y, width: w / 2, height: h / 2)
        case .topRight: return CGRect(x: x + w / 2, y: y, width: w / 2, height: h / 2)
        case .bottomLeft: return CGRect(x: x, y: y + h / 2, width: w / 2, height: h / 2)
        case .bottomRight: return CGRect(x: x + w / 2, y: y + h / 2, width: w / 2, height: h / 2)
        }
    }
}

// MARK: Durations and processes

public enum DurationParser {
    /// "25", "25m", "90s", "1h30m", "1:30" (m:ss), "pomodoro" -> seconds.
    public static func seconds(from text: String) -> TimeInterval? {
        let t = text.lowercased().trimmingCharacters(in: .whitespaces)
        if t == "pomodoro" { return 25 * 60 }
        if t.contains(":") {
            let parts = t.split(separator: ":").compactMap { Double($0) }
            guard parts.count == 2 || parts.count == 3 else { return nil }
            return parts.reduce(0) { $0 * 60 + $1 }
        }
        if let n = Double(t) { return n > 0 ? n * 60 : nil }   // bare numbers are minutes
        guard t.range(of: #"^(\d+(\.\d+)?\s*[hms]\s*)+$"#, options: .regularExpression) != nil else { return nil }
        var total = 0.0
        for m in t.matches(of: try! Regex(#"(\d+(?:\.\d+)?)\s*([hms])"#)) {
            let n = Double(m.output[1].substring ?? "") ?? 0
            switch m.output[2].substring ?? "" { case "h": total += n * 3600; case "m": total += n * 60; default: total += n }
        }
        return total > 0 ? total : nil
    }

    public static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.up)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }
}

public struct ProcessInfoRow: Identifiable, Equatable, Sendable {
    public var pid: Int32
    public var cpu: Double
    public var rssKB: Int
    public var command: String
    public var id: Int32 { pid }
    public var name: String { (command as NSString).lastPathComponent }
    public var memory: String { ByteCountFormatter.string(fromByteCount: Int64(rssKB) * 1024, countStyle: .memory) }
}

public enum ProcessParser {
    /// Parses `ps -axo pid=,pcpu=,rss=,comm=` output.
    public static func parse(_ output: String) -> [ProcessInfoRow] {
        output.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count == 4, let pid = Int32(parts[0]), let cpu = Double(parts[1]), let rss = Int(parts[2]) else { return nil }
            return ProcessInfoRow(pid: pid, cpu: cpu, rssKB: rss, command: String(parts[3]))
        }
    }
}

// MARK: Emoji and symbols

public struct EmojiItem: Identifiable, Hashable, Sendable {
    public let character: String
    public let name: String
    public var id: String { character }
}

public enum EmojiCatalog {
    /// Emoji built from the Unicode database the system already has, so there is no list to maintain.
    public static let emoji: [EmojiItem] = {
        var items: [EmojiItem] = []
        // Faces and people first, as in the system's own picker, then nature, food, places, objects and signs.
        let ordered = Array(0x1F600...0x1F64F) + Array(0x1F900...0x1F9FF) + Array(0x1F300...0x1F5FF)
            + Array(0x1F650...0x1F8FF) + Array(0x1FA00...0x1FAFF)
        for value in ordered + Array(0x2600...0x27BF) + [0x2B50, 0x2B55, 0x2705, 0x274C, 0x2764] {
            guard let scalar = Unicode.Scalar(UInt32(value)), scalar.properties.isEmojiPresentation || [0x2764, 0x2705, 0x274C].contains(value),
                  let name = scalar.properties.name else { continue }
            items.append(EmojiItem(character: String(scalar) + (scalar.properties.isEmojiPresentation ? "" : "\u{FE0F}"), name: name.lowercased()))
        }
        return items
    }()

    public static let symbols: [EmojiItem] = [
        ("→", "right arrow"), ("←", "left arrow"), ("↑", "up arrow"), ("↓", "down arrow"), ("↔", "left right arrow"), ("⇒", "double right arrow"),
        ("⌘", "command"), ("⌥", "option"), ("⌃", "control"), ("⇧", "shift"), ("⏎", "return"), ("⌫", "delete backspace"), ("⎋", "escape"),
        ("±", "plus minus"), ("×", "multiplication times"), ("÷", "division"), ("≠", "not equal"), ("≈", "approximately"), ("≤", "less or equal"), ("≥", "greater or equal"),
        ("∞", "infinity"), ("√", "square root"), ("π", "pi"), ("°", "degree"), ("µ", "micro"), ("Ω", "ohm omega"), ("∑", "sum"), ("∆", "delta"),
        ("©", "copyright"), ("®", "registered"), ("™", "trademark"), ("§", "section"), ("¶", "paragraph"), ("†", "dagger"), ("•", "bullet"), ("…", "ellipsis"),
        ("—", "em dash"), ("–", "en dash"), ("“", "left double quote"), ("”", "right double quote"), ("‘", "left single quote"), ("’", "right single quote"),
        ("€", "euro currency"), ("£", "pound currency"), ("¥", "yen currency"), ("¢", "cent currency"), ("₹", "rupee currency"), ("₿", "bitcoin currency"),
        ("✓", "check mark"), ("✗", "ballot x cross"), ("★", "black star"), ("☆", "white star"), ("♥", "heart suit"), ("♠", "spade suit"), ("☀", "sun"), ("☁", "cloud"),
    ].map { EmojiItem(character: $0.0, name: $0.1) }

    public static func search(_ query: String, in items: [EmojiItem], limit: Int = 200) -> [EmojiItem] {
        let tokens = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return Array(items.prefix(limit)) }
        return Array(items.filter { item in tokens.allSatisfy { item.name.contains($0) } }.prefix(limit))
    }
}
