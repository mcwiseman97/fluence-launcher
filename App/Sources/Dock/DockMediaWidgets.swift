import AppKit
import SwiftUI

// Now Playing and Notifications as dock widgets. Neither polls anything itself: they read `NowPlayingService` and
// `NotificationHub`, the same objects Fluence Notch shows, so the notch and the dock always agree and one bridge
// process / one banner scan serves both. The Fluence Dock holds a lease on each while a tile is on it.

extension BuiltInDockWidgets {
    /// Widgets that are off in the legacy widget bar unless switched on: they belong on the Fluence Dock.
    static let dockOnlyIDs: Set<String> = ["nowplaying", "notifications", "recents", "canvas"]

    static var nowPlaying: DockWidget {
        var widget = DockWidget(
            id: "nowplaying", title: "Now Playing", symbol: "music.note", defaultSide: .right,
            tile: { AnyView(NowPlayingTile()) },
            detail: { AnyView(NowPlayingDetail()) },
            detailSize: CGSize(width: 330, height: 400),
            inline: { AnyView(NowPlayingInline()) },
            inlineWidth: 250
        )
        widget.inlineInteractive = true
        widget.fittedSize = {
            let wide = DockArtCache.art(for: NowPlayingService.shared.artwork)?.isWide == true
            return CGSize(width: 330, height: wide ? 372 : 292)
        }
        widget.menuActions = [
            DockMenuAction(id: "toggle", title: "Play / Pause", symbol: "playpause.fill"),
            DockMenuAction(id: "next", title: "Next Track", symbol: "forward.fill"),
            DockMenuAction(id: "previous", title: "Previous Track", symbol: "backward.fill"),
            DockMenuAction(id: "open", title: "Open Player", symbol: "arrow.up.forward.app"),
        ]
        widget.performAction = { id in
            let service = NowPlayingService.shared
            switch id {
            case "toggle": service.send(.togglePlayPause)
            case "next": service.send(.nextTrack)
            case "previous": service.send(.previousTrack)
            default: service.openPlayer()
            }
        }
        widget.accessibilityValue = {
            guard let track = NowPlayingService.shared.track else { return "Nothing playing" }
            let who = track.artist.isEmpty ? "" : " by \(track.artist)"
            return (track.isPlaying ? "Playing " : "Paused: ") + track.title + who
        }
        return widget
    }

    static var notifications: DockWidget {
        var widget = DockWidget(
            id: "notifications", title: "Notifications", symbol: "bell", defaultSide: .right,
            tile: { AnyView(NotificationsTile()) },
            detail: { AnyView(NotificationsDetail()) },
            detailSize: CGSize(width: 360, height: 430),
            inline: { AnyView(NotificationsInline()) },
            inlineWidth: 250
        )
        widget.inlineInteractive = true
        widget.menuActions = [
            DockMenuAction(id: "clear", title: "Clear All Notifications", symbol: "xmark.circle"),
            DockMenuAction(id: "read", title: "Mark as Read", symbol: "checkmark.circle"),
        ]
        widget.performAction = { id in
            let hub = NotificationHub.shared
            if id == "clear" { withAnimation(.smooth) { hub.clearAll() } } else { hub.markRead() }
        }
        widget.accessibilityValue = {
            let hub = NotificationHub.shared
            guard NotchPreferences.shared.data.captureSystemNotifications else { return "Capture is off" }
            if hub.needsAccessibility { return "Needs Accessibility access" }
            guard let latest = hub.items.first else { return "No notifications" }
            let unread = hub.unread > 0 ? "\(hub.unread) unread. " : ""
            return unread + "Latest from \(latest.app): \(latest.title.isEmpty ? latest.body : latest.title)"
        }
        return widget
    }
}

// MARK: - Now playing

/// Cover art made ready for the dock: baked-in black bars trimmed off (a video's thumbnail is often letterboxed), a
/// centred square for the small slots, and the true aspect for the popup. Processed once per image and cached.
struct DockArt {
    let wide: NSImage
    let square: NSImage
    let aspect: CGFloat
    var isWide: Bool { aspect > 1.15 }
}

@MainActor
enum DockArtCache {
    private static var source: NSImage?
    private static var result: DockArt?

    static func art(for image: NSImage?) -> DockArt? {
        guard let image else { source = nil; result = nil; return nil }
        if source === image { return result }
        source = image
        result = process(image)
        return result
    }

    private static func process(_ image: NSImage) -> DockArt? {
        var rect = CGRect(origin: .zero, size: image.size)
        guard let full = image.cgImage(forProposedRect: &rect, context: nil, hints: nil), full.width > 8, full.height > 8 else { return nil }
        let trimmed = trimBars(full)
        let size = CGSize(width: trimmed.width, height: trimmed.height)
        let edge = min(size.width, size.height)
        let box = CGRect(x: ((size.width - edge) / 2).rounded(), y: ((size.height - edge) / 2).rounded(), width: edge, height: edge)
        guard let square = trimmed.cropping(to: box) else { return nil }
        return DockArt(wide: NSImage(cgImage: trimmed, size: NSSize(width: size.width, height: size.height)),
                       square: NSImage(cgImage: square, size: NSSize(width: edge, height: edge)),
                       aspect: size.width / size.height)
    }

    /// Cuts near-black bands off the top and bottom (and sides), never more than a quarter from any edge.
    private static func trimBars(_ image: CGImage) -> CGImage {
        let width = 96, height = max(8, Int((96 * CGFloat(image.height) / CGFloat(image.width)).rounded()))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        func dark(row: Int) -> Bool { (0..<width).allSatisfy { luma(pixels, (row * width + $0) * 4) < 26 } }
        func darkColumn(_ column: Int) -> Bool { (0..<height).allSatisfy { luma(pixels, ($0 * width + column) * 4) < 26 } }
        // The bitmap's first row is the image's bottom (CGContext origin), so "top" here is the end of the buffer.
        var bottom = 0, top = 0, left = 0, right = 0
        while bottom < height / 4, dark(row: bottom) { bottom += 1 }
        while top < height / 4, dark(row: height - 1 - top) { top += 1 }
        while left < width / 4, darkColumn(left) { left += 1 }
        while right < width / 4, darkColumn(width - 1 - right) { right += 1 }
        guard top + bottom + left + right > 0 else { return image }
        let scaleY = CGFloat(image.height) / CGFloat(height), scaleX = CGFloat(image.width) / CGFloat(width)
        let crop = CGRect(x: CGFloat(left) * scaleX, y: CGFloat(top) * scaleY,
                          width: CGFloat(width - left - right) * scaleX, height: CGFloat(height - top - bottom) * scaleY).integral
        return image.cropping(to: crop) ?? image
    }

    private static func luma(_ pixels: [UInt8], _ at: Int) -> Int {
        (Int(pixels[at]) * 3 + Int(pixels[at + 1]) * 6 + Int(pixels[at + 2])) / 10
    }
}

/// A square of cover art: the picture is cropped to fill it, never stretched, and a placeholder stands in when
/// there is none.
private struct ArtworkView: View {
    let image: NSImage?
    let fallback: NSImage?
    var corner: CGFloat = 8

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        let art = DockArtCache.art(for: image)
        Group {
            if let art {
                Color.clear.overlay {
                    Image(nsImage: art.square).resizable().interpolation(.high).scaledToFill()
                }
            } else if let fallback {
                Image(nsImage: fallback).resizable().interpolation(.high).scaledToFit().padding(4)
            } else {
                Image(systemName: "music.note").font(.system(size: 18, weight: .medium)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.white.opacity(0.10))
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
    }
}

/// The popup's cover: wide art keeps its shape on a card with its own blurred glow behind it; square art stays square.
private struct PopupArtwork: View {
    let image: NSImage?
    let fallback: NSImage?

    var body: some View {
        if let art = DockArtCache.art(for: image), art.isWide {
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            ZStack {
                Image(nsImage: art.wide).resizable().scaledToFill().blur(radius: 24).opacity(0.55)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                Image(nsImage: art.wide).resizable().interpolation(.high).aspectRatio(art.aspect, contentMode: .fit)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(.white.opacity(0.2), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
                    .padding(8)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 138)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityHidden(true)
        } else {
            ArtworkView(image: image, fallback: fallback, corner: 14).frame(width: 96, height: 96)
        }
    }
}

/// 1×: the cover, with a pause mark over it while paused and a little equaliser while playing.
private struct NowPlayingTile: View {
    private let service = NowPlayingService.shared
    @Environment(\.dockTileSide) private var side
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let track = service.track {
            let edge = side * 0.82
            ZStack(alignment: .bottomTrailing) {
                ArtworkView(image: service.artwork, fallback: service.playerIcon, corner: edge * 0.2)
                    .frame(width: edge, height: edge)
                    .opacity(track.isPlaying ? 1 : 0.62)
                Image(systemName: track.isPlaying ? "waveform" : "pause.fill")
                    .font(.system(size: max(9, side * 0.2), weight: .bold))
                    .foregroundStyle(.white)
                    .padding(3)
                    .background(.black.opacity(0.55), in: Circle())
                    .symbolEffect(.variableColor.iterative, isActive: track.isPlaying && !reduceMotion)
                    .offset(x: 3, y: 3)
            }
            .frame(width: side, height: side)
        } else {
            DockTileLabel(symbol: "music.note", caption: "Idle")
        }
    }
}

/// 2×: cover and title; the transport controls take the text's place under the pointer.
private struct NowPlayingInline: View {
    private let service = NowPlayingService.shared
    @Environment(\.dockTileSide) private var side
    @Environment(\.dockOpenPopup) private var openPopup
    @State private var hovering = false

    var body: some View {
        let track = service.track
        let cover = side * 0.8
        HStack(spacing: max(6, side * 0.12)) {
            Button(action: openPopup) {
                ArtworkView(image: service.artwork, fallback: service.playerIcon, corner: cover * 0.2)
                    .frame(width: cover, height: cover)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open Now Playing")
            ZStack(alignment: .leading) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(track?.title ?? "Idle")
                        .font(.system(size: max(10, side * 0.25), weight: .semibold))
                        .lineLimit(1)
                    Text(track.map { $0.artist.isEmpty ? ($0.album.isEmpty ? " " : $0.album) : $0.artist } ?? "Music")
                        .font(.system(size: max(9, side * 0.21)))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .opacity(hovering && track != nil ? 0 : 1)
                if track != nil {
                    HStack(spacing: max(2, side * 0.04)) {
                        control("backward.fill", "Previous Track") { service.send(.previousTrack) }
                        control(track?.isPlaying == true ? "pause.fill" : "play.fill", track?.isPlaying == true ? "Pause" : "Play") { service.send(.togglePlayPause) }
                        control("forward.fill", "Next Track") { service.send(.nextTrack) }
                    }
                    .opacity(hovering ? 1 : 0)
                    .allowsHitTesting(hovering)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, max(6, side * 0.1))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(FluenceMotion.hover, value: hovering)
        // The controls are reachable without the pointer: VoiceOver lists them as actions of the tile.
        .accessibilityElement(children: .contain)
    }

    private func control(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: max(10, side * 0.26), weight: .semibold))
                .frame(width: max(18, side * 0.4), height: max(22, side * 0.5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct NowPlayingDetail: View {
    private let service = NowPlayingService.shared
    @State private var scrubbing: Double?

    var body: some View {
        VStack(spacing: 12) {
            if let track = service.track {
                let wide = DockArtCache.art(for: service.artwork)?.isWide == true
                if wide {
                    PopupArtwork(image: service.artwork, fallback: service.playerIcon)
                    VStack(spacing: 2) {
                        Text(track.title).font(.system(size: 15, weight: .semibold)).lineLimit(2).multilineTextAlignment(.center)
                        if !track.artist.isEmpty { Text(track.artist).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1) }
                        Text(service.sourceName).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    HStack(spacing: 14) {
                        PopupArtwork(image: service.artwork, fallback: service.playerIcon)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.title).font(.system(size: 16, weight: .semibold)).lineLimit(2)
                            if !track.artist.isEmpty { Text(track.artist).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1) }
                            if !track.album.isEmpty { Text(track.album).font(.system(size: 12)).foregroundStyle(.tertiary).lineLimit(1) }
                            Spacer(minLength: 0)
                            Text(service.sourceName).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 96)
                }
                if track.duration > 0 {
                    TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                        let fraction = scrubbing ?? min(max(track.progress, 0), 1)
                        VStack(spacing: 2) {
                            Slider(value: Binding(get: { fraction }, set: { scrubbing = $0 }), in: 0...1) { editing in
                                if !editing, let value = scrubbing { service.seek(to: value); scrubbing = nil }
                            }
                            .accessibilityLabel("Position")
                            HStack {
                                Text(Self.time(fraction * track.duration))
                                Spacer()
                                Text(Self.time(track.duration))
                            }
                            .font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
                HStack(spacing: 26) {
                    button("backward.fill", "Previous Track") { service.send(.previousTrack) }
                    button(track.isPlaying ? "pause.fill" : "play.fill", track.isPlaying ? "Pause" : "Play", size: 28) { service.send(.togglePlayPause) }
                    button("forward.fill", "Next Track") { service.send(.nextTrack) }
                }
                Button("Open \(service.playerName ?? "Player")") { service.openPlayer() }
                    .buttonStyle(.link).font(.system(size: 12))
            } else {
                Spacer()
                Image(systemName: "music.note").font(.system(size: 34)).foregroundStyle(.secondary)
                Text("Nothing is playing").font(.headline)
                Text("Start music or a podcast in any app and it shows up here.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Spacer()
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Now Playing")
    }

    private func button(_ symbol: String, _ label: String, size: CGFloat = 20, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold)).frame(width: 44, height: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private static func time(_ seconds: Double) -> String {
        let total = Int(max(0, seconds.isFinite ? seconds : 0))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Notifications

private struct NotificationsTile: View {
    private let hub = NotificationHub.shared

    var body: some View {
        DockTileFace { metrics in
            ZStack(alignment: .topTrailing) {
                DockTileSymbol(symbol: hub.unread > 0 ? "bell.badge.fill" : "bell", tint: hub.unread > 0 ? .orange : nil, metrics: metrics)
            }
        } caption: { metrics in
            DockTileCaption(text: hub.unread > 0 ? "\(min(hub.unread, 99)) new" : (hub.items.isEmpty ? "None" : "\(hub.items.count)"), metrics: metrics)
        }
    }
}

private struct NotificationsInline: View {
    private let hub = NotificationHub.shared
    @Environment(\.dockTileSide) private var side
    @Environment(\.dockOpenPopup) private var openPopup

    var body: some View {
        let latest = hub.items.first
        let capture = NotchPreferences.shared.data.captureSystemNotifications
        Button(action: openPopup) {
            HStack(spacing: max(6, side * 0.12)) {
                ZStack(alignment: .topTrailing) {
                    Group {
                        if let latest, let icon = hub.appIcon(for: latest) {
                            Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                        } else {
                            Image(systemName: capture ? "bell" : "bell.slash").font(.system(size: side * 0.42, weight: .medium))
                        }
                    }
                    .frame(width: side * 0.7, height: side * 0.7)
                    if hub.unread > 0 {
                        Text("\(min(hub.unread, 99))")
                            .font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 4).frame(minWidth: 14, minHeight: 14)
                            .background(.red, in: Capsule())
                            .offset(x: 5, y: -4)
                    }
                }
                VStack(alignment: .leading, spacing: 1) {
                    if let latest {
                        Text(latest.title.isEmpty ? latest.app : latest.title)
                            .font(.system(size: max(10, side * 0.25), weight: .semibold)).lineLimit(1)
                        Text(latest.body.isEmpty ? latest.app : latest.body)
                            .font(.system(size: max(9, side * 0.21))).foregroundStyle(.secondary).lineLimit(1)
                    } else {
                        Text(capture ? "None" : "Off")
                            .font(.system(size: max(10, side * 0.25), weight: .semibold)).lineLimit(1)
                        Text(hub.needsAccessibility ? "Needs access" : "Quiet")
                            .font(.system(size: max(9, side * 0.21))).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, max(6, side * 0.1))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Notifications")
    }
}

private struct NotificationsDetail: View {
    private let hub = NotificationHub.shared
    private let prefs = NotchPreferences.shared
    @Environment(\.dismissDockPopover) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Notifications", systemImage: "bell").font(.headline)
                Spacer()
                if !hub.items.isEmpty {
                    Button("Clear All") { withAnimation(.smooth) { hub.clearAll() } }
                        .buttonStyle(.link).font(.system(size: 12))
                }
            }
            if !prefs.data.captureSystemNotifications {
                state("bell.slash", "Notifications are off", "Gathering the alerts macOS shows is switched off in Fluence Notch.", "Turn On") {
                    prefs.data.captureSystemNotifications = true
                    NotificationHub.shared.start()
                }
            } else if hub.needsAccessibility {
                state("hand.raised", "Fluence needs Accessibility", "Notifications are read from the banners macOS shows, which takes the Accessibility permission.", "Open Accessibility Settings") {
                    WindowManager.requestAccess()
                    WindowManager.openAccessibilitySettings()
                }
            } else if hub.items.isEmpty {
                state("bell", "All caught up", "New notifications collect here while Fluence is running. They're kept in memory only.", nil, nil)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) { ForEach(hub.items) { row($0) } }
                }
                .scrollIndicators(.never)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(.white)
        .onAppear { hub.markRead() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Notifications")
    }

    private func state(_ symbol: String, _ title: String, _ message: String, _ action: String?, _ perform: (() -> Void)?) -> some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: symbol).font(.system(size: 30)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let action, let perform { Button(action, action: perform).buttonStyle(.borderedProminent).padding(.top, 4) }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func row(_ item: NotchNotification) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if let icon = hub.appIcon(for: item) {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: item.symbol ?? "app.badge").resizable().scaledToFit().padding(5).foregroundStyle(.blue)
                }
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.app).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Text(item.date, format: .relative(presentation: .named)).font(.system(size: 10)).foregroundStyle(.tertiary)
                }
                if !item.title.isEmpty { Text(item.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1) }
                if !item.subtitle.isEmpty { Text(item.subtitle).font(.system(size: 11.5, weight: .medium)).lineLimit(1) }
                if !item.body.isEmpty { Text(item.body).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.78)).lineLimit(2) }
            }
            VStack(spacing: 4) {
                iconButton("xmark", "Clear") { withAnimation(.smooth) { hub.clear(item) } }
                iconButton("arrow.up.forward", "Open") { hub.open(item); dismiss() }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.08)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(item.app): \(item.title.isEmpty ? item.body : item.title)")
    }

    private func iconButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold)).frame(width: 22, height: 22)
                .background(.white.opacity(0.12), in: Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
