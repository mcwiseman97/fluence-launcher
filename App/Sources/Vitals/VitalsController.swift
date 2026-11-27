import AppKit
import CoreWLAN
import IOBluetooth
import IOKit.ps
import SwiftUI

/// Owns the Menu Bar Vitals status item: draws it, keeps its readings fresh at the lowest rate that still looks live,
/// shows the popover on a click and flashes a short "moment" when the Mac is plugged in or AirPods connect.
///
/// macOS does not let an app remove the system's own Battery, Wi-Fi and Bluetooth icons. This item sits beside them;
/// the settings page walks through hiding the native ones in System Settings › Control Center.
@MainActor
final class VitalsController: NSObject {
    private weak var appDelegate: AppDelegate?
    private let settings = VitalsSettings.shared
    private let model = VitalsModel.shared

    private var item: NSStatusItem?
    private var panel: DockPopoverPanel?
    private var appearanceObservation: NSKeyValueObservation?
    private var powerSource: CFRunLoopSource?
    private var pollTimer: Timer?
    private var liveTimer: Timer?
    private var liveTick = 0
    private var samplerHeld = false
    private var shownSignature = ""
    private var moment: String?
    private var momentTask: Task<Void, Never>?
    private var lastPluggedIn: Bool?
    private var connectNotification: IOBluetoothUserNotification?
    private var wifiDelegate: WiFiEvents?

    init(appDelegate: AppDelegate) {
        self.appDelegate = appDelegate
        super.init()
        settings.onChange = { [weak self] in self?.settingsChanged() }
        if settings.enabled { start() }
        if CommandLine.arguments.contains("--show-vitals-panel") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.showPopover() }
        }
    }

    // MARK: Lifecycle

    private var lastAppearanceDark: Bool?

    private func start() {
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "FluenceVitals"
        item.behavior = []
        if let button = item.button {
            button.target = self
            button.action = #selector(clicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("Menu Bar Vitals")
            button.setAccessibilityIdentifier("vitals-item")
            button.imagePosition = .imageOnly
            // Redraw only when light or dark really changes: drawing the item itself reports an appearance change,
            // which used to loop and kept the app near 100% CPU while the pointer moved.
            appearanceObservation = button.observe(\.effectiveAppearance, options: []) { [weak self] button, _ in
                let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                Task { @MainActor in
                    guard let self, self.lastAppearanceDark != dark else { return }
                    self.lastAppearanceDark = dark
                    self.render(force: true)
                }
            }
        }
        self.item = item
        model.refresh()
        model.refreshDisk()
        model.readOutputDeviceName()
        lastPluggedIn = model.battery.pluggedIn
        watchPower()
        watchWiFi()
        watchBluetooth()
        schedulePolling()
        render(force: true)
    }

    private func stop() {
        closePopover()
        momentTask?.cancel()
        moment = nil
        pollTimer?.invalidate(); pollTimer = nil
        if samplerHeld { SystemStats.shared.release(); samplerHeld = false }
        if let powerSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSource, .defaultMode); self.powerSource = nil }
        connectNotification?.unregister(); connectNotification = nil
        CWWiFiClient.shared().delegate = nil
        try? CWWiFiClient.shared().stopMonitoringAllEvents()
        wifiDelegate = nil
        appearanceObservation = nil
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
        shownSignature = ""
    }

    private func settingsChanged() {
        if settings.enabled, item == nil { start(); return }
        if !settings.enabled, item != nil { stop(); return }
        guard item != nil else { return }
        schedulePolling()
        if settings.showNetworkName { model.requestNetworkNameAccess() }
        render(force: true)
    }

    // MARK: Polling

    /// A slow beat for what has no event (Wi-Fi signal, Bluetooth), a two second beat only while a slot shows
    /// something that moves on its own (volume, brightness, CPU, memory). The popover adds its own beat while open.
    private func schedulePolling() {
        let wantsSampler = settings.wantsSampler
        if wantsSampler != samplerHeld {
            if wantsSampler { SystemStats.shared.acquire() } else { SystemStats.shared.release() }
            samplerHeld = wantsSampler
        }
        let interval: TimeInterval = (settings.wantsSampler || settings.wantsFastPoll) ? 2 : 20
        if pollTimer?.timeInterval == interval { return }
        pollTimer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = interval * 0.3
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func poll() {
        if panel == nil {
            model.refresh()
            if [settings.ring, settings.bar].contains(.disk) { model.refreshDisk() }
        }
        render()
    }

    // MARK: Events

    private func watchPower() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let controller = Unmanaged<VitalsController>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { controller.powerChanged() }
        }, context)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        powerSource = source
    }

    private func powerChanged() {
        model.refreshBattery()
        let plugged = model.battery.pluggedIn
        if let last = lastPluggedIn, plugged, !last, settings.momentPlugIn, model.battery.present {
            flash("Charging \(model.battery.percent)%")
        }
        lastPluggedIn = plugged
        render()
    }

    private func watchWiFi() {
        let events = WiFiEvents { [weak self] in self?.model.refresh(); self?.render() }
        wifiDelegate = events
        let client = CWWiFiClient.shared()
        client.delegate = events
        for event in [CWEventType.powerDidChange, .ssidDidChange, .linkDidChange] { try? client.startMonitoringEvent(with: event) }
    }

    private func watchBluetooth() {
        guard ProcessInfo.processInfo.environment["FLUENCE_TEST_NO_BLUETOOTH"] == nil else { return }
        connectNotification = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(bluetoothConnected(_:device:)))
    }

    /// IOBluetooth calls this on its own coordinator queue, so it must not be main-actor isolated (the runtime
    /// asserts the executor and traps otherwise). Read the device here, then hop to the main actor.
    @objc nonisolated private func bluetoothConnected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        let name = device.name ?? "Bluetooth device"
        let audio = device.deviceClassMajor == UInt32(kBluetoothDeviceClassMajorAudio)
        Task { @MainActor [self] in
            // The connect event fires a moment before the device is usable, and once for every paired device at
            // launch; only a fresh connection while the item is up counts.
            self.model.refreshBluetoothState()
            let isPods = name.localizedCaseInsensitiveContains("airpods") || name.localizedCaseInsensitiveContains("beats") || audio
            if isPods, self.settings.momentAirPods { self.flash("\(name) connected") }
            self.render()
        }
    }

    // MARK: Drawing

    private func flash(_ text: String) {
        moment = text
        momentTask?.cancel()
        render(force: true)
        momentTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            self?.moment = nil
            self?.render(force: true)
        }
    }

    private var foreground: NSColor {
        let dark = item?.button?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return dark ? .white : .black
    }

    private func render(force: Bool = false) {
        guard let button = item?.button else { return }
        let spec = VitalsRenderer.spec(settings: settings, model: model, foreground: foreground, moment: moment)
        let signature = "\(spec)"
        guard force || signature != shownSignature else { return }
        shownSignature = signature
        button.image = VitalsRenderer.image(spec)
        button.toolTip = tooltip()
    }

    private func tooltip() -> String {
        var parts: [String] = []
        if model.battery.present { parts.append("Battery \(model.battery.percent)%") }
        if model.wifiOn { parts.append(model.wifiConnected ? "Wi-Fi connected" : "Wi-Fi not connected") } else { parts.append("Wi-Fi off") }
        parts.append(model.bluetoothOn ? "Bluetooth \(model.bluetoothConnectedCount) connected" : "Bluetooth off")
        return parts.joined(separator: " · ")
    }

    // MARK: Clicks and popover

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu(from: sender)
        } else if panel != nil { closePopover() } else { showPopover() }
    }

    private func showMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        let open = NSMenuItem(title: "Menu Bar Vitals Settings…", action: #selector(openSettings), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        let hide = NSMenuItem(title: "Hide Menu Bar Vitals", action: #selector(hideItem), keyEquivalent: "")
        hide.target = self
        menu.addItem(hide)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @objc private func openSettings() {
        SettingsNavigator.shared.request = "vitals"
        appDelegate?.openSettings()
    }

    @objc private func hideItem() { settings.enabled = false }

    private func showPopover() {
        guard let button = item?.button, let window = button.window, panel == nil else { return }
        model.refresh()
        model.refreshDisk()
        model.readOutputDeviceName()
        model.refreshBluetoothDetail()
        SystemStats.shared.acquire()
        startLiveTimer()
        let root = VitalsPopoverView(openSettings: { [weak self] in self?.closePopover(); self?.openSettings() },
                                     close: { [weak self] in self?.closePopover() })
        let width: CGFloat = 352
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: width, height: 600)
        let height = min(max(host.fittingSize.height, 120), 760)
        let size = CGSize(width: width, height: height)
        let panel = DockPopoverPanel(size: size)
        panel.level = .popUpMenu
        panel.hasShadow = true
        panel.allowsTypingAssist = false
        panel.onClose = { [weak self] in self?.popoverClosed() }
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? anchor
        let x = min(max(anchor.midX - size.width / 2, visible.minX + 8), visible.maxX - size.width - 8)
        panel.setFrame(NSRect(x: x, y: max(anchor.minY - size.height - 6, visible.minY + 8), width: size.width, height: size.height), display: true)
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    private func closePopover() {
        guard let panel else { return }
        panel.orderOut(nil)
        popoverClosed()
    }

    private func popoverClosed() {
        guard panel != nil else { return }
        panel = nil
        liveTimer?.invalidate(); liveTimer = nil
        SystemStats.shared.release()
    }

    private func startLiveTimer() {
        liveTick = 0
        liveTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.liveTick += 1
                self.model.refreshLive()
                if self.liveTick % 5 == 0 { self.model.refreshBluetoothState() }
                if self.liveTick % 30 == 0 { self.model.refreshBluetoothDetail() }
                self.render()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        liveTimer = timer
    }
}

/// CoreWLAN calls its delegate on its own queue; this hops to the main actor.
private final class WiFiEvents: NSObject, CWEventDelegate, @unchecked Sendable {
    private let changed: @MainActor () -> Void
    init(changed: @escaping @MainActor () -> Void) { self.changed = changed }
    func powerStateDidChangeForWiFiInterface(withName interfaceName: String) { fire() }
    func ssidDidChangeForWiFiInterface(withName interfaceName: String) { fire() }
    func linkDidChangeForWiFiInterface(withName interfaceName: String) { fire() }
    private func fire() { let handler = changed; Task { @MainActor in handler() } }
}
