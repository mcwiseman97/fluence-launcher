import AppKit
import Foundation
import SwiftUI

/// Switches macOS between light and dark at set times of day.
@MainActor
final class AppearanceSchedule {
    static let shared = AppearanceSchedule()
    static let enabledKey = "appearanceScheduleEnabled"
    static let lightKey = "appearanceLightMinutes"   // minutes after midnight
    static let darkKey = "appearanceDarkMinutes"

    private var timer: Timer?
    private var lastApplied: Bool?

    static var lightMinutes: Int {
        UserDefaults.standard.object(forKey: lightKey) != nil ? UserDefaults.standard.integer(forKey: lightKey) : 7 * 60
    }
    static var darkMinutes: Int {
        UserDefaults.standard.object(forKey: darkKey) != nil ? UserDefaults.standard.integer(forKey: darkKey) : 19 * 60 + 30
    }

    /// Whether dark mode should be on at `minute` after midnight.
    static func shouldBeDark(at minute: Int, light: Int, dark: Int) -> Bool {
        if light == dark { return false }
        if light < dark { return minute < light || minute >= dark }
        return minute >= dark && minute < light
    }

    func sync() {
        timer?.invalidate()
        timer = nil
        guard UserDefaults.standard.bool(forKey: Self.enabledKey) else { return }
        evaluate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            FeatureMeter.shared.time(.appearanceSchedule) { MainActor.assumeIsolated { AppearanceSchedule.shared.evaluate() } }
        }
        timer?.tolerance = 10
    }

    private func evaluate() {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: Date())
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let dark = Self.shouldBeDark(at: minute, light: Self.lightMinutes, dark: Self.darkMinutes)
        // Only act when the wanted state changes, so a manual switch in between isn't undone every minute.
        guard dark != lastApplied else { return }
        lastApplied = dark
        let script = "tell application \"System Events\" to tell appearance preferences to set dark mode to \(dark ? "true" : "false")"
        DispatchQueue.global(qos: .utility).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
            process.waitUntilExit()
        }
    }
}

struct AppearanceScheduleSection: View {
    @AppStorage(AppearanceSchedule.enabledKey) private var enabled = false
    @State private var light = Self.date(from: AppearanceSchedule.lightMinutes)
    @State private var dark = Self.date(from: AppearanceSchedule.darkMinutes)

    private static func date(from minutes: Int) -> Date {
        Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
    }

    private static func minutes(of date: Date) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    var body: some View {
        Section {
            Toggle("Switch between light and dark by the time of day", isOn: $enabled)
                .onChange(of: enabled) { _, _ in AppearanceSchedule.shared.sync() }
                .accessibilityIdentifier("appearance-schedule")
            if enabled {
                DatePicker("Light from", selection: $light, displayedComponents: .hourAndMinute)
                    .onChange(of: light) { _, value in
                        UserDefaults.standard.set(Self.minutes(of: value), forKey: AppearanceSchedule.lightKey)
                        AppearanceSchedule.shared.sync()
                    }
                DatePicker("Dark from", selection: $dark, displayedComponents: .hourAndMinute)
                    .onChange(of: dark) { _, value in
                        UserDefaults.standard.set(Self.minutes(of: value), forKey: AppearanceSchedule.darkKey)
                        AppearanceSchedule.shared.sync()
                    }
            }
        } header: { Text("Appearance by time") } footer: {
            Text("macOS can follow sunrise and sunset itself in System Settings › Appearance › Auto. This is for fixed times. The first switch asks permission to control System Events. A manual change you make in between is left alone until the next scheduled time.")
        }
    }
}
