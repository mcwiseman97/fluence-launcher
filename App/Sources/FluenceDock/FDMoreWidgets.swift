import AppKit
import CoreAudio
import Observation
import SwiftUI

@MainActor
extension FDBuiltInWidgets {
    static var more: [DockWidget] { [weather, clipboard, micMute, screenshots, habits, ringClock, pixelClock] }

    // MARK: Weather (Open-Meteo; the city you type is the only thing sent)

    static let weather = DockWidget(
        id: "fd-weather", title: "Weather", symbol: "cloud.sun",
        tile: { AnyView(FDWeatherTile()) },
        detail: { AnyView(FDWeatherPanel()) },
        detailSize: CGSize(width: 280, height: 380),
        bare: true
    )

    // MARK: Clipboard

    static let clipboard = DockWidget(
        id: "fd-clipboard", title: "Clipboard", symbol: "doc.on.clipboard",
        tile: { AnyView(FDClipTile()) },
        detail: { AnyView(FDPanelContent(title: "Clipboard History", symbol: "doc.on.clipboard") {
            let clips = FDClipboard.shared.items
            ScrollView {
                VStack(spacing: 4) {
                    if clips.isEmpty { Text("Copied text shows up here.").foregroundStyle(.secondary) }
                    ForEach(Array(clips.enumerated()), id: \.offset) { _, t in
                        Button { FDClipboard.shared.copy(t); FDController.shared.features.widgets.close() } label: {
                            Text(t).font(.system(size: 12)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).padding(8).cardBackground()
                        }.buttonStyle(.plain)
                    }
                }
            }
        }) },
        detailSize: CGSize(width: 340, height: 380)
    )

    // MARK: Mic mute

    static let micMute = DockWidget(
        id: "fd-mic-mute", title: "Mic Mute", symbol: "mic",
        tile: { AnyView(TimelineView(.periodic(from: .now, by: 2)) { _ in
            DockTileLabel(symbol: FDMic.muted ? "mic.slash.fill" : "mic.fill", caption: FDMic.muted ? "Muted" : "Live", tint: FDMic.muted ? .red : nil)
        }) },
        detail: { AnyView(FDMicDetail()) },
        detailSize: CGSize(width: 280, height: 150)
    )

    // MARK: Screenshots

    static let screenshots = DockWidget(
        id: "fd-screenshots", title: "Screenshots", symbol: "camera.viewfinder",
        tile: { AnyView(DockTileLabel(symbol: "camera.viewfinder", caption: "Shots")) },
        detail: { AnyView(FDPanelContent(title: "Recent Screenshots", symbol: "camera.viewfinder") {
            let shots = FDScreenshots.recent()
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    if shots.isEmpty { Text("No screenshots found.").foregroundStyle(.secondary) }
                    ForEach(shots, id: \.path) { u in
                        Button { NSWorkspace.shared.open(u); FDController.shared.features.widgets.close() } label: {
                            Image(nsImage: NSImage(contentsOf: u) ?? NSImage()).resizable().scaledToFill().frame(height: 70).clipShape(RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain)
                    }
                }
            }
        }) },
        detailSize: CGSize(width: 340, height: 300)
    )

    // MARK: Habits

    static let habits = DockWidget(
        id: "fd-habits", title: "Habit Tracker", symbol: "checkmark.circle",
        tile: { AnyView(FDHabitTile()) },
        detail: { AnyView(FDHabitsDetail()) },
        detailSize: CGSize(width: 320, height: 320)
    )

    // MARK: More clocks

    static let ringClock = DockWidget(
        id: "fd-clock-ring", title: "Ring Clock", symbol: "circle.circle",
        tile: { AnyView(FDFaceTile(showsTime: true) { AnyView(RingFace(date: $0)) }) },
        detail: { AnyView(FDPanelContent(title: "Ring Clock", symbol: "circle.circle") {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in RingFace(date: ctx.date).frame(width: 200, height: 200).frame(maxWidth: .infinity) }
        }) },
        detailSize: CGSize(width: 300, height: 300)
    )

    static let pixelClock = DockWidget(
        id: "fd-clock-pixel", title: "Pixel Clock", symbol: "square.grid.3x3",
        tile: { AnyView(FDPixelClockTile()) },
        detail: { AnyView(FDPanelContent(title: "Pixel Clock", symbol: "square.grid.3x3") {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(FDTime.string(ctx.date, seconds: true)).minimumScaleFactor(0.4).lineLimit(1).font(.system(size: 46, weight: .bold, design: .monospaced)).foregroundStyle(.green).shadow(color: .green.opacity(0.7), radius: 6).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }) },
        detailSize: CGSize(width: 340, height: 180)
    )
}

struct RingFace: View {
    let date: Date
    var body: some View {
        let c = Calendar.current
        let h = Double(c.component(.hour, from: date) % 12) / 12 + Double(c.component(.minute, from: date)) / 720
        let m = Double(c.component(.minute, from: date)) / 60
        let s = Double(c.component(.second, from: date)) / 60
        ZStack {
            ring(1.0, s, .red)
            ring(0.74, m, .yellow)
            ring(0.48, h, .green)
        }
    }
    private func ring(_ scale: CGFloat, _ v: Double, _ color: Color) -> some View {
        GeometryReader { g in
            let d = min(g.size.width, g.size.height) * scale
            ZStack {
                Circle().stroke(color.opacity(0.2), lineWidth: max(3, d * 0.07))
                Circle().trim(from: 0, to: max(0.003, v)).stroke(color, style: StrokeStyle(lineWidth: max(3, d * 0.07), lineCap: .round)).rotationEffect(.degrees(-90))
            }.frame(width: d, height: d).position(x: g.size.width / 2, y: g.size.height / 2)
        }
    }
}

// MARK: - Weather

@MainActor
@Observable
final class FDWeather {
    static let shared = FDWeather()
    struct Hour: Identifiable { let id: Int; let hour: Int; let code: Int; let temp: Double }
    struct Day: Identifiable { let id: Int; let label: String; let code: Int; let low: Double; let high: Double }
    var city: String = UserDefaults.standard.string(forKey: "fdd.weather.city") ?? ""
    var temp: Double?
    var feels: Double?
    var code = 0
    var hours: [Hour] = []
    var days: [Day] = []
    var place = ""
    var error: String?
    var isDay = true
    var humidity: Int?
    var wind: Double?
    var uv: Double?
    var rainChance: Int?
    var sunriseDate: Date?
    var sunsetDate: Date?
    var sunrise: String?
    var sunset: String?
    var sunProgress: Double {
        guard let a = sunrise, let b = sunset else { return 0.5 }
        func minutes(_ s: String) -> Double { let p = s.split(separator: ":").compactMap { Double($0) }; return p.count == 2 ? p[0] * 60 + p[1] : 0 }
        let now = Double(Calendar.current.component(.hour, from: Date()) * 60 + Calendar.current.component(.minute, from: Date()))
        let lo = minutes(a), hi = minutes(b)
        return hi > lo ? (now - lo) / (hi - lo) : 0.5
    }
    @ObservationIgnored private var fetched = Date.distantPast
    @ObservationIgnored private var task: Task<Void, Never>?

    static func symbol(_ code: Int) -> String {
        switch code {
        case 0: "sun.max.fill"; case 1, 2: "cloud.sun.fill"; case 3: "cloud.fill"; case 45, 48: "cloud.fog.fill"
        case 51...57: "cloud.drizzle.fill"; case 61...67, 80...82: "cloud.rain.fill"; case 71...77, 85, 86: "cloud.snow.fill"; case 95...99: "cloud.bolt.rain.fill"
        default: "cloud.sun.fill" }
    }
    static func text(_ code: Int) -> String {
        switch code {
        case 0: "Clear"; case 1: "Mostly Clear"; case 2: "Partly Cloudy"; case 3: "Overcast"; case 45, 48: "Fog"
        case 51...57: "Drizzle"; case 61...67: "Rain"; case 80...82: "Showers"; case 71...77, 85, 86: "Snow"; case 95...99: "Thunderstorms"
        default: "—" }
    }
    var symbol: String { Self.symbol(code) }
    /// Sky colours for the current weather.
    var palette: [Color] {
        switch code {
        case 0, 1: [Color(red: 0.18, green: 0.52, blue: 0.95), Color(red: 0.36, green: 0.70, blue: 1.0)]
        case 2, 3, 45, 48: [Color(red: 0.36, green: 0.45, blue: 0.60), Color(red: 0.52, green: 0.60, blue: 0.72)]
        case 71...77, 85, 86: [Color(red: 0.45, green: 0.58, blue: 0.75), Color(red: 0.70, green: 0.80, blue: 0.92)]
        default: [Color(red: 0.22, green: 0.32, blue: 0.52), Color(red: 0.34, green: 0.44, blue: 0.64)]
        }
    }

    func setCity(_ c: String) {
        city = c
        UserDefaults.standard.set(c, forKey: "fdd.weather.city")
        fetched = .distantPast
        refreshIfNeeded()
    }

    func refreshIfNeeded() {
        guard !city.isEmpty, Date().timeIntervalSince(fetched) > 900, task == nil else { return }
        let name = city
        task = Task { [weak self] in
            defer { self?.task = nil }
            do {
                var gc = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
                gc.queryItems = [URLQueryItem(name: "name", value: name), URLQueryItem(name: "count", value: "1")]
                let (gd, _) = try await URLSession.shared.data(from: gc.url!)
                guard let g = (try JSONSerialization.jsonObject(with: gd) as? [String: Any])?["results"] as? [[String: Any]], let first = g.first,
                      let lat = first["latitude"] as? Double, let lon = first["longitude"] as? Double else { self?.error = "City not found"; return }
                var fc = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
                fc.queryItems = [URLQueryItem(name: "latitude", value: "\(lat)"), URLQueryItem(name: "longitude", value: "\(lon)"),
                                 URLQueryItem(name: "current", value: "temperature_2m,apparent_temperature,weather_code,is_day,relative_humidity_2m,wind_speed_10m"),
                                 URLQueryItem(name: "hourly", value: "temperature_2m,weather_code"),
                                 URLQueryItem(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset,uv_index_max,precipitation_probability_max"),
                                 URLQueryItem(name: "temperature_unit", value: Locale.current.measurementSystem == .us ? "fahrenheit" : "celsius"),
                                 URLQueryItem(name: "timezone", value: "auto"), URLQueryItem(name: "forecast_days", value: "5")]
                let (fd, _) = try await URLSession.shared.data(from: fc.url!)
                guard let root = try JSONSerialization.jsonObject(with: fd) as? [String: Any], let cur = root["current"] as? [String: Any] else { return }
                self?.temp = cur["temperature_2m"] as? Double
                self?.feels = cur["apparent_temperature"] as? Double
                self?.code = cur["weather_code"] as? Int ?? 0
                self?.isDay = (cur["is_day"] as? Int ?? 1) == 1
                self?.humidity = (cur["relative_humidity_2m"] as? Double).map { Int($0.rounded()) }
                self?.wind = cur["wind_speed_10m"] as? Double
                let offset = root["utc_offset_seconds"] as? Int ?? 0
                if let h = root["hourly"] as? [String: Any], let times = h["time"] as? [String], let temps = h["temperature_2m"] as? [Double], let codes = h["weather_code"] as? [Int] {
                    // "Now" in the city's own clock, so the strip starts at the next hour there.
                    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd'T'HH:00"; f.timeZone = TimeZone(secondsFromGMT: offset)
                    let nowCity = f.string(from: Date())
                    var out: [Hour] = []
                    for (i, t) in times.enumerated() where t >= nowCity {
                        let hour = Int(t.suffix(5).prefix(2)) ?? 0
                        out.append(Hour(id: i, hour: hour, code: codes[i], temp: temps[i]))
                        if out.count == 5 { break }
                    }
                    self?.hours = out
                }
                if let d = root["daily"] as? [String: Any], let times = d["time"] as? [String], let hi = d["temperature_2m_max"] as? [Double], let lo = d["temperature_2m_min"] as? [Double], let codes = d["weather_code"] as? [Int] {
                    let parser = DateFormatter(); parser.dateFormat = "yyyy-MM-dd"
                    self?.days = times.enumerated().map { i, t in
                        let label = i == 0 ? "Today" : (parser.date(from: t).map { $0.formatted(.dateTime.weekday(.wide)) } ?? t)
                        return Day(id: i, label: label, code: codes[i], low: lo[i], high: hi[i])
                    }
                }
                if let d = root["daily"] as? [String: Any] {
                    func clock(_ a: Any?) -> String? { (a as? [String])?.first.flatMap { $0.split(separator: "T").last.map(String.init) } }
                    self?.sunrise = clock(d["sunrise"]); self?.sunset = clock(d["sunset"])
                    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd'T'HH:mm"; f.timeZone = TimeZone(secondsFromGMT: offset)
                    self?.sunriseDate = (d["sunrise"] as? [String])?.first.flatMap { f.date(from: $0) }
                    self?.sunsetDate = (d["sunset"] as? [String])?.first.flatMap { f.date(from: $0) }
                    self?.uv = (d["uv_index_max"] as? [Double])?.first
                    self?.rainChance = (d["precipitation_probability_max"] as? [Int])?.first
                }
                self?.place = first["name"] as? String ?? name
                self?.error = nil
                self?.fetched = Date()
            } catch { self?.error = "Couldn't load the weather" }
        }
    }
}

// MARK: - Clipboard, mic, screenshots, habits

@MainActor
@Observable
final class FDClipboard {
    static let shared = FDClipboard()
    var items: [String] = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var count = NSPasteboard.general.changeCount

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
        poll()
    }

    private func poll() {
        let pb = NSPasteboard.general
        guard pb.changeCount != count else { return }
        count = pb.changeCount
        // Password managers mark what they copy; never keep those.
        let types = pb.types?.map(\.rawValue) ?? []
        guard !types.contains("org.nspasteboard.ConcealedType"), !types.contains("org.nspasteboard.TransientType"),
              let s = pb.string(forType: .string), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        items.removeAll { $0 == s }
        items.insert(String(s.prefix(500)), at: 0)
        if items.count > 15 { items.removeLast() }
    }

    func copy(_ t: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(t, forType: .string)
        count = NSPasteboard.general.changeCount
    }
}

enum FDMic {
    private static func device() -> AudioObjectID {
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id)
        return id
    }
    private static var addr: AudioObjectPropertyAddress { AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain) }
    static var muted: Bool {
        var v = Float32(1); var size = UInt32(4); var a = addr
        guard AudioObjectGetPropertyData(device(), &a, 0, nil, &size, &v) == noErr else { return false }
        return v < 0.01
    }
    static func set(muted: Bool) {
        var v: Float32 = muted ? 0 : 0.8; var a = addr
        AudioObjectSetPropertyData(device(), &a, 0, nil, 4, &v)
    }
}

struct FDMicDetail: View {
    @State private var muted = FDMic.muted
    var body: some View {
        FDPanelContent(title: "Microphone", symbol: "mic") {
            VStack(spacing: 10) {
                Image(systemName: muted ? "mic.slash.fill" : "mic.fill").font(.system(size: 32)).foregroundStyle(muted ? .red : .primary)
                Button(muted ? "Unmute" : "Mute") { FDMic.set(muted: !muted); muted = FDMic.muted }.buttonStyle(.borderedProminent)
            }.frame(maxWidth: .infinity)
        }
    }
}

enum FDScreenshots {
    static func recent() -> [URL] {
        let loc = (UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location") as NSString?)?.expandingTildeInPath
        let dir = URL(fileURLWithPath: loc ?? NSHomeDirectory() + "/Desktop")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)) ?? []
        return files.filter { $0.lastPathComponent.lowercased().hasPrefix("screenshot") || $0.lastPathComponent.lowercased().hasPrefix("screen shot") }
            .filter { ["png", "jpg", "heic"].contains($0.pathExtension.lowercased()) }
            .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .prefix(9).map { $0 }
    }
}

@MainActor
@Observable
final class FDHabits {
    static let shared = FDHabits()
    struct Habit: Codable, Identifiable {
        var id = UUID()
        var name: String
        var days: [String] = []
    }
    var habits: [Habit] = [] { didSet { if let d = try? JSONEncoder().encode(habits) { UserDefaults.standard.set(d, forKey: "fdd.habits") } } }
    init() { if let d = UserDefaults.standard.data(forKey: "fdd.habits"), let h = try? JSONDecoder().decode([Habit].self, from: d) { habits = h } }
    static var today: String { Date().formatted(.iso8601.year().month().day()) }
    var doneToday: Int { habits.filter { $0.days.contains(Self.today) }.count }
    func toggle(_ id: UUID) {
        guard let i = habits.firstIndex(where: { $0.id == id }) else { return }
        if habits[i].days.contains(Self.today) { habits[i].days.removeAll { $0 == Self.today } } else { habits[i].days.append(Self.today) }
    }
    func streak(_ h: Habit) -> Int {
        var n = 0
        var d = Date()
        while h.days.contains(d.formatted(.iso8601.year().month().day())) { n += 1; d = Calendar.current.date(byAdding: .day, value: -1, to: d)! }
        return n
    }
}

struct FDHabitsDetail: View {
    @State private var name = ""
    var body: some View {
        let h = FDHabits.shared
        FDPanelContent(title: "Habits", symbol: "checkmark.circle") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(h.habits) { habit in
                    HStack {
                        Button { h.toggle(habit.id) } label: { Image(systemName: habit.days.contains(FDHabits.today) ? "checkmark.circle.fill" : "circle").font(.system(size: 18)) }.buttonStyle(.plain)
                        Text(habit.name)
                        Spacer()
                        Text("\(h.streak(habit)) day streak").font(.caption).foregroundStyle(.secondary)
                        Button { h.habits.removeAll { $0.id == habit.id } } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    TextField("New habit", text: $name).textFieldStyle(.roundedBorder).onSubmit(add)
                    Button("Add", action: add)
                }
                Spacer(minLength: 0)
            }
        }
    }
    private func add() { let t = name.trimmingCharacters(in: .whitespaces); guard !t.isEmpty else { return }; FDHabits.shared.habits.append(.init(name: t)); name = "" }
}

// MARK: - Batch 5 widgets

@MainActor
extension FDBuiltInWidgets {
    static var batch5: [DockWidget] { [todos, thermal, emoji, wallpaper, overlapClock] }

    static let todos = DockWidget(
        id: "fd-todos", title: "To-Dos", symbol: "checklist",
        tile: { AnyView(FDTodoTile()) },
        detail: { AnyView(FDTodosDetail()) },
        detailSize: CGSize(width: 320, height: 340)
    )

    static let thermal = DockWidget(
        id: "fd-thermal", title: "Thermal State", symbol: "thermometer.medium",
        tile: { AnyView(FDThermalTile()) },
        detail: { AnyView(FDPanelContent(title: "Thermal State", symbol: "thermometer.medium") {
            VStack(alignment: .leading, spacing: 6) {
                Text(FDBuiltInWidgets.thermalName(ProcessInfo.processInfo.thermalState)).font(.title2.weight(.semibold))
                Text("macOS reports a thermal pressure level rather than a temperature. Nominal means the Mac is cool enough to run at full speed.").font(.caption).foregroundStyle(.secondary)
            }
        }) },
        detailSize: CGSize(width: 300, height: 150)
    )
    static func thermalName(_ s: ProcessInfo.ThermalState) -> String {
        switch s { case .nominal: "Cool"; case .fair: "Warm"; case .serious: "Hot"; case .critical: "Critical"; @unknown default: "—" }
    }

    static let emoji = DockWidget(
        id: "fd-emoji", title: "Emoji Search", symbol: "face.smiling",
        tile: { AnyView(DockTileLabel(symbol: "face.smiling", caption: "Emoji")) },
        detail: { AnyView(FDEmojiDetail()) },
        detailSize: CGSize(width: 320, height: 340)
    )

    static let wallpaper = DockWidget(
        id: "fd-wallpaper", title: "Wallpaper", symbol: "photo",
        tile: { AnyView(DockTileLabel(symbol: "photo", caption: "Wall")) },
        detail: { AnyView(FDWallpaperDetail()) },
        detailSize: CGSize(width: 300, height: 190)
    )

    static let overlapClock = DockWidget(
        id: "fd-clock-overlap", title: "Overlap Clock", symbol: "circle.lefthalf.filled",
        tile: { AnyView(FDFaceTile(showsTime: false) { AnyView(OverlapFace(date: $0, big: false)) }) },
        detail: { AnyView(FDPanelContent(title: "Overlap Clock", symbol: "circle.lefthalf.filled") {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in OverlapFace(date: ctx.date, big: true).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }) },
        detailSize: CGSize(width: 320, height: 200)
    )
}

struct OverlapFace: View {
    let date: Date
    let big: Bool
    var body: some View {
        let h = FDTime.hour(date)
        let m = date.formatted(.dateTime.minute(.twoDigits))
        ZStack {
            Circle().fill(Color.blue.opacity(0.55)).overlay(Text(h).font(.system(size: big ? 40 : 13, weight: .bold, design: .rounded)).offset(x: big ? -14 : -4)).offset(x: big ? -30 : -8)
            Circle().fill(Color.orange.opacity(0.55)).overlay(Text(m).font(.system(size: big ? 40 : 13, weight: .bold, design: .rounded)).offset(x: big ? 14 : 4)).offset(x: big ? 30 : 8)
        }.frame(width: big ? 200 : 40, height: big ? 100 : 22)
    }
}

@MainActor
@Observable
final class FDTodos {
    static let shared = FDTodos()
    struct Item: Codable, Identifiable {
        var id = UUID()
        var text: String
        var done = false
    }
    var items: [Item] = [] { didSet { if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: "fdd.todos") } } }
    init() { if let d = UserDefaults.standard.data(forKey: "fdd.todos"), let v = try? JSONDecoder().decode([Item].self, from: d) { items = v } }
    var open: Int { items.filter { !$0.done }.count }
}

struct FDTodosDetail: View {
    @State private var text = ""
    var body: some View {
        let t = FDTodos.shared
        FDPanelContent(title: "To-Dos", symbol: "checklist") {
            VStack(alignment: .leading, spacing: 8) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(t.items) { item in
                            HStack {
                                Button { if let i = t.items.firstIndex(where: { $0.id == item.id }) { t.items[i].done.toggle() } } label: { Image(systemName: item.done ? "checkmark.circle.fill" : "circle") }.buttonStyle(.plain)
                                Text(item.text).strikethrough(item.done).foregroundStyle(item.done ? .secondary : .primary)
                                Spacer()
                                Button { t.items.removeAll { $0.id == item.id } } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                TextField("Add a to-do", text: $text).textFieldStyle(.roundedBorder).onSubmit {
                    let s = text.trimmingCharacters(in: .whitespaces)
                    if !s.isEmpty { t.items.append(.init(text: s)); text = "" }
                }
            }
        }
    }
}

struct FDEmojiDetail: View {
    @State private var q = ""
    private static let all: [(String, String)] = [("😀", "grinning smile happy"), ("😂", "joy laugh tears"), ("🥹", "touched grateful"), ("😍", "love heart eyes"), ("🤔", "thinking hmm"), ("😎", "cool sunglasses"), ("😭", "crying sad"), ("😡", "angry mad"), ("🙏", "pray thanks please"), ("👍", "thumbs up yes ok"), ("👎", "thumbs down no"), ("👏", "clap applause"), ("🙌", "raised hands celebrate"), ("🔥", "fire hot lit"), ("✨", "sparkles magic"), ("🎉", "party tada celebrate"), ("💯", "hundred perfect"), ("❤️", "heart love red"), ("💔", "broken heart"), ("🚀", "rocket launch ship"), ("✅", "check done yes"), ("❌", "cross no wrong"), ("⚠️", "warning caution"), ("💡", "idea light bulb"), ("📌", "pin"), ("📎", "paperclip attach"), ("🔒", "lock secure"), ("🔑", "key"), ("🐛", "bug"), ("🛠️", "tools build"), ("⚡️", "lightning fast"), ("🌟", "star glow"), ("☕️", "coffee"), ("🍕", "pizza"), ("🍺", "beer"), ("🎵", "music note"), ("📷", "camera photo"), ("💻", "laptop computer"), ("📱", "phone mobile"), ("📅", "calendar date"), ("⏰", "alarm clock time"), ("🌈", "rainbow"), ("☀️", "sun"), ("🌙", "moon night"), ("⛅️", "cloud sun"), ("🌧️", "rain"), ("❄️", "snow cold"), ("🐶", "dog"), ("🐱", "cat"), ("🦊", "fox"), ("🌱", "seedling plant grow"), ("🏆", "trophy win"), ("🎯", "target goal"), ("👀", "eyes look"), ("🤝", "handshake deal"), ("💪", "strong muscle"), ("🧠", "brain smart"), ("😴", "sleep tired"), ("🤷", "shrug"), ("🙈", "see no evil monkey"), ("😅", "sweat smile nervous")]
    var body: some View {
        let list = q.isEmpty ? Self.all : Self.all.filter { $0.1.contains(q.lowercased()) }
        FDPanelContent(title: "Emoji", symbol: "face.smiling") {
            VStack(spacing: 8) {
                TextField("Search emoji", text: $q).textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 6), spacing: 4) {
                        ForEach(list, id: \.0) { e in
                            Button { FDClipboard.shared.copy(e.0); FDController.shared.features.widgets.close() } label: { Text(e.0).font(.system(size: 26)).frame(maxWidth: .infinity).padding(.vertical, 4).contentShape(Rectangle()) }.buttonStyle(.plain).help(e.1)
                        }
                    }
                }
            }
        }
    }
}

struct FDWallpaperDetail: View {
    @State private var folder = UserDefaults.standard.string(forKey: "fdd.wallpaper.folder") ?? ""
    var body: some View {
        FDPanelContent(title: "Wallpaper", symbol: "photo") {
            VStack(alignment: .leading, spacing: 10) {
                Text(folder.isEmpty ? "Choose a folder of pictures." : (folder as NSString).lastPathComponent).foregroundStyle(.secondary)
                HStack {
                    Button("Choose Folder…") {
                        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                        if p.runModal() == .OK, let u = p.url { folder = u.path; UserDefaults.standard.set(u.path, forKey: "fdd.wallpaper.folder") }
                    }
                    Button("Next Wallpaper") { next() }.buttonStyle(.borderedProminent).disabled(folder.isEmpty)
                }
            }
        }
    }
    private func next() {
        let files = ((try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .filter { ["png", "jpg", "jpeg", "heic"].contains($0.pathExtension.lowercased()) }
        guard let pick = files.randomElement() else { return }
        for screen in NSScreen.screens { try? NSWorkspace.shared.setDesktopImageURL(pick, for: screen, options: [:]) }
    }
}
