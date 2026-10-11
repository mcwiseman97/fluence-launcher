import AppKit
import VehlaDockWidgetSDK
import SwiftUI

/// A complete small widget. It shows the parts of the SDK in about a hundred lines:
///  - `settings` the host draws under Settings → Dock Bar,
///  - `context.schedule` for a timer that pauses while the widget is hidden,
///  - `context.setBadge` for a badge on the tile,
///  - `menuActions` on the tile's right-click menu,
///  - capabilities from extension.json (`clipboardWrite`, `notifications`) that gate what it may do.
@objc(ClockWidgetPlugin)
public final class ClockWidgetPlugin: NSObject, FluenceDockWidgetPlugin {
    public let apiVersion = FluenceDockWidgetAPIVersion
    public let widgets = [
        FluenceDockWidgetDescriptor(
            id: "clock", title: "Clock", subtitle: "Time with seconds and a chime", systemImage: "clock",
            preferredPopupWidth: 320, preferredPopupHeight: 220,
            supportedSurfaces: [.compact, .inline, .popup],
            settings: [
                .toggle(key: "use24Hour", title: "24-hour time", defaultValue: true),
                .toggle(key: "showSeconds", title: "Show seconds", defaultValue: false),
                .toggle(key: "chime", title: "Notify on the hour", detail: "Needs the notifications capability.", defaultValue: false),
                .choice(key: "style", title: "Digits", choices: [("rounded", "Rounded"), ("mono", "Monospaced")], defaultID: "rounded"),
            ],
            menuActions: [
                FluenceDockWidgetMenuAction(id: "copy", title: "Copy Time", systemImage: "doc.on.doc"),
                FluenceDockWidgetMenuAction(id: "toggle24", title: "Switch 12/24-Hour", systemImage: "arrow.2.squarepath"),
            ]
        ),
    ]

    @MainActor private let model = ClockModel()

    @MainActor
    public func makeViewController(widgetID: String, surface: FluenceDockWidgetSurface, context: FluenceDockWidgetContext) throws -> NSViewController {
        model.attach(context)
        return FluenceHostingController(ClockView(surface: surface, model: model))
    }

    @MainActor
    public func widget(_ widgetID: String, settingDidChange key: String) { model.refresh() }

    @MainActor
    public func widget(_ widgetID: String, performAction actionID: String) {
        switch actionID {
        case "copy": model.copyTime()
        case "toggle24": model.toggle24Hour()
        default: break
        }
    }

    @MainActor
    public func widgetWillClose(_ widgetID: String) { model.detach() }
}

@MainActor
final class ClockModel: ObservableObject {
    @Published var now = Date()
    private var context: FluenceDockWidgetContext?
    private var task: VehlaDockWidgetScheduledTask?
    private var lastChimeHour = -1

    var use24Hour: Bool { context?.settings.bool("use24Hour") ?? true }
    var showSeconds: Bool { context?.settings.bool("showSeconds") ?? false }
    var monospaced: Bool { context?.settings.string("style") == "mono" }

    var text: String {
        let formatter = DateFormatter()
        formatter.dateFormat = (use24Hour ? "HH:mm" : "h:mm") + (showSeconds ? ":ss" : "") + (use24Hour ? "" : " a")
        return formatter.string(from: now)
    }

    func attach(_ context: FluenceDockWidgetContext) {
        guard self.context == nil else { return }
        self.context = context
        // Runs once a second while the widget is on screen and not at all while it's hidden.
        task = context.schedule(every: 1) { [weak self] in self?.tick() }
        refresh()
    }

    func detach() {
        task?.cancel()
        context = nil
    }

    func refresh() {
        now = Date()
        // A badge shows the AM/PM marker in 12-hour mode, as a small example.
        let calendar = Calendar.current
        context?.setBadge(use24Hour ? nil : (calendar.component(.hour, from: now) < 12 ? "AM" : "PM"), tint: .systemIndigo)
        objectWillChange.send()
    }

    private func tick() {
        refresh()
        let hour = Calendar.current.component(.hour, from: now)
        if Calendar.current.component(.minute, from: now) == 0, hour != lastChimeHour {
            lastChimeHour = hour
            if context?.settings.bool("chime") == true { context?.notify(title: "It's \(text)", body: "On the hour.") }
        }
    }

    func copyTime() {
        guard context?.hasCapability("clipboardWrite") == true else { return }
        context?.copyText(text)
    }

    func toggle24Hour() { context?.log("Use Settings → Dock Bar to change the 12/24-hour setting.") }
}

struct ClockView: View {
    let surface: FluenceDockWidgetSurface
    @ObservedObject var model: ClockModel

    private var digits: Font { .system(size: surface == .popup ? 44 : 13, weight: .semibold, design: model.monospaced ? .monospaced : .rounded) }

    var body: some View {
        switch surface {
        case .compact:
            FluenceTileFace(symbol: "clock", value: model.text, caption: nil)
        case .inline:
            HStack {
                Image(systemName: "clock")
                Text(model.text).font(digits).monospacedDigit()
                Spacer()
            }
            .padding(.horizontal, 12)
        case .popup:
            VStack(spacing: 12) {
                Text(model.text).font(digits).monospacedDigit()
                Text(model.now.formatted(date: .complete, time: .omitted)).foregroundStyle(.secondary)
                Button("Copy Time") { model.copyTime() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
        @unknown default:
            EmptyView()
        }
    }
}
