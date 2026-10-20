import AppKit
import CoreGraphics
import Observation
import SwiftUI

/// Turns the keyboard off so it can be wiped without typing anything, pressing shortcuts or changing the volume.
///
/// Every key, modifier and media key is swallowed until it is turned off; the mouse and trackpad keep working, and
/// a small always-visible panel with a countdown and a Done button is the way out. It also turns itself off after a
/// few minutes, so it can never be left on by accident.
@MainActor
@Observable
final class KeyboardCleaning {
    static let shared = KeyboardCleaning()

    /// The longest it stays on without being turned off by hand.
    static let timeLimit: TimeInterval = 180

    private(set) var isOn = false
    private(set) var secondsLeft = Int(KeyboardCleaning.timeLimit)
    private(set) var message: String?

    @ObservationIgnored private var tap: CFMachPort?
    @ObservationIgnored private var tapSource: CFRunLoopSource?
    @ObservationIgnored private var countdown: Timer?
    @ObservationIgnored private var endsAt = Date()
    @ObservationIgnored private let panel = KeyboardCleaningPanel()

    func toggle() { isOn ? stop() : start() }

    func start() {
        guard !isOn else { return }
        guard AXIsProcessTrusted() else {
            message = "Allow Fluence Launcher under Privacy & Security → Accessibility to turn the keyboard off."
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            return
        }
        // Keys, modifiers (Shift, Caps Lock…) and system keys (volume, brightness, media).
        var mask: CGEventMask = 0
        for type in [CGEventType.keyDown, .keyUp, .flagsChanged] { mask |= CGEventMask(1) << CGEventMask(type.rawValue) }
        mask |= CGEventMask(1) << 14   // NSEvent.EventType.systemDefined
        let callback: CGEventTapCallBack = { _, type, event, info in
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let info {
                    let service = Unmanaged<KeyboardCleaning>.fromOpaque(info).takeUnretainedValue()
                    MainActor.assumeIsolated { if let tap = service.tap { CGEvent.tapEnable(tap: tap, enable: true) } }
                }
                return Unmanaged.passUnretained(event)
            }
            return nil   // swallowed
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            message = "The keyboard couldn't be turned off. Check Accessibility access in System Settings."
            return
        }
        tap = port
        tapSource = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), tapSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)

        message = nil
        isOn = true
        endsAt = Date().addingTimeInterval(Self.timeLimit)
        secondsLeft = Int(Self.timeLimit)
        panel.show()
        countdown = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            FeatureMeter.shared.time(.keyboardCleaning) { MainActor.assumeIsolated { KeyboardCleaning.shared.tick() } }
        }
    }

    func stop() {
        guard isOn else { return }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        tapSource = nil
        tap = nil
        countdown?.invalidate()
        countdown = nil
        isOn = false
        panel.hide()
    }

    private func tick() {
        let left = Int(ceil(endsAt.timeIntervalSinceNow))
        secondsLeft = max(left, 0)
        if left <= 0 { stop() }
    }
}

// MARK: - The panel that stays on screen while the keyboard is off

@MainActor
private final class KeyboardCleaningPanel {
    private var window: NSPanel?

    func show() {
        if window == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 84),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: KeyboardCleaningView())
            host.sizingOptions = []
            panel.contentView = host
            window = panel
        }
        guard let window else { return }
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let size = window.frame.size
        window.setFrameOrigin(CGPoint(x: screen.frame.midX - size.width / 2, y: screen.visibleFrame.maxY - size.height - 24))
        window.orderFrontRegardless()
    }

    func hide() { window?.orderOut(nil) }
}

private struct KeyboardCleaningView: View {
    @State private var model = KeyboardCleaning.shared

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "keyboard.badge.ellipsis")
                .font(.system(size: 24, weight: .regular))
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text("Keyboard is off").font(.system(size: 15, weight: .semibold))
                Text("Wipe away. On again in \(format(model.secondsLeft)).")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .accessibilityIdentifier("keyboardclean-countdown")
            }
            Spacer(minLength: 8)
            Button { model.stop() } label: {
                Text("Done").font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 16).padding(.vertical, 7)
                    .background(Color.accentColor, in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("keyboardclean-done")
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { FrostedSurface(cornerRadius: 22) }
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
    }

    private func format(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
