import SwiftUI

/// Live weather from Open-Meteo over a painted sky that follows the conditions and the time of day: now and the next
/// twelve hours on the left, humidity, wind, UV, pressure and the week on the right.
struct NotchWeatherView: View {
    private let weather = WeatherService.shared

    var body: some View {
        if let report = weather.report, weather.hasPlace {
            ZStack {
                NotchSkyView(condition: report.condition, isDay: report.isDay, cloudCover: report.cloudCover)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                HStack(alignment: .top, spacing: 12) {
                    current(report).frame(width: 290)
                    details(report)
                }
                .padding(14)
            }
            // Text on the painted sky is always white.
            .environment(\.colorScheme, .dark)
            .foregroundStyle(Color.primary)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("notch-weather")
        } else {
            NotchPlacePicker()
        }
    }

    private func current(_ report: WeatherReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "location.fill").font(.system(size: 9))
                Text(report.place.isEmpty ? String(localized: "Weather") : report.place).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if weather.loading { ProgressView().controlSize(.mini) }
            }
            HStack(alignment: .top, spacing: 8) {
                Text(weather.temperature(report.temperature)).font(.system(size: 54, weight: .thin, design: .rounded))
                    .accessibilityIdentifier("notch-weather-temperature")
                VStack(alignment: .leading, spacing: 2) {
                    Image(systemName: report.condition.symbol(isDay: report.isDay)).symbolRenderingMode(.multicolor).font(.system(size: 24))
                    Text(report.condition.title).font(.system(size: 12.5, weight: .semibold))
                    if let today = report.days.first(where: { report.placeCalendar.isDateInToday($0.date) }) ?? report.days.first {
                        Text("H:\(weather.temperature(today.high))  L:\(weather.temperature(today.low))").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.75))
                    }
                }
                .padding(.top, 8)
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                ForEach(report.upcomingHours.prefix(7)) { hour in
                    VStack(spacing: 4) {
                        Text(hour.time == report.upcomingHours.first?.time ? String(localized: "Now") : hour.time.formatted(.dateTime.hour()))
                            .font(.system(size: 9.5, weight: .medium)).foregroundStyle(.primary.opacity(0.75))
                        Image(systemName: SkyCondition(code: hour.code).symbol(isDay: hour.isDay)).symbolRenderingMode(.multicolor).font(.system(size: 13))
                            .frame(height: 16)
                        Text(weather.temperature(hour.temperature)).font(.system(size: 11.5, weight: .semibold))
                        if hour.precipitationChance >= 20 {
                            Text("\(hour.precipitationChance)%").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(.cyan)
                        } else {
                            Text(" ").font(.system(size: 8.5))
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.black.opacity(0.22)))
            if let problem = weather.problem {
                Text(problem).font(.system(size: 9.5)).foregroundStyle(.orange).lineLimit(1)
            } else {
                Text("Updated \(report.fetched.formatted(.relative(presentation: .named))) · Open-Meteo")
                    .font(.system(size: 9.5)).foregroundStyle(.primary.opacity(0.5))
            }
        }
        .shadow(color: .black.opacity(0.35), radius: 6)
    }

    private func details(_ report: WeatherReport) -> some View {
        VStack(spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                tile("humidity.fill", String(localized: "Humidity"), "\(report.humidity)%")
                tile("wind", String(localized: "Wind"), "\(Int(report.windSpeed.rounded())) \(report.windUnit) \(compass(report.windDirection))")
                tile("sun.max.trianglebadge.exclamationmark", String(localized: "UV Index"), "\(Int(report.uvIndex.rounded())) \(uvLabel(report.uvIndex))")
                tile("gauge.with.dots.needle.33percent", String(localized: "Pressure"), "\(Int(report.pressure.rounded())) hPa")
                tile("thermometer.medium", String(localized: "Feels Like"), weather.temperature(report.feelsLike))
                tile("cloud.fill", String(localized: "Clouds"), "\(report.cloudCover)%")
            }
            VStack(spacing: 1) {
                let low = report.days.map(\.low).min() ?? 0, high = report.days.map(\.high).max() ?? 1
                ForEach(report.days.filter { $0.date >= report.placeCalendar.startOfDay(for: Date()) }.prefix(7)) { day in
                    HStack(spacing: 8) {
                        Text(report.dayName(day))
                            .font(.system(size: 11, weight: .medium)).frame(width: 42, alignment: .leading)
                        Image(systemName: SkyCondition(code: day.code).symbol(isDay: true)).symbolRenderingMode(.multicolor).font(.system(size: 11)).frame(width: 18)
                        Text(day.precipitationChance >= 20 ? "\(day.precipitationChance)%" : "").font(.system(size: 9)).foregroundStyle(.cyan).frame(width: 26)
                        Text(weather.temperature(day.low)).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.65)).frame(width: 30, alignment: .trailing)
                        GeometryReader { proxy in
                            let span = max(high - low, 1)
                            Capsule().fill(.primary.opacity(0.15))
                                .overlay(alignment: .leading) {
                                    Capsule().fill(LinearGradient(colors: [.cyan, .yellow, .orange], startPoint: .leading, endPoint: .trailing))
                                        .frame(width: max(proxy.size.width * (day.high - day.low) / span, 6))
                                        .offset(x: proxy.size.width * (day.low - low) / span)
                                }
                        }
                        .frame(height: 4)
                        Text(weather.temperature(day.high)).font(.system(size: 11, weight: .semibold)).frame(width: 30, alignment: .trailing)
                    }
                    .frame(height: 19)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.black.opacity(0.22)))
        }
    }

    private func tile(_ symbol: String, _ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: symbol).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.primary.opacity(0.7)).lineLimit(1)
            Text(value).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.black.opacity(0.22)))
        .accessibilityElement(children: .combine)
    }

    private func compass(_ degrees: Int) -> String {
        let points = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        return points[Int((Double(degrees % 360) / 45).rounded()) % 8]
    }

    private func uvLabel(_ index: Double) -> String {
        switch index {
        case ..<3: String(localized: "Low")
        case ..<6: String(localized: "Moderate")
        case ..<8: String(localized: "High")
        case ..<11: String(localized: "Very High")
        default: String(localized: "Extreme")
        }
    }
}

/// Choose where the weather is for, by name or from this Mac's location.
struct NotchPlacePicker: View {
    private let weather = WeatherService.shared
    @State private var query = ""
    @State private var results: [WeatherPlace] = []
    @State private var searching = false

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "cloud.sun.fill").symbolRenderingMode(.multicolor).font(.system(size: 30))
            Text("Where should the weather be for?").font(.system(size: 14, weight: .semibold))
            HStack(spacing: 8) {
                NotchTextField(prompt: String(localized: "Search for a city"), text: $query, identifier: "notch-weather-search")
                NotchPillButton(title: String(localized: "Use My Location"), symbol: "location.fill", tint: .cyan, identifier: "notch-weather-locate") {
                    NotchPreferences.shared.data.weatherUsesCurrentLocation = true
                    weather.start()
                    weather.refresh()
                }
            }
            .frame(width: 440)
            if searching { ProgressView().controlSize(.small) }
            VStack(spacing: 2) {
                ForEach(results) { place in
                    Button { weather.choose(place) } label: {
                        HStack {
                            Text(place.name).font(.system(size: 12.5, weight: .semibold))
                            Text(place.detail).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.55)).lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 10).frame(height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(NotchRowStyle())
                    .accessibilityIdentifier("notch-weather-place-" + place.name)
                }
            }
            .frame(width: 440)
            if let problem = weather.problem { Text(problem).font(.system(size: 10.5)).foregroundStyle(.orange).multilineTextAlignment(.center) }
            Spacer(minLength: 0)
        }
        .padding(.top, 10)
        .task(id: query) {
            guard query.count >= 2 else { results = []; return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            searching = true
            results = Array(await WeatherService.search(query).prefix(5))
            searching = false
        }
    }
}

// MARK: - Sky

/// A painted sky: a gradient for the hour and conditions, a glowing sun or moon, slow-drifting clouds, and rain, snow,
/// fog or lightning when the forecast calls for it. Drawn live with Canvas, so it moves and costs no downloads.
struct NotchSkyView: View {
    let condition: SkyCondition
    let isDay: Bool
    let cloudCover: Int

    private var gradient: [Color] {
        switch (isDay, condition) {
        case (true, .clear): [Color(red: 0.16, green: 0.45, blue: 0.86), Color(red: 0.47, green: 0.72, blue: 0.97), Color(red: 0.86, green: 0.91, blue: 0.98)]
        case (true, .partlyCloudy): [Color(red: 0.22, green: 0.47, blue: 0.8), Color(red: 0.55, green: 0.73, blue: 0.92), Color(red: 0.85, green: 0.88, blue: 0.93)]
        case (true, .rain), (true, .drizzle), (true, .thunder): [Color(red: 0.2, green: 0.25, blue: 0.33), Color(red: 0.36, green: 0.42, blue: 0.5), Color(red: 0.55, green: 0.6, blue: 0.66)]
        case (true, .snow): [Color(red: 0.55, green: 0.62, blue: 0.72), Color(red: 0.76, green: 0.81, blue: 0.88), Color(red: 0.93, green: 0.95, blue: 0.98)]
        case (true, _): [Color(red: 0.36, green: 0.43, blue: 0.53), Color(red: 0.55, green: 0.62, blue: 0.7), Color(red: 0.75, green: 0.79, blue: 0.84)]
        case (false, .clear), (false, .partlyCloudy): [Color(red: 0.02, green: 0.04, blue: 0.14), Color(red: 0.07, green: 0.12, blue: 0.3), Color(red: 0.2, green: 0.2, blue: 0.42)]
        case (false, _): [Color(red: 0.05, green: 0.06, blue: 0.1), Color(red: 0.12, green: 0.14, blue: 0.2), Color(red: 0.2, green: 0.22, blue: 0.28)]
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            Canvas { canvas, size in
                canvas.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(Gradient(colors: gradient), startPoint: .zero, endPoint: CGPoint(x: size.width * 0.3, y: size.height)))
                drawLight(&canvas, size: size, time: time)
                if !isDay && (condition == .clear || condition == .partlyCloudy) { drawStars(&canvas, size: size, time: time) }
                drawClouds(&canvas, size: size, time: time)
                switch condition {
                case .rain, .drizzle, .thunder: drawRain(&canvas, size: size, time: time, heavy: condition != .drizzle)
                case .snow: drawSnow(&canvas, size: size, time: time)
                case .fog: canvas.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.primary.opacity(0.22)))
                default: break
                }
                if condition == .thunder, sin(time * 1.7) > 0.985 || sin(time * 2.3 + 1) > 0.992 {
                    canvas.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.primary.opacity(0.35)))
                }
                // A soft vignette keeps the text readable.
                canvas.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(Gradient(colors: [.black.opacity(0.35), .clear, .black.opacity(0.25)]),
                                                                                          startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: size.width, y: 0)))
            }
        }
        .accessibilityHidden(true)
    }

    private func drawLight(_ canvas: inout GraphicsContext, size: CGSize, time: Double) {
        // In the open sky above the hourly strip, clear of the readings on the right.
        let center = CGPoint(x: size.width * 0.36, y: size.height * 0.2)
        let radius: CGFloat = isDay ? 26 : 18
        let overcast = cloudCover > 75 || [.cloudy, .fog, .rain, .drizzle, .thunder, .snow].contains(condition)
        guard !overcast else {
            // Behind thick cloud only a soft glow comes through.
            let glow = Path(ellipseIn: CGRect(x: center.x - radius * 4, y: center.y - radius * 4, width: radius * 8, height: radius * 8))
            canvas.fill(glow, with: .radialGradient(Gradient(colors: [.primary.opacity(isDay ? 0.18 : 0.06), .clear]), center: center, startRadius: 0, endRadius: radius * 4))
            return
        }
        let glow = Path(ellipseIn: CGRect(x: center.x - radius * 4, y: center.y - radius * 4, width: radius * 8, height: radius * 8))
        canvas.fill(glow, with: .radialGradient(Gradient(colors: [(isDay ? Color.yellow : .white).opacity(isDay ? 0.55 : 0.25), .clear]),
                                                center: center, startRadius: radius * 0.5, endRadius: radius * 4))
        let disc = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        canvas.fill(disc, with: .color(isDay ? Color(red: 1, green: 0.96, blue: 0.8) : Color(white: 0.92)))
        if !isDay {
            let bite = Path(ellipseIn: CGRect(x: center.x - radius * 0.4, y: center.y - radius * 1.15, width: radius * 2, height: radius * 2))
            canvas.fill(bite, with: .color(gradient[0]))
        }
    }

    private func drawStars(_ canvas: inout GraphicsContext, size: CGSize, time: Double) {
        var generator = SeededGenerator(seed: 42)
        for index in 0..<70 {
            let x = CGFloat.random(in: 0...size.width, using: &generator), y = CGFloat.random(in: 0...size.height * 0.75, using: &generator)
            let twinkle = 0.45 + 0.55 * abs(sin(time * 0.8 + Double(index)))
            let star = Path(ellipseIn: CGRect(x: x, y: y, width: 1.6, height: 1.6))
            canvas.fill(star, with: .color(.primary.opacity(twinkle * 0.8)))
        }
    }

    private func drawClouds(_ canvas: inout GraphicsContext, size: CGSize, time: Double) {
        let amount: Int
        switch condition {
        case .clear: amount = cloudCover > 20 ? 2 : 1
        case .partlyCloudy: amount = 5
        case .fog: amount = 4
        default: amount = 8
        }
        let shade: Color = {
            switch condition {
            case .rain, .thunder, .drizzle: Color(white: isDay ? 0.55 : 0.25)
            case .cloudy, .fog, .snow: Color(white: isDay ? 0.85 : 0.35)
            default: Color(white: isDay ? 1 : 0.4)
            }
        }()
        var generator = SeededGenerator(seed: 7)
        canvas.drawLayer { layer in
            layer.addFilter(.blur(radius: 14))
            for index in 0..<amount {
                let base = CGFloat.random(in: 0...1, using: &generator)
                let y = CGFloat.random(in: 0.05...0.65, using: &generator) * size.height
                let width = CGFloat.random(in: 140...280, using: &generator)
                let speed = Double.random(in: 4...10, using: &generator)
                let x = ((base * (size.width + width) + CGFloat(time * speed)).truncatingRemainder(dividingBy: size.width + width * 2)) - width
                for puff in 0..<4 {
                    let offset = CGFloat(puff) * width * 0.22
                    let height = width * (0.28 + 0.06 * CGFloat(puff % 2))
                    let rect = CGRect(x: x + offset, y: y - height * 0.3 * CGFloat(puff % 2), width: width * 0.55, height: height)
                    layer.fill(Path(ellipseIn: rect), with: .color(shade.opacity(index % 2 == 0 ? 0.75 : 0.55)))
                }
            }
        }
    }

    private func drawRain(_ canvas: inout GraphicsContext, size: CGSize, time: Double, heavy: Bool) {
        var generator = SeededGenerator(seed: 3)
        let drops = heavy ? 120 : 60
        for _ in 0..<drops {
            let x0 = CGFloat.random(in: 0...size.width, using: &generator)
            let speed = Double.random(in: 220...340, using: &generator)
            let phase = Double.random(in: 0...1, using: &generator)
            let y = CGFloat((time * speed + phase * Double(size.height)).truncatingRemainder(dividingBy: Double(size.height) + 20)) - 10
            var path = Path()
            path.move(to: CGPoint(x: x0 - y * 0.12, y: y))
            path.addLine(to: CGPoint(x: x0 - y * 0.12 - 3, y: y + 12))
            canvas.stroke(path, with: .color(.primary.opacity(0.35)), lineWidth: 1)
        }
    }

    private func drawSnow(_ canvas: inout GraphicsContext, size: CGSize, time: Double) {
        var generator = SeededGenerator(seed: 5)
        for _ in 0..<90 {
            let x0 = CGFloat.random(in: 0...size.width, using: &generator)
            let speed = Double.random(in: 18...40, using: &generator)
            let phase = Double.random(in: 0...1, using: &generator)
            let radius = CGFloat.random(in: 1...2.6, using: &generator)
            let y = CGFloat((time * speed + phase * Double(size.height)).truncatingRemainder(dividingBy: Double(size.height) + 10)) - 5
            let x = x0 + CGFloat(sin(time + phase * 6) * 8)
            canvas.fill(Path(ellipseIn: CGRect(x: x, y: y, width: radius * 2, height: radius * 2)), with: .color(.primary.opacity(0.85)))
        }
    }
}

/// Repeatable randomness, so stars and clouds keep their places from frame to frame.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
