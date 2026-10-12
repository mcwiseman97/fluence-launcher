import SwiftUI

/// A cozy corner of the Dock bar: press play and a playlist of free-to-use lofi beats runs song after song,
/// looping, until you pause it.
extension BuiltInDockWidgets {
    static let lofi = DockWidget(
        id: "lofi", title: "Lofi", symbol: "headphones",
        tile: { AnyView(LofiTile()) },
        detail: { AnyView(LofiPopup()) },
        detailSize: CGSize(width: 380, height: 600),
        inline: { AnyView(LofiInline()) },
        inlineWidth: 210,
        close: { LofiPlayer.shared.shutdown() }
    )
}

private enum Cozy {
    // Dusk: plum into rose into warm amber.
    static let plum = Color(red: 0.20, green: 0.15, blue: 0.30)
    static let rose = Color(red: 0.55, green: 0.29, blue: 0.40)
    static let amber = Color(red: 0.98, green: 0.72, blue: 0.40)
    static let cream = Color(red: 1.0, green: 0.93, blue: 0.82)
    static let gradient = LinearGradient(colors: [plum, rose, Color(red: 0.80, green: 0.50, blue: 0.42)], startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// Three little bars that dance while music plays and rest when it doesn't.
private struct Equalizer: View {
    let active: Bool
    var tint: Color = Cozy.amber

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !active)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<3, id: \.self) { i in
                    let phase = active ? (sin(t * (3.2 + Double(i) * 1.1) + Double(i) * 1.7) + 1) / 2 : 0.25
                    RoundedRectangle(cornerRadius: 1.5).fill(tint).frame(width: 3, height: 4 + 10 * phase)
                }
            }
            .frame(height: 15, alignment: .bottom)
        }
    }
}

private struct LofiTile: View {
    @State private var player = LofiPlayer.shared

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                Image(systemName: "headphones").font(.system(size: 19, weight: .medium)).foregroundStyle(Cozy.amber)
            }
            if player.isPlaying {
                Equalizer(active: true)
            } else {
                Text("lofi").font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(Cozy.cream.opacity(0.85))
            }
        }
        .padding(4)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Cozy.gradient.opacity(player.isPlaying ? 0.55 : 0.32))
        }
    }
}

private struct LofiInline: View {
    @State private var player = LofiPlayer.shared

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "headphones").font(.system(size: 20, weight: .medium)).foregroundStyle(Cozy.amber)
            VStack(alignment: .leading, spacing: 1) {
                Text(player.isPlaying ? player.current.title : "Lofi").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(player.isPlaying ? "now playing" : "tap to relax").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if player.isPlaying { Equalizer(active: true) }
        }
        .padding(.horizontal, 12)
    }
}

/// A record that spins while the music plays.
private struct Vinyl: View {
    let spinning: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !spinning)) { timeline in
            let degrees = (timeline.date.timeIntervalSinceReferenceDate * 40).truncatingRemainder(dividingBy: 360)
            ZStack {
                Circle().fill(Color.black.opacity(0.85))
                ForEach([0.86, 0.72, 0.58], id: \.self) { scale in
                    Circle().strokeBorder(.white.opacity(0.07), lineWidth: 1).scaleEffect(scale)
                }
                // A highlight that sweeps round, so the spin is visible.
                Circle()
                    .trim(from: 0, to: 0.12)
                    .stroke(.white.opacity(0.16), style: StrokeStyle(lineWidth: 26, lineCap: .butt))
                    .scaleEffect(0.7)
                    .rotationEffect(.degrees(degrees))
                Circle().fill(Cozy.gradient).scaleEffect(0.34)
                Circle().fill(Cozy.cream).scaleEffect(0.06)
            }
            .rotationEffect(.degrees(spinning ? degrees : 0))
        }
        .compositingGroup()
    }
}

private struct LofiPopup: View {
    @State private var player = LofiPlayer.shared

    var body: some View {
        VStack(spacing: 14) {
            nowPlaying
            controls
            Divider().opacity(0.4)
            playlist
            footer
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // A warm glow behind everything, low enough not to fight the frosted panel.
            LinearGradient(colors: [Cozy.plum.opacity(0.55), Cozy.rose.opacity(0.18), .clear], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        }

    }

    private var nowPlaying: some View {
        VStack(spacing: 12) {
            Vinyl(spinning: player.isPlaying)
                .frame(width: 150, height: 150)
                .shadow(color: .black.opacity(0.4), radius: 12, y: 6)
            VStack(spacing: 3) {
                Text(player.current.title)
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                Text(player.current.artist.isEmpty ? "free-use lofi" : player.current.artist)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            VStack(spacing: 4) {
                Slider(value: Binding(get: { player.duration > 0 ? player.elapsed / player.duration : 0 },
                                      set: { player.seek(to: $0) }))
                    .tint(Cozy.amber)
                    .accessibilityLabel("Position")
                HStack {
                    Text(Self.time(player.elapsed))
                    Spacer()
                    Text(Self.time(player.duration))
                }
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
            }
            if let message = player.message {
                Text(message).font(.caption).foregroundStyle(Cozy.amber).multilineTextAlignment(.center)
            } else if let fetching = player.fetching, let track = player.tracks.first(where: { $0.id == fetching }), !player.isPlaying {
                Text("Getting “\(track.title)”…").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            HStack(spacing: 22) {
                Button { player.setShuffle(!player.shuffle) } label: {
                    Image(systemName: "shuffle").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(player.shuffle ? Cozy.amber : Color.secondary)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Cozy.amber.opacity(player.shuffle ? 0.16 : 0)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(player.shuffle ? "Shuffle is on: every song plays once before any repeats" : "Shuffle is off")
                .accessibilityLabel(player.shuffle ? "Shuffle on" : "Shuffle off")
                .accessibilityIdentifier("lofi-shuffle")
                control("backward.fill", 18, "Previous") { player.previous() }
                Button { player.togglePlay() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(Color.black.opacity(0.8))
                        .frame(width: 62, height: 62)
                        .background(Circle().fill(Cozy.amber))
                        .shadow(color: Cozy.amber.opacity(0.35), radius: 10)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play lofi")
                .accessibilityIdentifier("lofi-play")
                control("forward.fill", 18, "Next") { player.next() }
                Color.clear.frame(width: 34, height: 34)
            }
            HStack(spacing: 8) {
                Image(systemName: "speaker.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                Slider(value: Binding(get: { player.volume }, set: { player.volume = $0 }), in: 0...1)
                    .tint(Cozy.amber)
                    .accessibilityLabel("Volume")
                Image(systemName: "speaker.wave.3.fill").font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
    }

    private func control(_ symbol: String, _ size: CGFloat, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .medium))
                .frame(width: 40, height: 40).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var playlist: some View {
        VStack(spacing: 6) {
            HStack {
                Text(player.shuffle ? "Shuffled · \(player.remaining.count) still to play this round" : "In order")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                Spacer()
            }
            playlistList
        }
    }

    private var playlistList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(player.tracks.enumerated()), id: \.element.id) { position, track in
                        let isCurrent = position == player.index
                        Button { player.play(track: track.id) } label: {
                            HStack(spacing: 10) {
                                ZStack {
                                    if isCurrent && player.isPlaying { Equalizer(active: true).scaleEffect(0.8) }
                                    else { Text("\(position + 1)").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary) }
                                }
                                .frame(width: 20)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(track.title).font(.system(size: 13, weight: isCurrent ? .semibold : .regular)).lineLimit(1)
                                        .opacity(player.shuffle && !isCurrent && !player.remaining.contains(position) ? 0.45 : 1)
                                    if !track.artist.isEmpty {
                                        Text(track.artist).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 6)
                                stateIcon(for: track)
                                Text(Self.time(Double(track.seconds))).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .background {
                                if isCurrent { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Cozy.amber.opacity(0.16)) }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(track.id)
                        .accessibilityIdentifier("lofi-track-\(position + 1)")
                    }
                }
            }
            .scrollIndicators(.never)
            .onChange(of: player.index) { _, _ in
                withAnimation { proxy.scrollTo(player.current.id, anchor: .center) }
            }
        }
    }

    @ViewBuilder private func stateIcon(for track: LofiTrack) -> some View {
        if player.fetching == track.id {
            ProgressView().controlSize(.mini).frame(width: 14)
        } else if !player.downloaded.contains(track.id) {
            Image(systemName: "arrow.down.circle").font(.system(size: 11)).foregroundStyle(.tertiary).frame(width: 14)
        } else {
            Color.clear.frame(width: 14, height: 1)
        }
    }

    private var footer: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                if !player.allDownloaded {
                    Button { player.downloadAll() } label: {
                        Label("Save all (\(ByteCountFormatter.string(fromByteCount: Int64(player.remainingBytes), countStyle: .file)))",
                              systemImage: "arrow.down.circle")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    .accessibilityIdentifier("lofi-download-all")
                }
                if player.savedBytes > 0 {
                    Button { player.freeUpSpace() } label: {
                        Label("Free up \(ByteCountFormatter.string(fromByteCount: Int64(player.savedBytes), countStyle: .file))", systemImage: "trash")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    .accessibilityIdentifier("lofi-free-space")
                }
            }
            Text("\(player.tracks.count) free-to-use songs, looped · songs are fetched as they come up · Chillhop Raw Cuts (CC BY-NC-ND 4.0), ciij and Lofi Lion (CC BY 4.0)")
                .font(.system(size: 10)).foregroundStyle(.tertiary).multilineTextAlignment(.center)
        }
    }

    private static func time(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let total = Int(max(0, seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
