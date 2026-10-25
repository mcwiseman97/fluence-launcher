import AppKit
import SwiftUI

private func canvasLink(_ text: String?) -> URL? {
    guard let text, let url = URL(string: text), url.scheme == "https" else { return nil }
    return url
}

private struct CanvasListCard<Content: View>: View {
    var action: (() -> Void)?
    @ViewBuilder var content: () -> Content
    var body: some View {
        let card = HStack(spacing: 10) { content() }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
            .contentShape(Rectangle())
        if let action { Button(action: action) { card }.buttonStyle(.plain) } else { card }
    }
}

// MARK: - Announcements

struct CanvasAnnouncementRow: View {
    let topic: CanvasTopic
    @State private var store = CanvasStore.shared
    @Environment(CanvasNav.self) private var nav
    var body: some View {
        CanvasListCard(action: { nav.go(.announcement(topic.id.value)) }) {
            if let course = topic.courseID { CanvasCourseDot(courseId: course) }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(topic.title ?? "Announcement").font(.system(size: 13, weight: topic.isUnread ? .semibold : .medium)).lineLimit(1)
                    if topic.isUnread { Circle().fill(WDStyle.accent).frame(width: 7, height: 7) }
                }
                Text(CanvasHTML.plain(topic.message).replacingOccurrences(of: "\n", with: " ").prefix(120))
                    .font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary).lineLimit(1)
                HStack(spacing: 5) {
                    if let course = topic.courseID { Text(store.shortName(course)).foregroundStyle(CanvasFormat.color(for: course)) }
                    if !topic.authorName.isEmpty { Text("· " + topic.authorName) }
                    if let posted = topic.postedAt { Text("· " + posted.formatted(.relative(presentation: .named))) }
                }
                .font(.system(size: 11)).foregroundStyle(WDStyle.tertiary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(WDStyle.tertiary)
        }
    }
}

struct CanvasAnnouncementsView: View {
    let courseId: Int?
    @State private var store = CanvasStore.shared
    var body: some View {
        let list = store.announcements.filter { courseId == nil || $0.courseID == courseId }
        ScrollView {
            LazyVStack(spacing: 6) {
                if list.isEmpty { WDEmpty(symbol: "megaphone", title: "No announcements", message: "Announcements from the last two months appear here.").frame(height: 220) }
                ForEach(list) { CanvasAnnouncementRow(topic: $0) }
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
    }
}

struct CanvasAnnouncementDetail: View {
    let topicId: Int
    @State private var store = CanvasStore.shared
    var body: some View {
        ScrollView {
            if let topic = store.announcements.first(where: { $0.id.value == topicId }) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(topic.title ?? "Announcement").font(.system(size: 18, weight: .semibold)).textSelection(.enabled)
                    HStack(spacing: 6) {
                        if let course = topic.courseID { CanvasCourseDot(courseId: course); Text(store.shortName(course)) }
                        if !topic.authorName.isEmpty { Text("· " + topic.authorName) }
                        if let posted = topic.postedAt { Text("· " + posted.formatted(date: .abbreviated, time: .shortened)) }
                    }
                    .font(.system(size: 12)).foregroundStyle(WDStyle.secondary)
                    if let url = canvasLink(topic.htmlUrl) { WDButton(title: "Open in Canvas", symbol: "safari", prominent: true, id: "canvas-announcement-open") { wdOpen(url) } }
                    WDCard { CanvasRichText(html: topic.message) }
                }
                .padding(.bottom, 24)
            } else { WDEmpty(symbol: "megaphone", title: "Announcement not found", message: "Refresh and try again.") }
        }
        .scrollIndicators(.never)
    }
}

// MARK: - Modules

struct CanvasModulesView: View {
    let courseId: Int
    @State private var store = CanvasStore.shared
    @State private var collapsed: Set<Int> = []
    private var data: CanvasCourseData { store.detail(courseId) }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                CanvasLoadingNote(phase: data.phase(.modules), empty: "This class has no modules.", isEmpty: data.modules.isEmpty)
                ForEach(data.modules) { module in
                    let open = !collapsed.contains(module.id.value)
                    VStack(spacing: 0) {
                        Button { withAnimation(.smooth(duration: 0.15)) { if open { collapsed.insert(module.id.value) } else { collapsed.remove(module.id.value) } } } label: {
                            HStack {
                                Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .bold)).frame(width: 12)
                                Text(module.name ?? "Module").font(.system(size: 13.5, weight: .semibold))
                                Spacer()
                                Text("\(module.items?.count ?? module.itemsCount ?? 0) items").font(.system(size: 11)).foregroundStyle(WDStyle.secondary)
                            }
                            .padding(10).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if open {
                            ForEach(module.items ?? []) { item in moduleItem(item) }
                        }
                    }
                    .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                }
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
        .task { await data.load(.modules) }
    }

    @ViewBuilder private func moduleItem(_ item: CanvasModuleItem) -> some View {
        let type = item.type ?? ""
        if type == "SubHeader" {
            Text(item.title ?? "").font(.system(size: 11, weight: .bold)).foregroundStyle(WDStyle.tertiary).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, CGFloat(14 + (item.indent ?? 0) * 14)).padding(.top, 6)
        } else {
            Button {
                if let url = canvasLink(item.htmlUrl) ?? canvasLink(item.externalUrl) { wdOpen(url) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: symbol(type)).font(.system(size: 11)).foregroundStyle(WDStyle.secondary).frame(width: 16)
                    Text(item.title ?? "Item").font(.system(size: 12.5)).lineLimit(1)
                    Spacer(minLength: 4)
                    if let due = item.contentDetails?.dueAt { Text(CanvasFormat.due(due)).font(.system(size: 11)).foregroundStyle(WDStyle.secondary) }
                    if item.completionRequirement?.completed == true { Image(systemName: "checkmark.circle.fill").foregroundStyle(WDStyle.good) }
                }
                .padding(.leading, CGFloat(14 + (item.indent ?? 0) * 14)).padding(.trailing, 10).padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func symbol(_ type: String) -> String {
        switch type {
        case "Assignment": "doc.text"
        case "Quiz": "questionmark.circle"
        case "Discussion": "bubble.left.and.bubble.right"
        case "File": "paperclip"
        case "Page": "doc.plaintext"
        case "ExternalUrl", "ExternalTool": "link"
        default: "circle"
        }
    }
}

// MARK: - Discussions

struct CanvasDiscussionsView: View {
    let courseId: Int
    @State private var store = CanvasStore.shared
    @Environment(CanvasNav.self) private var nav
    private var data: CanvasCourseData { store.detail(courseId) }
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                CanvasLoadingNote(phase: data.phase(.discussions), empty: "No discussions.", isEmpty: data.discussions.isEmpty)
                ForEach(data.discussions) { topic in
                    CanvasListCard(action: { nav.go(.topic(courseId, topic.id.value)) }) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                if topic.pinned == true { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(WDStyle.warn) }
                                Text(topic.title ?? "Discussion").font(.system(size: 13, weight: topic.isUnread ? .semibold : .medium)).lineLimit(1)
                                if let n = topic.unreadCount, n > 0 { WDBadge(text: "\(n) new", tint: WDStyle.accent) }
                            }
                            Text("\(topic.discussionSubentryCount ?? 0) replies" + (topic.lastReplyAt.map { " · last " + $0.formatted(.relative(presentation: .named)) } ?? ""))
                                .font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(WDStyle.tertiary)
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
        .task { await data.load(.discussions) }
    }
}

struct CanvasTopicView: View {
    let courseId: Int
    let topicId: Int
    @State private var store = CanvasStore.shared
    @State private var topic: CanvasTopic?
    @State private var problem: String?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let topic {
                    Text(topic.title ?? "Discussion").font(.system(size: 18, weight: .semibold))
                    Text([topic.authorName, topic.postedAt?.formatted(date: .abbreviated, time: .shortened)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.system(size: 12)).foregroundStyle(WDStyle.secondary)
                    if let url = canvasLink(topic.htmlUrl) { WDButton(title: "Read & Reply in Canvas", symbol: "safari", prominent: true, id: "canvas-topic-open") { wdOpen(url) } }
                    WDCard { CanvasRichText(html: topic.message) }
                } else if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(WDStyle.warn) }
                else { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
        .task {
            do { topic = try await store.detail(courseId).topicDetail(topicId) }
            catch { if let c = error as? CanvasError { store.handle(c); problem = c.errorDescription } }
        }
    }
}

// MARK: - Pages and syllabus

struct CanvasPagesView: View {
    let courseId: Int
    @State private var store = CanvasStore.shared
    @Environment(CanvasNav.self) private var nav
    private var data: CanvasCourseData { store.detail(courseId) }
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                CanvasLoadingNote(phase: data.phase(.pages), empty: "No pages.", isEmpty: data.pages.isEmpty)
                ForEach(data.pages) { page in
                    CanvasListCard(action: { if let url = page.url { nav.go(.page(courseId, url)) } }) {
                        Image(systemName: page.frontPage == true ? "house" : "doc.plaintext").foregroundStyle(WDStyle.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(page.title ?? "Page").font(.system(size: 13, weight: .medium)).lineLimit(1)
                            if let updated = page.updatedAt { Text("Updated " + updated.formatted(.relative(presentation: .named))).font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary) }
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(WDStyle.tertiary)
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
        .task { await data.load(.pages) }
    }
}

struct CanvasPageView: View {
    let courseId: Int
    let pageURL: String
    @State private var store = CanvasStore.shared
    @State private var page: CanvasPage?
    @State private var problem: String?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let page {
                    Text(page.title ?? "Page").font(.system(size: 18, weight: .semibold))
                    if let url = canvasLink(page.htmlUrl) { WDButton(title: "Open in Canvas", symbol: "safari", id: "canvas-page-open") { wdOpen(url) } }
                    WDCard { CanvasRichText(html: page.body) }
                } else if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(WDStyle.warn) }
                else { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
        .task {
            do { page = try await store.detail(courseId).pageBody(CanvasPage(url: pageURL)) }
            catch { if let c = error as? CanvasError { store.handle(c); problem = c.errorDescription } }
        }
    }
}

struct CanvasSyllabusView: View {
    let courseId: Int
    @State private var store = CanvasStore.shared
    private var data: CanvasCourseData { store.detail(courseId) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                CanvasLoadingNote(phase: data.phase(.syllabus), empty: "", isEmpty: false)
                if data.phase(.syllabus) == .loaded {
                    if !data.teachers.isEmpty {
                        WDCard { Label(data.teachers.map(\.label).joined(separator: ", "), systemImage: "person.fill").font(.system(size: 12.5)) }
                    }
                    WDCard { CanvasRichText(html: data.syllabus, empty: "This class hasn't posted a syllabus.") }
                }
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
        .task { await data.load(.syllabus) }
    }
}

// MARK: - Quizzes, people, groups

struct CanvasQuizzesView: View {
    let courseId: Int
    @State private var store = CanvasStore.shared
    private var data: CanvasCourseData { store.detail(courseId) }
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                CanvasLoadingNote(phase: data.phase(.quizzes), empty: "No quizzes.", isEmpty: data.quizzes.isEmpty)
                ForEach(data.quizzes.sorted { ($0.dueAt ?? .distantFuture) < ($1.dueAt ?? .distantFuture) }) { quiz in
                    CanvasListCard(action: { if let url = canvasLink(quiz.htmlUrl) { wdOpen(url) } }) {
                        Image(systemName: "questionmark.circle").foregroundStyle(WDStyle.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(quiz.title ?? "Quiz").font(.system(size: 13, weight: .medium)).lineLimit(1)
                            HStack(spacing: 6) {
                                Text(CanvasFormat.due(quiz.dueAt))
                                if let n = quiz.questionCount { Text("· \(n) questions") }
                                if let t = quiz.timeLimit { Text("· \(t) min") }
                                if let p = quiz.pointsPossible { Text("· " + CanvasFormat.points(p)) }
                            }
                            .font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(WDStyle.tertiary)
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
        .task { await data.load(.quizzes) }
    }
}

struct CanvasPeopleView: View {
    let courseId: Int
    @State private var store = CanvasStore.shared
    @State private var query = ""
    private var data: CanvasCourseData { store.detail(courseId) }
    private func role(_ p: CanvasPerson) -> String {
        let types = (p.enrollments ?? []).compactMap(\.type)
        if types.contains("TeacherEnrollment") { return "Teacher" }
        if types.contains("TaEnrollment") { return "TA" }
        return "Student"
    }
    var body: some View {
        let people = data.people.filter { query.isEmpty || $0.label.localizedCaseInsensitiveContains(query) }
            .sorted { (role($0) == "Student" ? 1 : 0, $0.sortableName ?? $0.label) < (role($1) == "Student" ? 1 : 0, $1.sortableName ?? $1.label) }
        VStack(spacing: 8) {
            WDField(prompt: "Find a person", text: $query, identifier: "canvas-people-search")
            ScrollView {
                LazyVStack(spacing: 5) {
                    CanvasLoadingNote(phase: data.phase(.people), empty: "No one to show.", isEmpty: data.people.isEmpty)
                    ForEach(people) { person in
                        CanvasListCard {
                            Image(systemName: role(person) == "Student" ? "person" : "person.crop.circle.badge.checkmark").foregroundStyle(WDStyle.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(person.label).font(.system(size: 13, weight: .medium))
                                if let email = person.email ?? person.loginId, email.contains("@") { Text(email).font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary) }
                            }
                            Spacer(minLength: 4)
                            if role(person) != "Student" { WDBadge(text: role(person), tint: WDStyle.accent) }
                        }
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.never)
        }
        .task { await data.load(.people) }
    }
}

struct CanvasGroupsView: View {
    let courseId: Int
    @State private var store = CanvasStore.shared
    private var data: CanvasCourseData { store.detail(courseId) }
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                CanvasLoadingNote(phase: data.phase(.groups), empty: "You're not in any groups for this class.", isEmpty: data.groups.isEmpty)
                ForEach(data.groups) { group in
                    CanvasListCard {
                        Image(systemName: "person.3").foregroundStyle(WDStyle.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.name ?? "Group").font(.system(size: 13, weight: .medium))
                            Text("\(group.membersCount ?? 0) members").font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary)
                        }
                        Spacer(minLength: 4)
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
        .task { await data.load(.groups) }
    }
}

// MARK: - Files

@MainActor
@Observable
final class CanvasDownloads {
    static let shared = CanvasDownloads()
    private(set) var done: [Int: URL] = [:]
    private(set) var busy: Set<Int> = []
    private(set) var failure: String?

    static var folder: URL {
        if let custom = UserDefaults.standard.string(forKey: CanvasStore.Key.downloadFolder), !custom.isEmpty { return URL(fileURLWithPath: custom, isDirectory: true) }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appending(path: "Canvas", directoryHint: .isDirectory)
    }

    /// File names from a teacher are never trusted as paths: only the last component is used, with separators removed.
    static func safeName(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return cleaned.isEmpty ? "file" : String(cleaned.prefix(120))
    }

    func fetch(_ file: CanvasFile, course: String) async -> URL? {
        if let url = done[file.id.value], FileManager.default.fileExists(atPath: url.path) { return url }
        guard let link = canvasLink(file.url) else { failure = "Canvas gave no download link for this file."; return nil }
        busy.insert(file.id.value)
        defer { busy.remove(file.id.value) }
        let destination = Self.folder.appending(path: Self.safeName(course), directoryHint: .isDirectory).appending(path: Self.safeName(file.name))
        do {
            try await CanvasClient.shared.download(link, to: destination)
            done[file.id.value] = destination
            failure = nil
            return destination
        } catch {
            failure = (error as? CanvasError)?.errorDescription ?? error.localizedDescription
            return nil
        }
    }
}

struct CanvasFileRow: View {
    let file: CanvasFile
    let courseName: String
    @State private var downloads = CanvasDownloads.shared

    var body: some View {
        CanvasListCard {
            Image(systemName: symbol).foregroundStyle(WDStyle.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text([CanvasFormat.size(file.size), file.updatedAt?.formatted(date: .abbreviated, time: .omitted)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary)
            }
            Spacer(minLength: 4)
            if downloads.busy.contains(file.id.value) { ProgressView().controlSize(.small) }
            else if file.lockedForUser == true { Image(systemName: "lock").foregroundStyle(WDStyle.tertiary) }
            else {
                WDIconButton(symbol: "arrow.down.circle", label: "Download and Open") { Task { if let url = await downloads.fetch(file, course: courseName) { NSWorkspace.shared.open(url) } } }
                WDIconButton(symbol: "eye", label: "Quick Look") { Task { if let url = await downloads.fetch(file, course: courseName) { quickLook(url) } } }
                WDIconButton(symbol: "tray.and.arrow.down", label: "Add to Shelf") { Task { if let url = await downloads.fetch(file, course: courseName) { ShelfModel.shared.add([url]) } } }
                if let url = downloads.done[file.id.value] {
                    WDIconButton(symbol: "folder", label: "Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            }
        }
    }

    private var symbol: String {
        let type = file.contentType ?? ""
        if type.contains("pdf") { return "doc.richtext" }
        if type.hasPrefix("image/") { return "photo" }
        if type.hasPrefix("video/") { return "film" }
        if type.hasPrefix("audio/") { return "waveform" }
        if type.contains("zip") { return "doc.zipper" }
        return "doc"
    }

    private func quickLook(_ url: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
        process.arguments = ["-p", url.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }
}

struct CanvasFilesView: View {
    let courseId: Int
    @State private var store = CanvasStore.shared
    @State private var downloads = CanvasDownloads.shared
    @State private var query = ""
    private var data: CanvasCourseData { store.detail(courseId) }

    var body: some View {
        let files = data.files.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                WDField(prompt: "Search files", text: $query, identifier: "canvas-files-search")
                WDButton(title: "Open Downloads Folder", symbol: "folder", id: "canvas-open-downloads") {
                    try? FileManager.default.createDirectory(at: CanvasDownloads.folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(CanvasDownloads.folder)
                }
            }
            if let failure = downloads.failure { Label(failure, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(WDStyle.warn) }
            ScrollView {
                LazyVStack(spacing: 6) {
                    CanvasLoadingNote(phase: data.phase(.files), empty: "No files.", isEmpty: data.files.isEmpty)
                    ForEach(files) { CanvasFileRow(file: $0, courseName: store.shortName(courseId)) }
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.never)
        }
        .task { await data.load(.files) }
    }
}

// MARK: - Inbox

struct CanvasInboxView: View {
    @State private var store = CanvasStore.shared
    @Environment(CanvasNav.self) private var nav
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                if store.conversations.isEmpty { WDEmpty(symbol: "tray", title: "Inbox is empty", message: "Canvas messages from teachers and classmates appear here.").frame(height: 220) }
                ForEach(store.conversations) { message in
                    CanvasListCard(action: { nav.go(.conversation(message.id.value)) }) {
                        Circle().fill(message.isUnread ? WDStyle.accent : .clear).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(message.subject?.isEmpty == false ? message.subject! : "(no subject)").font(.system(size: 13, weight: message.isUnread ? .semibold : .medium)).lineLimit(1)
                            Text((message.lastMessage ?? "").replacingOccurrences(of: "\n", with: " ")).font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary).lineLimit(1)
                            HStack(spacing: 5) {
                                Text((message.participants ?? []).prefix(3).map(\.label).joined(separator: ", "))
                                if let at = message.lastMessageAt { Text("· " + at.formatted(.relative(presentation: .named))) }
                            }
                            .font(.system(size: 11)).foregroundStyle(WDStyle.tertiary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(WDStyle.tertiary)
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
    }
}

struct CanvasConversationView: View {
    let conversationId: Int
    @State private var store = CanvasStore.shared
    @State private var conversation: CanvasConversation?
    @State private var problem: String?
    @State private var reply = ""
    @State private var status: String?
    @Environment(\.wdWindowed) private var windowed
    @Environment(LauncherNavigation.self) private var navigation

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let conversation {
                    Text(conversation.subject?.isEmpty == false ? conversation.subject! : "(no subject)").font(.system(size: 18, weight: .semibold))
                    Text((conversation.participants ?? []).map(\.label).joined(separator: ", ")).font(.system(size: 12)).foregroundStyle(WDStyle.secondary)
                    let names = Dictionary((conversation.participants ?? []).compactMap { p in p.id.map { ($0, p.label) } }, uniquingKeysWith: { a, _ in a })
                    ForEach((conversation.messages ?? []).sorted { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) }) { message in
                        WDCard {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(message.authorId.flatMap { names[$0] } ?? "Someone").font(.system(size: 12, weight: .semibold))
                                    Spacer()
                                    if let at = message.createdAt { Text(at.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 11)).foregroundStyle(WDStyle.tertiary) }
                                }
                                Text(message.body ?? "").font(.system(size: 12.5)).textSelection(.enabled)
                            }
                        }
                    }
                    if CanvasWrites.enabled(CanvasStore.Key.writeReply) {
                        TextEditor(text: $reply).font(.system(size: 13)).frame(height: 90).padding(6)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityIdentifier("canvas-reply-text")
                        HStack {
                            WDButton(title: "Send Reply", symbol: "paperplane", prominent: true, id: "canvas-reply-send") {
                                let text = reply.wdTrimmed
                                guard !text.isEmpty else { return }
                                wdConfirm(navigation, windowed: windowed, title: "Send this reply?", message: "“\(text.prefix(120))” goes to everyone in this conversation.", confirmTitle: "Send") {
                                    Task {
                                        status = await CanvasWrites.reply(conversation: conversationId, body: text) ?? "Sent."
                                        if status == "Sent." { reply = ""; await load() }
                                    }
                                }
                            }
                            if let status { Text(status).font(.system(size: 12)).foregroundStyle(WDStyle.secondary) }
                        }
                    } else {
                        Text("Replying from Fluence is off. Turn it on in Settings → Canvas, or reply in Canvas.").font(.system(size: 11.5)).foregroundStyle(WDStyle.tertiary)
                    }
                } else if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(WDStyle.warn) }
                else { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
        .task { await load() }
    }

    private func load() async {
        do {
            // auto_mark_as_read=false: looking at a message in Fluence doesn't change its read state in Canvas.
            conversation = try await CanvasClient.shared.get(CanvasConversation.self, "/api/v1/conversations/\(conversationId)", [.init(name: "auto_mark_as_read", value: "false")])
        } catch {
            if let c = error as? CanvasError { store.handle(c); problem = c.errorDescription }
        }
    }
}

// MARK: - Calendar

struct CanvasCalendarView: View {
    @State private var store = CanvasStore.shared
    @State private var selected: Date?
    @State private var syncStatus: String?
    @Environment(CanvasNav.self) private var nav

    private struct Entry: Identifiable {
        var id: String
        var date: Date
        var title: String
        var subtitle: String
        var courseId: Int?
        var assignment: CanvasStore.DueItem?
        var link: String?
    }

    private var entries: [Entry] {
        var list: [Entry] = []
        var seen = Set<Int>()
        for item in store.dueSoon(within: 60, includeSubmitted: true) {
            seen.insert(item.id)
            list.append(Entry(id: "a\(item.id)", date: item.due, title: item.assignment.title, subtitle: store.shortName(item.courseId) + " · due " + item.due.formatted(date: .omitted, time: .shortened), courseId: item.courseId, assignment: item, link: item.assignment.htmlUrl))
        }
        for e in store.events {
            guard let start = e.startAt, start > Date().addingTimeInterval(-86_400) else { continue }
            list.append(Entry(id: "e\(e.id.value)", date: start, title: e.title ?? "Event", subtitle: store.shortName(e.courseID) + (e.allDay == true ? "" : " · " + start.formatted(date: .omitted, time: .shortened)) + (e.locationName.map { " · " + $0 } ?? ""), courseId: e.courseID, assignment: nil, link: e.htmlUrl))
        }
        for p in store.planner where p.plannableType == "planner_note" || p.plannableType == "calendar_event" {
            guard let date = p.plannableDate ?? p.plannable?.todoDate, date > Date().addingTimeInterval(-86_400) else { continue }
            list.append(Entry(id: "p\(p.id)", date: date, title: p.title, subtitle: p.contextName ?? "Planner", courseId: p.courseId?.value, assignment: nil, link: p.htmlUrl))
        }
        return list.sorted { $0.date < $1.date }
    }

    var body: some View {
        let all = entries
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: Date())
        let days = (0..<28).map { calendar.date(byAdding: .day, value: $0, to: start)! }
        let shown = selected.map { day in all.filter { calendar.isDate($0.date, inSameDayAs: day) } } ?? all
        VStack(spacing: 8) {
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    ForEach(days, id: \.self) { day in
                        let count = all.filter { calendar.isDate($0.date, inSameDayAs: day) }.count
                        let isSelected = selected.map { calendar.isDate($0, inSameDayAs: day) } ?? false
                        Button { selected = isSelected ? nil : day } label: {
                            VStack(spacing: 2) {
                                Text(day.formatted(.dateTime.weekday(.abbreviated))).font(.system(size: 10)).foregroundStyle(isSelected ? .white : WDStyle.secondary)
                                Text(day.formatted(.dateTime.day())).font(.system(size: 14, weight: .semibold)).foregroundStyle(isSelected ? .white : .primary)
                                Circle().fill(count == 0 ? .clear : (isSelected ? Color.white : WDStyle.accent)).frame(width: 5, height: 5)
                            }
                            .frame(width: 42, height: 54)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(isSelected ? WDStyle.accent : (calendar.isDateInToday(day) ? WDStyle.accent.opacity(0.14) : Color.primary.opacity(0.05))))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("canvas-day-\(calendar.component(.day, from: day))")
                    }
                }
            }
            .scrollIndicators(.never)
            HStack(spacing: 8) {
                WDButton(title: "Sync to Calendar app", symbol: "calendar.badge.plus", id: "canvas-sync-calendar") {
                    Task { syncStatus = await CanvasCalendarSync.shared.syncNow(store: store) }
                }
                if let syncStatus { Text(syncStatus).font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary).lineLimit(2) }
                Spacer(minLength: 0)
            }
            ScrollView {
                LazyVStack(spacing: 6) {
                    if shown.isEmpty { WDEmpty(symbol: "calendar", title: "Nothing scheduled", message: "Due dates and events from your classes appear here.").frame(height: 200) }
                    ForEach(shown) { entry in
                        CanvasListCard(action: {
                            if let item = entry.assignment { nav.go(.assignment(item.courseId, item.id)) }
                            else if let url = canvasLink(entry.link) { wdOpen(url) }
                        }) {
                            VStack(alignment: .center, spacing: 0) {
                                Text(entry.date.formatted(.dateTime.month(.abbreviated))).font(.system(size: 9, weight: .bold)).foregroundStyle(WDStyle.accent)
                                Text(entry.date.formatted(.dateTime.day())).font(.system(size: 16, weight: .semibold))
                            }
                            .frame(width: 34)
                            if let course = entry.courseId { CanvasCourseDot(courseId: course) }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                Text(entry.subtitle).font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                        }
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.never)
        }
    }
}

// MARK: - Search

struct CanvasSearchView: View {
    @State private var store = CanvasStore.shared
    @Environment(CanvasNav.self) private var nav
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var nav = nav
        let hits = store.search(nav.query)
        VStack(spacing: 8) {
            WDField(prompt: "Search classes, assignments, announcements, messages", text: $nav.query, identifier: "canvas-search-field")
                .focused($focused)
            ScrollView {
                LazyVStack(spacing: 6) {
                    if nav.query.count >= 2 && hits.isEmpty { Text("No matches in your saved Canvas data.").font(.callout).foregroundStyle(WDStyle.secondary).padding(.top, 30) }
                    if nav.query.count < 2 { Text("Searches everything Fluence has saved from Canvas, instantly and offline.").font(.callout).foregroundStyle(WDStyle.secondary).padding(.top, 30) }
                    ForEach(hits) { hit in
                        CanvasListCard(action: { open(hit) }) {
                            Image(systemName: icon(hit.kind)).foregroundStyle(WDStyle.secondary).frame(width: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(hit.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                Text(hit.subtitle).font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                        }
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.never)
        }
        .onAppear { focused = true }
    }

    private func icon(_ kind: CanvasStore.Hit.Kind) -> String {
        switch kind { case .course: "books.vertical"; case .assignment: "doc.text"; case .announcement: "megaphone"; case .message: "envelope"; case .event: "calendar" }
    }

    private func open(_ hit: CanvasStore.Hit) {
        switch hit.kind {
        case .course: if let id = hit.courseId { nav.go(.course(id, .home)) }
        case .assignment: if let course = hit.courseId, let id = Int(hit.id.dropFirst()) { nav.go(.assignment(course, id)) }
        case .announcement: if let id = Int(hit.id.dropFirst()) { nav.go(.announcement(id)) }
        case .message: if let id = Int(hit.id.dropFirst()) { nav.go(.conversation(id)) }
        case .event: if let url = canvasLink(hit.link) { wdOpen(url) }
        }
    }
}
