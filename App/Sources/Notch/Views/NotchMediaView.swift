import SwiftUI

/// Now Playing: album art over a gradient of its own colors, the track, a scrubber, transport controls and the
/// visualizer.
struct NotchMediaView: View {
    private let media = NowPlayingService.shared
    private let prefs = NotchPreferences.shared

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let track = media.track {
                player(track)
            } else {
                emptyState
            }
            NotchSourceSwitcher()
                .padding(10)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        let direct = DirectPlayerService.shared
        switch media.source {
        case .app(let bundle):
            let name = media.sourceName
            let running = !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty
            NotchEmptyState(symbol: "music.note", title: LocalizedStringKey(running ? String(localized: "Nothing playing in \(name)") : String(localized: "\(name) isn't open")),
                            message: LocalizedStringKey(direct.permissionProblem ?? String(localized: "Press play in \(name) and it shows here. Use Switch Source to follow something else.")),
                            actionTitle: running ? nil : String(localized: "Open \(name)")) {
                media.choose(.app(bundleID: bundle))
            }
        case .lofi:
            NotchEmptyState(symbol: "headphones", title: "Lofi is paused", message: "Fluence's own lofi playlist. Press play to start.",
                            actionTitle: String(localized: "Play Lofi"), action: { LofiPlayer.shared.play() })
        case .automatic:
            NotchEmptyState(symbol: "music.note", title: "Nothing playing",
                            message: "Play something in Music, Spotify, Plex, NetEase Cloud Music, VOX, VLC or a browser and it shows here.",
                            actionTitle: String(localized: "Play Lofi"), action: { LofiPlayer.shared.play() })
                .overlay(alignment: .top) {
                    if let problem = media.bridgeProblem {
                        Text(problem).font(.system(size: 10.5)).foregroundStyle(.orange)
                    }
                }
        }
    }

    private func player(_ track: NowPlayingTrack) -> some View {
        let palette = media.palette
        return ZStack {
            if prefs.data.artworkGradient {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LinearGradient(colors: [palette.primary.opacity(0.85), palette.secondary.opacity(0.6), .black.opacity(0.2)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(alignment: .topLeading) {
                        Circle().fill(palette.accent.opacity(0.35)).frame(width: 220).blur(radius: 70).offset(x: -40, y: -60)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .animation(.easeInOut(duration: 0.8), value: palette)
            }
            HStack(alignment: .center, spacing: 18) {
                NotchArtwork(size: 150, corner: 16)
                    .shadow(color: .black.opacity(0.5), radius: 16, y: 8)
                    .scaleEffect(track.isPlaying ? 1 : 0.94)
                    .animation(.spring(response: 0.45, dampingFraction: 0.7), value: track.isPlaying)
                    .onTapGesture { media.openPlayer() }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        if let icon = media.playerIcon {
                            Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                        }
                        Text(media.playerName ?? "")
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(.primary.opacity(0.6)).lineLimit(1)
                        Spacer()
                        if prefs.data.visualizer != .off {
                            NotchVisualizer(style: prefs.data.visualizer, barCount: 7, tint: palette.accent)
                                .frame(width: prefs.data.visualizer == .spectrum ? 90 : 34, height: 20)
                                .opacity(track.isPlaying ? 1 : 0.3)
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        NotchMarquee(text: track.title, font: .system(size: 19, weight: .bold))
                            .frame(height: 24)
                            .accessibilityIdentifier("notch-media-title")
                        Text(track.artist.isEmpty ? track.album : track.artist)
                            .font(.system(size: 13.5, weight: .medium)).foregroundStyle(.primary.opacity(0.75)).lineLimit(1)
                        if !track.album.isEmpty, !track.artist.isEmpty {
                            Text(track.album).font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.5)).lineLimit(1)
                        }
                    }
                    NotchScrubber(track: track, tint: palette.accent)
                    HStack(spacing: 14) {
                        Spacer()
                        NotchIconButton(symbol: "backward.fill", label: String(localized: "Previous"), size: 34, identifier: "notch-media-previous") {
                            media.send(.previousTrack)
                        }
                        NotchIconButton(symbol: track.isPlaying ? "pause.fill" : "play.fill",
                                        label: track.isPlaying ? String(localized: "Pause") : String(localized: "Play"),
                                        size: 46, tint: .primary, filled: true, identifier: "notch-media-play") {
                            media.send(.togglePlayPause)
                        }
                        NotchIconButton(symbol: "forward.fill", label: String(localized: "Next"), size: 34, identifier: "notch-media-next") {
                            media.send(.nextTrack)
                        }
                        Spacer()
                    }
                }
            }
            .padding(16)
        }
        // The player is its own artwork-colored card, always light-on-dark whatever the theme.
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.black.opacity(0.82)))
        .environment(\.colorScheme, .dark)
        .foregroundStyle(Color.primary)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notch-media")
    }
}

/// The playhead and times. Drag or click to seek.
private struct NotchScrubber: View {
    let track: NowPlayingTrack
    let tint: Color
    @State private var dragging: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let elapsed = track.elapsed(at: context.date)
            let fraction = dragging ?? (track.duration > 0 ? elapsed / track.duration : 0)
            VStack(spacing: 4) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.primary.opacity(0.18))
                        Capsule().fill(tint).frame(width: max(proxy.size.width * CGFloat(min(max(fraction, 0), 1)), 4))
                    }
                    .frame(height: dragging == nil ? 5 : 8)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in dragging = min(max(value.location.x / proxy.size.width, 0), 1) }
                        .onEnded { value in
                            NowPlayingService.shared.seek(to: min(max(value.location.x / proxy.size.width, 0), 1))
                            dragging = nil
                        })
                }
                .frame(height: 12)
                .animation(.spring(response: 0.25), value: dragging == nil)
                HStack {
                    Text(NotchFormat.clock(track.duration * fraction))
                    Spacer()
                    Text(track.duration > 0 ? "-" + NotchFormat.clock(max(track.duration - track.duration * fraction, 0)) : "--:--")
                }
                .font(.system(size: 10, weight: .medium, design: .rounded)).monospacedDigit()
                .foregroundStyle(.primary.opacity(0.55))
            }
            .disabled(track.duration <= 0)
        }
        .accessibilityElement()
        .accessibilityLabel(String(localized: "Playback position"))
        .accessibilityValue(NotchFormat.clock(track.elapsed()))
        .accessibilityIdentifier("notch-media-scrubber")
    }
}

/// "Switch source": pick which player the media page follows. Apple Music and Spotify are read and controlled directly;
/// the rest follow macOS's Now Playing.
struct NotchSourceSwitcher: View {
    private let media = NowPlayingService.shared

    var body: some View {
        Menu {
            Button {
                media.choose(.automatic)
            } label: {
                Label(String(localized: "Automatic (follows what's playing)"), systemImage: media.source == .automatic ? "checkmark" : "sparkles")
            }
            Divider()
            ForEach(installedPlayers, id: \.bundle) { player in
                Button {
                    media.choose(.app(bundleID: player.bundle))
                } label: {
                    Label(player.name + (running(player.bundle) ? "" : " · " + String(localized: "not open")),
                          systemImage: media.source == .app(bundleID: player.bundle) ? "checkmark" : player.symbol)
                }
            }
            Divider()
            Button {
                media.choose(.lofi)
            } label: {
                Label("Fluence Lofi", systemImage: media.source == .lofi ? "checkmark" : "headphones")
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 10, weight: .bold))
                Text(media.source == .automatic ? String(localized: "Switch Source") : media.sourceName)
                    .font(.system(size: 11, weight: .semibold)).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.7)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .glassEffect(.clear.interactive(), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .environment(\.colorScheme, .dark)
        .accessibilityLabel(String(localized: "Switch Source"))
        .accessibilityValue(media.sourceName)
        .accessibilityIdentifier("notch-media-source")
    }

    private var installedPlayers: [(bundle: String, name: String, symbol: String)] {
        NotchPlayerSource.knownPlayers.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundle) != nil }
    }

    private func running(_ bundle: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty
    }
}
