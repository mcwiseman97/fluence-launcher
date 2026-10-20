import AppKit
import CoreLocation
import MapKit
import Observation

/// What the sky is doing, from an Open-Meteo WMO weather code. Drives the symbol and the painted sky.
enum SkyCondition: String, Codable, Sendable {
    case clear, partlyCloudy, cloudy, fog, drizzle, rain, snow, thunder

    init(code: Int) {
        switch code {
        case 0, 1: self = .clear
        case 2: self = .partlyCloudy
        case 3: self = .cloudy
        case 45, 48: self = .fog
        case 51...57: self = .drizzle
        case 61...67, 80...82: self = .rain
        case 71...77, 85, 86: self = .snow
        case 95...99: self = .thunder
        default: self = .cloudy
        }
    }

    func symbol(isDay: Bool) -> String {
        switch self {
        case .clear: isDay ? "sun.max.fill" : "moon.stars.fill"
        case .partlyCloudy: isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case .cloudy: "cloud.fill"
        case .fog: "cloud.fog.fill"
        case .drizzle: "cloud.drizzle.fill"
        case .rain: "cloud.rain.fill"
        case .snow: "cloud.snow.fill"
        case .thunder: "cloud.bolt.rain.fill"
        }
    }

    var title: String {
        switch self {
        case .clear: String(localized: "Clear")
        case .partlyCloudy: String(localized: "Partly Cloudy")
        case .cloudy: String(localized: "Cloudy")
        case .fog: String(localized: "Fog")
        case .drizzle: String(localized: "Drizzle")
        case .rain: String(localized: "Rain")
        case .snow: String(localized: "Snow")
        case .thunder: String(localized: "Thunderstorms")
        }
    }
}

struct WeatherReport: Codable, Equatable, Sendable {
    struct Hour: Codable, Equatable, Sendable, Identifiable {
        var time: Date
        var temperature: Double
        var code: Int
        var precipitationChance: Int
        var isDay: Bool
        var id: Date { time }
    }

    struct Day: Codable, Equatable, Sendable, Identifiable {
        var date: Date
        var code: Int
        var high: Double
        var low: Double
        var precipitationChance: Int
        var uvMax: Double
        var sunrise: Date?
        var sunset: Date?
        var id: Date { date }
    }

    var place: String
    /// The place's own time zone, for naming its days.
    var timeZone: String
    var fetched: Date
    var temperature: Double
    var feelsLike: Double
    var humidity: Int
    var windSpeed: Double
    var windDirection: Int
    var uvIndex: Double
    var pressure: Double
    var cloudCover: Int
    var code: Int
    var isDay: Bool
    var hours: [Hour]
    var days: [Day]
    var usesFahrenheit: Bool
    /// "mph" or "km/h".
    var windUnit: String

    var condition: SkyCondition { SkyCondition(code: code) }

    /// A calendar on the place's clock.
    var placeCalendar: Calendar {
        var calendar = Calendar.current
        calendar.timeZone = TimeZone(identifier: timeZone) ?? .current
        return calendar
    }

    /// "Today", or the weekday, as the place counts days.
    func dayName(_ day: Day) -> String {
        if placeCalendar.isDateInToday(day.date) { return String(localized: "Today") }
        var style = Date.FormatStyle.dateTime.weekday(.abbreviated)
        style.timeZone = placeCalendar.timeZone
        return day.date.formatted(style)
    }

    /// The next twelve hours starting with the current one.
    var upcomingHours: [Hour] {
        let now = Date().addingTimeInterval(-3600)
        return Array(hours.filter { $0.time > now }.prefix(12))
    }
}

struct WeatherPlace: Codable, Equatable, Identifiable, Sendable {
    var name: String
    var detail: String
    var latitude: Double
    var longitude: Double
    var id: String { "\(latitude),\(longitude)" }
}

/// Live forecasts from Open-Meteo (free, no key, no account). The place is one chosen in Settings, or this Mac's
/// location when that is switched on and allowed. The last forecast is kept so the notch has something at launch.
@MainActor
@Observable
final class WeatherService: NSObject, CLLocationManagerDelegate {
    static let shared = WeatherService()
    private static let cacheKey = "notchWeatherCache"

    private(set) var report: WeatherReport?
    private(set) var loading = false
    private(set) var problem: String?
    private(set) var locationDenied = false

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var locationManager: CLLocationManager?
    @ObservationIgnored private var located: CLLocationCoordinate2D?
    @ObservationIgnored private var locatedName = ""
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?

    private override init() {
        super.init()
        report = UserDefaults.standard.data(forKey: Self.cacheKey).flatMap { try? JSONDecoder().decode(WeatherReport.self, from: $0) }
    }

    func start() {
        guard timer == nil else { return }
        refresh()
        let timer = Timer(timeInterval: 20 * 60, repeats: true) { _ in
            FeatureMeter.shared.time(.notchWeather) { MainActor.assumeIsolated { WeatherService.shared.refresh() } }
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { WeatherService.shared.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        locationManager?.stopUpdatingLocation()
    }

    var hasPlace: Bool {
        let prefs = NotchPreferences.shared.data
        return prefs.weatherUsesCurrentLocation || (prefs.weatherLatitude != nil && prefs.weatherLongitude != nil)
    }

    private var usesFahrenheit: Bool {
        switch NotchPreferences.shared.data.temperatureUnit {
        case .celsius: false
        case .fahrenheit: true
        case .automatic: Locale.current.measurementSystem == .us
        }
    }

    func refresh() {
        let prefs = NotchPreferences.shared.data
        if prefs.weatherUsesCurrentLocation {
            if let located { fetch(latitude: located.latitude, longitude: located.longitude, place: locatedName) } else { requestLocation() }
            return
        }
        guard let latitude = prefs.weatherLatitude, let longitude = prefs.weatherLongitude else {
            problem = nil
            return
        }
        fetch(latitude: latitude, longitude: longitude, place: prefs.weatherPlaceName)
    }

    // MARK: Forecast

    private func fetch(latitude: Double, longitude: Double, place: String) {
        guard (-90...90).contains(latitude), (-180...180).contains(longitude), !loading else { return }
        loading = true
        let fahrenheit = usesFahrenheit
        Task {
            defer { loading = false }
            do {
                let report = try await Self.download(latitude: latitude, longitude: longitude, place: place, fahrenheit: fahrenheit)
                self.report = report
                problem = nil
                if let data = try? JSONEncoder().encode(report) { UserDefaults.standard.set(data, forKey: Self.cacheKey) }
            } catch {
                problem = String(localized: "Couldn't update the weather: \(error.localizedDescription)")
            }
        }
    }

    nonisolated private static func download(latitude: Double, longitude: Double, place: String, fahrenheit: Bool) async throws -> WeatherReport {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            .init(name: "latitude", value: String(format: "%.4f", latitude)),
            .init(name: "longitude", value: String(format: "%.4f", longitude)),
            .init(name: "current", value: "temperature_2m,relative_humidity_2m,apparent_temperature,is_day,weather_code,cloud_cover,pressure_msl,wind_speed_10m,wind_direction_10m,uv_index"),
            .init(name: "hourly", value: "temperature_2m,weather_code,precipitation_probability,is_day"),
            .init(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,uv_index_max,sunrise,sunset"),
            .init(name: "timezone", value: "auto"),
            .init(name: "forecast_days", value: "7"),
            .init(name: "timeformat", value: "unixtime"),
            .init(name: "temperature_unit", value: fahrenheit ? "fahrenheit" : "celsius"),
            .init(name: "wind_speed_unit", value: fahrenheit ? "mph" : "kmh"),
        ]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let current = json["current"] as? [String: Any],
              let hourly = json["hourly"] as? [String: Any], let daily = json["daily"] as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        func double(_ object: [String: Any], _ key: String) -> Double { (object[key] as? NSNumber)?.doubleValue ?? 0 }
        func doubles(_ object: [String: Any], _ key: String) -> [Double] { (object[key] as? [Any])?.map { ($0 as? NSNumber)?.doubleValue ?? 0 } ?? [] }
        let hourTimes = doubles(hourly, "time"), hourTemps = doubles(hourly, "temperature_2m"), hourCodes = doubles(hourly, "weather_code")
        let hourRain = doubles(hourly, "precipitation_probability"), hourDay = doubles(hourly, "is_day")
        let hours = hourTimes.indices.map { index in
            WeatherReport.Hour(time: Date(timeIntervalSince1970: hourTimes[index]),
                               temperature: hourTemps[safe: index] ?? 0, code: Int(hourCodes[safe: index] ?? 0),
                               precipitationChance: Int(hourRain[safe: index] ?? 0), isDay: (hourDay[safe: index] ?? 1) > 0)
        }
        let dayTimes = doubles(daily, "time"), dayCodes = doubles(daily, "weather_code"), highs = doubles(daily, "temperature_2m_max")
        let lows = doubles(daily, "temperature_2m_min"), dayRain = doubles(daily, "precipitation_probability_max"), uv = doubles(daily, "uv_index_max")
        let sunrises = doubles(daily, "sunrise"), sunsets = doubles(daily, "sunset")
        // Daily times are midnight at the place, which can be a different day than on this Mac.
        let days = dayTimes.indices.map { index in
            WeatherReport.Day(date: Date(timeIntervalSince1970: dayTimes[index]), code: Int(dayCodes[safe: index] ?? 0),
                              high: highs[safe: index] ?? 0, low: lows[safe: index] ?? 0,
                              precipitationChance: Int(dayRain[safe: index] ?? 0), uvMax: uv[safe: index] ?? 0,
                              sunrise: sunrises[safe: index].map(Date.init(timeIntervalSince1970:)),
                              sunset: sunsets[safe: index].map(Date.init(timeIntervalSince1970:)))
        }
        return WeatherReport(place: place, timeZone: json["timezone"] as? String ?? TimeZone.current.identifier, fetched: Date(), temperature: double(current, "temperature_2m"),
                             feelsLike: double(current, "apparent_temperature"), humidity: Int(double(current, "relative_humidity_2m")),
                             windSpeed: double(current, "wind_speed_10m"), windDirection: Int(double(current, "wind_direction_10m")),
                             uvIndex: double(current, "uv_index"), pressure: double(current, "pressure_msl"),
                             cloudCover: Int(double(current, "cloud_cover")), code: Int(double(current, "weather_code")),
                             isDay: double(current, "is_day") > 0, hours: hours, days: days, usesFahrenheit: fahrenheit,
                             windUnit: fahrenheit ? "mph" : "km/h")
    }

    // MARK: Places

    /// Finds places by name with Open-Meteo's geocoder.
    nonisolated static func search(_ query: String) async -> [WeatherPlace] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        components.queryItems = [.init(name: "name", value: String(trimmed.prefix(80))), .init(name: "count", value: "8"),
                                 .init(name: "language", value: Locale.current.language.languageCode?.identifier ?? "en"),
                                 .init(name: "format", value: "json")]
        guard let url = components.url, let (data, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else { return [] }
        return results.compactMap { item in
            guard let name = item["name"] as? String, let latitude = (item["latitude"] as? NSNumber)?.doubleValue,
                  let longitude = (item["longitude"] as? NSNumber)?.doubleValue else { return nil }
            let detail = [item["admin1"] as? String, item["country"] as? String].compactMap { $0 }.joined(separator: ", ")
            return WeatherPlace(name: name, detail: detail, latitude: latitude, longitude: longitude)
        }
    }

    func choose(_ place: WeatherPlace) {
        NotchPreferences.shared.data.weatherPlaceName = place.name
        NotchPreferences.shared.data.weatherLatitude = place.latitude
        NotchPreferences.shared.data.weatherLongitude = place.longitude
        NotchPreferences.shared.data.weatherUsesCurrentLocation = false
        report = nil
        refresh()
    }

    // MARK: Location

    func requestLocation() {
        let manager = locationManager ?? CLLocationManager()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        locationManager = manager
        switch manager.authorizationStatus {
        case .notDetermined:
            NSApp.activate(ignoringOtherApps: true)
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            locationDenied = true
            problem = String(localized: "Location is off for Fluence. Choose a place instead, or allow it in System Settings › Privacy & Security › Location Services.")
        default:
            manager.requestLocation()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.locationDenied = status == .denied || status == .restricted
            if status == .authorizedAlways || status == .authorized { self.locationManager?.requestLocation() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in
            self.located = location.coordinate
            var name: String?
            if let request = MKReverseGeocodingRequest(location: location), let item = try? await request.mapItems.first {
                name = item.addressRepresentations?.cityName ?? item.name
            }
            self.locatedName = name ?? String(localized: "Current Location")
            self.fetch(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude, place: self.locatedName)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            self.problem = String(localized: "Couldn't find this Mac's location: \(error.localizedDescription)")
        }
    }

    // MARK: Formatting

    func temperature(_ value: Double) -> String { "\(Int(value.rounded()))°" }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
