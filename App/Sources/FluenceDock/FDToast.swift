import AppKit
import SwiftUI

/// A small glass confirmation above the dock: "Force Quit Notes?" with Confirm and Cancel, gone after a few seconds.
@MainActor
final class FDToast {
    private var panel: NSPanel?
    private var dismiss: DispatchWorkItem?

    func confirm(_ text: String, near rect: NSRect, action: @escaping () -> Void) {
        close()
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.isFloatingPanel = true
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 5)
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        let view = FDToastView(text: text, confirm: { [weak self] in self?.close(); action() }, cancel: { [weak self] in self?.close() })
        let host = NSHostingView(rootView: view)
        host.sizingOptions = [.intrinsicContentSize]
        p.contentView = host
        let size = host.fittingSize
        let dock = FDController.shared.dockFrame()
        p.setFrame(NSRect(x: rect.midX - size.width / 2, y: dock.maxY + 4 - 20, width: size.width, height: size.height), display: true)
        p.orderFrontRegardless()
        panel = p
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.close() } }
        dismiss = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    func close() {
        dismiss?.cancel(); dismiss = nil
        panel?.orderOut(nil); panel?.contentView = nil; panel = nil
    }
}

struct FDToastView: View {
    let text: String
    let confirm: () -> Void
    let cancel: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Text(text).font(.system(size: 13, weight: .semibold))
            Button("Confirm", action: confirm).buttonStyle(.borderedProminent).controlSize(.small).tint(.red)
            Button("Cancel", action: cancel).buttonStyle(.bordered).controlSize(.small)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .fdGlass(16)
        .padding(20)
        .preferredColorScheme(FDStore.shared.s.panelScheme)
    }
}
