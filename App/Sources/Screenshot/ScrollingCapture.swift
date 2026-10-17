import AppKit
import ApplicationServices
import SwiftUI

/// Captures something taller than the screen: it scrolls the chosen area itself, takes a picture after each step,
/// finds how far the content moved by matching rows between pictures, and joins the new rows on. Headers and
/// footers that stay put are kept once. It stops at the end of the content, after a sensible height, or on Done.
@MainActor
final class ScrollingCapture {
    static let shared = ScrollingCapture()

    private(set) var isActive = false
    private var stopRequested = false
    private var cancelled = false
    private var outline: NSPanel?
    private var controls: NSPanel?
    private let state = ScrollingState()
    private static let maxPixelHeight = 30_000

    func start(rect: CGRect, on screen: NSScreen) {
        guard !isActive else { return }
        guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) else {
            CaptureToast.show("Scrolling capture needs Accessibility access for Fluence", symbol: "hand.raised")
            return
        }
        isActive = true
        stopRequested = false
        cancelled = false
        state.height = 0
        showChrome(around: rect, on: screen)
        Task { @MainActor in
            let result = await run(rect: rect, on: screen)
            hideChrome()
            isActive = false
            guard !cancelled else { return }
            guard let result else { CaptureToast.show("Couldn't capture that area", symbol: "exclamationmark.triangle"); return }
            ScreenshotService.shared.deliver(result, from: nil, context: WindowCatalog.context(at: CGPoint(x: rect.midX, y: rect.midY)))
        }
    }

    func finish() { stopRequested = true }
    func cancel() { cancelled = true; stopRequested = true }

    private func run(rect: CGRect, on screen: NSScreen) async -> NSImage? {
        // Bring the pointer over the area first (the scroll goes to the view under it) and let the page settle.
        let mainHeightForWarp = NSScreen.screens.first?.frame.height ?? 0
        CGWarpMouseCursorPosition(CGPoint(x: rect.midX, y: mainHeightForWarp - rect.midY))
        try? await Task.sleep(for: .milliseconds(300))
        guard let first = await ScreenGrabber.capture(rect: rect, on: screen), let firstCG = first.bestCGImage else { return nil }
        let scale = first.pixelScale
        let height = firstCG.height
        var strips: [CGImage] = []
        var previous = firstCG
        var previousRows = RowSignatures(firstCG)
        var footer = 0
        var total = height
        var stalls = 0
        // Each step scrolls a bit under half the area, so consecutive pictures overlap well.
        let step = max(20, rect.height * 0.45)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let mainHeight = mainHeightForWarp
        state.height = Int(CGFloat(total) / scale)

        var settleOnly = false
        while !stopRequested, total < Self.maxPixelHeight {
            // After an unclear result the page is given more time instead of being scrolled further, so no rows
            // are skipped while it is still moving.
            if !settleOnly { scroll(by: step, at: center, mainHeight: mainHeight) }
            try? await Task.sleep(for: .milliseconds(settleOnly ? 350 : 220))
            settleOnly = false
            if stopRequested { break }
            guard let next = await ScreenGrabber.capture(rect: rect, on: screen)?.bestCGImage, next.height == height else { break }
            let nextRows = RowSignatures(next)
            let staticBottom = previousRows.staticRows(comparedTo: nextRows, fromBottom: true)
            if staticBottom >= height - 2 {
                // Nothing moved: the end of the content (twice in a row, in case the page was still settling).
                stalls += 1
                if stalls >= 2 { break }
                continue
            }
            footer = max(footer, min(staticBottom, height / 3))
            let header = min(previousRows.staticRows(comparedTo: nextRows, fromBottom: false), height / 3)
            guard let shift = previousRows.shift(to: nextRows, header: header, footer: footer, expected: Int(step * scale)), shift > 0 else {
                // No clear move (the app was still catching up, or only a hover changed): look again, then stop.
                stalls += 1
                if stalls >= 3 { break }
                settleOnly = true
                continue
            }
            stalls = 0
            // The rows that scrolled into view, just above the footer.
            let slice = CGRect(x: 0, y: height - footer - shift, width: next.width, height: shift)
            if let piece = next.cropping(to: slice) {
                strips.append(piece)
                total += shift
                state.height = Int(CGFloat(total) / scale)
            }
            previous = next
            previousRows = nextRows
        }
        if cancelled { return nil }
        return Self.join(top: firstCG, footer: footer, strips: strips, last: previous, scale: scale)
    }

    private func scroll(by points: CGFloat, at point: CGPoint, mainHeight: CGFloat) {
        // Pixel-unit wheel events in a few small pieces, which apps treat like a trackpad scroll.
        let pieces = 4
        for _ in 0..<pieces {
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(-(points / CGFloat(pieces)).rounded()), wheel2: 0, wheel3: 0) else { continue }
            event.location = CGPoint(x: point.x, y: mainHeight - point.y)
            event.post(tap: .cghidEventTap)
        }
    }

    /// The first picture without its footer, then each new strip, then the footer once at the bottom.
    private static func join(top: CGImage, footer: Int, strips: [CGImage], last: CGImage, scale: CGFloat) -> NSImage? {
        let width = top.width
        let body = top.height - footer
        let height = body + strips.map(\.height).reduce(0, +) + footer
        let space = top.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var y = height
        func place(_ image: CGImage?) {
            guard let image else { return }
            y -= image.height
            context.draw(image, in: CGRect(x: 0, y: y, width: image.width, height: image.height))
        }
        place(top.cropping(to: CGRect(x: 0, y: 0, width: width, height: body)))
        strips.forEach { place($0) }
        if footer > 0 { place(last.cropping(to: CGRect(x: 0, y: last.height - footer, width: width, height: footer))) }
        guard let image = context.makeImage() else { return nil }
        return NSImage(cgImage: image, scale: scale)
    }

    // MARK: Chrome

    private func showChrome(around rect: CGRect, on screen: NSScreen) {
        let outline = NSPanel(contentRect: rect.insetBy(dx: -3, dy: -3), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        outline.identifier = ScreenGrabber.chromeIdentifier
        outline.level = .screenSaver
        outline.isOpaque = false
        outline.backgroundColor = .clear
        outline.ignoresMouseEvents = true
        outline.hasShadow = false
        let view = NSView()
        view.wantsLayer = true
        view.layer?.borderColor = NSColor.controlAccentColor.cgColor
        view.layer?.borderWidth = 2
        view.layer?.cornerRadius = 3
        outline.contentView = view
        outline.orderFrontRegardless()
        self.outline = outline

        let size = NSSize(width: 250, height: 40)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.identifier = ScreenGrabber.chromeIdentifier
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        let host = NSHostingView(rootView: ScrollingControls(state: state, done: { [weak self] in self?.finish() }, cancel: { [weak self] in self?.cancel() }))
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        let visible = screen.dockClearFrame
        var origin = NSPoint(x: rect.midX - size.width / 2, y: rect.minY - size.height - 10)
        if origin.y < visible.minY + 8 { origin.y = min(rect.maxY + 10, visible.maxY - size.height - 8) }
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
        controls = panel
    }

    private func hideChrome() {
        outline?.orderOut(nil)
        outline = nil
        controls?.orderOut(nil)
        controls = nil
    }
}

/// A compact fingerprint of each row of a picture (64 grey samples per row), enough to tell how far content moved.
struct RowSignatures {
    let rows: Int
    private let width = 64
    private let data: [UInt8]

    init(_ image: CGImage) {
        rows = image.height
        var buffer = [UInt8](repeating: 0, count: width * image.height)
        if let context = CGContext(data: &buffer, width: width, height: image.height, bitsPerComponent: 8, bytesPerRow: width,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) {
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: image.height))
        }
        data = buffer
    }

    /// The average difference between row `a` here and row `b` of `other`, 0–255.
    private func difference(_ a: Int, _ other: RowSignatures, _ b: Int) -> Int {
        var total = 0
        let ai = a * width, bi = b * other.width
        for index in 0..<width { total += abs(Int(data[ai + index]) - Int(other.data[bi + index])) }
        return total / width
    }

    /// How many rows at the bottom (or top) are the same in both pictures: a footer or header that stays put.
    func staticRows(comparedTo other: RowSignatures, fromBottom: Bool) -> Int {
        var count = 0
        while count < rows {
            let row = fromBottom ? rows - 1 - count : count
            if difference(row, other, row) > 1 { break }
            count += 1
        }
        return count
    }

    /// How many rows the content moved up between this picture and `other`, skipping a fixed header and footer.
    /// How much a row varies across its width; blank rows (a plain background) carry no information.
    private func texture(_ row: Int) -> Int {
        let start = row * width
        var low = 255, high = 0
        for index in start..<(start + width) { let value = Int(data[index]); low = min(low, value); high = max(high, value) }
        return high - low
    }

    /// How many rows the content moved up between this picture and `other`, skipping a fixed header and footer.
    /// Only rows with something in them are compared, so long runs of plain background can't fake a match, and a
    /// move has to fit clearly better than no move at all (a hover highlight alone isn't a scroll).
    /// `expected` is roughly how far the scroll should have moved it; among equally good fits the nearest one wins,
    /// so repeated rows (a list of look-alike items) don't pull the match to the wrong place.
    func shift(to other: RowSignatures, header: Int, footer: Int, expected: Int? = nil) -> Int? {
        let bottom = rows - footer
        let textured = (header..<bottom).filter { other.texture($0) > 10 }
        guard textured.count >= 12 else { return nil }
        // Up to 64 rows, spread over the picture.
        let step = max(1, textured.count / 64)
        let sample = stride(from: 0, to: textured.count, by: step).map { textured[$0] }

        // The median row difference: a few rows that changed (a hover highlight, a blinking cursor) don't spoil it.
        func score(_ shift: Int) -> Double? {
            var differences: [Int] = []
            for row in sample where row + shift < bottom { differences.append(difference(row + shift, other, row)) }
            // Enough of the picture has to overlap to trust the comparison.
            guard differences.count >= max(8, sample.count / 4) else { return nil }
            differences.sort()
            return Double(differences[differences.count / 2])
        }

        let still = score(0)
        var scores: [(shift: Int, score: Double)] = []
        for shift in 1..<max(2, bottom - header) {
            guard let value = score(shift) else { break }
            scores.append((shift, value))
        }
        guard let lowest = scores.map(\.score).min(), lowest <= 4 else { return nil }
        let fits = scores.filter { $0.score <= lowest + 0.5 }
        guard let best = fits.min(by: { abs($0.shift - (expected ?? $0.shift)) < abs($1.shift - (expected ?? $1.shift)) }) else { return nil }
        if let still, still <= best.score + 4 { return nil }
        return best.shift
    }
}

@MainActor
@Observable
private final class ScrollingState {
    var height = 0
}

private struct ScrollingControls: View {
    let state: ScrollingState
    let done: () -> Void
    let cancel: () -> Void

    var body: some View {
        ZStack {
            FrostedSurface(cornerRadius: 20)
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Scrolling · \(state.height) pt").monospacedDigit().font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                Spacer(minLength: 0)
                Button("Done", action: done).buttonStyle(.borderedProminent).controlSize(.small).accessibilityIdentifier("scrolling-done")
                Button(action: cancel) { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(.white.opacity(0.75))
                    .accessibilityLabel("Cancel scrolling capture")
            }
            .padding(.horizontal, 14)
        }
        .frame(width: 250, height: 40)
        .environment(\.colorScheme, .dark)
    }
}
