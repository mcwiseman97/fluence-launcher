import SwiftUI

/// Wallhaven: search wallpapers, preview them, and set one on every display.
struct NotchWallhavenView: View {
    private let service = WallhavenService.shared
    @AppStorage(WallhavenSettings.sortingKey) private var sortingRaw = WallhavenSorting.toplist.rawValue
    @AppStorage(WallhavenSettings.sketchyKey) private var sketchy = false
    @AppStorage(WallhavenSettings.nsfwKey) private var nsfw = false
    @State private var text = ""
    @State private var selected: WallhavenWallpaper?
    @State private var started = false
    @State private var showFavorites = false

    private var sorting: WallhavenSorting { WallhavenSorting(rawValue: sortingRaw) ?? .toplist }
    private var query: WallhavenService.Query {
        .init(text: text, sorting: sorting, sketchy: sketchy && service.hasKey, nsfw: nsfw && service.hasKey)
    }
    private let columns = [GridItem(.adaptive(minimum: 118, maximum: 170), spacing: 8)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                NotchTextField(prompt: String(localized: "Search wallpapers"), text: $text, identifier: "notch-wallhaven-search") { runSearch() }
                Menu {
                    ForEach(WallhavenSorting.allCases) { option in
                        Button(option.title) { sortingRaw = option.rawValue; runSearch() }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.arrow.down").font(.system(size: 10, weight: .bold))
                        Text(sorting.title).font(.system(size: 12, weight: .semibold))
                    }
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.07)))
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(String(localized: "Sort by"))
                .accessibilityIdentifier("notch-wallhaven-sort")
                if service.hasKey {
                    NotchPillButton(title: "Sketchy", tint: .orange, prominent: sketchy, identifier: "notch-wallhaven-sketchy") {
                        sketchy.toggle(); runSearch()
                    }
                    .accessibilityValue(sketchy ? String(localized: "On") : String(localized: "Off"))
                    NotchPillButton(title: "NSFW", tint: .red, prominent: nsfw, identifier: "notch-wallhaven-nsfw") {
                        nsfw.toggle(); runSearch()
                    }
                    .accessibilityValue(nsfw ? String(localized: "On") : String(localized: "Off"))
                }
                NotchPillButton(title: String(localized: "Favorites"), symbol: showFavorites ? "heart.fill" : "heart", tint: .pink,
                                prominent: showFavorites, identifier: "notch-wallhaven-favorites") {
                    withAnimation(FluenceMotion.swap) { showFavorites.toggle(); selected = nil }
                }
                .accessibilityValue(showFavorites ? String(localized: "On") : String(localized: "Off"))
                NotchIconButton(symbol: "arrow.clockwise", label: String(localized: "Refresh"), size: 28, identifier: "notch-wallhaven-refresh") { runSearch() }
            }
            // The grid stays in place (hidden) while a wallpaper is open, so Back returns to the same spot.
            ZStack {
                content
                    .opacity(selected == nil ? 1 : 0)
                    .allowsHitTesting(selected == nil)
                    .accessibilityHidden(selected != nil)
                if let selected { detail(selected).transition(.opacity) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            guard !started else { return }
            started = true
            if service.results.isEmpty { runSearch() }
        }
    }

    private func runSearch() {
        selected = nil
        showFavorites = false
        service.search(query)
    }

    @ViewBuilder
    private var content: some View {
        if showFavorites {
            if service.favorites.isEmpty {
                NotchEmptyState(symbol: "heart", title: "No favorites yet",
                                message: "Tap the heart on a wallpaper to keep it here.")
            } else {
                grid(service.favorites, paged: false)
            }
        } else if service.results.isEmpty {
            if service.loading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                NotchEmptyState(symbol: "photo.on.rectangle.angled", title: "Nothing to show",
                                message: LocalizedStringKey(service.problem ?? String(localized: "Search Wallhaven for a wallpaper.")),
                                actionTitle: String(localized: "Try Again")) { runSearch() }
            }
        } else {
            grid(service.results, paged: true)
        }
    }

    private func grid(_ items: [WallhavenWallpaper], paged: Bool) -> some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(items) { wallpaper in
                    Button { withAnimation(FluenceMotion.swap) { selected = wallpaper } } label: {
                        Thumbnail(wallpaper: wallpaper, applied: service.appliedID == wallpaper.id, saved: service.isSaved(wallpaper),
                                  favorite: service.isFavorite(wallpaper))
                    }
                    .buttonStyle(NotchPressStyle())
                    .accessibilityLabel(String(localized: "Wallpaper \(wallpaper.resolution)"))
                    .accessibilityValue(service.isFavorite(wallpaper) ? String(localized: "Favorite") : "")
                    .accessibilityIdentifier("notch-wallhaven-item-" + wallpaper.id)
                    .onAppear { if paged, wallpaper.id == service.results.last?.id { service.loadMore() } }
                }
            }
            if paged, service.loading { ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(8) }
        }
        .scrollIndicators(.never)
        .accessibilityIdentifier("notch-wallhaven-grid")
    }

    private func detail(_ wallpaper: WallhavenWallpaper) -> some View {
        NotchCard {
            HStack(alignment: .top, spacing: 12) {
                PreviewImage(url: wallpaper.thumbURL)
                    .aspectRatio(16.0 / 10.0, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        NotchHeading("Wallpaper")
                        Spacer(minLength: 0)
                        HeartButton(favorite: service.isFavorite(wallpaper), size: 26, identifier: "notch-wallhaven-detail-heart") {
                            service.toggleFavorite(wallpaper)
                        }
                    }
                    Text(wallpaper.resolution).font(.system(size: 15, weight: .semibold))
                    Text(info(wallpaper)).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.6))
                    HStack(spacing: 4) {
                        ForEach(wallpaper.colors.prefix(5), id: \.self) { hex in
                            Circle().fill(Color(hex: hex)).frame(width: 12, height: 12)
                                .overlay(Circle().strokeBorder(.primary.opacity(0.2), lineWidth: 0.5))
                        }
                    }
                    Spacer(minLength: 0)
                    if let problem = service.problem {
                        Text(problem).font(.system(size: 10.5)).foregroundStyle(.orange).lineLimit(3)
                    } else if let notice = service.notice {
                        Text(notice).font(.system(size: 10.5)).foregroundStyle(.green).lineLimit(2)
                    }
                    HStack(spacing: 6) {
                        if service.applyingID == wallpaper.id || service.savingID == wallpaper.id {
                            ProgressView().controlSize(.small)
                            Text("Downloading…").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.6))
                        } else {
                            NotchPillButton(title: String(localized: "Set Wallpaper"), symbol: "photo.fill", tint: .pink, prominent: true,
                                            identifier: "notch-wallhaven-set") { service.setWallpaper(wallpaper) }
                                .disabled(service.applyingID != nil)
                            NotchPillButton(title: service.isSaved(wallpaper) ? String(localized: "Saved") : String(localized: "Download"),
                                            symbol: service.isSaved(wallpaper) ? "checkmark" : "arrow.down.circle", tint: .primary,
                                            identifier: "notch-wallhaven-download") { service.download(toLibrary: wallpaper) }
                                .disabled(service.applyingID != nil || service.savingID != nil)
                        }
                    }
                    HStack(spacing: 6) {
                        NotchPillButton(title: String(localized: "Open"), symbol: "safari", tint: .primary,
                                        identifier: "notch-wallhaven-open") { NSWorkspace.shared.open(wallpaper.pageURL) }
                        NotchPillButton(title: String(localized: "Back"), symbol: "chevron.left", tint: .primary,
                                        identifier: "notch-wallhaven-back") { withAnimation(FluenceMotion.swap) { selected = nil } }
                    }
                }
                .frame(width: 190, alignment: .leading)
            }
        }
    }

    private func info(_ wallpaper: WallhavenWallpaper) -> String {
        var parts = [wallpaper.purity.uppercased()]
        if wallpaper.fileSize > 0 { parts.append(ByteCountFormatter.string(fromByteCount: Int64(wallpaper.fileSize), countStyle: .file)) }
        return parts.joined(separator: " · ")
    }
}

private struct Thumbnail: View {
    let wallpaper: WallhavenWallpaper
    let applied: Bool
    let saved: Bool
    let favorite: Bool
    @State private var hovering = false

    var body: some View {
        PreviewImage(url: wallpaper.thumbURL)
            .aspectRatio(16.0 / 10.0, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .bottomLeading) {
                Text(wallpaper.resolution).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Capsule().fill(.black.opacity(0.55)))
                    .padding(4).opacity(hovering ? 1 : 0)
            }
            .overlay(alignment: .topTrailing) {
                if applied {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, .green).padding(4)
                }
            }
            .overlay(alignment: .topLeading) {
                if favorite {
                    Image(systemName: "heart.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(.pink)
                        .frame(width: 22, height: 22).background(Circle().fill(.black.opacity(0.45))).padding(4)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if saved {
                    Image(systemName: "arrow.down.circle.fill").font(.system(size: 13)).foregroundStyle(.white, .black.opacity(0.55))
                        .padding(4).help(String(localized: "In Pictures/Wallhaven"))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(hovering ? 0.35 : 0.08), lineWidth: 1))
            .onHover { hovering = $0 }
            .contentShape(Rectangle())
    }
}

/// A round heart that fills in pink when the wallpaper is a favorite.
private struct HeartButton: View {
    let favorite: Bool
    let size: CGFloat
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button { withAnimation(FluenceMotion.swap) { action() } } label: {
            Image(systemName: favorite ? "heart.fill" : "heart")
                .font(.system(size: size * 0.5, weight: .bold))
                .foregroundStyle(favorite ? Color.pink : .white)
                .frame(width: size, height: size)
                .background(Circle().fill(.black.opacity(0.45)))
                .contentShape(Circle())
        }
        .buttonStyle(NotchPressStyle())
        .accessibilityLabel(favorite ? String(localized: "Remove from favorites") : String(localized: "Add to favorites"))
        .accessibilityIdentifier(identifier)
    }
}

private struct PreviewImage: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        // The picture is an overlay so filling the cell never changes the cell's own size.
        Color.primary.opacity(0.08)
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    ProgressView().controlSize(.mini)
                }
            }
            .clipped()
            .task(id: url) { image = await WallhavenThumbnails.shared.image(for: url) }
    }
}

// MARK: - Settings

/// Settings → Fluence Notch → Modules → Wallhaven.
struct NotchWallhavenSettingsSection: View {
    private let service = WallhavenService.shared
    @AppStorage(WallhavenSettings.tagsKey) private var tags = ""
    @AppStorage(WallhavenSettings.minResolutionKey) private var minimum = ""
    @AppStorage(WallhavenSettings.sketchyKey) private var sketchy = false
    @AppStorage(WallhavenSettings.nsfwKey) private var nsfw = false
    @AppStorage(WallhavenSettings.cacheLimitKey) private var cacheLimit = 500
    @State private var keyDraft = ""
    @State private var status: String?
    @State private var statusIsError = false
    @State private var checking = false

    var body: some View {
        Section {
            if service.hasKey {
                LabeledContent(String(localized: "API key")) {
                    HStack {
                        Label(String(localized: "Saved in Keychain"), systemImage: "checkmark.seal").foregroundStyle(.secondary)
                        Button(checking ? String(localized: "Checking…") : String(localized: "Validate")) { Task { await validate(nil) } }
                            .disabled(checking)
                            .accessibilityIdentifier("notch-wallhaven-key-validate")
                        Button(String(localized: "Remove"), role: .destructive) { save(nil) }
                            .accessibilityIdentifier("notch-wallhaven-key-remove")
                    }
                }
            } else {
                LabeledContent(String(localized: "API key")) {
                    HStack {
                        SecureField("", text: $keyDraft, prompt: Text("Optional: unlocks Sketchy and NSFW"))
                            .frame(width: 220)
                            .accessibilityIdentifier("notch-wallhaven-key")
                        Button(checking ? String(localized: "Checking…") : String(localized: "Validate & Save")) { Task { await validate(keyDraft) } }
                            .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty || checking)
                            .accessibilityIdentifier("notch-wallhaven-key-save")
                    }
                }
            }
            if let status { Text(status).font(.caption).foregroundStyle(statusIsError ? Color.red : Color.secondary) }
            Toggle(String(localized: "Include Sketchy"), isOn: $sketchy).disabled(!service.hasKey)
                .accessibilityIdentifier("notch-wallhaven-setting-sketchy")
            Toggle(String(localized: "Include NSFW"), isOn: $nsfw).disabled(!service.hasKey)
                .accessibilityIdentifier("notch-wallhaven-setting-nsfw")
            TextField(String(localized: "Default tags"), text: $tags, prompt: Text("nature, minimal"))
                .accessibilityIdentifier("notch-wallhaven-setting-tags")
            Picker(String(localized: "Minimum resolution"), selection: $minimum) {
                ForEach(WallhavenSettings.resolutions, id: \.value) { Text($0.title).tag($0.value) }
            }
            .accessibilityIdentifier("notch-wallhaven-setting-resolution")
        } header: {
            Text("Wallhaven")
        } footer: {
            Text("Without a key only safe-for-work wallpapers are searched. The key is stored in the macOS Keychain, never in files or backups, and is only sent to wallhaven.cc. Default tags are added to every search.")
        }

        Section {
            LabeledContent(String(localized: "Downloaded wallpapers")) {
                Text(ByteCountFormatter.string(fromByteCount: service.cacheBytes, countStyle: .file)).foregroundStyle(.secondary)
            }
            Stepper(String(localized: "Keep at most \(cacheLimit) MB"), value: $cacheLimit, in: 100...5000, step: 100)
                .onChange(of: cacheLimit) { _, _ in service.trimCache() }
                .accessibilityIdentifier("notch-wallhaven-setting-cache-limit")
            Button(String(localized: "Clear Downloaded Wallpapers"), role: .destructive) { service.clearCache() }
                .accessibilityIdentifier("notch-wallhaven-clear-cache")
        } footer: {
            Text("Full-size files are kept so the desktop keeps showing them. Older ones are removed past the limit; the one on the desktop now is always kept.")
        }
        .onAppear { service.refreshCacheSize() }
    }

    private func validate(_ candidate: String?) async {
        checking = true
        let error = await service.validate(candidate)
        checking = false
        if let error { status = error; statusIsError = true; return }
        if let candidate {
            do {
                try service.setKey(candidate)
                keyDraft = ""
            } catch {
                status = error.localizedDescription
                statusIsError = true
                return
            }
        }
        status = String(localized: "The key works and is saved in the Keychain.")
        statusIsError = false
    }

    private func save(_ key: String?) {
        do {
            try service.setKey(key)
            status = key == nil ? String(localized: "Key removed. Searches are safe-for-work only.") : nil
            statusIsError = false
        } catch {
            status = error.localizedDescription
            statusIsError = true
        }
    }
}
