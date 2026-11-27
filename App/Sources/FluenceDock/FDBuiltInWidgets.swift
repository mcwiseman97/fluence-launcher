import AppKit
import Darwin
import Observation
import SwiftUI

/// Widgets made for Fluence Dock stacks. They add to the existing widget catalog.
@MainActor
enum FDBuiltInWidgets {
    static var all: [DockWidget] {
        FDBuiltInWidgets.art + FDBuiltInWidgets.more + FDBuiltInWidgets.batch5 + [quickActions, digitalClock, analogClock, flipClock, worldClock, dayProgress, cpuMemory, storage, pomodoro, timer, calculator, showDesktop, colorPicker]
    }

    static let quickActions = DockWidget(
        id: "fd-quick-actions", title: "Quick Actions", symbol: "bolt.square",
        tile: { AnyView(DockTileLabel(symbol: "bolt.square", caption: "Actions")) },
        detail: { AnyView(FDPanelContent(title: "Quick Actions", symbol: "bolt.square") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(FDStore.shared.s.ccActions.filter { $0.kind != .empty }) { a in
                    Button { FDController.shared.features.widgets.close(); FDQuick.run(a) } label: {
                        VStack(spacing: 4) { Image(systemName: a.icon).font(.system(size: 18 * a.scale)); Text(a.label).font(.system(size: 10)).lineLimit(1) }
                            .frame(maxWidth: .infinity).padding(.vertical, 10).cardBackground()
                    }.buttonStyle(.plain)
                }
            }
        }) },
        detailSize: CGSize(width: 320, height: 200)
    )

    // MARK: Clocks

    static let digitalClock = DockWidget(
        id: "fd-clock-digital", title: "Clock", symbol: "clock",
        tile: { AnyView(FDClockTile()) },
        detail: { AnyView(FDPanelContent(title: "Clock", symbol: "clock") {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                VStack(spacing: 6) {
                    Text(FDTime.string(ctx.date, seconds: true)).font(.system(size: 48, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text(ctx.date, format: .dateTime.weekday(.wide).month(.wide).day().year()).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }) },
        detailSize: CGSize(width: 340, height: 200)
    )

    static let analogClock = DockWidget(
        id: "fd-clock-analog", title: "Analog Clock", symbol: "clock.fill",
        tile: { AnyView(FDFaceTile(showsTime: true) { AnyView(AnalogFace(date: $0)) }) },
        detail: { AnyView(FDPanelContent(title: "Analog Clock", symbol: "clock.fill") {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in AnalogFace(date: ctx.date).frame(width: 200, height: 200).frame(maxWidth: .infinity) }
        }) },
        detailSize: CGSize(width: 300, height: 300)
    )

    static let flipClock = DockWidget(
        id: "fd-clock-flip", title: "Flip Clock", symbol: "rectangle.split.2x1",
        tile: { AnyView(FDFaceTile(showsTime: false) { d in AnyView(HStack(spacing: 2) {
            flipCard(FDTime.hour(d))
            flipCard(d.formatted(.dateTime.minute(.twoDigits)))
        }) }) },
        detail: { AnyView(FDPanelContent(title: "Flip Clock", symbol: "rectangle.split.2x1") {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                HStack(spacing: 6) {
                    flipCard(FDTime.hour(ctx.date), big: true)
                    flipCard(ctx.date.formatted(.dateTime.minute(.twoDigits)), big: true)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }) },
        detailSize: CGSize(width: 320, height: 200)
    )

    @ViewBuilder static func flipCard(_ text: String, big: Bool = false) -> some View {
        Text(text).font(.system(size: big ? 56 : 16, weight: .bold, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.4)
            .padding(.horizontal, big ? 12 : 4).padding(.vertical, big ? 8 : 2)
            .background(RoundedRectangle(cornerRadius: big ? 12 : 5).fill(Color.black.opacity(0.45)))
            .overlay(Rectangle().fill(Color.black.opacity(0.5)).frame(height: 1))
    }

    static let worldClock = DockWidget(
        id: "fd-clock-world", title: "World Clock", symbol: "globe",
        tile: { AnyView(TimelineView(.periodic(from: .now, by: 30)) { ctx in
            VStack(spacing: 0) {
                Image(systemName: "globe").font(.system(size: 14))
                Text("\(FDTime.string(ctx.date)) \(TimeZone.current.abbreviation() ?? "")").font(.system(size: 10, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5).padding(.horizontal, 4)
            }
        }) },
        detail: { AnyView(FDPanelContent(title: "World Clock", symbol: "globe") {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                VStack(spacing: 8) {
                    ForEach([("Los Angeles", "America/Los_Angeles"), ("New York", "America/New_York"), ("London", "Europe/London"), ("Tokyo", "Asia/Tokyo"), ("Sydney", "Australia/Sydney")], id: \.1) { city in
                        HStack {
                            Text(city.0)
                            Spacer()
                            Text(FDTime.string(ctx.date, timeZone: TimeZone(identifier: city.1) ?? .current))
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }) },
        detailSize: CGSize(width: 320, height: 260)
    )

    static let dayProgress = DockWidget(
        id: "fd-day-progress", title: "Day Progress", symbol: "sun.max",
        tile: { AnyView(FDDayProgressTile()) },
        detail: { AnyView(FDPanelContent(title: "Day Progress", symbol: "sun.max") {
            TimelineView(.periodic(from: .now, by: 30)) { ctx in
                let p = dayFraction(ctx.date)
                VStack(spacing: 10) {
                    ProgressView(value: p)
                    Text("\(Int(p * 100))% of the day is gone").foregroundStyle(.secondary)
                    Text(Calendar.current.date(bySettingHour: 0, minute: 0, second: 0, of: ctx.date.addingTimeInterval(86400))!.timeIntervalSince(ctx.date).formattedLeft + " left").font(.title3)
                }
            }
        }) },
        detailSize: CGSize(width: 300, height: 180)
    )

    static func dayFraction(_ d: Date) -> Double {
        let start = Calendar.current.startOfDay(for: d)
        return min(1, max(0, d.timeIntervalSince(start) / 86400))
    }

    // MARK: System

    static let cpuMemory = DockWidget(
        id: "fd-cpu-memory", title: "CPU & Memory", symbol: "cpu",
        tile: { AnyView(FDStatTile()) },
        detail: { AnyView(FDPanelContent(title: "CPU & Memory", symbol: "cpu") {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let s = FDSysStats.shared.sample()
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading) { Text("CPU \(Int(s.cpu * 100))%"); ProgressView(value: s.cpu) }
                    VStack(alignment: .leading) { Text("Memory \(Int(s.memory * 100))%"); ProgressView(value: s.memory) }
                }
            }
        }) },
        detailSize: CGSize(width: 300, height: 170)
    )

    @ViewBuilder static func statLine(_ label: String, _ v: Double) -> some View {
        HStack(spacing: 3) {
            Text(label).font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary).frame(width: 22, alignment: .leading)
            Text("\(Int(v * 100))").font(.system(size: 11, weight: .semibold)).monospacedDigit()
        }
        .overlay(alignment: .bottom) { GeometryReader { g in Rectangle().fill(Color.accentColor).frame(width: g.size.width * v, height: 2).offset(y: g.size.height - 2) } }
    }

    static let storage = DockWidget(
        id: "fd-storage", title: "Storage", symbol: "internaldrive",
        tile: { AnyView(FDStorageTile()) },
        detail: { AnyView(FDPanelContent(title: "Storage", symbol: "internaldrive") {
            let s = FDSysStats.storage()
            VStack(alignment: .leading, spacing: 8) {
                ProgressView(value: s.total > 0 ? (s.total - s.free) / s.total : 0)
                Text("\(Int(s.free / 1_000_000_000)) GB available of \(Int(s.total / 1_000_000_000)) GB").foregroundStyle(.secondary)
            }
        }) },
        detailSize: CGSize(width: 300, height: 150)
    )

    // MARK: Focus

    static let pomodoro = DockWidget(
        id: "fd-pomodoro", title: "Pomodoro", symbol: "timer",
        tile: { AnyView(FDTimerTile(model: FDTimerModel.pomodoro, symbol: "timer")) },
        detail: { AnyView(FDTimerDetail(model: FDTimerModel.pomodoro, title: "Pomodoro")) },
        detailSize: CGSize(width: 300, height: 220)
    )

    static let timer = DockWidget(
        id: "fd-timer", title: "Timer", symbol: "hourglass",
        tile: { AnyView(FDTimerTile(model: FDTimerModel.countdown, symbol: "hourglass")) },
        detail: { AnyView(FDTimerDetail(model: FDTimerModel.countdown, title: "Timer")) },
        detailSize: CGSize(width: 300, height: 220)
    )

    // MARK: Utilities

    static let calculator = DockWidget(
        id: "fd-calculator", title: "Calculator", symbol: "plus.forwardslash.minus",
        tile: { AnyView(DockTileLabel(symbol: "plus.forwardslash.minus", caption: "Calc")) },
        detail: { AnyView(FDCalculatorView()) },
        detailSize: CGSize(width: 300, height: 190)
    )

    static let showDesktop = DockWidget(
        id: "fd-show-desktop", title: "Show Desktop", symbol: "menubar.dock.rectangle",
        tile: { AnyView(DockTileLabel(symbol: "menubar.dock.rectangle", caption: "Desktop")) },
        detail: { AnyView(FDPanelContent(title: "Show Desktop", symbol: "menubar.dock.rectangle") {
            Button("Hide All Windows") {
                FDController.shared.features.widgets.close()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != getpid() { app.hide() }
                }
            }.buttonStyle(.borderedProminent)
        }) },
        detailSize: CGSize(width: 260, height: 130)
    )

    static let colorPicker = DockWidget(
        id: "fd-color-picker", title: "Color Picker", symbol: "eyedropper",
        tile: { AnyView(DockTileLabel(symbol: "eyedropper", caption: "Color")) },
        detail: { AnyView(FDColorPickerView()) },
        detailSize: CGSize(width: 280, height: 170)
    )
}

// MARK: - Helpers

struct AnalogFace: View {
    let date: Date
    var body: some View {
        GeometryReader { g in
            let r = min(g.size.width, g.size.height) / 2
            let c = Calendar.current
            let h = Double(c.component(.hour, from: date) % 12), m = Double(c.component(.minute, from: date)), s = Double(c.component(.second, from: date))
            ZStack {
                Circle().fill(Color.black.opacity(0.35)).overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
                ForEach(0..<12, id: \.self) { i in
                    Rectangle().fill(Color.white.opacity(0.6)).frame(width: 1, height: r * 0.1).offset(y: -r * 0.88).rotationEffect(.degrees(Double(i) * 30))
                }
                hand(r * 0.5, 3, (h + m / 60) * 30)
                hand(r * 0.75, 2, (m + s / 60) * 6)
                hand(r * 0.8, 1, s * 6, .red)
                Circle().fill(Color.white).frame(width: 5, height: 5)
            }
            .frame(width: r * 2, height: r * 2).position(x: g.size.width / 2, y: g.size.height / 2)
        }
    }
    private func hand(_ len: CGFloat, _ w: CGFloat, _ deg: Double, _ color: Color = .white) -> some View {
        Capsule().fill(color).frame(width: w, height: len).offset(y: -len / 2).rotationEffect(.degrees(deg))
    }
}

@MainActor
final class FDSysStats {
    static let shared = FDSysStats()
    private var last: (user: UInt32, sys: UInt32, idle: UInt32, nice: UInt32)?
    private var cachedAt = Date.distantPast
    private var cached: (cpu: Double, memory: Double) = (0, 0)

    func sample() -> (cpu: Double, memory: Double) {
        if Date().timeIntervalSince(cachedAt) < 0.8 { return cached }
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) } }
        var cpu = cached.cpu
        if ok == KERN_SUCCESS {
            let cur = (info.cpu_ticks.0, info.cpu_ticks.3, info.cpu_ticks.2, info.cpu_ticks.1)
            if let l = last {
                let busy = Double((cur.0 &- l.user) &+ (cur.1 &- l.sys) &+ (cur.3 &- l.nice))
                let total = busy + Double(cur.2 &- l.idle)
                if total > 0 { cpu = busy / total }
            }
            last = (cur.0, cur.1, cur.2, cur.3)
        }
        var vm = vm_statistics64()
        var vcount = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let vok = withUnsafeMutablePointer(to: &vm) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(vcount)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &vcount) } }
        var mem = cached.memory
        if vok == KERN_SUCCESS {
            let page = 16384.0
            let used = (Double(vm.active_count) + Double(vm.wire_count) + Double(vm.compressor_page_count)) * page
            mem = min(1, used / Double(ProcessInfo.processInfo.physicalMemory))
        }
        cached = (cpu, mem)
        cachedAt = Date()
        return cached
    }

    static func storage() -> (free: Double, total: Double) {
        let url = URL(fileURLWithPath: "/")
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        return (Double(v?.volumeAvailableCapacityForImportantUsage ?? 0), Double(v?.volumeTotalCapacity ?? 0))
    }
}

@MainActor
@Observable
final class FDTimerModel {
    static let pomodoro = FDTimerModel(work: 25 * 60, rest: 5 * 60)
    static let countdown = FDTimerModel(work: 10 * 60, rest: 0)
    var duration: Double
    let rest: Double
    var isBreak = false
    var endsAt: Date?
    var remainingWhenPaused: Double
    let isPomodoro: Bool

    init(work: Double, rest: Double) {
        duration = work; self.rest = rest; remainingWhenPaused = work; isPomodoro = rest > 0
    }
    var running: Bool { endsAt != nil }
    var remaining: Double {
        guard let e = endsAt else { return remainingWhenPaused }
        let r = e.timeIntervalSinceNow
        if r <= 0 { finish(); return remainingWhenPaused }
        return r
    }
    var display: String { let r = Int(remaining.rounded(.up)); return String(format: "%d:%02d", r / 60, r % 60) }
    func start() { endsAt = Date().addingTimeInterval(remainingWhenPaused) }
    func pause() { remainingWhenPaused = remaining; endsAt = nil }
    func reset() { endsAt = nil; isBreak = false; remainingWhenPaused = duration }
    private func finish() {
        endsAt = nil
        NSSound.beep()
        if isPomodoro { isBreak.toggle(); remainingWhenPaused = isBreak ? rest : duration } else { remainingWhenPaused = duration }
    }
}

struct FDTimerDetail: View {
    let model: FDTimerModel
    let title: String
    var body: some View {
        FDPanelContent(title: title, symbol: model.isPomodoro ? "timer" : "hourglass") {
            VStack(spacing: 12) {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(model.display).font(.system(size: 44, weight: .semibold, design: .rounded)).monospacedDigit()
                }
                Text(model.isBreak ? "Break" : (model.running ? "Focus" : "Ready")).foregroundStyle(.secondary)
                HStack {
                    Button(model.running ? "Pause" : "Start") { model.running ? model.pause() : model.start() }.buttonStyle(.borderedProminent)
                    Button("Reset") { model.reset() }
                    if !model.isPomodoro {
                        Menu("Length") {
                            ForEach([1, 5, 10, 15, 30, 60], id: \.self) { m in Button("\(m) min") { model.duration = Double(m * 60); model.reset() } }
                        }.fixedSize()
                    }
                }
            }.frame(maxWidth: .infinity)
        }
    }
}

struct FDCalculatorView: View {
    @State private var text = ""
    @State private var result = ""
    var body: some View {
        FDPanelContent(title: "Calculator", symbol: "plus.forwardslash.minus") {
            VStack(alignment: .leading, spacing: 10) {
                TextField("2 * (3 + 4)", text: $text).textFieldStyle(.roundedBorder).onSubmit { evaluate() }
                Text(result).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit().textSelection(.enabled)
                Text("Press Return to calculate.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private func evaluate() {
        let cleaned = text.replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
        guard !cleaned.isEmpty, cleaned.allSatisfy({ "0123456789+-*/().% ".contains($0) }) else { result = "Invalid"; return }
        let exp = NSExpression(format: cleaned.contains(".") ? cleaned : cleaned.replacingOccurrences(of: "/", with: ".0/"))
        if let v = exp.expressionValue(with: nil, context: nil) as? NSNumber { result = v.doubleValue.formatted(.number.precision(.fractionLength(0...8))) } else { result = "Invalid" }
    }
}

struct FDColorPickerView: View {
    @State private var hex = ""
    var body: some View {
        FDPanelContent(title: "Color Picker", symbol: "eyedropper") {
            VStack(alignment: .leading, spacing: 10) {
                Button("Pick a Color on Screen") {
                    NSColorSampler().show { color in
                        guard let c = color?.usingColorSpace(.sRGB) else { return }
                        let value = String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
                        Task { @MainActor in
                            hex = value
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(value, forType: .string)
                        }
                    }
                }.buttonStyle(.borderedProminent)
                if !hex.isEmpty { Text("\(hex) copied").font(.system(size: 18, weight: .semibold, design: .monospaced)) }
            }
        }
    }
}

extension Double {
    var formattedLeft: String { let m = Int(self / 60); return "\(m / 60)h \(m % 60)m" }
}
