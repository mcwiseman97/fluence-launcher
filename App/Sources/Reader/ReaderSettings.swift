import AppKit
import SwiftUI

/// Reading preferences. Everything here is a global default; a book can keep its own look (see `Book.ownLook`).
enum ReaderPrefs {
    static let theme = "readerTheme"                // auto, paper, sepia, dark, black, custom
    static let font = "readerFont"
    static let fontSize = "readerFontSize"
    static let lineHeight = "readerLineHeight"
    static let width = "readerWidth"                // legacy text width, kept for settings written by older versions
    static let margin = "readerMargin"              // side margin in points
    static let justify = "readerJustify"
    static let hyphenate = "readerHyphenate"
    static let paraSpacing = "readerParaSpacing"    // em
    static let indent = "readerIndent"
    static let paged = "readerPaged"                // true: pages, false: scrolling
    static let columns = "readerColumns"            // 0 auto, 1, 2
    static let animation = "readerPageAnimation"    // none, slide, fade, flip
    static let customBackground = "readerCustomBackground"
    static let customText = "readerCustomText"
    static let customLink = "readerCustomLink"
    static let brightness = "readerBrightness"      // 0...0.6 dimming
    static let warmth = "readerWarmth"              // 0...1 amber tint
    static let comicFit = "readerComicFit"          // page, width, height, actual
    static let comicSpread = "readerComicSpread"
    static let comicCrop = "readerComicCrop"
    static let pdfMode = "readerPdfMode"            // kept for older settings
    static let pdfCrop = "readerPdfCrop"
    static let lastColor = "readerLastColor"
    static let tapZones = "readerTapZones"          // off, narrow, normal, wide
    static let tapSwap = "readerTapSwap"
    static let swipeTurns = "readerSwipeTurns"
    static let showClock = "readerShowClock"
    static let showBattery = "readerShowBattery"
    static let showPage = "readerShowPage"
    static let showPercent = "readerShowPercent"
    static let showChapter = "readerShowChapter"
    static let showTimeLeft = "readerShowTimeLeft"
    static let showBar = "readerShowBar"
    static let keepAwake = "readerKeepAwake"
    static let autoTurn = "readerAutoTurn"          // seconds, 0 off
    static let goalMinutes = "readerGoalMinutes"
    static let goalPages = "readerGoalPages"

    static func defaultInt(_ key: String, _ fallback: Int) -> Int { UserDefaults.standard.object(forKey: key) as? Int ?? fallback }
    static func defaultDouble(_ key: String, _ fallback: Double) -> Double { UserDefaults.standard.object(forKey: key) as? Double ?? fallback }
    static func defaultString(_ key: String, _ fallback: String) -> String { UserDefaults.standard.string(forKey: key) ?? fallback }
    static func defaultBool(_ key: String, _ fallback: Bool) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? fallback }

    /// Page-turn zone width as a fraction of the page (each side). 0 means off.
    static var tapZoneFraction: Double {
        switch defaultString(tapZones, "normal") { case "off": 0; case "narrow": 0.2; case "wide": 0.4; default: 0.3 }
    }
}

struct ReaderPalette {
    var background: String
    var text: String
    var link: String
    var selection: String
    var isDark: Bool

    static func resolve(theme: String, systemDark: Bool) -> ReaderPalette {
        let name = theme == "auto" ? (systemDark ? "dark" : "paper") : theme
        switch name {
        case "dark": return ReaderPalette(background: "#1b1b1d", text: "#d9d9dc", link: "#7db4ff", selection: "rgba(125,180,255,0.35)", isDark: true)
        case "black": return ReaderPalette(background: "#000000", text: "#c8c8cc", link: "#6aa8ff", selection: "rgba(106,168,255,0.35)", isDark: true)
        case "sepia": return ReaderPalette(background: "#f4ecd8", text: "#4a3b2a", link: "#8a4b14", selection: "rgba(180,120,40,0.30)", isDark: false)
        case "custom":
            let bg = ReaderPrefs.defaultString(ReaderPrefs.customBackground, "#fbfaf7")
            let fg = ReaderPrefs.defaultString(ReaderPrefs.customText, "#1d1d1f")
            let link = ReaderPrefs.defaultString(ReaderPrefs.customLink, "#0a5fd0")
            let dark = (NSColor(hex: bg)?.usingColorSpace(.sRGB)?.brightnessComponent ?? 1) < 0.5
            return ReaderPalette(background: bg, text: fg, link: link, selection: dark ? "rgba(125,180,255,0.35)" : "rgba(10,95,208,0.25)", isDark: dark)
        default: return ReaderPalette(background: "#fbfaf7", text: "#1d1d1f", link: "#0a5fd0", selection: "rgba(10,95,208,0.25)", isDark: false)
        }
    }

    var nsBackground: NSColor { NSColor(hex: background) ?? .textBackgroundColor }
    var nsText: NSColor { NSColor(hex: text) ?? .labelColor }
}

extension NSColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}

/// The typography and layout in force for one book: the global defaults with that book's own choices on top.
struct ReaderLook: Equatable {
    var theme = "auto"
    var font = "serif"
    var fontSize = 19
    var lineHeight = 1.6
    var margin = 56
    var justify = false
    var hyphenate = true
    var paraSpacing = 0.6
    var indent = false
    var paged = true
    var columns = 0
    var animation = "slide"

    static let keys = ["theme", "font", "fontSize", "lineHeight", "margin", "justify", "hyphenate", "paraSpacing", "indent", "paged", "columns", "animation"]

    static func resolve(overrides: [String: String]? = nil) -> ReaderLook {
        var l = ReaderLook()
        l.theme = ReaderPrefs.defaultString(ReaderPrefs.theme, "auto")
        l.font = ReaderPrefs.defaultString(ReaderPrefs.font, "serif")
        l.fontSize = ReaderPrefs.defaultInt(ReaderPrefs.fontSize, 19)
        l.lineHeight = ReaderPrefs.defaultDouble(ReaderPrefs.lineHeight, 1.6)
        l.margin = ReaderPrefs.defaultInt(ReaderPrefs.margin, 56)
        l.justify = ReaderPrefs.defaultBool(ReaderPrefs.justify, false)
        l.hyphenate = ReaderPrefs.defaultBool(ReaderPrefs.hyphenate, true)
        l.paraSpacing = ReaderPrefs.defaultDouble(ReaderPrefs.paraSpacing, 0.6)
        l.indent = ReaderPrefs.defaultBool(ReaderPrefs.indent, false)
        l.paged = ReaderPrefs.defaultBool(ReaderPrefs.paged, true)
        l.columns = ReaderPrefs.defaultInt(ReaderPrefs.columns, 0)
        l.animation = ReaderPrefs.defaultString(ReaderPrefs.animation, "slide")
        guard let o = overrides else { return l }
        if let v = o["theme"] { l.theme = v }
        if let v = o["font"] { l.font = v }
        if let v = o["fontSize"], let n = Int(v) { l.fontSize = min(40, max(10, n)) }
        if let v = o["lineHeight"], let n = Double(v) { l.lineHeight = min(2.6, max(1.1, n)) }
        if let v = o["margin"], let n = Int(v) { l.margin = min(200, max(16, n)) }
        if let v = o["justify"] { l.justify = v == "1" }
        if let v = o["hyphenate"] { l.hyphenate = v == "1" }
        if let v = o["paraSpacing"], let n = Double(v) { l.paraSpacing = min(2, max(0, n)) }
        if let v = o["indent"] { l.indent = v == "1" }
        if let v = o["paged"] { l.paged = v == "1" }
        if let v = o["columns"], let n = Int(v) { l.columns = min(2, max(0, n)) }
        if let v = o["animation"] { l.animation = v }
        return l
    }

    var fontFamily: String {
        switch font {
        case "georgia": "Georgia, 'New York', serif"
        case "palatino": "'Palatino', 'Palatino Linotype', 'Book Antiqua', serif"
        case "charter": "'Charter', 'Iowan Old Style', Georgia, serif"
        case "sans": "-apple-system, 'Helvetica Neue', Helvetica, Arial, sans-serif"
        case "avenir": "'Avenir Next', 'Avenir', 'Helvetica Neue', sans-serif"
        case "system": "system-ui, -apple-system, sans-serif"
        case "mono": "'SF Mono', Menlo, Monaco, monospace"
        case "book": "inherit"                                   // whatever the book itself asks for
        default: "'New York', 'Iowan Old Style', 'Palatino', Georgia, serif"
        }
    }

    static let fontChoices: [(String, String)] = [("serif", "New York"), ("georgia", "Georgia"), ("palatino", "Palatino"), ("charter", "Charter"), ("sans", "Helvetica"), ("avenir", "Avenir"), ("system", "SF Pro"), ("mono", "Mono"), ("book", "Book's own")]
}

/// The typography stylesheet injected into every chapter (the page layout itself is built in the page script).
enum ReaderCSS {
    static func make(palette: ReaderPalette, look: ReaderLook) -> String {
        let hl = HighlightPalette.css.enumerated().map { i, c in
            "mark.fl-c\(i){background:\(c)\(palette.isDark ? "66" : "99") !important;color:inherit !important;border-radius:2px;cursor:pointer;}"
        }.joined(separator: "\n")
        let family = look.font == "book" ? "" : "font-family:\(look.fontFamily) !important;"
        let inherit = look.font == "book" ? "" : "body *:not(code):not(pre):not(kbd):not(samp):not(tt){font-family:inherit !important;}"
        let para = """
        body p{margin-top:0 !important;margin-bottom:\(look.indent ? 0 : look.paraSpacing)em !important;text-indent:\(look.indent ? "1.4em" : "0") !important;}
        body p:first-of-type, body h1 + p, body h2 + p, body h3 + p, body hr + p{text-indent:0 !important;}
        """
        return """
        :root{color-scheme:\(palette.isDark ? "dark" : "light");}
        html{background:\(palette.background) !important;font-size:\(look.fontSize)px !important;-webkit-text-size-adjust:none;}
        body{background:\(palette.background) !important;color:\(palette.text) !important;\(family)line-height:\(look.lineHeight) !important;
             text-align:\(look.justify ? "justify" : "left") !important;-webkit-hyphens:\(look.hyphenate ? "auto" : "manual");hyphens:\(look.hyphenate ? "auto" : "manual");
             -webkit-font-smoothing:antialiased;orphans:2;widows:2;}
        \(inherit)
        body *:not(a):not(a *){color:inherit !important;}
        a, a *{color:\(palette.link) !important;}
        img,svg,video,canvas{max-width:100% !important;height:auto !important;}
        pre,code{white-space:pre-wrap;}
        table{max-width:100%;}
        h1,h2,h3,h4{break-after:avoid;page-break-after:avoid;}
        ::selection{background:\(palette.selection);}
        mark.fl-hl{padding:0;}
        \(para)
        \(hl)
        """
    }
}
