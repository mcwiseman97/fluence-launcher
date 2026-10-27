import Foundation
import SwiftUI

/// An sRGB colour with the maths the CSS tools need: formats, WCAG contrast, OKLCH, harmonies and shade scales.
struct WDColor: Equatable, Hashable, Codable, Sendable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double = 1

    static let named: [String: UInt32] = [
        "black": 0x000000, "white": 0xFFFFFF, "red": 0xFF0000, "green": 0x008000, "blue": 0x0000FF, "yellow": 0xFFFF00,
        "orange": 0xFFA500, "purple": 0x800080, "pink": 0xFFC0CB, "gray": 0x808080, "grey": 0x808080, "silver": 0xC0C0C0,
        "navy": 0x000080, "teal": 0x008080, "maroon": 0x800000, "lime": 0x00FF00, "aqua": 0x00FFFF, "cyan": 0x00FFFF,
        "magenta": 0xFF00FF, "fuchsia": 0xFF00FF, "olive": 0x808000, "rebeccapurple": 0x663399, "tomato": 0xFF6347,
        "coral": 0xFF7F50, "gold": 0xFFD700, "crimson": 0xDC143C, "indigo": 0x4B0082, "violet": 0xEE82EE,
        "salmon": 0xFA8072, "skyblue": 0x87CEEB, "tan": 0xD2B48C, "brown": 0xA52A2A, "whitesmoke": 0xF5F5F5,
        "aliceblue": 0xF0F8FF,
        "antiquewhite": 0xFAEBD7,
        "aquamarine": 0x7FFFD4,
        "azure": 0xF0FFFF,
        "beige": 0xF5F5DC,
        "bisque": 0xFFE4C4,
        "blanchedalmond": 0xFFEBCD,
        "blueviolet": 0x8A2BE2,
        "burlywood": 0xDEB887,
        "cadetblue": 0x5F9EA0,
        "chartreuse": 0x7FFF00,
        "chocolate": 0xD2691E,
        "cornflowerblue": 0x6495ED,
        "cornsilk": 0xFFF8DC,
        "darkblue": 0x00008B,
        "darkcyan": 0x008B8B,
        "darkgoldenrod": 0xB8860B,
        "darkgray": 0xA9A9A9,
        "darkgreen": 0x006400,
        "darkgrey": 0xA9A9A9,
        "darkkhaki": 0xBDB76B,
        "darkmagenta": 0x8B008B,
        "darkolivegreen": 0x556B2F,
        "darkorange": 0xFF8C00,
        "darkorchid": 0x9932CC,
        "darkred": 0x8B0000,
        "darksalmon": 0xE9967A,
        "darkseagreen": 0x8FBC8F,
        "darkslateblue": 0x483D8B,
        "darkslategray": 0x2F4F4F,
        "darkturquoise": 0x00CED1,
        "darkviolet": 0x9400D3,
        "deeppink": 0xFF1493,
        "deepskyblue": 0x00BFFF,
        "dimgray": 0x696969,
        "dodgerblue": 0x1E90FF,
        "firebrick": 0xB22222,
        "floralwhite": 0xFFFAF0,
        "forestgreen": 0x228B22,
        "gainsboro": 0xDCDCDC,
        "ghostwhite": 0xF8F8FF,
        "goldenrod": 0xDAA520,
        "greenyellow": 0xADFF2F,
        "honeydew": 0xF0FFF0,
        "hotpink": 0xFF69B4,
        "indianred": 0xCD5C5C,
        "ivory": 0xFFFFF0,
        "khaki": 0xF0E68C,
        "lavender": 0xE6E6FA,
        "lavenderblush": 0xFFF0F5,
        "lawngreen": 0x7CFC00,
        "lemonchiffon": 0xFFFACD,
        "lightblue": 0xADD8E6,
        "lightcoral": 0xF08080,
        "lightcyan": 0xE0FFFF,
        "lightgoldenrodyellow": 0xFAFAD2,
        "lightgray": 0xD3D3D3,
        "lightgreen": 0x90EE90,
        "lightpink": 0xFFB6C1,
        "lightsalmon": 0xFFA07A,
        "lightseagreen": 0x20B2AA,
        "lightskyblue": 0x87CEFA,
        "lightslategray": 0x778899,
        "lightsteelblue": 0xB0C4DE,
        "lightyellow": 0xFFFFE0,
        "limegreen": 0x32CD32,
        "linen": 0xFAF0E6,
        "mediumaquamarine": 0x66CDAA,
        "mediumblue": 0x0000CD,
        "mediumorchid": 0xBA55D3,
        "mediumpurple": 0x9370DB,
        "mediumseagreen": 0x3CB371,
        "mediumslateblue": 0x7B68EE,
        "mediumspringgreen": 0x00FA9A,
        "mediumturquoise": 0x48D1CC,
        "mediumvioletred": 0xC71585,
        "midnightblue": 0x191970,
        "mintcream": 0xF5FFFA,
        "mistyrose": 0xFFE4E1,
        "moccasin": 0xFFE4B5,
        "navajowhite": 0xFFDEAD,
        "oldlace": 0xFDF5E6,
        "olivedrab": 0x6B8E23,
        "orangered": 0xFF4500,
        "orchid": 0xDA70D6,
        "palegoldenrod": 0xEEE8AA,
        "palegreen": 0x98FB98,
        "paleturquoise": 0xAFEEEE,
        "palevioletred": 0xDB7093,
        "papayawhip": 0xFFEFD5,
        "peachpuff": 0xFFDAB9,
        "peru": 0xCD853F,
        "plum": 0xDDA0DD,
        "powderblue": 0xB0E0E6,
        "rosybrown": 0xBC8F8F,
        "royalblue": 0x4169E1,
        "saddlebrown": 0x8B4513,
        "sandybrown": 0xF4A460,
        "seagreen": 0x2E8B57,
        "seashell": 0xFFF5EE,
        "sienna": 0xA0522D,
        "slateblue": 0x6A5ACD,
        "slategray": 0x708090,
        "snow": 0xFFFAFA,
        "springgreen": 0x00FF7F,
        "steelblue": 0x4682B4,
        "thistle": 0xD8BFD8,
        "turquoise": 0x40E0D0,
        "wheat": 0xF5DEB3,
        "yellowgreen": 0x9ACD32,
    ]

    init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    init(hex6: UInt32) {
        self.init(r: Double((hex6 >> 16) & 0xFF) / 255, g: Double((hex6 >> 8) & 0xFF) / 255, b: Double(hex6 & 0xFF) / 255)
    }

    /// Reads #rgb, #rgba, #rrggbb, #rrggbbaa, rgb(), hsl() and a few colour names.
    init?(css input: String) {
        let s = input.wdTrimmed.lowercased()
        if let n = Self.named[s] { self.init(hex6: n); return }
        if s.hasPrefix("#") {
            var h = String(s.dropFirst())
            guard h.allSatisfy(\.isHexDigit) else { return nil }
            if h.count == 3 || h.count == 4 { h = h.map { "\($0)\($0)" }.joined() }
            guard h.count == 6 || h.count == 8, let v = UInt64(h, radix: 16) else { return nil }
            if h.count == 6 { self.init(hex6: UInt32(v)) }
            else { self.init(r: Double((v >> 24) & 0xFF) / 255, g: Double((v >> 16) & 0xFF) / 255, b: Double((v >> 8) & 0xFF) / 255, a: Double(v & 0xFF) / 255) }
            return
        }
        if s.hasPrefix("rgb") || s.hasPrefix("hsl") {
            let nums = s.components(separatedBy: CharacterSet(charactersIn: "0123456789.-").inverted).filter { !$0.isEmpty }.compactMap(Double.init)
            guard nums.count >= 3 else { return nil }
            let alpha = nums.count > 3 ? min(max(nums[3], 0), 1) : 1
            if s.hasPrefix("rgb") { self.init(r: min(max(nums[0], 0), 255) / 255, g: min(max(nums[1], 0), 255) / 255, b: min(max(nums[2], 0), 255) / 255, a: alpha) }
            else { self.init(h: nums[0], s: nums[1] / 100, l: nums[2] / 100, a: alpha) }
            return
        }
        return nil
    }

    init(h: Double, s: Double, l: Double, a: Double = 1) {
        let hh = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let c = (1 - abs(2 * l - 1)) * s
        let x = c * (1 - abs((hh / 60).truncatingRemainder(dividingBy: 2) - 1))
        let m = l - c / 2
        let (r1, g1, b1): (Double, Double, Double)
        switch hh {
        case ..<60: (r1, g1, b1) = (c, x, 0)
        case ..<120: (r1, g1, b1) = (x, c, 0)
        case ..<180: (r1, g1, b1) = (0, c, x)
        case ..<240: (r1, g1, b1) = (0, x, c)
        case ..<300: (r1, g1, b1) = (x, 0, c)
        default: (r1, g1, b1) = (c, 0, x)
        }
        self.init(r: r1 + m, g: g1 + m, b: b1 + m, a: a)
    }

    // MARK: Output

    private func byte(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
    var hex: String {
        let base = String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
        return a < 0.999 ? base + String(format: "%02X", byte(a)) : base
    }
    var rgbString: String {
        a < 0.999 ? "rgb(\(byte(r)) \(byte(g)) \(byte(b)) / \(Self.trim(a * 100))%)" : "rgb(\(byte(r)) \(byte(g)) \(byte(b)))"
    }
    var hslString: String {
        let c = hsl
        let base = "\(Self.trim(c.h)) \(Self.trim(c.s * 100))% \(Self.trim(c.l * 100))%"
        return a < 0.999 ? "hsl(\(base) / \(Self.trim(a * 100))%)" : "hsl(\(base))"
    }
    var oklchString: String {
        let c = oklch
        let base = "\(Self.trim(c.l * 100, 1))% \(Self.trim(c.c, 3)) \(Self.trim(c.h, 1))"
        return a < 0.999 ? "oklch(\(base) / \(Self.trim(a * 100))%)" : "oklch(\(base))"
    }
    var swiftUI: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }

    static func trim(_ v: Double, _ places: Int = 0) -> String {
        let f = pow(10.0, Double(places))
        let rounded = (v * f).rounded() / f
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }

    // MARK: Spaces

    var hsl: (h: Double, s: Double, l: Double) {
        let mx = max(r, g, b), mn = min(r, g, b), l = (mx + mn) / 2, d = mx - mn
        guard d > 0 else { return (0, 0, l) }
        let s = d / (1 - abs(2 * l - 1))
        var h: Double
        switch mx {
        case r: h = ((g - b) / d).truncatingRemainder(dividingBy: 6)
        case g: h = (b - r) / d + 2
        default: h = (r - g) / d + 4
        }
        h *= 60
        if h < 0 { h += 360 }
        return (h, s, l)
    }

    private static func toLinear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    private static func fromLinear(_ v: Double) -> Double { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }

    var luminance: Double { 0.2126 * Self.toLinear(r) + 0.7152 * Self.toLinear(g) + 0.0722 * Self.toLinear(b) }

    func contrast(with other: WDColor) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    var oklab: (l: Double, a: Double, b: Double) {
        let lr = Self.toLinear(r), lg = Self.toLinear(g), lb = Self.toLinear(b)
        let l = cbrt(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb)
        let m = cbrt(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb)
        let s = cbrt(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    var oklch: (l: Double, c: Double, h: Double) {
        let lab = oklab
        var h = atan2(lab.b, lab.a) * 180 / .pi
        if h < 0 { h += 360 }
        return (lab.l, hypot(lab.a, lab.b), h)
    }

    /// Builds a colour from OKLCH, lowering chroma until it fits in sRGB.
    init(l: Double, c: Double, h: Double, a: Double = 1) {
        var chroma = c
        var result = WDColor(r: 0, g: 0, b: 0)
        for _ in 0..<40 {
            let hr = h * .pi / 180
            let aa = chroma * cos(hr), bb = chroma * sin(hr)
            let l_ = l + 0.3963377774 * aa + 0.2158037573 * bb
            let m_ = l - 0.1055613458 * aa - 0.0638541728 * bb
            let s_ = l - 0.0894841775 * aa - 1.2914855480 * bb
            let lc = l_ * l_ * l_, mc = m_ * m_ * m_, sc = s_ * s_ * s_
            let lr = 4.0767416621 * lc - 3.3077115913 * mc + 0.2309699292 * sc
            let lg = -1.2684380046 * lc + 2.6097574011 * mc - 0.3413193965 * sc
            let lb = -0.0041960863 * lc - 0.7034186147 * mc + 1.7076147010 * sc
            let inGamut = [lr, lg, lb].allSatisfy { $0 >= -0.0005 && $0 <= 1.0005 }
            result = WDColor(r: Self.fromLinear(min(max(lr, 0), 1)), g: Self.fromLinear(min(max(lg, 0), 1)), b: Self.fromLinear(min(max(lb, 0), 1)), a: a)
            if inGamut { break }
            chroma *= 0.93
        }
        self = result
    }

    // MARK: Derived colours

    /// The closest colour to `self` (same hue, lightness moved) that reaches `target` contrast against `background`.
    func adjusted(toContrast target: Double, against background: WDColor) -> WDColor? {
        if contrast(with: background) >= target { return self }
        let lch = oklch
        for direction in [background.luminance > 0.5 ? -1.0 : 1.0, background.luminance > 0.5 ? 1.0 : -1.0] {
            var l = lch.l
            while l >= 0 && l <= 1 {
                l += direction * 0.01
                let candidate = WDColor(l: min(max(l, 0), 1), c: lch.c, h: lch.h, a: a)
                if candidate.contrast(with: background) >= target { return candidate }
            }
        }
        return nil
    }

    static let shadeNames = [50, 100, 200, 300, 400, 500, 600, 700, 800, 900, 950]

    /// An 11-step scale from light to dark that keeps the hue, with chroma easing off at the ends.
    func shades() -> [(name: Int, color: WDColor)] {
        let lch = oklch
        let ladder: [Double] = [0.975, 0.94, 0.88, 0.80, 0.71, 0.62, 0.53, 0.44, 0.36, 0.29, 0.22]
        let chromaScale: [Double] = [0.12, 0.25, 0.45, 0.68, 0.88, 1.0, 0.95, 0.82, 0.68, 0.55, 0.42]
        let peak = max(lch.c, 0.04)
        return zip(Self.shadeNames, zip(ladder, chromaScale)).map { name, pair in
            (name, WDColor(l: pair.0, c: peak * pair.1, h: lch.h))
        }
    }

    func harmony(_ offsets: [Double]) -> [WDColor] {
        let c = hsl
        return offsets.map { WDColor(h: c.h + $0, s: c.s, l: c.l) }
    }
}
