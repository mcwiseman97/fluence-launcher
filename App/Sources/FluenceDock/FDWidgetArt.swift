import AppKit
import SwiftUI

/// Dot-matrix digits for the LED clock, drawn the way DockDoor's pixel clock is: blue dots on a black card.
struct FDLEDText: View {
    let text: String
    var dot: CGFloat = 3
    var color = Color(red: 0.12, green: 0.38, blue: 1.0)

    private static let font: [Character: [UInt8]] = [
        "0": [0b01110, 0b10001, 0b10011, 0b10101, 0b11001, 0b10001, 0b01110],
        "1": [0b00100, 0b01100, 0b00100, 0b00100, 0b00100, 0b00100, 0b01110],
        "2": [0b01110, 0b10001, 0b00001, 0b00010, 0b00100, 0b01000, 0b11111],
        "3": [0b11110, 0b00001, 0b00001, 0b01110, 0b00001, 0b00001, 0b11110],
        "4": [0b00010, 0b00110, 0b01010, 0b10010, 0b11111, 0b00010, 0b00010],
        "5": [0b11111, 0b10000, 0b11110, 0b00001, 0b00001, 0b10001, 0b01110],
        "6": [0b00110, 0b01000, 0b10000, 0b11110, 0b10001, 0b10001, 0b01110],
        "7": [0b11111, 0b00001, 0b00010, 0b00100, 0b01000, 0b01000, 0b01000],
        "8": [0b01110, 0b10001, 0b10001, 0b01110, 0b10001, 0b10001, 0b01110],
        "9": [0b01110, 0b10001, 0b10001, 0b01111, 0b00001, 0b00010, 0b01100],
        ":": [0b00000, 0b00100, 0b00100, 0b00000, 0b00100, 0b00100, 0b00000],
    ]

    var body: some View {
        let chars = Array(text)
        let widths: [CGFloat] = chars.map { $0 == ":" ? 3 : 6 }
        let total = widths.reduce(0, +) - 1
        Canvas { ctx, size in
            var x: CGFloat = 0
            for (i, ch) in chars.enumerated() {
                if let rows = Self.font[ch] {
                    for (r, bits) in rows.enumerated() {
                        for c in 0..<5 where bits & (1 << (4 - c)) != 0 {
                            let px = (x + CGFloat(c) + (ch == ":" ? -1 : 0)) * dot
                            let rect = CGRect(x: px + dot * 0.12, y: CGFloat(r) * dot + dot * 0.12, width: dot * 0.76, height: dot * 0.76)
                            ctx.fill(Path(ellipseIn: rect), with: .color(color))
                        }
                    }
                }
                x += widths[i]
            }
        }
        .frame(width: total * dot, height: 7 * dot)
        .shadow(color: color.opacity(0.6), radius: dot)
    }
}

/// A sunrise-to-sunset arc with the sun on it, like DockDoor's sun cycle card.
struct FDSunArc: View {
    let progress: Double
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let base = h * 0.78
            var curve = Path()
            curve.move(to: CGPoint(x: 0, y: base))
            curve.addQuadCurve(to: CGPoint(x: w, y: base), control: CGPoint(x: w / 2, y: base - h * 1.05))
            ctx.stroke(curve, with: .color(.white.opacity(0.35)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
            let t = min(max(progress, 0), 1)
            let x = (1 - t) * (1 - t) * 0 + 2 * (1 - t) * t * (w / 2) + t * t * w
            let y = (1 - t) * (1 - t) * base + 2 * (1 - t) * t * (base - h * 1.05) + t * t * base
            ctx.fill(Path(ellipseIn: CGRect(x: x - 6, y: y - 6, width: 12, height: 12)), with: .color(Color(red: 1, green: 0.85, blue: 0.2)))
            var line = Path(); line.move(to: CGPoint(x: 0, y: base)); line.addLine(to: CGPoint(x: w, y: base))
            ctx.stroke(line, with: .color(.white.opacity(0.5)), lineWidth: 1)
        }
    }
}

struct FDMonthView: View {
    let date: Date
    struct Cell: Identifiable { let id: String; let label: String; let kind: Int }
    private func cells(names: [String], lead: Int, days: Int) -> [Cell] {
        names.enumerated().map { Cell(id: "h\($0.offset)", label: $0.element, kind: 0) }
            + (0..<lead).map { Cell(id: "b\($0)", label: "", kind: 1) }
            + (1...days).map { Cell(id: "d\($0)", label: "\($0)", kind: 2) }
    }
    var body: some View {
        let cal = Calendar.current
        let start = cal.date(from: cal.dateComponents([.year, .month], from: date))!
        let days = cal.range(of: .day, in: .month, for: start)!.count
        let lead = (cal.component(.weekday, from: start) - cal.firstWeekday + 7) % 7
        let symbols = cal.veryShortStandaloneWeekdaySymbols
        let names = (0..<7).map { symbols[(cal.firstWeekday - 1 + $0) % 7] }
        let today = cal.component(.day, from: Date())
        let isThisMonth = cal.isDate(date, equalTo: Date(), toGranularity: .month)
        VStack(spacing: 6) {
            Text(date.formatted(.dateTime.month(.wide).year())).font(.system(size: 15, weight: .semibold)).frame(maxWidth: .infinity, alignment: .leading)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 4) {
                ForEach(cells(names: names, lead: lead, days: days)) { cell in
                    switch cell.kind {
                    case 0: Text(cell.label).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    case 1: Color.clear.frame(height: 26)
                    default:
                        let d = Int(cell.label) ?? 0
                        let now = d == today && isThisMonth
                        Text(cell.label).font(.system(size: 12, weight: now ? .bold : .regular)).monospacedDigit()
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(now ? Color.red : .clear))
                            .foregroundStyle(now ? .white : .primary)
                    }
                }
            }
        }
    }
}

@MainActor
extension FDBuiltInWidgets {
    static var art: [DockWidget] { [ledClock, sunCycle, monthCalendar] }

    static let ledClock = DockWidget(
        id: "fd-clock-led", title: "LED Clock", symbol: "square.grid.3x3.fill",
        tile: { AnyView(FDLEDTile()) },
        detail: { AnyView(FDPanelContent(title: "LED Clock", symbol: "square.grid.3x3.fill") {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                FDLEDText(text: FDTime.string(ctx.date, seconds: true, ampm: false), dot: 5.5)
                    .padding(16).background(RoundedRectangle(cornerRadius: 16).fill(Color.black)).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }) },
        detailSize: CGSize(width: 380, height: 170)
    )

    static let sunCycle = DockWidget(
        id: "fd-sun-cycle", title: "Sun Cycle", symbol: "sunrise",
        tile: { AnyView(TimelineView(.periodic(from: .now, by: 60)) { _ in
            let w = FDWeather.shared
            ZStack(alignment: .bottom) {
                LinearGradient(colors: [Color(red: 0.25, green: 0.55, blue: 0.95), Color(red: 0.45, green: 0.72, blue: 1)], startPoint: .top, endPoint: .bottom)
                FDSunArc(progress: w.sunProgress).padding(.horizontal, 4).padding(.bottom, 12)
                HStack { Text(FDTime.clock(w.sunrise)); Spacer(); Text(FDTime.clock(w.sunset)) }.font(.system(size: 8, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 5).padding(.bottom, 3)
            }.onAppear { w.refreshIfNeeded() }
        }) },
        detail: { AnyView(FDPanelContent(title: "Sun Cycle", symbol: "sunrise") {
            let w = FDWeather.shared
            VStack(spacing: 8) {
                FDSunArc(progress: w.sunProgress).frame(height: 110)
                HStack { Label(FDTime.clock(w.sunrise), systemImage: "sunrise"); Spacer(); Label(FDTime.clock(w.sunset), systemImage: "sunset") }
                if w.city.isEmpty { Text("Set a city in the Weather widget first.").font(.caption).foregroundStyle(.secondary) }
            }
        }) },
        detailSize: CGSize(width: 320, height: 240)
    )

    static let monthCalendar = DockWidget(
        id: "fd-month", title: "Month Calendar", symbol: "calendar",
        tile: { AnyView(FDMonthTile()) },
        detail: { AnyView(FDPanelContent(title: "Calendar", symbol: "calendar") { FDMonthPager() }) },
        detailSize: CGSize(width: 320, height: 330)
    )
}

struct FDMonthPager: View {
    @State private var offset = 0
    var body: some View {
        let date = Calendar.current.date(byAdding: .month, value: offset, to: Date())!
        VStack(spacing: 8) {
            HStack {
                Spacer()
                Button { offset -= 1 } label: { Image(systemName: "chevron.left") }.buttonStyle(.plain)
                Button("Today") { offset = 0 }.buttonStyle(.plain).font(.system(size: 11))
                Button { offset += 1 } label: { Image(systemName: "chevron.right") }.buttonStyle(.plain)
            }
            FDMonthView(date: date)
        }
    }
}
