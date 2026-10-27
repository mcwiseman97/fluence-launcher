import Foundation

/// A color in sRGB, each channel 0...1. Everything the clipboard understands as a color is read into this and written
/// back out in whichever format the user picks.
public struct ColorValue: Equatable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double
    public var a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = r.clamped; self.g = g.clamped; self.b = b.clamped; self.a = a.clamped
    }

    public init(red255 r: Int, green g: Int, blue b: Int, alpha255 a: Int = 255) {
        self.init(r: Double(r) / 255, g: Double(g) / 255, b: Double(b) / 255, a: Double(a) / 255)
    }

    var r255: Int { Int((r * 255).rounded()) }
    var g255: Int { Int((g * 255).rounded()) }
    var b255: Int { Int((b * 255).rounded()) }
    var a255: Int { Int((a * 255).rounded()) }
    var isOpaque: Bool { a255 == 255 }

    /// "#RRGGBBAA" with the alpha left off when opaque, used to store and show a swatch's value.
    public var storageHex: String { ColorFormat.hex.string(for: self) }
}

private extension Double {
    var clamped: Double { Swift.min(Swift.max(isFinite ? self : 0, 0), 1) }
}

// MARK: - Color spaces

enum ColorMath {
    static func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    static func gamma(_ c: Double) -> Double { c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055 }

    // HSL / HSB / HWB (hue in degrees, the rest 0...1)
    static func hsl(_ c: ColorValue) -> (h: Double, s: Double, l: Double) {
        let mx = max(c.r, c.g, c.b), mn = min(c.r, c.g, c.b), d = mx - mn
        let l = (mx + mn) / 2
        guard d > 0 else { return (0, 0, l) }
        let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
        return (hue(c, max: mx, delta: d), s, l)
    }

    static func hsb(_ c: ColorValue) -> (h: Double, s: Double, b: Double) {
        let mx = max(c.r, c.g, c.b), mn = min(c.r, c.g, c.b), d = mx - mn
        guard d > 0 else { return (0, 0, mx) }
        return (hue(c, max: mx, delta: d), d / mx, mx)
    }

    static func hwb(_ c: ColorValue) -> (h: Double, w: Double, b: Double) {
        let h = hsb(c)
        return (h.h, min(c.r, c.g, c.b), 1 - max(c.r, c.g, c.b))
    }

    private static func hue(_ c: ColorValue, max mx: Double, delta d: Double) -> Double {
        var h: Double
        if mx == c.r { h = ((c.g - c.b) / d).truncatingRemainder(dividingBy: 6) }
        else if mx == c.g { h = (c.b - c.r) / d + 2 }
        else { h = (c.r - c.g) / d + 4 }
        h *= 60
        return h < 0 ? h + 360 : h
    }

    static func fromHSL(h: Double, s: Double, l: Double, a: Double) -> ColorValue {
        let s = s.clampedUnit, l = l.clampedUnit
        let c = (1 - abs(2 * l - 1)) * s
        return fromHue(h, chroma: c, m: l - c / 2, a: a)
    }

    static func fromHSB(h: Double, s: Double, b: Double, a: Double) -> ColorValue {
        let s = s.clampedUnit, b = b.clampedUnit
        let c = b * s
        return fromHue(h, chroma: c, m: b - c, a: a)
    }

    static func fromHWB(h: Double, w: Double, b: Double, a: Double) -> ColorValue {
        var w = w.clampedUnit, bl = b.clampedUnit
        if w + bl >= 1 { let gray = w / (w + bl); return ColorValue(r: gray, g: gray, b: gray, a: a) }
        w = w.clampedUnit; bl = bl.clampedUnit
        let base = fromHSB(h: h, s: 1, b: 1, a: a)
        let k = 1 - w - bl
        return ColorValue(r: base.r * k + w, g: base.g * k + w, b: base.b * k + w, a: a)
    }

    private static func fromHue(_ hue: Double, chroma c: Double, m: Double, a: Double) -> ColorValue {
        var h = hue.truncatingRemainder(dividingBy: 360)
        if h < 0 { h += 360 }
        let x = c * (1 - abs((h / 60).truncatingRemainder(dividingBy: 2) - 1))
        let (r, g, b): (Double, Double, Double)
        switch h {
        case ..<60: (r, g, b) = (c, x, 0)
        case ..<120: (r, g, b) = (x, c, 0)
        case ..<180: (r, g, b) = (0, c, x)
        case ..<240: (r, g, b) = (0, x, c)
        case ..<300: (r, g, b) = (x, 0, c)
        default: (r, g, b) = (c, 0, x)
        }
        return ColorValue(r: r + m, g: g + m, b: b + m, a: a)
    }

    // CMYK (naive, as design tools and CSS drafts convert it)
    static func cmyk(_ c: ColorValue) -> (c: Double, m: Double, y: Double, k: Double) {
        let k = 1 - max(c.r, c.g, c.b)
        guard k < 1 else { return (0, 0, 0, 1) }
        return ((1 - c.r - k) / (1 - k), (1 - c.g - k) / (1 - k), (1 - c.b - k) / (1 - k), k)
    }

    static func fromCMYK(c: Double, m: Double, y: Double, k: Double, a: Double) -> ColorValue {
        let c = c.clampedUnit, m = m.clampedUnit, y = y.clampedUnit, k = k.clampedUnit
        return ColorValue(r: (1 - c) * (1 - k), g: (1 - m) * (1 - k), b: (1 - y) * (1 - k), a: a)
    }

    // CIE Lab / LCH, D50 white, as CSS defines them.
    private static let d50 = (x: 0.96422, y: 1.0, z: 0.82521)
    private static let eps = 216.0 / 24389, kappa = 24389.0 / 27

    static func lab(_ c: ColorValue) -> (l: Double, a: Double, b: Double) {
        let lr = linear(c.r), lg = linear(c.g), lb = linear(c.b)
        let x = (0.4360747 * lr + 0.3850649 * lg + 0.1430804 * lb) / d50.x
        let y = (0.2225045 * lr + 0.7168786 * lg + 0.0606169 * lb) / d50.y
        let z = (0.0139322 * lr + 0.0971045 * lg + 0.7141733 * lb) / d50.z
        func f(_ t: Double) -> Double { t > eps ? cbrt(t) : (kappa * t + 16) / 116 }
        let fx = f(x), fy = f(y), fz = f(z)
        return (116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))
    }

    static func fromLab(l: Double, a: Double, b: Double, alpha: Double) -> ColorValue {
        let fy = (l + 16) / 116, fx = a / 500 + fy, fz = fy - b / 200
        func inv(_ t: Double) -> Double { pow(t, 3) > eps ? pow(t, 3) : (116 * t - 16) / kappa }
        let x = inv(fx) * d50.x
        let y = (l > kappa * eps ? pow(fy, 3) : l / kappa) * d50.y
        let z = inv(fz) * d50.z
        let lr = 3.1338561 * x - 1.6168667 * y - 0.4906146 * z
        let lg = -0.9787684 * x + 1.9161415 * y + 0.0334540 * z
        let lb = 0.0719453 * x - 0.2289914 * y + 1.4052427 * z
        return ColorValue(r: gamma(lr), g: gamma(lg), b: gamma(lb), a: alpha)
    }

    static func lch(_ c: ColorValue) -> (l: Double, c: Double, h: Double) {
        let v = lab(c)
        let chroma = (v.a * v.a + v.b * v.b).squareRoot()
        var h = atan2(v.b, v.a) * 180 / .pi
        if h < 0 { h += 360 }
        return (v.l, chroma, chroma < 0.0015 ? 0 : h)
    }

    static func fromLCH(l: Double, c: Double, h: Double, alpha: Double) -> ColorValue {
        fromLab(l: l, a: c * cos(h * .pi / 180), b: c * sin(h * .pi / 180), alpha: alpha)
    }

    // Oklab / Oklch
    static func oklab(_ c: ColorValue) -> (l: Double, a: Double, b: Double) {
        let r = linear(c.r), g = linear(c.g), b = linear(c.b)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    static func fromOklab(l: Double, a: Double, b: Double, alpha: Double) -> ColorValue {
        let l_ = l + 0.3963377774 * a + 0.2158037573 * b
        let m_ = l - 0.1055613458 * a - 0.0638541728 * b
        let s_ = l - 0.0894841775 * a - 1.2914855480 * b
        let lc = l_ * l_ * l_, mc = m_ * m_ * m_, sc = s_ * s_ * s_
        return ColorValue(r: gamma(4.0767416621 * lc - 3.3077115913 * mc + 0.2309699292 * sc),
                          g: gamma(-1.2684380046 * lc + 2.6097574011 * mc - 0.3413193965 * sc),
                          b: gamma(-0.0041960863 * lc - 0.7034186147 * mc + 1.7076147010 * sc), a: alpha)
    }

    static func oklch(_ c: ColorValue) -> (l: Double, c: Double, h: Double) {
        let v = oklab(c)
        let chroma = (v.a * v.a + v.b * v.b).squareRoot()
        var h = atan2(v.b, v.a) * 180 / .pi
        if h < 0 { h += 360 }
        return (v.l, chroma, chroma < 0.0001 ? 0 : h)
    }

    static func fromOklch(l: Double, c: Double, h: Double, alpha: Double) -> ColorValue {
        fromOklab(l: l, a: c * cos(h * .pi / 180), b: c * sin(h * .pi / 180), alpha: alpha)
    }

    // Display P3
    static func displayP3(_ c: ColorValue) -> (r: Double, g: Double, b: Double) {
        let r = linear(c.r), g = linear(c.g), b = linear(c.b)
        let x = 0.4124564 * r + 0.3575761 * g + 0.1804375 * b
        let y = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b
        let z = 0.0193339 * r + 0.1191920 * g + 0.9503041 * b
        return (gamma(2.4934969 * x - 0.9313836 * y - 0.4027108 * z),
                gamma(-0.8294890 * x + 1.7626641 * y + 0.0236247 * z),
                gamma(0.0358458 * x - 0.0761724 * y + 0.9568845 * z))
    }

    static func fromDisplayP3(r: Double, g: Double, b: Double, a: Double) -> ColorValue {
        let lr = linear(r), lg = linear(g), lb = linear(b)
        let x = 0.4865709486 * lr + 0.2656676932 * lg + 0.1982172852 * lb
        let y = 0.2289745641 * lr + 0.6917385218 * lg + 0.0792869141 * lb
        let z = 0.0451133819 * lg + 1.0439443689 * lb
        return ColorValue(r: gamma(3.2404542 * x - 1.5371385 * y - 0.4985314 * z),
                          g: gamma(-0.9692660 * x + 1.8760108 * y + 0.0415560 * z),
                          b: gamma(0.0556434 * x - 0.2040259 * y + 1.0572252 * z), a: a)
    }
}

private extension Double {
    var clampedUnit: Double { Swift.min(Swift.max(self, 0), 1) }
}

// MARK: - Output formats

/// Every format a copied color can be pasted back in.
public enum ColorFormat: String, CaseIterable, Identifiable, Sendable {
    case hex, hexLower, hexAlpha, hexShort, hex0x, argbInt
    case rgb, rgba, rgbPercent, rgbSpace
    case hsl, hsla, hwb, hsb
    case lab, lch, oklab, oklch, cmyk, displayP3, floatRGB
    case uiColorRGB, uiColorHSB, nsColor, swiftUI, colorLiteral
    case androidParse, flutter, javaColor
    case tailwind, cssVariable

    public var id: String { rawValue }

    public enum Group: String, CaseIterable, Sendable { case hex = "Hex", css = "CSS", spaces = "Color spaces", code = "Swift & code" }

    public var group: Group {
        switch self {
        case .hex, .hexLower, .hexAlpha, .hexShort, .hex0x, .argbInt: .hex
        case .rgb, .rgba, .rgbPercent, .rgbSpace, .hsl, .hsla, .hwb, .tailwind, .cssVariable: .css
        case .hsb, .lab, .lch, .oklab, .oklch, .cmyk, .displayP3, .floatRGB: .spaces
        default: .code
        }
    }

    public var title: String {
        switch self {
        case .hex: "HEX"
        case .hexLower: "hex (lowercase)"
        case .hexAlpha: "HEX with alpha"
        case .hexShort: "HEX short"
        case .hex0x: "0x hex"
        case .argbInt: "ARGB integer"
        case .rgb: "RGB"
        case .rgba: "RGBA"
        case .rgbPercent: "RGB percent"
        case .rgbSpace: "RGB (space syntax)"
        case .hsl: "HSL"
        case .hsla: "HSLA"
        case .hwb: "HWB"
        case .hsb: "HSB / HSV"
        case .lab: "Lab"
        case .lch: "LCH"
        case .oklab: "Oklab"
        case .oklch: "Oklch"
        case .cmyk: "CMYK"
        case .displayP3: "Display P3"
        case .floatRGB: "Float RGB"
        case .uiColorRGB: "UIColor (RGB)"
        case .uiColorHSB: "UIColor (HSB)"
        case .nsColor: "NSColor"
        case .swiftUI: "SwiftUI Color"
        case .colorLiteral: "Color literal"
        case .androidParse: "Android Color"
        case .flutter: "Flutter Color"
        case .javaColor: "Java Color"
        case .tailwind: "Tailwind"
        case .cssVariable: "CSS variable"
        }
    }

    /// The format as text for `color`.
    public func string(for c: ColorValue) -> String {
        func n(_ v: Double, _ places: Int = 3) -> String { ColorFormat.number(v, places) }
        func p(_ v: Double) -> String { ColorFormat.number(v * 100, 1) + "%" }
        func hex2(_ v: Int) -> String { String(format: "%02X", v) }
        let rgbHex = hex2(c.r255) + hex2(c.g255) + hex2(c.b255)
        let alphaHex = hex2(c.a255)
        let alphaText = n(c.a, 2)
        switch self {
        case .hex: return "#" + rgbHex + (c.isOpaque ? "" : alphaHex)
        case .hexLower: return ("#" + rgbHex + (c.isOpaque ? "" : alphaHex)).lowercased()
        case .hexAlpha: return "#" + rgbHex + alphaHex
        case .hexShort:
            let digits = Array(rgbHex)
            if c.isOpaque, digits[0] == digits[1], digits[2] == digits[3], digits[4] == digits[5] { return "#" + String([digits[0], digits[2], digits[4]]) }
            return "#" + rgbHex + (c.isOpaque ? "" : alphaHex)
        case .hex0x: return "0x" + rgbHex
        case .argbInt: return "0x" + alphaHex + rgbHex
        case .rgb: return "rgb(\(c.r255), \(c.g255), \(c.b255))"
        case .rgba: return "rgba(\(c.r255), \(c.g255), \(c.b255), \(alphaText))"
        case .rgbPercent: return "rgb(\(p(c.r)), \(p(c.g)), \(p(c.b)))"
        case .rgbSpace: return "rgb(\(c.r255) \(c.g255) \(c.b255)" + (c.isOpaque ? ")" : " / \(alphaText))")
        case .hsl:
            let v = ColorMath.hsl(c)
            return "hsl(\(n(v.h, 0)), \(n(v.s * 100, 0))%, \(n(v.l * 100, 0))%)"
        case .hsla:
            let v = ColorMath.hsl(c)
            return "hsla(\(n(v.h, 0)), \(n(v.s * 100, 0))%, \(n(v.l * 100, 0))%, \(alphaText))"
        case .hwb:
            let v = ColorMath.hwb(c)
            return "hwb(\(n(v.h, 0)) \(n(v.w * 100, 0))% \(n(v.b * 100, 0))%" + (c.isOpaque ? ")" : " / \(alphaText))")
        case .hsb:
            let v = ColorMath.hsb(c)
            return "hsb(\(n(v.h, 0)), \(n(v.s * 100, 0))%, \(n(v.b * 100, 0))%)"
        case .lab:
            let v = ColorMath.lab(c)
            return "lab(\(n(v.l, 2))% \(n(v.a, 2)) \(n(v.b, 2))" + (c.isOpaque ? ")" : " / \(alphaText))")
        case .lch:
            let v = ColorMath.lch(c)
            return "lch(\(n(v.l, 2))% \(n(v.c, 2)) \(n(v.h, 2))" + (c.isOpaque ? ")" : " / \(alphaText))")
        case .oklab:
            let v = ColorMath.oklab(c)
            return "oklab(\(n(v.l * 100, 2))% \(n(v.a, 4)) \(n(v.b, 4))" + (c.isOpaque ? ")" : " / \(alphaText))")
        case .oklch:
            let v = ColorMath.oklch(c)
            return "oklch(\(n(v.l * 100, 2))% \(n(v.c, 4)) \(n(v.h, 2))" + (c.isOpaque ? ")" : " / \(alphaText))")
        case .cmyk:
            let v = ColorMath.cmyk(c)
            return "cmyk(\(n(v.c * 100, 0))%, \(n(v.m * 100, 0))%, \(n(v.y * 100, 0))%, \(n(v.k * 100, 0))%)"
        case .displayP3:
            let v = ColorMath.displayP3(c)
            return "color(display-p3 \(n(v.r, 4)) \(n(v.g, 4)) \(n(v.b, 4))" + (c.isOpaque ? ")" : " / \(alphaText))")
        case .floatRGB: return "(\(n(c.r)), \(n(c.g)), \(n(c.b)), \(n(c.a)))"
        case .uiColorRGB: return "UIColor(red: \(n(c.r)), green: \(n(c.g)), blue: \(n(c.b)), alpha: \(n(c.a)))"
        case .uiColorHSB:
            let v = ColorMath.hsb(c)
            return "UIColor(hue: \(n(v.h / 360)), saturation: \(n(v.s)), brightness: \(n(v.b)), alpha: \(n(c.a)))"
        case .nsColor: return "NSColor(srgbRed: \(n(c.r)), green: \(n(c.g)), blue: \(n(c.b)), alpha: \(n(c.a)))"
        case .swiftUI: return "Color(red: \(n(c.r)), green: \(n(c.g)), blue: \(n(c.b)))" + (c.isOpaque ? "" : ".opacity(\(n(c.a, 2)))")
        case .colorLiteral: return "#colorLiteral(red: \(n(c.r)), green: \(n(c.g)), blue: \(n(c.b)), alpha: \(n(c.a)))"
        case .androidParse: return "Color.parseColor(\"#\(c.isOpaque ? "" : alphaHex)\(rgbHex)\")"
        case .flutter: return "Color(0x\(alphaHex)\(rgbHex))"
        case .javaColor: return "new Color(\(c.r255), \(c.g255), \(c.b255)" + (c.isOpaque ? ")" : ", \(c.a255))")
        case .tailwind: return "bg-[#\(rgbHex)\(c.isOpaque ? "" : alphaHex)]"
        case .cssVariable: return "--color: #\(rgbHex)\(c.isOpaque ? "" : alphaHex);"
        }
    }

    /// Up to `places` decimals, trailing zeros dropped.
    static func number(_ v: Double, _ places: Int) -> String {
        var v = v
        if abs(v) < pow(10, -Double(places)) / 2 { v = 0 }
        var s = String(format: "%.\(places)f", v)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s == "-0" ? "0" : s
    }
}

// MARK: - Parsing

public enum ColorParser {
    /// The color a piece of text is, or nil when it isn't one. Only a whole value counts, never a color mentioned in a sentence.
    public static func parse(_ raw: String) -> ColorValue? {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 160, !t.contains("\n") else { return nil }
        while t.hasSuffix(";") || t.hasSuffix(",") { t.removeLast() }
        if t.hasPrefix("--"), let colon = t.firstIndex(of: ":") { t = String(t[t.index(after: colon)...]).trimmingCharacters(in: .whitespaces) }
        for prefix in ["bg-[", "text-[", "border-["] where t.hasPrefix(prefix) && t.hasSuffix("]") {
            t = String(t.dropFirst(prefix.count).dropLast())
        }
        if let hex = parseHex(t) { return hex }
        return parseFunction(t)
    }

    // "#RGB", "#RGBA", "#RRGGBB", "#RRGGBBAA", "0xRRGGBB", "0xAARRGGBB"
    private static func parseHex(_ t: String) -> ColorValue? {
        var digits: Substring
        let argb: Bool
        if t.hasPrefix("#") { digits = t.dropFirst(); argb = false }
        else if t.lowercased().hasPrefix("0x") { digits = t.dropFirst(2); argb = true }
        else { return nil }
        guard digits.allSatisfy(\.isHexDigit) else { return nil }
        func byte(_ s: Substring) -> Int { Int(s, radix: 16) ?? 0 }
        func double(_ c: Character) -> Int { let v = Int(String(c), radix: 16) ?? 0; return v * 17 }
        let chars = Array(digits)
        switch digits.count {
        case 3 where !argb: return ColorValue(red255: double(chars[0]), green: double(chars[1]), blue: double(chars[2]))
        case 4 where !argb: return ColorValue(red255: double(chars[0]), green: double(chars[1]), blue: double(chars[2]), alpha255: double(chars[3]))
        case 6: return ColorValue(red255: byte(digits.prefix(2)), green: byte(digits.dropFirst(2).prefix(2)), blue: byte(digits.dropFirst(4)))
        case 8:
            let first = byte(digits.prefix(2)), r = byte(digits.dropFirst(2).prefix(2)), g = byte(digits.dropFirst(4).prefix(2)), b = byte(digits.dropFirst(6))
            if argb { return ColorValue(red255: r, green: g, blue: b, alpha255: first) }
            return ColorValue(red255: first, green: r, blue: g, alpha255: b)
        default: return nil
        }
    }

    private static func parseFunction(_ text: String) -> ColorValue? {
        var t = text
        // A bare tuple of 0...1 decimals, the way "Float RGB" is written.
        if t.hasPrefix("("), t.hasSuffix(")") {
            let parts = splitTopLevel(String(t.dropFirst().dropLast()), on: ",")
            let numbers = parts.compactMap { Double($0) }
            guard [3, 4].contains(parts.count), numbers.count == parts.count, parts.contains(where: { $0.contains(".") }),
                  numbers.allSatisfy({ (0...1).contains($0) }) else { return nil }
            return ColorValue(r: numbers[0], g: numbers[1], b: numbers[2], a: numbers.count == 4 ? numbers[3] : 1)
        }
        if t.hasPrefix("new ") { t = String(t.dropFirst(4)) }
        guard let open = t.firstIndex(of: "("), t.hasSuffix(")") else { return nil }
        let name = t[..<open].trimmingCharacters(in: .whitespaces).lowercased()
        var inner = String(t[t.index(after: open)..<t.index(before: t.endIndex)])
        // A trailing ".opacity(0.5)" on SwiftUI colors is outside the parentheses we split on.
        guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "#" }) else { return nil }
        guard balanced(inner) else { return nil }
        inner = inner.trimmingCharacters(in: .whitespaces)

        switch name {
        case "rgb", "rgba": return cssRGB(inner)
        case "hsl", "hsla": return cssTriple(inner) { v, a in
            ColorMath.fromHSL(h: v[0].degrees, s: v[1].fraction, l: v[2].fraction, a: a) }
        case "hsb", "hsv", "hsba": return cssTriple(inner) { v, a in
            ColorMath.fromHSB(h: v[0].degrees, s: v[1].fraction, b: v[2].fraction, a: a) }
        case "hwb": return cssTriple(inner) { v, a in
            ColorMath.fromHWB(h: v[0].degrees, w: v[1].fraction, b: v[2].fraction, a: a) }
        case "lab": return cssTriple(inner) { v, a in
            ColorMath.fromLab(l: v[0].lightness(scale: 100), a: v[1].axis(percentScale: 125), b: v[2].axis(percentScale: 125), alpha: a) }
        case "lch": return cssTriple(inner) { v, a in
            ColorMath.fromLCH(l: v[0].lightness(scale: 100), c: v[1].axis(percentScale: 150), h: v[2].degrees, alpha: a) }
        case "oklab": return cssTriple(inner) { v, a in
            ColorMath.fromOklab(l: v[0].lightness(scale: 1), a: v[1].axis(percentScale: 0.4), b: v[2].axis(percentScale: 0.4), alpha: a) }
        case "oklch": return cssTriple(inner) { v, a in
            ColorMath.fromOklch(l: v[0].lightness(scale: 1), c: v[1].axis(percentScale: 0.4), h: v[2].degrees, alpha: a) }
        case "cmyk", "device-cmyk": return cmyk(inner)
        case "color": return colorFunction(inner) ?? labeled(name: name, inner: inner)
        default: return labeled(name: name, inner: inner)
        }
    }

    private static func balanced(_ s: String) -> Bool {
        var depth = 0
        for ch in s { if ch == "(" { depth += 1 } else if ch == ")" { depth -= 1; if depth < 0 { return false } } }
        return depth == 0
    }

    // MARK: CSS

    private struct Component {
        var value: Double
        var isPercent = false
        var unit = ""

        var fraction: Double { isPercent ? value / 100 : (value > 1 ? value / 100 : value) }
        var degrees: Double {
            switch unit {
            case "turn": value * 360
            case "rad": value * 180 / .pi
            case "grad": value * 0.9
            default: value
            }
        }
        func lightness(scale: Double) -> Double { isPercent ? value / 100 * scale : value }
        func axis(percentScale: Double) -> Double { isPercent ? value / 100 * percentScale : value }
    }

    private static func component(_ s: String) -> Component? {
        var t = s.trimmingCharacters(in: .whitespaces).lowercased()
        guard !t.isEmpty else { return nil }
        if t == "none" { return Component(value: 0) }
        var component = Component(value: 0)
        if t.hasSuffix("%") { component.isPercent = true; t.removeLast() }
        for unit in ["turn", "grad", "deg", "rad"] where t.hasSuffix(unit) { component.unit = unit; t.removeLast(unit.count); break }
        guard let v = expression(t) else { return nil }
        component.value = v
        return component
    }

    /// A number, possibly written as a division ("128/255"), with a Swift suffix ("0.5f", "CGFloat(…)") tolerated.
    private static func expression(_ raw: String) -> Double? {
        var t = raw.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("CGFloat("), t.hasSuffix(")") { t = String(t.dropFirst(8).dropLast()) }
        if t.hasPrefix("0x") || t.hasPrefix("0X") { return Int(t.dropFirst(2), radix: 16).map(Double.init) }
        if let slash = t.firstIndex(of: "/") {
            guard let a = number(String(t[..<slash])), let b = number(String(t[t.index(after: slash)...])), b != 0 else { return nil }
            return a / b
        }
        return number(t)
    }

    private static func number(_ raw: String) -> Double? {
        var t = raw.trimmingCharacters(in: .whitespaces)
        if t.hasSuffix("f") || t.hasSuffix("F") || t.hasSuffix("d") { t.removeLast() }
        if t.hasPrefix(".") { t = "0" + t }
        guard let v = Double(t), v.isFinite else { return nil }
        return v
    }

    /// The components of a CSS function's argument list, in comma or space syntax, and the alpha written after a slash.
    private static func cssArguments(_ inner: String) -> (values: [Component], slashAlpha: Double?)? {
        var body = inner
        var slashAlpha: Double?
        if let slash = body.firstIndex(of: "/") {
            let after = body[body.index(after: slash)...].trimmingCharacters(in: .whitespaces)
            guard let a = component(after) else { return nil }
            slashAlpha = a.isPercent ? a.value / 100 : a.value
            body = String(body[..<slash])
        }
        let parts: [String]
        if body.contains(",") { parts = splitTopLevel(body, on: ",") }
        else { parts = body.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init) }
        var values: [Component] = []
        for part in parts { guard let c = component(part) else { return nil }; values.append(c) }
        return (values, slashAlpha)
    }

    /// Three components plus an alpha, which is either a fourth value or follows a slash.
    private static func cssTriple(_ inner: String, _ make: ([Component], Double) -> ColorValue) -> ColorValue? {
        guard let (values, slashAlpha) = cssArguments(inner) else { return nil }
        var v = values
        var alpha = slashAlpha ?? 1
        if v.count == 4, slashAlpha == nil { let a = v.removeLast(); alpha = a.isPercent ? a.value / 100 : a.value }
        guard v.count == 3 else { return nil }
        return make(v, alpha)
    }

    private static func cssRGB(_ inner: String) -> ColorValue? {
        cssTriple(inner) { v, alpha in
            func channel(_ c: Component) -> Double { c.isPercent ? c.value / 100 : c.value / 255 }
            return ColorValue(r: channel(v[0]), g: channel(v[1]), b: channel(v[2]), a: alpha)
        }
    }

    private static func cmyk(_ inner: String) -> ColorValue? {
        guard let (v, slashAlpha) = cssArguments(inner), v.count == 4 else { return nil }
        // Percentages, or 0...1 fractions when nothing is above 1.
        let asPercent = v.contains { $0.isPercent } || v.contains { $0.value > 1 }
        let f = v.map { asPercent ? $0.value / 100 : $0.value }
        return ColorMath.fromCMYK(c: f[0], m: f[1], y: f[2], k: f[3], a: slashAlpha ?? 1)
    }

    /// `color(display-p3 0.9 0.2 0.1 / 0.5)`, `color(srgb 1 0 0)`.
    private static func colorFunction(_ inner: String) -> ColorValue? {
        let t = inner.trimmingCharacters(in: .whitespaces)
        guard let space = t.firstIndex(of: " ") else { return nil }
        let name = t[..<space].lowercased()
        guard ["srgb", "display-p3", "srgb-linear"].contains(name),
              let (v, slashAlpha) = cssArguments(String(t[t.index(after: space)...])), v.count == 3 else { return nil }
        let alpha = slashAlpha ?? 1
        let c = v.map { $0.isPercent ? $0.value / 100 : $0.value }
        switch name {
        case "display-p3": return ColorMath.fromDisplayP3(r: c[0], g: c[1], b: c[2], a: alpha)
        case "srgb-linear": return ColorValue(r: ColorMath.gamma(c[0]), g: ColorMath.gamma(c[1]), b: ColorMath.gamma(c[2]), a: alpha)
        default: return ColorValue(r: c[0], g: c[1], b: c[2], a: alpha)
        }
    }

    // MARK: Swift, Android, Flutter, Java

    private static func splitTopLevel(_ s: String, on separator: Character) -> [String] {
        var parts: [String] = [], current = "", depth = 0, quoted = false
        for ch in s {
            if ch == "\"" { quoted.toggle() }
            if !quoted { if ch == "(" { depth += 1 } else if ch == ")" { depth -= 1 } }
            if ch == separator, depth == 0, !quoted { parts.append(current); current = "" } else { current.append(ch) }
        }
        parts.append(current)
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// `UIColor(red:…)`, `NSColor(srgbRed:…)`, `Color(.sRGB, red:…)`, `#colorLiteral(…)`, `Color.parseColor("#…")`, `Color(0xFF…)`, `Color.fromARGB(…)`.
    private static func labeled(name: String, inner: String) -> ColorValue? {
        let known = ["uicolor", "nscolor", "color", "#colorliteral", "color.parsecolor", "color.rgb", "color.argb",
                     "color.fromrgbo", "color.fromargb", "cgcolor", "color.init", "uicolor.init", "nscolor.init"]
        guard known.contains(name) else { return nil }
        let args = splitTopLevel(inner, on: ",")

        if name == "color.parsecolor" {
            guard let first = args.first, first.hasPrefix("\""), first.hasSuffix("\""), first.count > 2 else { return nil }
            return parseHex(String(first.dropFirst().dropLast()))
        }
        if name == "color.rgb" || name == "color.argb" || name == "color.fromrgbo" || name == "color.fromargb" {
            let numbers = args.compactMap { expression($0) }
            guard numbers.count == args.count else { return nil }
            switch (name, numbers.count) {
            case ("color.rgb", 3): return ColorValue(r: numbers[0] / 255, g: numbers[1] / 255, b: numbers[2] / 255)
            case ("color.argb", 4), ("color.fromargb", 4): return ColorValue(r: numbers[1] / 255, g: numbers[2] / 255, b: numbers[3] / 255, a: numbers[0] / 255)
            case ("color.fromrgbo", 4): return ColorValue(r: numbers[0] / 255, g: numbers[1] / 255, b: numbers[2] / 255, a: numbers[3])
            default: return nil
            }
        }

        var displayP3 = false
        var values: [String: Double] = [:]
        var positional: [String] = []
        for arg in args {
            if arg.hasPrefix(".") || arg.hasPrefix("Color.") || arg.hasPrefix("ColorSpace") {
                if arg.lowercased().contains("p3") { displayP3 = true }
                continue
            }
            if let colon = arg.firstIndex(of: ":") {
                let label = normalizeLabel(String(arg[..<colon]))
                guard let v = expression(String(arg[arg.index(after: colon)...])) else { return nil }
                values[label] = v
            } else { positional.append(arg) }
        }

        let alpha = values["alpha"] ?? values["opacity"] ?? 1
        let made: ColorValue?
        if let r = values["red"], let g = values["green"], let b = values["blue"] {
            made = ColorValue(r: r, g: g, b: b, a: alpha)
        } else if let h = values["hue"], let s = values["saturation"], let b = values["brightness"] {
            made = ColorMath.fromHSB(h: h * 360, s: s, b: b, a: alpha)
        } else if let w = values["white"] {
            made = ColorValue(r: w, g: w, b: w, a: alpha)
        } else if values.isEmpty, positional.count == 1, let literal = positional.first, literal.lowercased().hasPrefix("0x") {
            made = parseHex(literal)
        } else if values.isEmpty, [3, 4].contains(positional.count), let numbers = Optional(positional.compactMap { expression($0) }), numbers.count == positional.count {
            // Java's `new Color(r, g, b[, a])`: 0...255 whole numbers, or 0...1 when written with decimals.
            let fractional = positional.contains { $0.contains(".") }
            let scale = fractional ? 1.0 : 255.0
            made = ColorValue(r: numbers[0] / scale, g: numbers[1] / scale, b: numbers[2] / scale, a: numbers.count == 4 ? numbers[3] / scale : 1)
        } else {
            made = nil
        }
        guard let made else { return nil }
        if displayP3 { return ColorMath.fromDisplayP3(r: made.r, g: made.g, b: made.b, a: made.a) }
        return made
    }

    /// "calibratedRed" → "red", "srgbRed" → "red", "deviceWhite" → "white".
    private static func normalizeLabel(_ raw: String) -> String {
        var label = raw.trimmingCharacters(in: .whitespaces).lowercased()
        for prefix in ["srgb", "displayp3", "calibrated", "device", "genericgamma22"] where label.hasPrefix(prefix) && label.count > prefix.count {
            label.removeFirst(prefix.count)
            break
        }
        return label
    }
}
