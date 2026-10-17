import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Texts in the notch: recent conversations on the left, the open thread on the right. New texts appear in the thread as
/// they arrive, and the bar at the bottom replies (text, photos, files) through the Messages app.
struct NotchMessagesView: View {
    private let service = MessagesService.shared
    private let prefs = NotchPreferences.shared
    @State private var draft = ""
    @State private var search = ""
    @State private var staged: [URL] = []
    @State private var composing = false
    @State private var recipient = ""

    private static let quickReplies = ["👍", "On my way", "Thanks!", "Be right back"]
    private static let maxFileBytes = 100 * 1024 * 1024

    var body: some View {
        Group {
            if !prefs.data.messagesEnabled {
                NotchEmptyState(symbol: "message", title: "Messages are off",
                                message: "Turn them on to read and answer texts here.",
                                actionTitle: String(localized: "Turn On")) { prefs.data.messagesEnabled = true }
            } else {
                switch service.access {
                case .unknown:
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                case .needsFullDiskAccess:
                    VStack(spacing: 6) {
                        NotchEmptyState(symbol: "lock.shield", title: "Fluence needs Full Disk Access",
                                        message: "Texts live in a protected database. Allow Fluence under Privacy & Security → Full Disk Access, then quit and reopen it. Fluence only reads it, and nothing leaves this Mac.",
                                        actionTitle: String(localized: "Open Full Disk Access")) { MessagesService.openFullDiskAccess() }
                        NotchPillButton(title: String(localized: "Check Again"), symbol: "arrow.clockwise", identifier: "notch-messages-recheck") { service.recheck() }
                    }
                case .noDatabase:
                    NotchEmptyState(symbol: "message", title: "No messages found",
                                    message: "Sign in to Messages on this Mac and your conversations will appear here.")
                case .failed:
                    NotchEmptyState(symbol: "exclamationmark.triangle", title: "Couldn't read Messages",
                                    message: "Messages' database didn't answer. Try again in a moment.",
                                    actionTitle: String(localized: "Try Again")) { service.recheck() }
                case .ready:
                    content
                }
            }
        }
        .padding(.horizontal, 4)
        .onAppear {
            service.requestContactsIfNeeded()
            service.selectDefault()
            service.markViewed()
        }
        .onChange(of: service.messages.count) { _, _ in service.markViewed() }
    }

    // MARK: Layout

    private var content: some View {
        HStack(alignment: .top, spacing: NotchLayout.gap) {
            conversationList.frame(width: 190)
            if composing { composeView } else { thread }
        }
    }

    private var visibleConversations: [NotchConversation] {
        let needle = search.trimmingCharacters(in: .whitespaces).lowercased()
        let all = service.conversations.filter {
            needle.isEmpty || $0.displayName.lowercased().contains(needle) || $0.lastText.lowercased().contains(needle)
                || $0.participants.contains { $0.lowercased().contains(needle) }
        }
        return all.filter { service.pinned.contains($0.guid) } + all.filter { !service.pinned.contains($0.guid) }
    }

    private var conversationList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                NotchHeading("Conversations")
                NotchIconButton(symbol: "square.and.pencil", label: String(localized: "New message"), size: 24, identifier: "notch-messages-new") {
                    withAnimation(FluenceMotion.swap) { composing.toggle() }
                    recipient = ""
                    draft = ""
                }
            }
            NotchTextField(prompt: String(localized: "Search"), text: $search, identifier: "notch-messages-search")
            if service.contactsStatus != .authorized {
                NotchPillButton(title: String(localized: "Show Contact Names"), symbol: "person.crop.circle", tint: .green,
                                identifier: "notch-messages-contacts") { service.requestContacts() }
            }
            if visibleConversations.isEmpty {
                Text(search.isEmpty ? "No conversations yet" : "No matches").font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.5))
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(visibleConversations) { conversation in row(conversation) }
                    }
                }
                .scrollIndicators(.never)
            }
        }
    }

    private func row(_ conversation: NotchConversation) -> some View {
        let unread = service.unreadByChat[conversation.id] ?? 0
        let selected = service.selectedChatID == conversation.id && !composing
        let pinned = service.pinned.contains(conversation.guid)
        let muted = service.muted.contains(conversation.guid)
        return Button {
            withAnimation(FluenceMotion.swap) { composing = false; service.select(conversation.id) }
            draft = ""
            staged = []
        } label: {
            HStack(spacing: 8) {
                avatar(for: conversation.displayName, group: conversation.isGroup, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(conversation.displayName).font(.system(size: 12, weight: unread > 0 ? .bold : .semibold)).lineLimit(1)
                        if pinned { Image(systemName: "pin.fill").font(.system(size: 8)).foregroundStyle(.primary.opacity(0.5)) }
                        if muted { Image(systemName: "bell.slash.fill").font(.system(size: 8)).foregroundStyle(.primary.opacity(0.5)) }
                        Spacer(minLength: 2)
                        Text(conversation.lastDate, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                            .font(.system(size: 9.5)).foregroundStyle(.primary.opacity(0.4)).lineLimit(1)
                    }
                    Text((conversation.lastFromMe ? String(localized: "You: ") : "") + conversation.lastText)
                        .font(.system(size: 11)).foregroundStyle(.primary.opacity(unread > 0 ? 0.85 : 0.55)).lineLimit(1)
                }
                if unread > 0 { Circle().fill(.green).frame(width: 7, height: 7) }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(selected ? 0.14 : 0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(NotchPressStyle())
        .contextMenu {
            Button(pinned ? String(localized: "Unpin") : String(localized: "Pin to Top")) { service.togglePinned(conversation) }
            Button(muted ? String(localized: "Unmute") : String(localized: "Mute")) { service.toggleMuted(conversation) }
        }
        .accessibilityIdentifier("notch-messages-chat-" + conversation.displayName)
    }

    private func avatar(for title: String, group: Bool, size: CGFloat) -> some View {
        let initials = service.initials(for: title)
        return ZStack {
            Circle().fill(LinearGradient(colors: [Color(white: 0.62), Color(white: 0.42)], startPoint: .top, endPoint: .bottom))
            if group {
                Image(systemName: "person.2.fill").font(.system(size: size * 0.4)).foregroundStyle(.white)
            } else if initials.isEmpty {
                Image(systemName: "person.fill").font(.system(size: size * 0.42)).foregroundStyle(.white)
            } else {
                Text(initials).font(.system(size: size * 0.4, weight: .semibold, design: .rounded)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
    }

    // MARK: Thread

    private var current: NotchConversation? {
        service.conversations.first { $0.id == service.selectedChatID }
    }

    private func sentTint(_ conversation: NotchConversation) -> Color {
        conversation.service == "iMessage" || conversation.service.isEmpty ? .blue : .green
    }

    private func serviceBadge(_ conversation: NotchConversation) -> some View {
        let tint = sentTint(conversation)
        return Text(conversation.service).font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.18)))
            .opacity(conversation.service.isEmpty ? 0 : 1)
    }

    @ViewBuilder
    private var thread: some View {
        if let conversation = current {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Text(conversation.displayName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    serviceBadge(conversation)
                    if conversation.isGroup {
                        Text("\(conversation.participants.count) people").font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.5))
                    }
                    Spacer()
                    if let status = service.sendStatus {
                        Text(status).font(.system(size: 10.5)).foregroundStyle(.orange).lineLimit(2)
                        if status.contains("Automation") {
                            NotchPillButton(title: String(localized: "Open"), tint: .orange, identifier: "notch-messages-automation") { MessagesService.openAutomation() }
                        }
                    }
                    NotchIconButton(symbol: "arrow.up.forward", label: String(localized: "Open in Messages"), size: 24,
                                    identifier: "notch-messages-open") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Messages.app"))
                        NotchController.shared.collapse()
                    }
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(threadItems(), id: \.message.id) { item in
                                bubble(item.message, previous: item.previous, group: conversation.isGroup,
                                       isLastSent: item.message.id == lastSentID, sent: sentTint(conversation))
                                    .id(item.message.id)
                                    .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .scrollIndicators(.never)
                    .defaultScrollAnchor(.bottom)
                    .onChange(of: service.messages.last?.id) { _, id in
                        guard let id else { return }
                        withAnimation(FluenceMotion.resize) { proxy.scrollTo(id, anchor: .bottom) }
                    }
                }
                if draft.isEmpty, staged.isEmpty { quickReplyRow(conversation) }
                if !staged.isEmpty { stagedRow }
                composer(conversation)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: NotchLayout.cardRadius, style: .continuous).fill(Color.primary.opacity(0.055)))
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                stage(files)
                return !files.isEmpty
            }
        } else {
            NotchEmptyState(symbol: "message", title: "Pick a conversation", message: "Choose a thread on the left to read and reply.")
        }
    }

    private var lastSentID: Int64? {
        service.messages.last { $0.fromMe && !$0.pending }?.id
    }

    /// Each text with the one before it, taken from one snapshot so a text arriving mid-layout can't desync them.
    private func threadItems() -> [(message: NotchTextMessage, previous: NotchTextMessage?)] {
        let list = service.messages
        var seen = Set<Int64>()
        var items: [(message: NotchTextMessage, previous: NotchTextMessage?)] = []
        var previous: NotchTextMessage?
        for message in list where seen.insert(message.id).inserted {
            items.append((message, previous))
            previous = message
        }
        return items
    }

    private func linked(_ text: String, fromMe: Bool) -> AttributedString {
        var result = AttributedString(text)
        let types: NSTextCheckingResult.CheckingType = [.link, .phoneNumber, .address]
        guard let detector = try? NSDataDetector(types: types.rawValue) else { return result }
        let ns = text as NSString
        for match in detector.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let range = Range(match.range, in: text), let target = Range(range, in: result) else { continue }
            var url: URL?
            switch match.resultType {
            case .link: url = match.url
            case .phoneNumber: url = match.phoneNumber.flatMap { URL(string: "tel:" + $0.filter { $0.isNumber || $0 == "+" }) }
            case .address:
                if let query = ns.substring(with: match.range).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                    url = URL(string: "https://maps.apple.com/?q=" + query)
                }
            default: break
            }
            guard let url, ["http", "https", "tel", "mailto"].contains(url.scheme?.lowercased() ?? "") else { continue }
            result[target].link = url
            result[target].underlineStyle = .single
            if fromMe { result[target].foregroundColor = .white }
        }
        return result
    }

    private func bubble(_ message: NotchTextMessage, previous: NotchTextMessage?, group: Bool, isLastSent: Bool, sent: Color) -> some View {
        let showStamp = previous.map { message.date.timeIntervalSince($0.date) > 1800 } ?? true
        let body: String = message.retracted ? String(localized: "Message unsent")
            : message.text.isEmpty ? (message.hasAttachment && message.attachments.isEmpty ? String(localized: "Attachment") : "") : message.text
        let shownReactions = message.reactions
        let quoted = message.replyToGUID.isEmpty ? nil : service.messages.first { $0.guid == message.replyToGUID }
        return VStack(spacing: 3) {
            if showStamp {
                Text(message.date, format: .dateTime.month(.abbreviated).day().hour().minute())
                    .font(.system(size: 9.5)).foregroundStyle(.primary.opacity(0.4)).padding(.top, 4)
            }
            VStack(alignment: message.fromMe ? .trailing : .leading, spacing: 2) {
                if group, !message.fromMe, previous?.handle != message.handle || showStamp {
                    Text(service.shortName(forHandle: message.handle)).font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.5)).padding(.leading, 8)
                }
                HStack {
                    if message.fromMe { Spacer(minLength: 40) }
                    VStack(alignment: message.fromMe ? .trailing : .leading, spacing: 4) {
                        if let quoted {
                            HStack(spacing: 4) {
                                Image(systemName: "arrowshape.turn.up.left.fill").font(.system(size: 8))
                                Text(quoted.text.isEmpty ? String(localized: "Attachment") : quoted.text).font(.system(size: 10.5)).lineLimit(1)
                            }
                            .foregroundStyle(.primary.opacity(0.55)).padding(.horizontal, 8)
                        }
                        ForEach(message.attachments, id: \.path) { attachment in
                            NotchAttachmentView(attachment: attachment, fromMe: message.fromMe, tint: sent)
                        }
                        if !body.isEmpty {
                            Text(message.retracted ? AttributedString(body) : linked(body, fromMe: message.fromMe))
                                .font(.system(size: 12.5)).italic(message.retracted).textSelection(.enabled)
                                .foregroundStyle(message.fromMe ? Color.white : Color.primary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(message.fromMe ? AnyShapeStyle(sent.opacity(message.pending ? 0.55 : 1)) : AnyShapeStyle(Color.primary.opacity(0.12))))
                                .overlay(alignment: message.fromMe ? .topLeading : .topTrailing) {
                                    if !shownReactions.isEmpty {
                                        Text(shownReactions.joined())
                                            .font(.system(size: 11))
                                            .padding(.horizontal, 5).padding(.vertical, 2)
                                            .background(Capsule().fill(.regularMaterial))
                                            .offset(x: message.fromMe ? -8 : 8, y: -9)
                                    }
                                }
                        } else if !shownReactions.isEmpty {
                            Text(shownReactions.joined()).font(.system(size: 11))
                        }
                    }
                    .opacity(message.pending ? 0.7 : 1)
                    if !message.fromMe { Spacer(minLength: 40) }
                }
                if message.edited && !message.retracted {
                    Text("Edited").font(.system(size: 9.5)).foregroundStyle(.primary.opacity(0.4))
                }
                if isLastSent {
                    Text(deliveryText(message)).font(.system(size: 9.5)).foregroundStyle(.primary.opacity(0.45))
                }
            }
        }
        .contextMenu {
            if !message.text.isEmpty {
                Button(String(localized: "Copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(message.text, forType: .string)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel((message.fromMe ? String(localized: "You: ") : "") + body)
    }

    private func deliveryText(_ message: NotchTextMessage) -> String {
        if let read = message.readDate { return String(localized: "Read \(read.formatted(date: .omitted, time: .shortened))") }
        return message.delivered ? String(localized: "Delivered") : String(localized: "Sent")
    }

    // MARK: Composer

    private func quickReplyRow(_ conversation: NotchConversation) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(Self.quickReplies, id: \.self) { reply in
                    NotchPillButton(title: reply, tint: .primary, identifier: "notch-messages-quick-" + reply) {
                        Task { _ = await service.send(reply, to: conversation.id) }
                    }
                }
            }
        }
        .scrollIndicators(.never)
    }

    private var stagedRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(staged, id: \.self) { url in
                    HStack(spacing: 5) {
                        NotchStagedThumb(url: url)
                        Text(url.lastPathComponent).font(.system(size: 10.5)).lineLimit(1).frame(maxWidth: 110)
                        Button { staged.removeAll { $0 == url } } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.primary.opacity(0.6))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Remove attachment"))
                    }
                    .padding(.horizontal, 6).padding(.vertical, 4)
                    .background(Capsule().fill(Color.primary.opacity(0.1)))
                }
            }
        }
        .scrollIndicators(.never)
    }

    private func composer(_ conversation: NotchConversation) -> some View {
        HStack(spacing: 6) {
            NotchIconButton(symbol: "photo", label: String(localized: "Add a photo or file"), size: 28, identifier: "notch-messages-attach") {
                chooseFiles()
            }
            NotchIconButton(symbol: "face.smiling", label: String(localized: "Emoji"), size: 28, identifier: "notch-messages-emoji") {
                NSApp.orderFrontCharacterPalette(nil)
            }
            NotchTextField(prompt: String(localized: "Reply to \(conversation.displayName)"), text: $draft,
                           identifier: "notch-messages-reply-field") { send(conversation) }
            NotchIconButton(symbol: service.sending ? "ellipsis" : "arrow.up", label: String(localized: "Send"), size: 28, tint: sentTint(conversation),
                            filled: true, identifier: "notch-messages-send") { send(conversation) }
                .opacity(canSend ? 1 : 0.45)
        }
        .onPasteCommand(of: [.image, .fileURL]) { _ in pasteFromClipboard() }
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !staged.isEmpty
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image, .movie, .pdf, .audio]
        panel.prompt = String(localized: "Add")
        panel.level = .popUpMenu
        NotchController.shared.isEditing = true
        panel.begin { response in
            Task { @MainActor in
                NotchController.shared.isEditing = false
                guard response == .OK else { return }
                stage(panel.urls)
            }
        }
    }

    private func pasteFromClipboard() {
        let board = NSPasteboard.general
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            stage(urls)
        } else if let image = NSImage(pasteboard: board), let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
                  let url = MessagesService.stage(png, ext: "png") {
            stage([url])
        }
    }

    /// Adds files to the pending list, within a size limit.
    private func stage(_ urls: [URL]) {
        for url in urls where url.isFileURL && !staged.contains(url) && staged.count < 10 {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size > 0, size <= Self.maxFileBytes else { continue }
            staged.append(url)
        }
    }

    private func send(_ conversation: NotchConversation) {
        let text = draft
        let files = staged
        guard canSend else { return }
        draft = ""
        staged = []
        Task {
            for file in files {
                if await !service.sendFile(file, to: conversation.id) { staged = files; draft = text; return }
            }
            MessagesService.discardStaged(files)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if await !service.send(text, to: conversation.id) { draft = text }
            }
        }
    }

    // MARK: New message

    private var suggestions: [(name: String, handle: String)] {
        let needle = recipient.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return [] }
        return Array(service.directory.filter { $0.name.lowercased().contains(needle) || $0.handle.contains(needle) }.prefix(5))
    }

    private var composeView: some View {
        VStack(alignment: .leading, spacing: 8) {
            NotchHeading("New message")
            NotchTextField(prompt: String(localized: "To: name, number or email"), text: $recipient, identifier: "notch-messages-recipient")
            ForEach(suggestions, id: \.handle) { person in
                Button {
                    recipient = person.handle
                } label: {
                    HStack {
                        Text(person.name).font(.system(size: 12, weight: .semibold))
                        Text(person.handle).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.5))
                        Spacer()
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.07)))
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 6) {
                NotchTextField(prompt: String(localized: "Message"), text: $draft, identifier: "notch-messages-new-field") { sendNew() }
                NotchIconButton(symbol: "arrow.up", label: String(localized: "Send"), size: 28, tint: .blue, filled: true,
                                identifier: "notch-messages-new-send") { sendNew() }
            }
            if let status = service.sendStatus {
                Text(status).font(.system(size: 10.5)).foregroundStyle(.orange)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: NotchLayout.cardRadius, style: .continuous).fill(Color.primary.opacity(0.055)))
    }

    private func sendNew() {
        let text = draft
        let handle = recipient
        Task {
            if await service.sendNew(text, to: handle) {
                draft = ""
                recipient = ""
                withAnimation(.smooth) { composing = false }
            }
        }
    }
}

/// A small preview of a staged file.
private struct NotchStagedThumb: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "doc.fill").font(.system(size: 10)).foregroundStyle(.primary.opacity(0.6))
            }
        }
        .frame(width: 22, height: 22)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .task(id: url) { image = await NotchThumbnails.load(path: url.path, maxPixels: 96) }
    }
}

enum NotchThumbnails {
    static func load(path: String, maxPixels: Int) async -> NSImage? {
        await Task.detached(priority: .utility) { () -> NSImage? in
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: maxPixels]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }.value
    }
}

/// A picture sent in a text (or any other file, as a chip). Pictures are decoded small, off the main thread; a click
/// opens the original in Preview.
private struct NotchAttachmentView: View {
    let attachment: NotchAttachment
    let fromMe: Bool
    let tint: Color
    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        Group {
            if attachment.isImage, !failed {
                if let image {
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(maxWidth: 200, maxHeight: 160)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .onTapGesture { NSWorkspace.shared.open(URL(fileURLWithPath: attachment.path)) }
                        .help(String(localized: "Open"))
                } else {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.1))
                        .frame(width: 120, height: 90).overlay(ProgressView().controlSize(.small))
                }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: attachment.isImage ? "photo" : attachment.mime.hasPrefix("video/") ? "video.fill"
                          : attachment.mime.hasPrefix("audio/") ? "waveform" : "doc.fill").font(.system(size: 11))
                    Text(failed ? String(localized: "Photo unavailable") : attachment.name).font(.system(size: 11.5)).lineLimit(1)
                }
                .foregroundStyle(fromMe ? Color.white : Color.primary)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Capsule().fill(fromMe ? AnyShapeStyle(tint) : AnyShapeStyle(Color.primary.opacity(0.12))))
                .onTapGesture { if !failed { NSWorkspace.shared.open(URL(fileURLWithPath: attachment.path)) } }
            }
        }
        .task(id: attachment.path) {
            guard attachment.isImage else { return }
            if let loaded = await NotchThumbnails.load(path: attachment.path, maxPixels: 480) { image = loaded } else { failed = true }
        }
    }
}
