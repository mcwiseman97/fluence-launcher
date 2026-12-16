import AppKit
import SwiftUI

/// A settings-page sample of the preview panel, the switcher or Glance, built from the real panel views and the current
/// settings, with sample windows. Nothing is captured and nothing in it is clickable.
struct FDPreviewSample: View {
    let mode: FDPreviewModel.Mode
    @State private var store = FDStore.shared

    private func model() -> FDPreviewModel {
        let m = FDPreviewModel()
        m.settings = store.s
        m.mode = mode
        let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        m.app = finder
        let pid = finder?.processIdentifier ?? getpid()
        let titles = ["Downloads", "Documents", "Pictures"]
        m.windows = titles.enumerated().map { i, t in
            FDWindow(id: CGWindowID(900_001 + i), pid: pid, title: t, ax: AXUIElementCreateSystemWide(), minimized: i == 2,
                     frame: CGRect(x: 0, y: 0, width: 1200, height: 760), fullscreen: false, onScreen: true)
        }
        m.selected = m.windows.first?.id
        m.memoryMB = 212
        return m
    }

    var body: some View {
        let s = store.s
        let cols: CGFloat = 3
        let naturalW = cols * (CGFloat(s.previewWidth) + 12) + 70
        let naturalH = CGFloat(s.previewWidth) * 0.62 + 150
        GeometryReader { g in
            let k = min(1, max(0.3, g.size.width / naturalW))
            FDPreviewView(model: model(), onHide: {})
                .frame(width: naturalW, alignment: .topLeading)
                .scaleEffect(k, anchor: .topLeading)
                .frame(width: g.size.width, height: naturalH * k, alignment: .topLeading)
                .allowsHitTesting(false)
        }
        .frame(height: naturalH * min(1, max(0.3, 600 / naturalW)) + 6)
    }
}

// MARK: - Test hook

extension FDPreviews {
    /// Test copies only (`--fdd-preview-demo N`): shows the real preview panel with made-up windows, so the panel's sizing,
    /// placement and card layout can be checked without Accessibility or Screen Recording. Nothing is read from other apps.
    func showDemo(_ kind: Int, anchor: NSRect, edge: FDEdge, settings s: FDSettings) {
        let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        let pid = finder?.processIdentifier ?? getpid()
        // (title, width, height, minimized)
        let specs: [(String, CGFloat, CGFloat, Bool)]
        switch kind {
        case 0: specs = [("Downloads", 1280, 800, false)]
        case 1: specs = [("Documents", 1440, 900, false), ("Very wide window", 2400, 700, false), ("Very tall window", 700, 1500, false)]
        case 2: specs = [("Notes", 1100, 700, false), ("Draft (minimized)", 1100, 700, true), ("Inbox", 1280, 800, false), ("Calendar", 1000, 760, false)]
        default: specs = (1...7).map { ("Window \($0) with a rather long title that must truncate", 1200, 760, false) }
        }
        model.settings = s
        model.mode = .hover
        model.app = finder
        model.needsAccessibility = false
        model.memoryMB = 212
        model.windows = specs.enumerated().map { i, sp in
            FDWindow(id: CGWindowID(800_001 + i), pid: pid, title: sp.0, ax: AXUIElementCreateSystemWide(), minimized: sp.3,
                     frame: CGRect(x: 0, y: 0, width: sp.1, height: sp.2), fullscreen: false, onScreen: true)
        }
        var images: [CGWindowID: NSImage] = [:]
        for w in model.windows {
            let size = NSSize(width: w.frame.width / 2, height: w.frame.height / 2)
            images[w.id] = NSImage(size: size, flipped: false) { r in
                NSGradient(colors: [NSColor(calibratedHue: CGFloat(w.id % 7) / 7, saturation: 0.5, brightness: 0.9, alpha: 1), .white])?.draw(in: r, angle: 60)
                NSColor.black.withAlphaComponent(0.35).setStroke()
                let border = NSBezierPath(rect: r.insetBy(dx: 1, dy: 1)); border.lineWidth = 2; border.stroke()
                NSColor.black.withAlphaComponent(0.7).setFill()
                NSRect(x: 0, y: r.height - 28, width: r.width, height: 28).fill()
                return true
            }
        }
        model.images = images
        model.selected = nil
        presentDemo(anchor: anchor, edge: edge, settings: s)
    }
}
