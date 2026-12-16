import AppKit
import SwiftUI

private struct FDSlotsKey: EnvironmentKey { static let defaultValue = 1 }
extension EnvironmentValues {
    /// How many icon slots wide the widget's tile is: 1 small, 2 medium, 3 large.
    var fdSlots: Int {
        get { self[FDSlotsKey.self] }
        set { self[FDSlotsKey.self] = newValue }
    }
}

/// A clock face that stays as it is at Small and, at Medium and Large, gets the date (and the time for faces that don't
/// already spell it out) beside it.
struct FDFaceTile: View {
    @Environment(\.fdSlots) private var slots
    let showsTime: Bool
    let face: (Date) -> AnyView
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            GeometryReader { g in
                if slots == 1 {
                    face(ctx.date).padding(4).frame(width: g.size.width, height: g.size.height)
                } else {
                    let side = g.size.height - 10
                    HStack(spacing: 8) {
                        face(ctx.date).frame(width: showsTime ? side : (slots == 2 ? g.size.width * 0.58 : min(side * 1.6, g.size.width * 0.4)), height: side)
                        VStack(alignment: .leading, spacing: 1) {
                            if showsTime {
                                Text(FDTime.string(ctx.date, seconds: slots >= 3))
                                    .font(.system(size: slots >= 3 ? 22 : 18, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.4)
                            }
                            if showsTime || slots >= 3 { Text(ctx.date, format: slots >= 3 ? .dateTime.weekday(.wide).month(.abbreviated).day() : .dateTime.weekday(.abbreviated).day())
                                .font(.system(size: showsTime ? 11 : 12, weight: showsTime ? .regular : .medium)).foregroundStyle(showsTime ? .secondary : .primary).lineLimit(1).minimumScaleFactor(0.3) }
                        }
                        Spacer(minLength: 0)
                    }.padding(.horizontal, 8).frame(width: g.size.width, height: g.size.height)
                }
            }
        }
    }
}

/// Day progress: a ring at Small; Medium adds the percentage in words, Large the time left.
struct FDDayProgressTile: View {
    @Environment(\.fdSlots) private var slots
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let p = FDBuiltInWidgets.dayFraction(ctx.date)
            let ring = ZStack {
                Circle().stroke(Color.primary.opacity(0.2), lineWidth: 4)
                Circle().trim(from: 0, to: p).stroke(Color.accentColor, style: StrokeStyle(lineWidth: 4, lineCap: .round)).rotationEffect(.degrees(-90))
                Text("\(Int(p * 100))%").font(.system(size: 10, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
            }
            if slots == 1 {
                ring.padding(8)
            } else {
                let left = Calendar.current.startOfDay(for: ctx.date).addingTimeInterval(86400).timeIntervalSince(ctx.date)
                HStack(spacing: 10) {
                    ring.frame(width: slots == 2 ? 34 : 40, height: slots == 2 ? 34 : 40)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(slots >= 3 ? "\(Int(left / 3600))h \(Int(left.truncatingRemainder(dividingBy: 3600) / 60))m left" : "gone").font(.system(size: 14, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.4)
                        Text(slots >= 3 ? "\(Int(p * 100))% of today is gone" : "of today").font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.4)
                    }
                    Spacer(minLength: 0)
                }.padding(.horizontal, 10)
            }
        }
    }
}

/// Pixel clock sized from its tile; the digits scale down rather than wrap.
struct FDPixelClockTile: View {
    @Environment(\.fdSlots) private var slots
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            Text(FDTime.string(ctx.date, seconds: slots >= 3, ampm: slots >= 3))
                .font(.system(size: [17, 26, 30][slots - 1 < 3 ? slots - 1 : 2], weight: .bold, design: .monospaced))
                .lineLimit(1).minimumScaleFactor(0.4).padding(.horizontal, 5)
                .foregroundStyle(.green).shadow(color: .green.opacity(0.6), radius: 3)
        }
    }
}

/// Digital clock: time on every size; the date at medium; seconds too at large.
struct FDClockTile: View {
    @Environment(\.fdSlots) private var slots
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            VStack(spacing: slots == 1 ? 0 : 2) {
                Text(FDTime.string(ctx.date, seconds: slots >= 3, ampm: slots > 1))
                    .font(.system(size: [18, 26, 30][slots - 1 < 3 ? slots - 1 : 2], weight: .semibold, design: .rounded)).monospacedDigit()
                    .minimumScaleFactor(0.4).lineLimit(1)
                Text(ctx.date, format: slots == 1 ? .dateTime.weekday(.abbreviated).day() : (slots == 2 ? .dateTime.weekday(.abbreviated).month(.abbreviated).day() : .dateTime.weekday(.wide).month(.wide).day()))
                    .font(.system(size: slots == 1 ? 9 : 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.5)
            }
            .padding(.horizontal, 6).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Weather: small temperature; medium adds condition and high/low; large adds a short hourly strip.
struct FDWeatherTile: View {
    @Environment(\.fdSlots) private var slots
    var body: some View {
        let w = FDWeather.shared
        ZStack {
            FDWeatherSky(weather: w)
            Group {
                if slots == 1 {
                    Text(w.temp.map { "\(Int($0.rounded()))°" } ?? "—").font(.system(size: 17, weight: .semibold, design: .rounded))
                } else {
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(w.temp.map { "\(Int($0.rounded()))°" } ?? "—").font(.system(size: 24, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
                            Text(FDWeather.text(w.code)).font(.system(size: 9, weight: .medium)).lineLimit(1).minimumScaleFactor(0.6)
                            if let d = w.days.first { Text("↓\(Int(d.low.rounded()))° ↑\(Int(d.high.rounded()))°").font(.system(size: 8)).lineLimit(1).minimumScaleFactor(0.6).opacity(0.85) }
                        }.layoutPriority(1)
                        if slots >= 3 {
                            Spacer(minLength: 4)
                            ForEach(w.hours.prefix(3)) { h in
                                VStack(spacing: 2) {
                                    Text(FDTime.forecastHour(h.hour)).font(.system(size: 8)).opacity(0.8).lineLimit(1).minimumScaleFactor(0.6)
                                    Image(systemName: w.symbol(for: h.code, night: false)).symbolRenderingMode(.multicolor).font(.system(size: 11))
                                    Text("\(Int(h.temp.rounded()))°").font(.system(size: 10, weight: .semibold))
                                }
                            }
                        } else {
                            Spacer(minLength: 0)
                            Image(systemName: w.currentSymbol).symbolRenderingMode(.multicolor).font(.system(size: 24))
                        }
                    }.padding(.horizontal, 8)
                }
            }
            .foregroundStyle(.white).shadow(color: .black.opacity(0.25), radius: 2)
        }
        .onAppear { w.refreshIfNeeded() }
    }
}

/// Calendar date tile; medium and large add the rest of the week.
struct FDMonthTile: View {
    @Environment(\.fdSlots) private var slots
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { ctx in
            if slots == 1 {
                VStack(spacing: 0) {
                    Text(ctx.date.formatted(.dateTime.weekday(.abbreviated)).uppercased()).font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).background(Color.red)
                    Text(ctx.date.formatted(.dateTime.day())).font(.system(size: 22, weight: .semibold, design: .rounded)).frame(maxHeight: .infinity)
                }.background(Color.white).foregroundStyle(.black)
            } else {
                let cal = Calendar.current
                let days = (0..<(slots == 2 ? 4 : 7)).compactMap { cal.date(byAdding: .day, value: $0, to: cal.startOfDay(for: ctx.date)) }
                VStack(spacing: 0) {
                    Text(ctx.date.formatted(.dateTime.month(.wide).year()).uppercased()).font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).background(Color.red)
                    HStack(spacing: 0) {
                        ForEach(Array(days.enumerated()), id: \.offset) { i, d in
                            VStack(spacing: 1) {
                                Text(d.formatted(.dateTime.weekday(.narrow))).font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
                                Text(d.formatted(.dateTime.day())).font(.system(size: i == 0 ? 17 : 14, weight: i == 0 ? .bold : .medium, design: .rounded)).foregroundStyle(i == 0 ? Color.red : .black).lineLimit(1).minimumScaleFactor(0.5)
                            }.frame(maxWidth: .infinity)
                        }
                    }.frame(maxHeight: .infinity)
                }.background(Color.white).foregroundStyle(.black)
            }
        }
    }
}

/// To-dos: how many are left; medium and large list the first ones.
struct FDTodoTile: View {
    @Environment(\.fdSlots) private var slots
    var body: some View {
        let t = FDTodos.shared
        let open = t.items.filter { !$0.done }
        if slots == 1 {
            DockTileLabel(symbol: "checklist", caption: "\(open.count) left")
        } else if slots == 2 {
            // Medium is narrow: a count line over the next item, each using the full width.
            VStack(alignment: .leading, spacing: 2) {
                Label(open.isEmpty ? "All done" : "\(open.count) left", systemImage: "checklist").font(.system(size: 13, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
                Text(open.first?.text ?? "Nothing to do").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
            }.padding(.horizontal, 10).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(spacing: 10) {
                VStack(spacing: 0) { Image(systemName: "checklist").font(.system(size: 18)); Text("\(open.count)").font(.system(size: 16, weight: .semibold, design: .rounded)) }.frame(width: 34)
                VStack(alignment: .leading, spacing: 2) {
                    if open.isEmpty { Text("All done").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6) }
                    ForEach(open.prefix(slots == 2 ? 2 : 3)) { i in Text("• " + i.text).font(.system(size: 10)).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 10)
        }
    }
}

/// Habits: today's count; the larger sizes list habits with their check marks.
struct FDHabitTile: View {
    @Environment(\.fdSlots) private var slots
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let h = FDHabits.shared
            if slots == 1 {
                DockTileLabel(symbol: "checkmark.circle", caption: "\(h.doneToday)/\(h.habits.count)")
            } else if slots == 2 {
                let next = h.habits.first { !$0.days.contains(FDHabits.today) }
                VStack(alignment: .leading, spacing: 2) {
                    Label("\(h.doneToday)/\(h.habits.count) today", systemImage: "checkmark.circle").font(.system(size: 13, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
                    Text(h.habits.isEmpty ? "Add a habit" : (next?.name ?? "All done")).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
                }.padding(.horizontal, 10).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 10) {
                    VStack(spacing: 0) {
                        Image(systemName: "checkmark.circle").font(.system(size: 18))
                        Text("\(h.doneToday)/\(h.habits.count)").font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                    }.frame(width: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        if h.habits.isEmpty { Text("Add a habit").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6) }
                        ForEach(h.habits.prefix(slots == 2 ? 2 : 3)) { habit in
                            HStack(spacing: 4) {
                                Image(systemName: habit.days.contains(FDHabits.today) ? "checkmark.circle.fill" : "circle").font(.system(size: 9))
                                Text(habit.name).font(.system(size: 10)).lineLimit(1).minimumScaleFactor(0.7)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }.padding(.horizontal, 10)
            }
        }
    }
}

/// Clipboard: the latest copied text on larger sizes.
struct FDClipTile: View {
    @Environment(\.fdSlots) private var slots
    var body: some View {
        let last = FDClipboard.shared.items.first
        if slots == 1 || last == nil {
            DockTileLabel(symbol: "doc.on.clipboard", caption: "Clips").onAppear { FDClipboard.shared.start() }
        } else {
            HStack(spacing: 8) {
                Image(systemName: "doc.on.clipboard").font(.system(size: 18))
                Text(last ?? "").font(.system(size: 10)).lineLimit(slots == 2 ? 2 : 3)
                Spacer(minLength: 0)
            }.padding(.horizontal, 10)
        }
    }
}

/// Pomodoro and timer: the time left, with the state on larger sizes.
struct FDTimerTile: View {
    @Environment(\.fdSlots) private var slots
    let model: FDTimerModel
    let symbol: String

    private func label(_ m: FDTimerModel) -> String {
        m.isPomodoro ? (m.isBreak ? "Break" : (m.running ? "Focus" : "Ready")) : (m.running ? "Running" : "Ready")
    }

    var body: some View {
        // Redraws every second whenever the dock is on screen, so the countdown always ticks.
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            GeometryReader { g in
                let _ = ctx.date
                let total = max(1, model.isBreak ? model.rest : model.duration)
                let progress = min(1, max(0, 1 - model.remaining / total))
                let time = model.display
                let bar = ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.16))
                    Capsule().fill(Color.accentColor).frame(width: max(3, (g.size.width - 16) * progress))
                }.frame(height: 3)
                if slots == 1 {
                    VStack(spacing: 4) {
                        Text(time).font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.3)
                        bar.frame(width: g.size.width - 16)
                    }.padding(.horizontal, 6).frame(width: g.size.width, height: g.size.height)
                } else if slots == 2 {
                    VStack(spacing: 2) {
                        Text(time).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.3)
                        Text(label(model)).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
                        bar.frame(width: g.size.width - 16).padding(.top, 3)
                    }.padding(.horizontal, 8).frame(width: g.size.width, height: g.size.height)
                } else {
                    let ring = min(g.size.height - 16, 44)
                    HStack(spacing: 10) {
                        ZStack {
                            Circle().stroke(Color.primary.opacity(0.14), lineWidth: 4)
                            Circle().trim(from: 0, to: progress).stroke(Color.accentColor, style: StrokeStyle(lineWidth: 4, lineCap: .round)).rotationEffect(.degrees(-90))
                            Image(systemName: model.running ? "pause.fill" : "play.fill").font(.system(size: ring * 0.3)).foregroundStyle(.secondary)
                        }.frame(width: ring, height: ring)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(time).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.3)
                            Text(label(model)).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
                        }
                        Spacer(minLength: 0)
                    }.padding(.horizontal, 10).frame(width: g.size.width, height: g.size.height)
                }
            }
        }
    }
}

/// CPU and memory as two bars that use the tile's width.
struct FDStatTile: View {
    @Environment(\.fdSlots) private var slots
    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let s = FDSysStats.shared.sample()
            if slots == 1 {
                VStack(spacing: 2) {
                    ForEach([("CPU", s.cpu), ("RAM", s.memory)], id: \.0) { label, v in
                        Text("\(label) \(Int(v * 100))").font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.4)
                    }
                }.padding(.horizontal, 4)
            } else {
                VStack(spacing: 5) {
                    bar("CPU", s.cpu)
                    bar("RAM", s.memory)
                }.padding(.horizontal, 12)
            }
        }
    }
    private func bar(_ label: String, _ v: Double) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: slots == 1 ? 8 : 10, weight: .bold)).foregroundStyle(.secondary).frame(width: slots == 1 ? 22 : 28, alignment: .leading)
            if slots > 1 {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.15))
                        Capsule().fill(Color.accentColor).frame(width: g.size.width * v)
                    }
                }.frame(height: 6)
            }
            Text("\(Int(v * 100))").font(.system(size: slots == 1 ? 11 : 12, weight: .semibold)).monospacedDigit()
        }
    }
}

/// Free space; the bar and the total join at larger sizes.
struct FDStorageTile: View {
    @Environment(\.fdSlots) private var slots
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            let s = FDSysStats.storage()
            let free = Int(s.free / 1_000_000_000), total = Int(s.total / 1_000_000_000)
            let used = s.total > 0 ? (s.total - s.free) / s.total : 0
            if slots == 1 {
                VStack(spacing: 1) {
                    Image(systemName: "internaldrive").font(.system(size: 14))
                    Text("\(free) GB").font(.system(size: 10, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                }.padding(.horizontal, 4)
            } else {
                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "internaldrive").font(.system(size: 14))
                        Text("\(free) GB free").font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                    }
                    ZStack(alignment: .leading) {
                        GeometryReader { g in
                            Capsule().fill(Color.primary.opacity(0.16))
                            Capsule().fill(Color.accentColor).frame(width: g.size.width * used)
                        }
                    }.frame(height: 5)
                    if slots >= 3 { Text("\(total - free) of \(total) GB used").font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.5) }
                }.padding(.horizontal, 12)
            }
        }
    }
}

/// Thermal pressure; the larger sizes say what it means.
struct FDThermalTile: View {
    @Environment(\.fdSlots) private var slots
    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { _ in
            let s = ProcessInfo.processInfo.thermalState
            let symbol = s == .nominal ? "thermometer.low" : (s == .fair ? "thermometer.medium" : "thermometer.high")
            let hot = s == .critical || s == .serious
            if slots == 1 {
                DockTileLabel(symbol: symbol, caption: FDBuiltInWidgets.thermalName(s), tint: hot ? .red : nil)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(hot ? Color.red : Color.primary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(FDBuiltInWidgets.thermalName(s)).font(.system(size: 17, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.5)
                        Text(slots >= 3 ? (hot ? "The Mac is slowing down to cool off" : "Running at full speed") : "Thermal state")
                            .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.5)
                    }
                    Spacer(minLength: 0)
                }.padding(.horizontal, 12)
            }
        }
    }
}

/// The LED clock sized from its tile: the dots shrink or grow so the digits always fit, with a margin.
struct FDLEDTile: View {
    @Environment(\.fdSlots) private var slots
    var body: some View {
        GeometryReader { g in
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let text = FDTime.string(ctx.date, seconds: slots >= 3, ampm: false)   // the dot font has digits only
                let cols = text.reduce(CGFloat(0)) { $0 + ($1 == ":" ? 3 : 6) } - 1
                let dot = max(1.2, min((g.size.width - 14) / cols, (g.size.height - 14) / 7))
                FDLEDText(text: text, dot: dot).frame(width: g.size.width, height: g.size.height)
            }
        }
        .background(Color.black)
    }
}
