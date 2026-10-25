import Foundation

/// "3pm EST in Tokyo", "now in London, Sydney", "tokyo time", "tomorrow 9:30 pst to cet". Zones come from the system
/// time-zone database, so daylight saving is right for the date asked about, not just for today.
enum TimeConversion {
    struct Zone {
        var tz: TimeZone
        /// What to call it in captions: "Tokyo", "New York", "UTC+5:30".
        var label: String
        var note: String?
    }

    // MARK: Entry point

    static func evaluate(_ original: String, now: Date, local: TimeZone) -> [InlineResult] {
        let input = normalise(original)
        guard !input.isEmpty else { return [] }
        if let results = currentTime(input, now: now, local: local) { return results }
        return explicitTime(input, now: now, local: local)
    }

    private static func normalise(_ text: String) -> String {
        var s = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        for (a, b) in [("a.m.", "am"), ("p.m.", "pm"), ("a.m", "am"), ("p.m", "pm"), ("’", "'")] { s = s.replacingOccurrences(of: a, with: b) }
        s = s.replacingOccurrences(of: "?", with: "")
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        return s
    }

    // MARK: "time in Tokyo", "tokyo time", "now in sydney, paris"

    private static func currentTime(_ input: String, now: Date, local: TimeZone) -> [InlineResult]? {
        var targetText: String?
        let phrases = #"^(?:what(?:'s| is) the (?:current |local )?time|what time is it|what(?:'s| is) the date|current time|local time|time now|time|date|now|today)(?:\s+right now|\s+now)?\s+(?:in|at|for)\s+(.+)$"#
        if let m = capture(phrases, input), let t = m[1] { targetText = t }
        else if let m = capture(#"^(.+?)\s+(?:local time|time now|current time|time|time zone|timezone)$"#, input), let t = m[1] { targetText = t }
        guard let text = targetText else { return nil }
        guard let zones = zones(from: text) else { return nil }
        return zones.map { rendered(instant: now, source: nil, target: $0, local: local, now: now, requested: nil) }
    }

    // MARK: "3pm est in tokyo"

    private static let timePattern = #"""
    ^(?:convert\s+|what(?:'s| is)\s+)?(?:(?<day1>today|tomorrow|tmrw|yesterday|(?:next\s+)?(?:mon|tue|wed|thu|fri|sat|sun)[a-z]*)\s+)?(?:at\s+)?(?<time>\d{1,2}(?::\d{2})?\s*(?:am|pm)|\d{1,2}:\d{2}|noon|midnight|now)(?:\s+(?<day2>today|tomorrow|tmrw|yesterday))?(?:\s+(?:from\s+)?(?!(?:to|in|into|->|→|=)\s)(?<src>.+?))?(?:\s+(?:to|in|into|->|→|=)\s+(?<dst>.+))?$
    """#

    private static func explicitTime(_ input: String, now: Date, local: TimeZone) -> [InlineResult] {
        guard let m = capture(timePattern, input, names: ["day1", "time", "day2", "src", "dst"]), let timeText = m["time"] else { return [] }
        let srcText = m["src"], dstText = m["dst"]
        // "5 pm" alone, or "5 pm friday", is not a conversion: a source zone or a target is needed.
        guard srcText != nil || dstText != nil else { return [] }
        let source: Zone?
        if let srcText { guard let z = zone(for: srcText) else { return [] }; source = z } else { source = nil }
        let targets: [Zone]
        if let dstText { guard let z = zones(from: dstText) else { return [] }; targets = z }
        else { targets = [Zone(tz: local, label: "your time zone")] }   // "3pm est" with no target means here
        let sourceZone = source?.tz ?? local
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = sourceZone
        let (instant, requested): (Date, (Int, Int)?)
        if timeText == "now" { instant = now; requested = nil }
        else {
            guard let (h, min) = clock(timeText) else { return [] }
            guard let date = resolveDate(day: m["day1"] ?? m["day2"], now: now, calendar: calendar),
                  let built = calendar.date(bySettingHour: h, minute: min, second: 0, of: date) else { return [] }
            instant = built; requested = (h, min)
        }
        return targets.map { rendered(instant: instant, source: source ?? Zone(tz: local, label: "your time zone"), target: $0, local: local, now: now, requested: requested) }
    }

    /// 24-hour clock value of "3pm", "3:30 pm", "15:00", "noon", "midnight".
    private static func clock(_ text: String) -> (Int, Int)? {
        if text == "noon" { return (12, 0) }
        if text == "midnight" { return (0, 0) }
        let isPM = text.hasSuffix("pm"), isAM = text.hasSuffix("am")
        let digits = text.replacingOccurrences(of: "am", with: "").replacingOccurrences(of: "pm", with: "").trimmingCharacters(in: .whitespaces)
        let parts = digits.split(separator: ":").map { Int($0) }
        guard parts.count >= 1, parts.count <= 2, let hour = parts[0] else { return nil }
        let minute = parts.count == 2 ? (parts[1] ?? -1) : 0
        guard (0...59).contains(minute) else { return nil }
        if isAM || isPM {
            guard (1...12).contains(hour) else { return nil }
            return ((hour % 12) + (isPM ? 12 : 0), minute)
        }
        guard (0...23).contains(hour) else { return nil }
        return (hour, minute)
    }

    /// The calendar day a phrase like "tomorrow" or "friday" points to, in the source zone's calendar.
    private static func resolveDate(day: String?, now: Date, calendar: Calendar) -> Date? {
        let today = calendar.startOfDay(for: now)
        guard var day else { return today }
        day = day.replacingOccurrences(of: "next ", with: "")
        switch day {
        case "today": return today
        case "tomorrow", "tmrw": return calendar.date(byAdding: .day, value: 1, to: today)
        case "yesterday": return calendar.date(byAdding: .day, value: -1, to: today)
        default:
            let names = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
            guard let index = names.firstIndex(where: { day.hasPrefix($0) }) else { return nil }
            let current = calendar.component(.weekday, from: today) - 1
            return calendar.date(byAdding: .day, value: (index - current + 7) % 7, to: today)
        }
    }

    // MARK: Rendering

    /// - Parameters:
    ///   - source: nil for "what time is it in X" (no source side to show).
    ///   - requested: the wall-clock time the user typed, to catch a time that doesn't exist (clocks springing forward).
    private static func rendered(instant: Date, source: Zone?, target: Zone, local: TimeZone, now: Date, requested: (Int, Int)?) -> InlineResult {
        let time = clock(target.tz, instant)
        let abbr = abbreviation(target.tz, at: instant)
        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale.autoupdatingCurrent
        dayFormatter.timeZone = target.tz
        dayFormatter.setLocalizedDateFormatFromTemplate("EEEMMMd")
        let targetDay = dayFormatter.string(from: instant)

        var targetCal = Calendar(identifier: .gregorian); targetCal.timeZone = target.tz
        var notes: [String] = []
        let display: String
        let copy: String
        var shift = 0
        if let source {
            var sourceCal = Calendar(identifier: .gregorian); sourceCal.timeZone = source.tz
            let sTime = clock(source.tz, instant)
            let sAbbr = abbreviation(source.tz, at: instant)
            shift = dayDifference(from: (sourceCal, instant), to: (targetCal, instant))
            let shiftText = shift == 0 ? "" : shift > 0 ? (shift == 1 ? " (next day)" : " (+\(shift) days)") : (shift == -1 ? " (previous day)" : " (\(shift) days)")
            display = "\(sTime) \(sAbbr) = \(time) \(abbr)\(shiftText)"
            copy = shift == 0 ? "\(time) \(abbr)" : "\(targetDay), \(time) \(abbr)"
            if let requested {
                let h = sourceCal.component(.hour, from: instant), mi = sourceCal.component(.minute, from: instant)
                if h != requested.0 || mi != requested.1 { notes.append("that time doesn't exist in \(source.label) that day (clocks spring forward)") }
            }
            if let n = source.note { notes.append(n) }
        } else {
            display = "\(time) \(abbr) · \(targetDay)"
            copy = "\(time) \(abbr)"
        }
        if let n = target.note { notes.append(n) }
        var parts: [String] = []
        if let source {
            parts.append("\(source.label) → \(target.label)")
            parts.append(offsetDescription(target.tz, relativeTo: source.tz, at: instant))
            parts.append(targetDay)
        } else {
            parts.append(target.label)
            if target.tz.identifier != local.identifier { parts.append(offsetDescription(target.tz, relativeTo: local, at: instant)) }
        }
        parts += notes
        let caption = parts.joined(separator: " · ")
        return InlineResult(display: display, copyText: copy, caption: caption, symbol: "clock.fill")
    }

    /// "4:00 AM" or "16:00" per the user's locale, with the narrow no-break space newer macOS puts before AM/PM turned into
    /// a plain one so the copied text pastes cleanly anywhere.
    private static func clock(_ tz: TimeZone, _ date: Date) -> String {
        timeFormatter(tz).string(from: date).replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    private static func timeFormatter(_ tz: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale.autoupdatingCurrent
        f.timeZone = tz
        f.setLocalizedDateFormatFromTemplate("jm")
        return f
    }

    private static func dayDifference(from a: (Calendar, Date), to b: (Calendar, Date)) -> Int {
        func ymd(_ x: (Calendar, Date)) -> Date {
            let c = x.0.dateComponents([.year, .month, .day], from: x.1)
            var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(secondsFromGMT: 0)!
            return utc.date(from: c)!
        }
        return Int(ymd(b).timeIntervalSince(ymd(a)) / 86400)
    }

    private static func offsetDescription(_ tz: TimeZone, relativeTo other: TimeZone, at date: Date) -> String {
        let delta = tz.secondsFromGMT(for: date) - other.secondsFromGMT(for: date)
        if delta == 0 { return "same time" }
        let total = abs(delta) / 60
        let h = total / 60, m = total % 60
        let span = m == 0 ? "\(h) h" : (h == 0 ? "\(m) min" : "\(h) h \(m) min")
        return span + (delta > 0 ? " ahead" : " behind")
    }

    // MARK: Zones

    /// A list like "tokyo, london and sydney", at most six places; nil if any of them isn't a known zone.
    private static func zones(from text: String) -> [Zone]? {
        var pieces: [String] = []
        for part in text.components(separatedBy: ",") {
            for sub in part.components(separatedBy: " and ") { for p in sub.components(separatedBy: " & ") { pieces.append(p) } }
        }
        pieces = pieces.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !pieces.isEmpty, pieces.count <= 6 else { return nil }
        var result: [Zone] = []
        for p in pieces { guard let z = zone(for: p) else { return nil }; result.append(z) }
        return result
    }

    static func zone(for raw: String) -> Zone? {
        var key = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["the ", "in ", "from ", "at "] where key.hasPrefix(prefix) { key.removeFirst(prefix.count) }
        for suffix in [" time zone", " timezone", " time", " standard time", " daylight time"] where key.hasSuffix(suffix) && key.count > suffix.count + 1 {
            // "eastern standard time" is a name in itself; only strip a bare "time"
            if suffix == " time" || suffix == " time zone" || suffix == " timezone" { key.removeLast(suffix.count) }
        }
        key = key.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }

        if let z = fixedOffset(key) { return z }
        if let entry = abbreviations[key], let tz = TimeZone(identifier: entry.id) {
            return Zone(tz: tz, label: entry.label ?? city(of: entry.id), note: entry.note)
        }
        if let id = aliases[key], let tz = TimeZone(identifier: id) { return Zone(tz: tz, label: title(key), note: nil) }
        if let id = index[key], let tz = TimeZone(identifier: id) { return Zone(tz: tz, label: city(of: id), note: nil) }
        if key.hasPrefix("st "), let id = index["saint " + key.dropFirst(3)] ?? index["st " + key.dropFirst(3)], let tz = TimeZone(identifier: id) {
            return Zone(tz: tz, label: city(of: id), note: nil)
        }
        return nil
    }

    /// "utc", "gmt+5", "utc-3:30", "gmt +0530".
    private static func fixedOffset(_ key: String) -> Zone? {
        if ["utc", "gmt", "z", "zulu", "ut"].contains(key) { return Zone(tz: TimeZone(secondsFromGMT: 0)!, label: "UTC", note: nil) }
        guard let m = capture(#"^(?:utc|gmt|ut)\s*([+-])\s*(\d{1,2})(?::?(\d{2}))?$"#, key), let sign = m[1], let hourText = m[2], let hours = Int(hourText) else { return nil }
        let minutes = m[3].flatMap { Int($0) } ?? 0
        guard hours <= 14, minutes < 60 else { return nil }
        let seconds = (hours * 3600 + minutes * 60) * (sign == "-" ? -1 : 1)
        guard let tz = TimeZone(secondsFromGMT: seconds) else { return nil }
        let label = "UTC" + (sign == "-" ? "−" : "+") + String(hours) + (minutes == 0 ? "" : String(format: ":%02d", minutes))
        return Zone(tz: tz, label: label, note: nil)
    }

    private static func title(_ text: String) -> String {
        let small: Set<String> = ["of", "de", "la", "do", "the"]
        let upper: Set<String> = ["nyc", "la", "sf", "uk", "us", "usa", "uae", "dc", "nz", "hk"]
        return text.split(separator: " ").enumerated().map { i, w in
            let word = String(w)
            if upper.contains(word) { return word.uppercased() }
            return i > 0 && small.contains(word) ? word : word.prefix(1).uppercased() + word.dropFirst()
        }.joined(separator: " ")
    }

    private static func city(of id: String) -> String {
        (id.split(separator: "/").last.map(String.init) ?? id).replacingOccurrences(of: "_", with: " ")
    }

    /// "new york", "america/new_york", "buenos aires" → identifier. Built once from the system database.
    private static let index: [String: String] = {
        var table: [String: String] = [:]
        for id in TimeZone.knownTimeZoneIdentifiers {
            let lower = id.lowercased()
            table[lower] = id
            table[lower.replacingOccurrences(of: "_", with: " ")] = id
            if let last = lower.split(separator: "/").last {
                let name = String(last).replacingOccurrences(of: "_", with: " ")
                if table[name] == nil || id.hasPrefix("America/") || id.hasPrefix("Europe/") || id.hasPrefix("Asia/") { table[name] = id }
            }
        }
        // "us/pacific" style legacy ids are not offered; keep the table to real places.
        for bad in ["utc", "gmt", "etc", "uct", "universal", "zulu", "greenwich"] { table[bad] = nil }
        return table
    }()

    struct Abbreviation { var id: String; var label: String?; var note: String? }
    private static func a(_ id: String, _ label: String? = nil, _ note: String? = nil) -> Abbreviation { Abbreviation(id: id, label: label, note: note) }

    /// Time-zone abbreviations, mapped to the region they usually mean. "EST" means US Eastern time, and the answer
    /// shows EST or EDT depending on the date, because people say "EST" all year round.
    private static let abbreviations: [String: Abbreviation] = [
        "est": a("America/New_York", "US Eastern"), "edt": a("America/New_York", "US Eastern"), "et": a("America/New_York", "US Eastern"), "eastern": a("America/New_York", "US Eastern"),
        "cst": a("America/Chicago", "US Central", "CST read as US Central (say Shanghai for China)"), "cdt": a("America/Chicago", "US Central"), "ct": a("America/Chicago", "US Central"), "central": a("America/Chicago", "US Central"),
        "mst": a("America/Denver", "US Mountain"), "mdt": a("America/Denver", "US Mountain"), "mt": a("America/Denver", "US Mountain"), "mountain": a("America/Denver", "US Mountain"),
        "pst": a("America/Los_Angeles", "US Pacific"), "pdt": a("America/Los_Angeles", "US Pacific"), "pt": a("America/Los_Angeles", "US Pacific"), "pacific": a("America/Los_Angeles", "US Pacific"),
        "akst": a("America/Anchorage", "Alaska"), "akdt": a("America/Anchorage", "Alaska"), "akt": a("America/Anchorage", "Alaska"),
        "hst": a("Pacific/Honolulu", "Hawaii"), "hast": a("Pacific/Honolulu", "Hawaii"),
        "ast": a("America/Halifax", "Atlantic"), "adt": a("America/Halifax", "Atlantic"), "nst": a("America/St_Johns", "Newfoundland"), "ndt": a("America/St_Johns", "Newfoundland"),
        "bst": a("Europe/London", "London", "BST read as British Summer Time"), "wet": a("Europe/Lisbon", "Lisbon"), "west": a("Europe/Lisbon", "Lisbon"),
        "cet": a("Europe/Paris", "Central Europe"), "cest": a("Europe/Paris", "Central Europe"), "eet": a("Europe/Athens", "Eastern Europe"), "eest": a("Europe/Athens", "Eastern Europe"),
        "msk": a("Europe/Moscow", "Moscow"), "trt": a("Europe/Istanbul", "Istanbul"),
        "ist": a("Asia/Kolkata", "India", "IST read as India Standard Time"), "pkt": a("Asia/Karachi", "Pakistan"), "bdt": a("Asia/Dhaka", "Bangladesh"),
        "ict": a("Asia/Bangkok", "Bangkok"), "wib": a("Asia/Jakarta", "Jakarta"), "sgt": a("Asia/Singapore", "Singapore"), "hkt": a("Asia/Hong_Kong", "Hong Kong"),
        "pht": a("Asia/Manila", "Manila"), "jst": a("Asia/Tokyo", "Tokyo"), "kst": a("Asia/Seoul", "Seoul"), "gst": a("Asia/Dubai", "Gulf (Dubai)"),
        "awst": a("Australia/Perth", "Perth"), "acst": a("Australia/Adelaide", "Adelaide"), "acdt": a("Australia/Adelaide", "Adelaide"),
        "aest": a("Australia/Sydney", "Sydney"), "aedt": a("Australia/Sydney", "Sydney"), "aet": a("Australia/Sydney", "Sydney"),
        "nzst": a("Pacific/Auckland", "Auckland"), "nzdt": a("Pacific/Auckland", "Auckland"), "nzt": a("Pacific/Auckland", "Auckland"),
        "sast": a("Africa/Johannesburg", "South Africa"), "eat": a("Africa/Nairobi", "East Africa"), "wat": a("Africa/Lagos", "West Africa"), "cat": a("Africa/Maputo", "Central Africa"),
        "brt": a("America/Sao_Paulo", "São Paulo"), "art": a("America/Argentina/Buenos_Aires", "Buenos Aires"),
    ]

    /// Short names for the zone at a moment, with a "UTC+9" fallback where no short name is in common use.
    static func abbreviation(_ tz: TimeZone, at date: Date) -> String {
        let dst = tz.isDaylightSavingTime(for: date)
        let names: [String: (String, String)] = [
            "America/New_York": ("EST", "EDT"), "America/Toronto": ("EST", "EDT"), "America/Detroit": ("EST", "EDT"),
            "America/Chicago": ("CST", "CDT"), "America/Mexico_City": ("CST", "CST"), "America/Denver": ("MST", "MDT"), "America/Phoenix": ("MST", "MST"),
            "America/Los_Angeles": ("PST", "PDT"), "America/Vancouver": ("PST", "PDT"), "America/Anchorage": ("AKST", "AKDT"), "Pacific/Honolulu": ("HST", "HST"),
            "America/Halifax": ("AST", "ADT"), "America/St_Johns": ("NST", "NDT"),
            "Europe/London": ("GMT", "BST"), "Europe/Dublin": ("GMT", "IST"), "Europe/Lisbon": ("WET", "WEST"),
            "Europe/Paris": ("CET", "CEST"), "Europe/Berlin": ("CET", "CEST"), "Europe/Madrid": ("CET", "CEST"), "Europe/Rome": ("CET", "CEST"),
            "Europe/Amsterdam": ("CET", "CEST"), "Europe/Brussels": ("CET", "CEST"), "Europe/Vienna": ("CET", "CEST"), "Europe/Zurich": ("CET", "CEST"),
            "Europe/Stockholm": ("CET", "CEST"), "Europe/Oslo": ("CET", "CEST"), "Europe/Copenhagen": ("CET", "CEST"), "Europe/Prague": ("CET", "CEST"),
            "Europe/Warsaw": ("CET", "CEST"), "Europe/Budapest": ("CET", "CEST"),
            "Europe/Athens": ("EET", "EEST"), "Europe/Helsinki": ("EET", "EEST"), "Europe/Kyiv": ("EET", "EEST"), "Europe/Kiev": ("EET", "EEST"), "Europe/Bucharest": ("EET", "EEST"),
            "Europe/Moscow": ("MSK", "MSK"), "Europe/Istanbul": ("TRT", "TRT"),
            "Asia/Tokyo": ("JST", "JST"), "Asia/Seoul": ("KST", "KST"), "Asia/Kolkata": ("IST", "IST"), "Asia/Calcutta": ("IST", "IST"), "Asia/Shanghai": ("CST", "CST"),
            "Asia/Hong_Kong": ("HKT", "HKT"), "Asia/Singapore": ("SGT", "SGT"), "Asia/Dubai": ("GST", "GST"), "Asia/Karachi": ("PKT", "PKT"), "Asia/Manila": ("PHT", "PHT"),
            "Asia/Jakarta": ("WIB", "WIB"), "Asia/Bangkok": ("ICT", "ICT"), "Asia/Jerusalem": ("IST", "IDT"),
            "Australia/Sydney": ("AEST", "AEDT"), "Australia/Melbourne": ("AEST", "AEDT"), "Australia/Brisbane": ("AEST", "AEST"), "Australia/Perth": ("AWST", "AWST"),
            "Australia/Adelaide": ("ACST", "ACDT"), "Pacific/Auckland": ("NZST", "NZDT"),
            "Africa/Johannesburg": ("SAST", "SAST"), "Africa/Nairobi": ("EAT", "EAT"), "Africa/Lagos": ("WAT", "WAT"), "Africa/Cairo": ("EET", "EEST"),
            "America/Sao_Paulo": ("BRT", "BRT"), "America/Argentina/Buenos_Aires": ("ART", "ART"),
        ]
        if tz.identifier == "GMT" || (tz.secondsFromGMT(for: date) == 0 && tz.identifier.hasPrefix("GMT")) { return "UTC" }
        if let pair = names[tz.identifier] { return dst ? pair.1 : pair.0 }
        let offset = tz.secondsFromGMT(for: date)
        if offset == 0 { return "UTC" }
        let total = abs(offset) / 60
        let h = total / 60, m = total % 60
        return "UTC" + (offset < 0 ? "−" : "+") + String(h) + (m == 0 ? "" : String(format: ":%02d", m))
    }

    /// Cities and countries people say instead of an official zone name.
    private static let aliases: [String: String] = [
        "nyc": "America/New_York", "new york city": "America/New_York", "ny": "America/New_York", "boston": "America/New_York", "miami": "America/New_York",
        "washington": "America/New_York", "washington dc": "America/New_York", "dc": "America/New_York", "atlanta": "America/New_York", "philadelphia": "America/New_York",
        "orlando": "America/New_York", "florida": "America/New_York", "montreal": "America/Toronto", "ottawa": "America/Toronto",
        "chicago": "America/Chicago", "dallas": "America/Chicago", "houston": "America/Chicago", "austin": "America/Chicago", "texas": "America/Chicago",
        "new orleans": "America/Chicago", "minneapolis": "America/Chicago", "winnipeg": "America/Winnipeg",
        "colorado": "America/Denver", "salt lake city": "America/Denver", "arizona": "America/Phoenix", "calgary": "America/Edmonton",
        "la": "America/Los_Angeles", "los angeles": "America/Los_Angeles", "sf": "America/Los_Angeles", "san francisco": "America/Los_Angeles",
        "bay area": "America/Los_Angeles", "silicon valley": "America/Los_Angeles", "seattle": "America/Los_Angeles", "portland": "America/Los_Angeles",
        "san diego": "America/Los_Angeles", "las vegas": "America/Los_Angeles", "vegas": "America/Los_Angeles", "california": "America/Los_Angeles",
        "hawaii": "Pacific/Honolulu", "alaska": "America/Anchorage", "mexico": "America/Mexico_City", "cdmx": "America/Mexico_City",
        "brazil": "America/Sao_Paulo", "rio": "America/Sao_Paulo", "rio de janeiro": "America/Sao_Paulo", "argentina": "America/Argentina/Buenos_Aires",
        "colombia": "America/Bogota", "peru": "America/Lima", "chile": "America/Santiago", "cuba": "America/Havana",
        "uk": "Europe/London", "united kingdom": "Europe/London", "england": "Europe/London", "britain": "Europe/London", "great britain": "Europe/London", "scotland": "Europe/London",
        "ireland": "Europe/Dublin", "france": "Europe/Paris", "germany": "Europe/Berlin", "spain": "Europe/Madrid", "italy": "Europe/Rome", "netherlands": "Europe/Amsterdam",
        "switzerland": "Europe/Zurich", "sweden": "Europe/Stockholm", "norway": "Europe/Oslo", "denmark": "Europe/Copenhagen", "finland": "Europe/Helsinki",
        "poland": "Europe/Warsaw", "portugal": "Europe/Lisbon", "greece": "Europe/Athens", "austria": "Europe/Vienna", "belgium": "Europe/Brussels",
        "czechia": "Europe/Prague", "hungary": "Europe/Budapest", "romania": "Europe/Bucharest", "ukraine": "Europe/Kyiv", "kiev": "Europe/Kyiv",
        "russia": "Europe/Moscow", "turkey": "Europe/Istanbul", "israel": "Asia/Jerusalem", "tel aviv": "Asia/Jerusalem",
        "uae": "Asia/Dubai", "abu dhabi": "Asia/Dubai", "saudi arabia": "Asia/Riyadh", "qatar": "Asia/Qatar", "egypt": "Africa/Cairo",
        "india": "Asia/Kolkata", "mumbai": "Asia/Kolkata", "delhi": "Asia/Kolkata", "new delhi": "Asia/Kolkata", "bangalore": "Asia/Kolkata", "bengaluru": "Asia/Kolkata",
        "chennai": "Asia/Kolkata", "hyderabad": "Asia/Kolkata", "pakistan": "Asia/Karachi", "bangladesh": "Asia/Dhaka", "nepal": "Asia/Kathmandu", "sri lanka": "Asia/Colombo",
        "china": "Asia/Shanghai", "beijing": "Asia/Shanghai", "shenzhen": "Asia/Shanghai", "taiwan": "Asia/Taipei", "hk": "Asia/Hong_Kong",
        "japan": "Asia/Tokyo", "osaka": "Asia/Tokyo", "kyoto": "Asia/Tokyo", "korea": "Asia/Seoul", "south korea": "Asia/Seoul",
        "thailand": "Asia/Bangkok", "vietnam": "Asia/Ho_Chi_Minh", "hanoi": "Asia/Ho_Chi_Minh", "saigon": "Asia/Ho_Chi_Minh", "indonesia": "Asia/Jakarta", "bali": "Asia/Makassar",
        "philippines": "Asia/Manila", "malaysia": "Asia/Kuala_Lumpur", "kl": "Asia/Kuala_Lumpur",
        "australia": "Australia/Sydney", "canberra": "Australia/Sydney", "nz": "Pacific/Auckland", "new zealand": "Pacific/Auckland", "wellington": "Pacific/Auckland",
        "south africa": "Africa/Johannesburg", "cape town": "Africa/Johannesburg", "kenya": "Africa/Nairobi", "nigeria": "Africa/Lagos", "morocco": "Africa/Casablanca",
        "ethiopia": "Africa/Addis_Ababa", "ghana": "Africa/Accra", "iceland": "Atlantic/Reykjavik",
    ]

    // MARK: Regex helper

    /// Captures by index (and by name when given) from the first match; groups that didn't take part are nil.
    private struct Captures {
        var byIndex: [Int: String]
        var byName: [String: String]
        subscript(_ i: Int) -> String? { byIndex[i] }
        subscript(_ n: String) -> String? { byName[n] }
    }

    private static func capture(_ pattern: String, _ text: String, names: [String] = []) -> Captures? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        var byIndex: [Int: String] = [:], byName: [String: String] = [:]
        for i in 0..<m.numberOfRanges where m.range(at: i).location != NSNotFound { byIndex[i] = ns.substring(with: m.range(at: i)) }
        for n in names { let r = m.range(withName: n); if r.location != NSNotFound { byName[n] = ns.substring(with: r) } }
        return Captures(byIndex: byIndex, byName: byName)
    }
}
