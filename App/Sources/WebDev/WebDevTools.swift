import SwiftUI

/// One tile on the Web Dev Toolkit's front page, and the tool it opens.
struct WDToolInfo: Identifiable {
    let id: String
    let title: String
    let blurb: String
    let symbol: String
    let tint: Color
}

enum WDCatalog {
    static let tools: [WDToolInfo] = [
        WDToolInfo(id: "wd-snippets", title: "Snippet Generator", blurb: "Ask in plain words, get standards-checked HTML, CSS and JS", symbol: "sparkles", tint: .purple),
        WDToolInfo(id: "wd-ref", title: "Web Reference", blurb: "Search HTML, CSS and JS with Baseline support and modern replacements", symbol: "text.book.closed", tint: .mint),
        WDToolInfo(id: "wd-codeaudit", title: "Code Audit", blurb: "Audit your HTML, CSS and JS; fix each finding in place", symbol: "text.magnifyingglass", tint: .red),
        WDToolInfo(id: "wd-git", title: "Git", blurb: "Status, diff, commit & push, PR link, weekly summary", symbol: "arrow.triangle.branch", tint: .orange),
        WDToolInfo(id: "wd-runner", title: "Project Runner", blurb: "Start Vite dev servers, live logs, packages and .env check", symbol: "play.rectangle", tint: .green),
        WDToolInfo(id: "wd-css", title: "CSS Tools", blurb: "Live playground, easing editor, colors, contrast, palettes, flex & grid builder", symbol: "paintbrush.pointed", tint: .pink),
        WDToolInfo(id: "wd-html", title: "HTML Scratchpad", blurb: "Live preview, accessibility checker, boilerplate for forms and pages", symbol: "chevron.left.slash.chevron.right", tint: .orange),
        WDToolInfo(id: "wd-js", title: "JavaScript Lab", blurb: "Sandboxed console with DOM preview, regex tester, JSON formatter", symbol: "terminal", tint: .yellow),
        WDToolInfo(id: "wd-demos", title: "JS Examples", blurb: "Runnable vanilla JavaScript demos by category and difficulty: practical, games, DOM, async, animation", symbol: "curlybraces.square", tint: .yellow),
        WDToolInfo(id: "wd-api", title: "API Tester", blurb: "Saved requests, JSON viewer, fetch() snippet generator", symbol: "paperplane", tint: .blue),
        WDToolInfo(id: "wd-mock", title: "Mock API", blurb: "A local fake backend with full CRUD for building fetch code", symbol: "server.rack", tint: .brown),
        WDToolInfo(id: "wd-forms", title: "Form Tester", blurb: "Try good and bad input against your form's validation", symbol: "checklist.checked", tint: .teal),
        WDToolInfo(id: "wd-audit", title: "Page Audit", blurb: "Accessibility, performance and SEO checks on a live page", symbol: "stethoscope", tint: .red),
        WDToolInfo(id: "wd-responsive", title: "Responsive Preview", blurb: "See your page at phone, tablet and desktop sizes together", symbol: "iphone.and.ipad", tint: .cyan),
        WDToolInfo(id: "wd-images", title: "Image Prep", blurb: "Resize, compress, convert to AVIF/WebP, make favicons", symbol: "photo.on.rectangle.angled", tint: .indigo),
        WDToolInfo(id: "wd-svg", title: "SVG Tools", blurb: "Optimize SVGs, preview at icon sizes, get CSS data URIs", symbol: "scribble.variable", tint: .orange),
        WDToolInfo(id: "wd-text", title: "Text & Data Helpers", blurb: "Lorem ipsum, placeholder images, fake data, Markdown to HTML", symbol: "text.quote", tint: .gray),
        WDToolInfo(id: "wd-checklist", title: "Course Checklist", blurb: "A weekly to-do list for assignments and team work", symbol: "checklist", tint: .green),
    ]
}

extension LauncherTool {
    @MainActor static let webDevToolkit = LauncherTool(
        id: "web-dev-toolkit", title: "Web Dev Toolkit",
        summary: "Code generation, web reference, Git, dev servers, CSS, HTML, JavaScript, API and form testing, audits, images and more in one place",
        symbol: "chevron.left.forwardslash.chevron.right", tint: .teal,
        keywords: ["web", "web dev", "toolkit", "frontend", "wdd", "wdd330", "html", "css", "javascript", "dev"],
        screen: { dismiss in AnyView(WDHubScreen(dismiss: dismiss)) },
        options: { AnyView(WDHubOptions()) }
    )

    @MainActor static let wdGit = LauncherTool(
        id: "wd-git", title: "Git", summary: "Every repo at a glance, commit graph, stage and commit, stash, branches, diffs and a weekly summary",
        symbol: "arrow.triangle.branch", tint: .orange,
        keywords: ["git", "git panel", "git dashboard", "commit", "push", "pull request", "pr", "github", "diff", "branch", "repo", "repos", "stash", "graph", "history", "what changed"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDGitScreen(dismiss: dismiss)) },
        jarvis: [.gitPanel]
    )

    @MainActor static let wdRunner = LauncherTool(
        id: "wd-runner", title: "Project Runner", summary: "Start and stop Vite and npm dev servers, read their logs, check packages and .env files",
        symbol: "play.rectangle", tint: .green,
        keywords: ["runner", "vite", "npm", "dev server", "localhost", "run project", "start server", "install", "build", "port", "env", "outdated"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDRunnerScreen(dismiss: dismiss)) }
    )

    @MainActor static let wdCSS = LauncherTool(
        id: "wd-css", title: "CSS Tools", summary: "Live CSS playground with nesting and animations, easing editor, color picker, contrast checker, palettes and a flexbox/grid builder",
        symbol: "paintbrush.pointed", tint: .pink,
        keywords: ["css", "playground", "easing", "cubic-bezier", "animation", "keyframes", "transition", "contrast", "wcag", "palette", "color", "flexbox", "flex", "grid", "layout", "variables", "nesting"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDCSSScreen(dismiss: dismiss)) }
    )

    @MainActor static let wdAPI = LauncherTool(
        id: "wd-api", title: "API Tester", summary: "Send saved requests, explore JSON responses and copy ready-made fetch() code",
        symbol: "paperplane", tint: .blue,
        keywords: ["api", "fetch", "request", "http", "rest", "json", "curl", "postman", "endpoint", "headers", "get", "post", "bearer"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDAPIScreen(dismiss: dismiss)) }
    )

    @MainActor static let wdHTML = LauncherTool(
        id: "wd-html", title: "HTML Scratchpad", summary: "Write HTML with a live preview, check accessibility and semantics, and insert form and page boilerplate",
        symbol: "chevron.left.slash.chevron.right", tint: .orange,
        keywords: ["html", "scratchpad", "accessibility", "a11y", "semantics", "alt text", "heading", "label", "boilerplate", "template", "form", "skeleton", "dialog", "lint"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDHTMLScreen(dismiss: dismiss)) }
    )

    @MainActor static let wdJS = LauncherTool(
        id: "wd-js", title: "JavaScript Lab", summary: "Run JavaScript in a sandbox with a live DOM and console, test regular expressions and format JSON",
        symbol: "terminal", tint: .yellow,
        keywords: ["javascript", "js", "console", "scratchpad", "sandbox", "repl", "dom", "run code", "playground"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDJSLabScreen(dismiss: dismiss)) }
    )

    @MainActor static let wdRef = LauncherTool(
        id: "wd-ref", title: "Web Reference", summary: "Find the modern way to do something in HTML, CSS and JavaScript, with Baseline browser support and copyable examples",
        symbol: "text.book.closed", tint: .mint,
        keywords: ["reference", "mdn", "docs", "baseline", "browser support", "caniuse", "modern css", "deprecated", "how do i", "syntax", "html reference", "css reference", "javascript reference", "web reference", "search web"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDRefScreen(dismiss: dismiss)) },
        jarvis: [.webReference]
    )

    @MainActor static let wdSnippets = LauncherTool(
        id: "wd-snippets", title: "Snippet Generator", summary: "Describe a component in plain words and get modern, accessible HTML, CSS and JavaScript that has been checked against web standards",
        symbol: "sparkles", tint: .purple,
        keywords: ["snippet", "generate code", "code generator", "ai code", "component", "write code", "claude code", "html css js", "prompt", "boilerplate", "scaffold"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDSnippetScreen(dismiss: dismiss)) },
        jarvis: [.codeSnippet]
    )

    @MainActor static let wdAudit = LauncherTool(
        id: "wd-audit", title: "Page Audit", summary: "Check a live page (like your Vite dev server) for accessibility problems, performance issues and missing metadata",
        symbol: "stethoscope", tint: .red,
        keywords: ["audit", "accessibility", "a11y", "wcag", "contrast", "lighthouse", "performance", "page speed", "seo", "core web vitals", "lcp", "cls", "tab order", "screen reader", "check page"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDAuditScreen(dismiss: dismiss)) },
        jarvis: [.pageAudit, .pageAuditFix]
    )

    @MainActor static let wdResponsive = LauncherTool(
        id: "wd-responsive", title: "Responsive Preview", summary: "Show your running site at several device sizes side by side, with dark mode, rotation and the breakpoints from your CSS",
        symbol: "iphone.and.ipad", tint: .cyan,
        keywords: ["responsive", "mobile", "phone", "tablet", "breakpoints", "device", "viewport", "media queries", "screen sizes", "resize", "dark mode preview"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDResponsiveScreen(dismiss: dismiss)) },
        jarvis: [.responsivePreview]
    )

    @MainActor static let wdImages = LauncherTool(
        id: "wd-images", title: "Image Prep", summary: "Resize, compress and convert images to AVIF, WebP or JPEG, get responsive srcset markup, and make favicons and app icons",
        symbol: "photo.on.rectangle.angled", tint: .indigo,
        keywords: ["image", "images", "compress", "optimize", "resize", "webp", "avif", "jpeg", "png", "srcset", "picture", "favicon", "icon", "apple touch icon", "assets", "photos"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDImageScreen(dismiss: dismiss)) },
        jarvis: [.imagePrep]
    )

    @MainActor static let wdForms = LauncherTool(
        id: "wd-forms", title: "Form Tester", summary: "Load a page with a form and test its validation with valid and invalid input, including the messages your own JavaScript shows",
        symbol: "checklist.checked", tint: .teal,
        keywords: ["form", "validation", "validate", "required", "pattern", "email", "constraint", "input test", "form test", "error messages", "signup form", "login form"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDFormScreen(dismiss: dismiss)) }
    )

    @MainActor static let wdMock = LauncherTool(
        id: "wd-mock", title: "Mock API", summary: "Run a local fake API on this Mac with collections (full CRUD), custom routes, delays and simulated errors, so you can build fetch code before a real backend exists",
        symbol: "server.rack", tint: .brown,
        keywords: ["mock", "api", "fake api", "json server", "backend", "rest", "crud", "endpoint", "stub", "fake data", "local server", "cors"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDMockScreen(dismiss: dismiss)) },
        jarvis: [.mockAPI]
    )

    @MainActor static let wdSVG = LauncherTool(
        id: "wd-svg", title: "SVG Tools", summary: "Optimize and sanitize SVG icons, preview them at icon sizes on light, dark and checker backgrounds, and copy them as inline SVG, data URIs or CSS masks",
        symbol: "scribble.variable", tint: .orange,
        keywords: ["svg", "icon", "vector", "optimize svg", "svgo", "data uri", "currentcolor", "mask", "sprite", "inline svg", "illustration"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDSVGScreen(dismiss: dismiss)) }
    )

    @MainActor static let wdText = LauncherTool(
        id: "wd-text", title: "Text & Data Helpers", summary: "Generate lorem ipsum, placeholder images and fake JSON/CSV data, and turn Markdown into clean HTML",
        symbol: "text.quote", tint: .gray,
        keywords: ["lorem", "lorem ipsum", "placeholder", "placeholder image", "fake data", "dummy data", "sample data", "markdown", "markdown to html", "readme", "faker", "mock data", "test data"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDTextScreen(dismiss: dismiss)) }
    )

    @MainActor static let wdChecklist = LauncherTool(
        id: "wd-checklist", title: "Course Checklist", summary: "Track each week's assignments, learning activities and team work with progress bars and a Markdown export for Trello or a standup",
        symbol: "checklist", tint: .green,
        keywords: ["checklist", "assignments", "homework", "todo", "to-do", "weekly", "course", "wdd", "wdd330", "tasks", "trello", "progress", "school"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDChecklistScreen(dismiss: dismiss)) }
    )

    @MainActor static let wdCodeAudit = LauncherTool(
        id: "wd-codeaudit", title: "Code Audit", summary: "Audit pasted code or a project folder for deprecated patterns, accessibility, CSS and JS problems, then fix each finding in place with AI, only that spot",
        symbol: "text.magnifyingglass", tint: .red,
        keywords: ["audit", "code audit", "lint", "review code", "check code", "fix code", "deprecated", "unused css", "duplicate css", "code review", "audit code"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDCodeAuditScreen(dismiss: dismiss)) },
        jarvis: [.codeAudit, .codeAuditFix]
    )

    @MainActor static let wdPerf = LauncherTool(
        id: "wd-perf", title: "Performance Check", summary: "Measure load speed, page weight, images and scripts on a live page",
        symbol: "gauge.with.dots.needle.67percent", tint: .red,
        keywords: ["performance", "speed", "page weight", "lighthouse", "lcp", "cls", "fcp", "slow", "bundle size", "optimize"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDAuditScreen(dismiss: dismiss, initialTab: .perf)) }
    )

    @MainActor static let wdRegex = LauncherTool(
        id: "wd-regex", title: "Regex Tester", summary: "Try JavaScript regular expressions with live highlighting, groups and replace",
        symbol: "textformat.abc.dottedunderline", tint: .yellow,
        keywords: ["regex", "regexp", "regular expression", "pattern", "match", "replace", "test regex"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDJSLabScreen(dismiss: dismiss, initialTab: .regex)) }
    )

    @MainActor static let wdJSON = LauncherTool(
        id: "wd-json", title: "JSON Formatter", summary: "Format, validate, minify and explore JSON, with the exact line of any error",
        symbol: "curlybraces", tint: .yellow,
        keywords: ["json", "format json", "validate json", "pretty print", "minify", "json lint", "json viewer"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDJSLabScreen(dismiss: dismiss, initialTab: .json)) }
    )
}

struct WDHubScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation

    var body: some View {
        WDPage(title: "Web Dev Toolkit", subtitle: "Tools for HTML, CSS, JavaScript and the course workflow") {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10)], spacing: 10) {
                    ForEach(WDCatalog.tools) { tool in
                        Button { navigation.path.append(.tool(tool.id)) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: tool.symbol).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                                    .frame(width: 38, height: 38)
                                    .background(tool.tint.gradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(tool.title).font(.system(size: 13.5, weight: .semibold))
                                    Text(tool.blurb).font(.system(size: 11)).foregroundStyle(WDStyle.secondary).lineLimit(2).multilineTextAlignment(.leading)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                            .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tool.title)
                        .accessibilityIdentifier("wd-tile-" + tool.id)
                    }
                }
                .padding(2)
            }
            .scrollIndicators(.never)
        }
    }
}

/// The toolkit's page in Settings: where your course folders are.
struct WDHubOptions: View {
    @State private var workspace = WDWorkspace.shared

    var body: some View {
        Section {
            if workspace.folders.isEmpty {
                Text("No folders yet. Git and Project Runner ask for one the first time you open them.").foregroundStyle(.secondary)
            }
            ForEach(workspace.folders, id: \.self) { path in
                HStack {
                    Image(systemName: "folder")
                    Text((path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Remove") { workspace.remove(path) }.buttonStyle(.borderless)
                }
            }
            Button("Add Folder…") { workspace.chooseFolder() }
        } header: { Text("Course folders") } footer: {
            Text("Git and Project Runner look for repositories and npm projects up to two levels inside these folders. Nothing is changed unless you press a button.")
        }
        Section("Tools") {
            Label("Each tool is also a launcher command: type snippet, reference, git, runner, css, html, console, regex, json, examples, api, mock, form, audit, responsive, image, svg, lorem or checklist.", systemImage: "magnifyingglass")
        }
    }
}
