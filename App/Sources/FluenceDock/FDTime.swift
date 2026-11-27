import Foundation

/// Every clock time the dock shows goes through here, so one setting ("Use 24-Hour Time", off by default) covers the
/// clock faces, their panels, the weather strip and sunrise and sunset. Dates and countdowns are not affected.
@MainActor
enum FDTime {
    static var use24: Bool { FDStore.shared.s.use24Hour }

    /// The user's locale with the hour cycle fixed to the setting, whatever the region's default is.
    private static var locale: Locale {
        var parts = Locale.Components(locale: .current)
        parts.hourCycle = use24 ? .zeroToTwentyThree : .oneToTwelve
        return Locale(components: parts)
    }

    /// "3:38 PM" (or "15:38"). `ampm: false` drops AM/PM where a small tile has no room for it.
    static func string(_ date: Date, seconds: Bool = false, ampm: Bool = true, timeZone: TimeZone = .current) -> String {
        if !use24, !ampm {
            let c = Calendar.current.dateComponents(in: timeZone, from: date)
            let base = "\(hour(date, timeZone: timeZone)):" + String(format: "%02d", c.minute ?? 0)
            return seconds ? base + ":" + String(format: "%02d", c.second ?? 0) : base
        }
        var style = Date.FormatStyle(locale: locale, timeZone: timeZone)
            .hour(use24 ? .twoDigits(amPM: .omitted) : .defaultDigits(amPM: .abbreviated))
            .minute(.twoDigits)
        if seconds { style = style.second(.twoDigits) }
        return date.formatted(style)
    }

    /// The hour alone, as a clock face writes it: 1 to 12, or 00 to 23.
    static func hour(_ date: Date, timeZone: TimeZone = .current) -> String {
        let h = Calendar.current.dateComponents(in: timeZone, from: date).hour ?? 0
        return label(hour: h)
    }

    private static func label(hour h: Int) -> String {
        use24 ? String(format: "%02d", h) : String(h % 12 == 0 ? 12 : h % 12)
    }

    /// An hour in a forecast strip: "3 PM" or "15 h".
    static func forecastHour(_ h: Int) -> String {
        use24 ? "\(h) h" : "\(label(hour: h)) \(h < 12 ? "AM" : "PM")"
    }

    /// Re-writes a service's "HH:mm" (sunrise, sunset) in the chosen style.
    static func clock(_ hhmm: String?) -> String {
        guard let hhmm else { return "—" }
        let parts = hhmm.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return hhmm }
        if use24 { return hhmm }
        return "\(label(hour: parts[0])):" + String(format: "%02d", parts[1]) + (parts[0] < 12 ? " AM" : " PM")
    }
}
