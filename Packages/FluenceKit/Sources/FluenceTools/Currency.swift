import Foundation

/// Exchange rates (units per US dollar). A fixed offline table is always there; the app can lay fresher rates
/// over it with `setLive`, and a code the live table doesn't know still falls back to the offline one.
public enum Currency {
    public static let asOf = "2026-10-01"
    static let perUSD: [String: Double] = [
        "usd": 1, "eur": 0.92, "gbp": 0.78, "jpy": 149.5, "cad": 1.36, "aud": 1.52, "chf": 0.88,
        "cny": 7.25, "inr": 83.2, "mxn": 17.1, "brl": 5.0, "krw": 1340, "sek": 10.7, "nzd": 1.65,
        "hkd": 7.8, "sgd": 1.35, "nok": 10.8, "dkk": 6.9, "pln": 4.0, "zar": 18.5, "aed": 3.6725, "thb": 35,
    ]

    private static let lock = NSLock()
    nonisolated(unsafe) private static var live: [String: Double] = [:]
    nonisolated(unsafe) private static var liveDate: String?
    nonisolated(unsafe) private static var liveUpdated: Date?
    nonisolated(unsafe) private static var refreshFailed = false
    nonisolated(unsafe) private static var onUse: (@Sendable () -> Void)?

    /// Replaces the live table. Codes are case-insensitive; non-positive or non-finite rates are dropped.
    /// `updated` is when the rates were published (shown as "updated 5 min ago").
    public static func setLive(_ rates: [String: Double], date: String, updated: Date? = nil) {
        var clean: [String: Double] = [:]
        for (code, value) in rates where value > 0 && value.isFinite { clean[code.lowercased()] = value }
        lock.lock(); defer { lock.unlock() }
        live = clean
        liveDate = clean.isEmpty ? nil : date
        liveUpdated = clean.isEmpty ? nil : updated
        if clean.isEmpty { refreshFailed = false }
    }

    /// Set by the app when a refresh failed, so the caption says the rates are cached rather than fresh.
    public static func setRefreshFailed(_ failed: Bool) { lock.lock(); refreshFailed = failed; lock.unlock() }

    /// The app registers a callback that runs whenever a currency answer is shown, so it can refresh stale rates.
    public static func setUseHandler(_ handler: (@Sendable () -> Void)?) { lock.lock(); onUse = handler; lock.unlock() }
    static func noteUse() { lock.lock(); let handler = onUse; lock.unlock(); handler?() }

    public static var isLive: Bool { lock.lock(); defer { lock.unlock() }; return liveDate != nil }

    /// Where the numbers came from and how fresh they are, for a caption.
    public static func sourceCaption(now: Date = Date()) -> String {
        lock.lock(); defer { lock.unlock() }
        guard let liveDate else { return "Offline rates, \(asOf) — approximate, not live" }
        let age: String = liveUpdated.map { " · updated " + relative($0, now: now) } ?? ", \(liveDate)"
        return (refreshFailed ? "Cached rates (couldn't refresh)" : "Live rates") + age
    }
    public static var sourceCaption: String { sourceCaption() }

    static func relative(_ date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<90: return "just now"
        case ..<3600: return "\(Int(seconds / 60)) min ago"
        case ..<(48 * 3600): let h = Int(seconds / 3600); return "\(h) h ago"
        default: return "\(Int(seconds / 86400)) days ago"
        }
    }

    public static func rate(_ code: String) -> Double? {
        let key = code.lowercased()
        lock.lock(); defer { lock.unlock() }
        return live[key] ?? perUSD[key]
    }

    /// Every code with a rate, upper case, sorted.
    public static var knownCodes: [String] {
        lock.lock(); defer { lock.unlock() }
        return Set(live.keys).union(perUSD.keys).map { $0.uppercased() }.sorted()
    }

    /// Converts between two codes, or nil when either is unknown.
    public static func convert(_ amount: Double, from: String, to: String) -> Double? {
        guard let a = rate(from), let b = rate(to) else { return nil }
        return amount / a * b
    }

    /// "$", "€", "euros", "bucks" … to an ISO code (lower case). Plain three-letter codes are not handled here.
    static let symbols: [String: String] = [
        "$": "usd", "us$": "usd", "€": "eur", "£": "gbp", "¥": "jpy", "₹": "inr", "₩": "krw", "₽": "rub", "₺": "try",
        "₪": "ils", "₫": "vnd", "฿": "thb", "₱": "php", "zł": "pln", "kr": "sek", "r$": "brl", "a$": "aud", "c$": "cad",
        "nz$": "nzd", "hk$": "hkd", "s$": "sgd", "chf": "chf", "₴": "uah", "₦": "ngn", "₡": "crc", "₲": "pyg",
        "﷼": "sar", "kč": "czk", "mx$": "mxn",
    ]

    /// Written names ("yen", "japanese yen", "canadian dollars"). The first block is hand-picked for the common
    /// short forms; the rest comes from the system's currency names, so every ISO code can be said in words.
    static let names: [String: String] = {
        var table: [String: String] = [
            "dollar": "usd", "dollars": "usd", "buck": "usd", "bucks": "usd", "usd": "usd", "greenback": "usd", "greenbacks": "usd",
            "euro": "eur", "euros": "eur", "pound sterling": "gbp", "pounds sterling": "gbp", "quid": "gbp", "gbp": "gbp",
            "yen": "jpy", "rupee": "inr", "rupees": "inr", "yuan": "cny", "renminbi": "cny", "rmb": "cny",
            "peso": "mxn", "pesos": "mxn", "franc": "chf", "francs": "chf", "won": "krw", "krona": "sek", "kronor": "sek",
            "real": "brl", "reais": "brl", "loonie": "cad", "canadian dollars": "cad", "australian dollars": "aud",
            "baht": "thb", "rand": "zar", "dirham": "aed", "dirhams": "aed", "shekel": "ils", "shekels": "ils",
            "zloty": "pln", "ruble": "rub", "rubles": "rub", "roubles": "rub", "rouble": "rub", "lira": "try",
            "krone": "nok", "kroner": "nok", "forint": "huf", "hryvnia": "uah", "riyal": "sar", "ringgit": "myr",
            "rupiah": "idr", "dong": "vnd", "taka": "bdt", "naira": "ngn", "shilling": "kes", "shillings": "kes",
        ]
        let english = Locale(identifier: "en_US")
        var firstWords: [String: String?] = [:]
        for code in Locale.commonISOCurrencyCodes {
            guard let name = english.localizedString(forCurrencyCode: code)?.lowercased() else { continue }
            let lower = code.lowercased()
            if table[name] == nil { table[name] = lower }
            // the plural of the last word ("japanese yens" is wrong, but "yen" and "dollars" are common), and the bare
            // last word when it is unique ("baht", "zloty").
            if let last = name.split(separator: " ").last.map(String.init), last != name {
                if let existing = firstWords[last] { if existing != lower { firstWords[last] = .some(nil) } }
                else { firstWords[last] = lower }
            }
        }
        for (word, code) in firstWords { if let code, table[word] == nil { table[word] = code } }
        return table
    }()

    /// The ISO code (lower case) for a symbol, a currency name or a three-letter code with a known rate.
    static func code(for text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        if let code = symbols[t] ?? names[t] { return rate(code) != nil ? code : nil }
        if t.hasSuffix("s"), let code = names[String(t.dropLast())] { return rate(code) != nil ? code : nil }
        return t.count == 3 && rate(t) != nil ? t : nil
    }

    /// Digits after the decimal point worth showing for a code: none for yen and won, three for dinars, otherwise two.
    static func fractionDigits(_ code: String) -> Int {
        switch code.lowercased() {
        case "jpy", "krw", "vnd", "clp", "isk", "ugx", "pyg", "xaf", "xof", "xpf", "kmf", "gnf", "rwf", "vuv", "bif", "djf": 0
        case "kwd", "bhd", "omr", "jod", "tnd", "lyd", "iqd": 3
        default: 2
        }
    }
}
