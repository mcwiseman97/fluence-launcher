import AppKit
import SwiftUI

enum FDSkyPhase { case dawn, day, dusk, night }

extension FDWeather {
    var phase: FDSkyPhase {
        let now = Date()
        guard let rise = sunriseDate, let set = sunsetDate else { return isDay ? .day : .night }
        let edge: TimeInterval = 45 * 60
        if abs(now.timeIntervalSince(rise)) < edge { return .dawn }
        if abs(now.timeIntervalSince(set)) < edge { return .dusk }
        return now > rise && now < set ? .day : .night
    }
    var isNight: Bool { phase == .night }
    var cloudy: Bool { [2, 3, 45, 48].contains(code) || (51...99).contains(code) }
    var raining: Bool { (51...67).contains(code) || (80...82).contains(code) || (95...99).contains(code) }
    var snowing: Bool { (71...77).contains(code) || code == 85 || code == 86 }
    var stormy: Bool { (95...99).contains(code) }
    var foggy: Bool { code == 45 || code == 48 }

    var skyColors: [Color] {
        var c: [Color]
        switch phase {
        case .day: c = [Color(red: 0.16, green: 0.50, blue: 0.95), Color(red: 0.45, green: 0.75, blue: 1.0)]
        case .dawn: c = [Color(red: 0.36, green: 0.40, blue: 0.80), Color(red: 1.0, green: 0.66, blue: 0.50)]
        case .dusk: c = [Color(red: 0.28, green: 0.24, blue: 0.62), Color(red: 0.98, green: 0.52, blue: 0.40)]
        case .night: c = [Color(red: 0.03, green: 0.04, blue: 0.16), Color(red: 0.16, green: 0.14, blue: 0.40)]
        }
        if cloudy || raining || snowing {
            // Overcast skies are greyer and darker, whatever the hour.
            let grey: Color = phase == .night ? Color(red: 0.10, green: 0.11, blue: 0.20) : Color(red: 0.42, green: 0.50, blue: 0.62)
            c = [c[0].opacity(0.55), grey]
        }
        return c
    }

    /// SF Symbol for the moon's phase tonight.
    var moonSymbol: String {
        let synodic = 29.530588853
        let ref = Date(timeIntervalSince1970: 947182440)   // new moon, 6 Jan 2000
        let days = Date().timeIntervalSince(ref) / 86400
        let frac = (days.truncatingRemainder(dividingBy: synodic) + synodic).truncatingRemainder(dividingBy: synodic) / synodic
        let names = ["new.moon", "waxing.crescent", "first.quarter", "waxing.gibbous", "full.moon", "waning.gibbous", "last.quarter", "waning.crescent"]
        return "moonphase." + names[Int((frac * 8).rounded()) % 8]
    }

    func symbol(for code: Int, night: Bool) -> String {
        switch code {
        case 0: night ? "moon.stars.fill" : "sun.max.fill"
        case 1, 2: night ? "cloud.moon.fill" : "cloud.sun.fill"
        case 3: "cloud.fill"
        case 45, 48: "cloud.fog.fill"
        case 51...57: "cloud.drizzle.fill"
        case 61...67, 80...82: "cloud.rain.fill"
        case 71...77, 85, 86: "cloud.snow.fill"
        case 95...99: "cloud.bolt.rain.fill"
        default: night ? "cloud.moon.fill" : "cloud.sun.fill" }
    }
    var currentSymbol: String { symbol(for: code, night: isNight) }
}

/// Where everything in the sky sits at time `t`. The animated panel and the still dock tile draw from the same numbers.
private enum FDSkyGeometry {
    static func star(_ i: Int, _ size: CGSize) -> CGRect {
        let seed = Double(i) * 12.9898
        return CGRect(x: (sin(seed) * 0.5 + 0.5) * size.width, y: (sin(seed * 1.7) * 0.5 + 0.5) * size.height * 0.65, width: 1.6, height: 1.6)
    }
    static func cloud(_ i: Int, _ t: Double, _ size: CGSize) -> [CGRect] {
        let w = size.width, h = size.height
        let speed = 6.0 + Double(i) * 3
        let x = (t * speed + Double(i) * w * 0.5).truncatingRemainder(dividingBy: w * 1.6) - w * 0.3
        let y = h * (0.12 + 0.17 * Double(i))
        let cw = w * (0.5 + 0.08 * Double(i))
        return [CGRect(x: x, y: y, width: cw, height: cw * 0.34), CGRect(x: x + cw * 0.25, y: y - cw * 0.1, width: cw * 0.5, height: cw * 0.3)]
    }
    static func raindrop(_ i: Int, _ t: Double, _ size: CGSize) -> Path {
        let seed = Double(i) * 7.31
        let x = (sin(seed) * 0.5 + 0.5) * size.width
        let y = (t * (160 + Double(i % 5) * 30) + seed * 40).truncatingRemainder(dividingBy: size.height + 20) - 10
        var p = Path(); p.move(to: CGPoint(x: x, y: y)); p.addLine(to: CGPoint(x: x - 2, y: y + 9))
        return p
    }
    static func flake(_ i: Int, _ t: Double, _ size: CGSize) -> CGRect {
        let seed = Double(i) * 5.17
        let x = (sin(seed) * 0.5 + 0.5) * size.width + sin(t + seed) * 5
        let y = (t * (28 + Double(i % 4) * 8) + seed * 30).truncatingRemainder(dividingBy: size.height + 10) - 5
        return CGRect(x: x, y: y, width: 3, height: 3)
    }
}

/// A path built from the size it is given.
private struct FDSkyShape: Shape {
    let build: @Sendable (CGSize) -> Path
    func path(in rect: CGRect) -> Path { build(rect.size) }
}

/// The sky behind the weather: gradient for the hour, stars and a moon at night, clouds, rain, snow, lightning.
///
/// `animated` is only for the open weather panel. A Canvas that redraws keeps about 80 MB of graphics buffers alive for
/// as long as it is on screen, so the dock tile, which is always on screen, is a still picture made of plain shapes.
struct FDWeatherSky: View {
    let weather: FDWeather
    var animated = false
    var detail = false

    var body: some View {
        if animated {
            TimelineView(.animation(minimumInterval: 1 / 15)) { ctx in sky(at: ctx.date.timeIntervalSinceReferenceDate) }
        } else {
            // Once a minute is enough to move from day to dusk to night.
            TimelineView(.everyMinute) { _ in sky(at: nil) }
        }
    }

    /// The whole sky; `time` is nil for the still picture.
    private func sky(at time: Double?) -> some View {
        ZStack {
            // A solid base so nothing behind the panel shows through, then the sky on top of it.
            (weather.skyColors.last ?? .black).opacity(1)
            Color.black.opacity(weather.isNight ? 0.55 : 0.0)
            LinearGradient(colors: weather.skyColors, startPoint: .top, endPoint: .bottom)
            if let time { movingWeather(time) } else { stillWeather }
            if let t = time, weather.stormy, Int(t * 2) % 11 == 0, t.truncatingRemainder(dividingBy: 0.5) < 0.12 { Color.white.opacity(0.35) }
            // The sun or the moon.
            GeometryReader { g in
                if weather.isNight {
                    Image(systemName: detail ? weather.moonSymbol : "moon.fill").symbolRenderingMode(.hierarchical).foregroundStyle(.white.opacity(0.9))
                        .font(.system(size: detail ? 26 : 11)).position(x: g.size.width * (detail ? 0.56 : 0.8), y: g.size.height * (detail ? 0.075 : 0.2))
                } else if !weather.cloudy || weather.code == 2 {
                    Circle().fill(RadialGradient(colors: [Color(red: 1, green: 0.95, blue: 0.7), Color(red: 1, green: 0.8, blue: 0.3).opacity(0)], center: .center, startRadius: 0, endRadius: detail ? 46 : 20))
                        .frame(width: detail ? 70 : 40, height: detail ? 70 : 40)
                        .position(x: g.size.width * (detail ? 0.56 : 0.78), y: g.size.height * (detail ? 0.08 : 0.24))
                }
            }
        }
    }

    private var showsStars: Bool { weather.isNight && !(weather.cloudy && weather.code == 3) }
    private var showsClouds: Bool { weather.cloudy || weather.code == 1 || weather.code == 2 }
    private var starCount: Int { detail ? 44 : 14 }
    private var cloudCount: Int { detail ? 4 : 2 }
    private var dropCount: Int { detail ? 36 : 12 }
    private var flakeCount: Int { detail ? 30 : 10 }
    private var cloudOpacity: Double { weather.isNight ? 0.05 : 0.22 }

    private func movingWeather(_ t: Double) -> some View {
        Canvas { gc, size in
            if showsStars {
                for i in 0..<starCount {
                    let tw = 0.45 + 0.55 * abs(sin(t * 0.9 + Double(i) * 12.9898))
                    gc.fill(Path(ellipseIn: FDSkyGeometry.star(i, size)), with: .color(.white.opacity(tw * 0.9)))
                }
            }
            if showsClouds {
                for i in 0..<cloudCount {
                    for puff in FDSkyGeometry.cloud(i, t, size) { gc.fill(Path(ellipseIn: puff), with: .color(.white.opacity(cloudOpacity))) }
                }
            }
            if weather.raining {
                for i in 0..<dropCount { gc.stroke(FDSkyGeometry.raindrop(i, t, size), with: .color(.white.opacity(0.45)), lineWidth: 1) }
            }
            if weather.snowing {
                for i in 0..<flakeCount { gc.fill(Path(ellipseIn: FDSkyGeometry.flake(i, t, size)), with: .color(.white.opacity(0.85))) }
            }
            if weather.foggy {
                gc.fill(Path(CGRect(x: 0, y: size.height * 0.45, width: size.width, height: size.height * 0.4)), with: .color(.white.opacity(0.14)))
            }
        }
    }

    /// The same weather frozen at a fixed moment, as shapes.
    @ViewBuilder private var stillWeather: some View {
        // A moment that spreads clouds, drops and flakes nicely across a tile.
        let t = 7.0
        if showsStars {
            let count = starCount
            FDSkyShape { size in Path { p in for i in 0..<count { p.addEllipse(in: FDSkyGeometry.star(i, size)) } } }
                .fill(.white.opacity(0.7))
        }
        if showsClouds {
            // One shape per puff, so overlapping puffs build up as they do in the animated sky.
            ForEach(0..<cloudCount, id: \.self) { i in
                ForEach(0..<2, id: \.self) { puff in
                    FDSkyShape { size in Path(ellipseIn: FDSkyGeometry.cloud(i, t, size)[puff]) }.fill(.white.opacity(cloudOpacity))
                }
            }
        }
        if weather.raining {
            let count = dropCount
            FDSkyShape { size in Path { p in for i in 0..<count { p.addPath(FDSkyGeometry.raindrop(i, t, size)) } } }
                .stroke(.white.opacity(0.45), lineWidth: 1)
        }
        if weather.snowing {
            let count = flakeCount
            FDSkyShape { size in Path { p in for i in 0..<count { p.addEllipse(in: FDSkyGeometry.flake(i, t, size)) } } }
                .fill(.white.opacity(0.85))
        }
        if weather.foggy {
            FDSkyShape { size in Path(CGRect(x: 0, y: size.height * 0.45, width: size.width, height: size.height * 0.4)) }
                .fill(.white.opacity(0.14))
        }
    }
}

struct FDWeatherPanel: View {
    @State private var draft = FDWeather.shared.city
    @State private var editing = false

    var body: some View {
        let w = FDWeather.shared
        ZStack {
            FDWeatherSky(weather: w, animated: true, detail: true)
            if w.city.isEmpty || editing || w.error != nil {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Weather").font(.system(size: 18, weight: .semibold))
                    HStack {
                        TextField("City", text: $draft).textFieldStyle(.roundedBorder).onSubmit { w.setCity(draft); editing = false }
                        Button("Set") { w.setCity(draft); editing = false }
                    }
                    Text(w.error ?? "Only the city name is sent to open-meteo.com.").font(.system(size: 11)).opacity(0.8)
                }.padding(22).frame(maxHeight: .infinity, alignment: .top)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 4) { Text(w.place).font(.system(size: 14, weight: .semibold)); Button { draft = w.city; editing = true } label: { Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)) }.buttonStyle(.plain).opacity(0.7) }
                            Text(w.temp.map { "\(Int($0.rounded()))°" } ?? "—").font(.system(size: 62, weight: .thin, design: .rounded)).monospacedDigit()
                            if let f = w.feels { Text("Feels like \(Int(f.rounded()))°").font(.system(size: 11)).opacity(0.85) }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 3) {
                            Image(systemName: w.currentSymbol).symbolRenderingMode(.multicolor).font(.system(size: 24))
                            Text(FDWeather.text(w.code)).font(.system(size: 12, weight: .semibold))
                            if let d = w.days.first { Text("↓ \(Int(d.low.rounded()))°  ↑ \(Int(d.high.rounded()))°").font(.system(size: 10)).opacity(0.85) }
                        }
                    }.padding(.horizontal, 18).padding(.top, 16)
                    divider
                    HStack {
                        ForEach(w.hours) { h in
                            VStack(spacing: 4) {
                                Text(FDTime.forecastHour(h.hour)).font(.system(size: 10)).opacity(0.8)
                                Image(systemName: w.symbol(for: h.code, night: false)).symbolRenderingMode(.multicolor).font(.system(size: 14))
                                Text("\(Int(h.temp.rounded()))°").font(.system(size: 12, weight: .semibold))
                            }.frame(maxWidth: .infinity)
                        }
                    }.padding(.vertical, 9).padding(.horizontal, 10)
                    divider
                    HStack(spacing: 0) {
                        stat("humidity", w.humidity.map { "\($0)%" } ?? "—", "Humidity")
                        stat("wind", w.wind.map { "\(Int($0.rounded()))" } ?? "—", "Wind")
                        stat("sun.max", w.uv.map { "\(Int($0.rounded()))" } ?? "—", "UV")
                        stat("drop", w.rainChance.map { "\($0)%" } ?? "—", "Rain")
                    }.padding(.vertical, 8)
                    divider
                    VStack(spacing: 0) {
                        ForEach(w.days.prefix(4)) { d in
                            HStack {
                                Text(d.label).font(.system(size: 12, weight: .semibold)).frame(width: 84, alignment: .leading)
                                Image(systemName: w.symbol(for: d.code, night: false)).symbolRenderingMode(.multicolor).frame(width: 26)
                                Spacer()
                                Text("\(Int(d.low.rounded()))°").opacity(0.7).frame(width: 34, alignment: .trailing)
                                Text("\(Int(d.high.rounded()))°").font(.system(size: 12, weight: .semibold)).frame(width: 34, alignment: .trailing)
                            }.font(.system(size: 12)).padding(.horizontal, 18).padding(.vertical, 4)
                        }
                    }.padding(.top, 4)
                    Spacer(minLength: 0)
                    HStack {
                        Label(FDTime.clock(w.sunrise), systemImage: "sunrise.fill"); Spacer(); Label(FDTime.clock(w.sunset), systemImage: "sunset.fill")
                    }.font(.system(size: 11, weight: .medium)).padding(.horizontal, 18).padding(.bottom, 12).opacity(0.9)
                }
            }
        }
        .foregroundStyle(.white)
        .frame(width: 280, height: 380)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.12)], startPoint: .top, endPoint: .bottom), lineWidth: 0.9))
        .shadow(color: .black.opacity(0.32), radius: 14, y: 6)
        .onAppear { w.refreshIfNeeded() }
    }

    private var divider: some View { Divider().overlay(Color.white.opacity(0.22)) }

    private func stat(_ symbol: String, _ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Image(systemName: symbol).font(.system(size: 12)).opacity(0.8)
            Text(value).font(.system(size: 13, weight: .semibold)).monospacedDigit()
            Text(label).font(.system(size: 9)).opacity(0.7)
        }.frame(maxWidth: .infinity)
    }
}
