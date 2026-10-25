import AppKit
import SwiftUI

enum WDRunnerTab: String { case log, packages, env }

struct WDRunnerScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation
    @State private var model = WDRunnerModel.shared
    @State private var workspace = WDWorkspace.shared
    @State private var tab: WDRunnerTab = .log

    var body: some View {
        WDPage(title: "Project Runner", subtitle: subtitle) {
            HStack(spacing: 6) {
                WDIconButton(symbol: "folder.badge.plus", label: "Add Folder") { workspace.chooseFolder { Task { await model.reload() } } }
                WDIconButton(symbol: "arrow.clockwise", label: "Rescan") { Task { await model.reload() } }
            }
        } content: {
            if model.projects.isEmpty {
                if !model.scanned { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if workspace.folders.isEmpty {
                    WDEmpty(symbol: "play.rectangle", title: "Choose your course folder",
                            message: "Project Runner finds npm and Vite projects (folders with a package.json) inside it.",
                            action: ("Choose Folder…", { workspace.chooseFolder { Task { await model.reload() } } }))
                } else {
                    WDEmpty(symbol: "shippingbox", title: "No npm projects found",
                            message: "None of your folders has a package.json within two levels. Run npm create vite@latest in a project folder, or add another folder.",
                            action: ("Add Another Folder…", { workspace.chooseFolder { Task { await model.reload() } } }))
                }
            } else {
                HStack(alignment: .top, spacing: 10) {
                    projectList.frame(width: 170)
                    detail
                }
            }
        }
        .task {
            await model.reload()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                await model.scanPorts()
            }
        }
        .onChange(of: tab) { _, t in
            Task {
                if t == .env { await model.loadEnv() }
                if t == .packages, model.packages == nil { await model.loadOutdated() }
            }
        }
        .onChange(of: model.selectedID) { _, _ in
            Task {
                if tab == .env { await model.loadEnv() }
                if tab == .packages { await model.loadOutdated() }
            }
        }
    }

    private var subtitle: String {
        if let p = model.selected { return p.name + (p.isVite ? " · Vite" : "") }
        return wdPlural(model.projects.count, "project")
    }

    // MARK: List

    private var projectList: some View {
        ScrollView {
            VStack(spacing: 3) {
                ForEach(model.projects) { project in
                    let run = model.runs[project.id]
                    let external = model.externalServer(for: project)
                    Button { model.selectedID = project.id } label: {
                        HStack(spacing: 7) {
                            Circle().fill(statusColor(run, external)).frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(project.folderName).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                                Text(statusText(project, run, external)).font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 9).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(model.selectedID == project.id ? WDStyle.accent.opacity(0.2) : Color.clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(project.folderName)
                    .accessibilityAddTraits(model.selectedID == project.id ? .isSelected : [])
                    .accessibilityIdentifier("runner-project-" + project.folderName)
                }
            }
            .padding(2)
        }
        .scrollIndicators(.never)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private func statusColor(_ run: WDProjectRun?, _ external: WDListener?) -> Color {
        switch run?.phase {
        case .running: return WDStyle.good
        case .starting, .installing, .stopping: return WDStyle.warn
        default: return external != nil ? WDStyle.accent : WDStyle.tertiary
        }
    }

    private func statusText(_ project: WDNodeProject, _ run: WDProjectRun?, _ external: WDListener?) -> String {
        if let run, let name = run.taskName { return name + "…" }
        switch run?.phase {
        case .running: return "running :" + String(run?.port ?? 0)
        case .starting: return "starting…"
        case .stopping: return "stopping…"
        default: break
        }
        if let external { return "running in terminal :\(external.port)" }
        return project.isVite ? "Vite" : "npm"
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        if let project = model.selected {
            let run = model.run(for: project.id)
            VStack(spacing: 8) {
                controls(project, run)
                banners(project, run)
                WDSegmented(options: [(WDRunnerTab.log, "Log"), (.packages, "Packages"), (.env, "Environment")], selection: $tab, identifier: "runner-tab")
                    .frame(maxWidth: .infinity, alignment: .leading)
                switch tab {
                case .log: WDLogView(run: run)
                case .packages: packagesView(project)
                case .env: envView(project)
                }
            }
        }
    }

    private func controls(_ project: WDNodeProject, _ run: WDProjectRun) -> some View {
        HStack(spacing: 6) {
            if run.serverActive {
                WDButton(title: run.phase == .stopping ? "Stopping…" : "Stop", symbol: "stop.fill", prominent: true, tint: WDStyle.danger, id: "runner-stop") {
                    model.stopServer(project)
                }
                .disabled(run.phase == .stopping)
                WDIconButton(symbol: "arrow.triangle.2.circlepath", label: "Restart") { Task { await model.restart(project) } }
            } else {
                WDButton(title: project.devScript.map { "Start (npm run \($0))" } ?? "No dev script", symbol: "play.fill", prominent: true, id: "runner-start") {
                    Task { await model.startServer(project) }
                }
                .disabled(project.devScript == nil || run.taskName != nil || model.npmMissing)
            }
            if let url = run.url {
                WDButton(title: "localhost:" + String(run.port ?? 0), symbol: "safari", id: "runner-open-browser") { wdOpen(url) }
                WDIconButton(symbol: "doc.on.doc", label: "Copy URL") { wdCopy(url.absoluteString, navigation, message: "URL copied") }
            }
            Spacer(minLength: 4)
            if let task = run.taskName {
                ProgressView().controlSize(.small)
                Text(task + "…").font(.system(size: 11)).foregroundStyle(WDStyle.secondary).lineLimit(1)
                WDIconButton(symbol: "xmark.circle", label: "Cancel Task") { model.cancelTask(project) }
            } else {
                Menu {
                    Button("npm install") { Task { await model.runTask(project, name: "install", args: ["install"]) } }
                    ForEach(project.orderedScripts, id: \.name) { script in
                        Button("npm run \(script.name)") { Task { await model.runScript(project, script.name) } }
                    }
                } label: { Label("Tasks", systemImage: "list.bullet") }
                .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize()
                .accessibilityIdentifier("runner-tasks")
            }
            WDIconButton(symbol: "chevron.left.forwardslash.chevron.right", label: "Open in Editor") { WDOpenWith.editor(project.url) }
            WDIconButton(symbol: "terminal", label: "Open in Terminal") { WDOpenWith.terminal(project.url) }
        }
    }

    @ViewBuilder private func banners(_ project: WDNodeProject, _ run: WDProjectRun) -> some View {
        if model.npmMissing {
            WDBanner(text: "npm isn't installed, or isn't on your PATH. Install Node.js from nodejs.org.", tint: WDStyle.danger)
        }
        if let note = run.note { WDBanner(text: note, tint: WDStyle.warn) }
        if !project.hasNodeModules && !run.busy {
            WDBanner(text: "Dependencies aren't installed yet. Start will run npm install first.", tint: WDStyle.accent)
        }
        if let clash = model.clash, clash.projectID == project.id {
            VStack(alignment: .leading, spacing: 6) {
                let who = clash.listener.map { "\($0.command) (pid \($0.pid))" } ?? "another program"
                let owner = clash.ownerProject.map { ", which is your project “\($0)”" } ?? ""
                Text("Port \(String(clash.port)) is already in use by \(who)\(owner).").font(.system(size: 12, weight: .semibold))
                HStack(spacing: 6) {
                    if !(project.strictPort && !project.isVite) {
                        WDButton(title: "Start on :\(clash.freePort)", symbol: "play.fill", prominent: true, id: "runner-alt-port") {
                            Task { await model.startServer(project, portOverride: clash.freePort) }
                        }
                    }
                    if let l = clash.listener, ["node", "bun", "deno"].contains(l.command.lowercased()) {
                        WDButton(title: "Stop that process", symbol: "stop.circle", tint: WDStyle.danger, id: "runner-kill-clash") { confirmStop(l) }
                    }
                    WDButton(title: "Dismiss") { model.clash = nil }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(WDStyle.warn.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityIdentifier("runner-clash")
        } else if let ext = model.externalServer(for: project), !run.serverActive {
            HStack(spacing: 8) {
                Image(systemName: "bolt.horizontal.circle.fill").foregroundStyle(WDStyle.accent)
                Text("A dev server for this project is already running outside Fluence on port \(ext.port).").font(.system(size: 11.5))
                Spacer(minLength: 4)
                if let url = URL(string: "http://localhost:\(ext.port)") { WDButton(title: "Open", symbol: "safari") { wdOpen(url) } }
                WDButton(title: "Stop", symbol: "stop.circle", tint: WDStyle.danger) { confirmStop(ext) }
            }
            .padding(8)
            .background(WDStyle.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityIdentifier("runner-external")
        }
    }

    private func confirmStop(_ l: WDListener) {
        navigation.confirmation = PendingConfirmation(
            title: "Stop \(l.command) (pid \(l.pid))?",
            message: "This ends the program listening on port \(l.port). Anything unsaved in it is lost.",
            confirmTitle: "Stop It"
        ) { model.stopExternal(l); model.clash = nil }
    }

    // MARK: Packages

    private func packagesView(_ project: WDNodeProject) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                WDLabel("\(project.dependencies.count) dependencies · \(project.devDependencies.count) dev")
                Spacer()
                if let audit = model.audit {
                    if audit.failed { WDBadge(text: "audit unavailable", tint: .secondary) }
                    else if audit.total == 0 { WDBadge(text: "no known vulnerabilities", tint: WDStyle.good) }
                    else { WDBadge(text: "\(audit.total) vulnerabilities (\(audit.critical) critical, \(audit.high) high)", tint: audit.critical + audit.high > 0 ? WDStyle.danger : WDStyle.warn) }
                }
                WDButton(title: model.auditLoading ? "Auditing…" : "Audit", symbol: "checkmark.shield", id: "runner-audit") { Task { await model.loadAudit() } }
                    .disabled(model.auditLoading || !project.hasNodeModules && false)
                WDButton(title: model.packagesLoading ? "Checking…" : "Check for updates", symbol: "arrow.triangle.2.circlepath", id: "runner-outdated") { Task { await model.loadOutdated() } }
                    .disabled(model.packagesLoading)
            }
            if model.packagesLoading {
                ProgressView("Asking the npm registry…").controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let packages = model.packages {
                if packages.isEmpty {
                    WDEmpty(symbol: "checkmark.seal", title: "Everything is up to date", message: "No dependency has a newer version available.")
                } else {
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(packages) { item in
                                HStack(spacing: 8) {
                                    Text(item.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                                    if item.isDev { WDBadge(text: "dev") }
                                    Spacer(minLength: 4)
                                    Text("\(item.current) → \(item.latest)").font(.system(size: 11, design: .monospaced)).foregroundStyle(WDStyle.secondary)
                                    WDBadge(text: item.bump == .major ? "major" : item.bump == .minor ? "minor" : "patch",
                                            tint: item.bump == .major ? WDStyle.danger : item.bump == .minor ? WDStyle.warn : WDStyle.good)
                                    if item.wanted != item.current {
                                        WDButton(title: "Update", id: "runner-update-" + item.name) { Task { await model.updatePackage(item, toLatest: false) } }
                                    }
                                    if item.latest != item.wanted {
                                        WDButton(title: "Latest", tint: item.bump == .major ? WDStyle.warn : nil, id: "runner-latest-" + item.name) { Task { await model.updatePackage(item, toLatest: true) } }
                                    }
                                }
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            Text("“Update” stays within the range in package.json. “Latest” can include breaking changes (major).")
                                .font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary).padding(.top, 4)
                        }
                    }
                    .scrollIndicators(.never)
                }
            } else {
                WDEmpty(symbol: "shippingbox", title: "Check your dependencies", message: "See which packages have newer versions, and audit them for known security problems.")
            }
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: Environment

    private func envView(_ project: WDNodeProject) -> some View {
        Group {
            if let env = model.env {
                if env.files.isEmpty {
                    WDEmpty(symbol: "key", title: "No .env files", message: "This project has no .env file. Vite reads .env, .env.local and .env.development from the project folder; only names starting with VITE_ reach your browser code.")
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Values are never shown in full.").font(.system(size: 11)).foregroundStyle(WDStyle.tertiary)
                            if !env.missingFromReal.isEmpty {
                                WDBanner(text: "Missing from your .env (listed in the example): " + env.missingFromReal.joined(separator: ", "), tint: WDStyle.warn)
                            }
                            if !env.undocumented.isEmpty {
                                WDBanner(text: "Not in the example file, so a teammate won't know to set: " + env.undocumented.joined(separator: ", "), tint: WDStyle.accent)
                            }
                            ForEach(env.files) { file in
                                WDCard {
                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack(spacing: 6) {
                                            Text(file.name).font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                            if file.tracked && !file.isTemplate { WDBadge(text: "committed to git!", tint: WDStyle.danger) }
                                            else if file.isTemplate { WDBadge(text: "template", tint: WDStyle.good) }
                                            else if env.isGitRepo && file.ignored { WDBadge(text: "git-ignored", tint: WDStyle.good) }
                                            else if env.isGitRepo { WDBadge(text: "not ignored", tint: WDStyle.warn) }
                                            Spacer()
                                            Text(wdPlural(file.vars.count, "variable")).font(.system(size: 11)).foregroundStyle(WDStyle.secondary)
                                        }
                                        ForEach(file.vars) { v in
                                            HStack(spacing: 8) {
                                                Text(v.key).font(.system(size: 11.5, weight: .medium, design: .monospaced)).lineLimit(1)
                                                Spacer(minLength: 4)
                                                if v.empty { if !file.isTemplate { WDBadge(text: "empty", tint: WDStyle.warn) } }
                                                else { Text(v.masked).font(.system(size: 11, design: .monospaced)).foregroundStyle(WDStyle.secondary) }
                                                if v.exposedToBrowser && v.looksSecret && !file.isTemplate { WDBadge(text: "visible in browser", tint: WDStyle.danger) }
                                                Button { wdCopy(v.key, navigation, message: "Name copied") } label: { Image(systemName: "doc.on.doc").font(.system(size: 10)) }
                                                    .buttonStyle(.plain).foregroundStyle(WDStyle.tertiary).help("Copy name").accessibilityLabel("Copy \(v.key)")
                                            }
                                        }
                                    }
                                }
                                .accessibilityIdentifier("runner-env-" + file.name)
                            }
                            if env.files.contains(where: { $0.name == ".env" && !$0.ignored && !$0.tracked }) && env.isGitRepo {
                                WDBanner(text: ".env isn't in .gitignore. Add a line “.env” so your keys never get committed.", tint: WDStyle.danger)
                            }
                        }
                    }
                    .scrollIndicators(.never)
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity)
        .task { await model.loadEnv() }
    }
}

struct WDBanner: View {
    let text: String
    var tint: Color
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "info.circle.fill").foregroundStyle(tint)
            Text(text).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

struct WDLogView: View {
    let run: WDProjectRun
    @Environment(LauncherNavigation.self) private var navigation
    @State private var follow = true

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if run.lines.isEmpty {
                            Text("The server's output shows up here.").font(.system(size: 11.5)).foregroundStyle(WDStyle.tertiary).padding(10)
                        }
                        ForEach(run.lines.suffix(1500)) { line in
                            Text(line.text)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(color(line.kind))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(line.id)
                        }
                    }
                    .padding(8)
                    .textSelection(.enabled)
                }
                .onChange(of: run.lines.last?.id) { _, id in
                    if follow, let id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
            HStack(spacing: 4) {
                WDIconButton(symbol: follow ? "arrow.down.to.line.compact" : "arrow.down.to.line", label: follow ? "Stop Following" : "Follow Output") { follow.toggle() }
                WDIconButton(symbol: "doc.on.doc", label: "Copy Log") { wdCopy(run.lines.map(\.text).joined(separator: "\n"), navigation, message: "Log copied") }
                WDIconButton(symbol: "trash", label: "Clear Log") { run.clear() }
            }
            .padding(6)
        }
        .frame(maxHeight: .infinity)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
        .accessibilityIdentifier("runner-log")
    }

    private func color(_ kind: WDLogLine.Kind) -> Color {
        switch kind {
        case .error: WDStyle.danger
        case .warn: WDStyle.warn
        case .system: WDStyle.accent
        case .highlight: WDStyle.good
        case .output: .primary
        }
    }
}

enum WDOpenWith {
    /// The first editor that is installed.
    static func editor(_ folder: URL) {
        let candidates = ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed", "com.sublimetext.4", "com.apple.dt.Xcode"]
        for id in candidates {
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
                return
            }
        }
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    static func terminal(_ folder: URL) {
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
            NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
