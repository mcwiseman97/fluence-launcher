import SwiftUI

enum WDReqTab: String { case headers, body, auth }
enum WDRespTab: String { case body, tree, headers, code }
enum WDCodeKind: String { case asyncFetch, thenFetch, curl }

struct WDAPIScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation
    @State private var model = WDAPIModel.shared
    @State private var reqTab: WDReqTab = .headers
    @State private var respTab: WDRespTab = .body
    @State private var codeKind: WDCodeKind = .asyncFetch
    @State private var showVariables = false

    var body: some View {
        @Bindable var model = model
        WDPage(title: "API Tester", subtitle: "Saved requests, JSON viewer and fetch snippets") {
            HStack(spacing: 6) {
                WDButton(title: "Variables", symbol: "curlybraces", id: "api-variables") { showVariables.toggle() }
                    .popover(isPresented: $showVariables, arrowEdge: .bottom) { WDVariablesEditor(model: model) }
            }
        } content: {
            HStack(alignment: .top, spacing: 10) {
                list.frame(width: 168)
                if model.selected != nil { editor } else {
                    WDEmpty(symbol: "paperplane", title: "No request", message: "Create a request to try an API.", action: ("New Request", { model.add() }))
                }
            }
        }
    }

    // MARK: List

    private var list: some View {
        VStack(spacing: 6) {
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(model.requests) { r in
                        Button { model.selectedID = r.id; model.response = nil } label: {
                            HStack(spacing: 6) {
                                Text(r.method).font(.system(size: 9.5, weight: .bold, design: .monospaced)).foregroundStyle(methodColor(r.method)).frame(width: 34, alignment: .leading)
                                Text(r.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(model.selectedID == r.id ? WDStyle.accent.opacity(0.2) : Color.clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(r.name)
                        .accessibilityAddTraits(model.selectedID == r.id ? .isSelected : [])
                        .accessibilityIdentifier("api-req-" + r.name)
                    }
                }
                .padding(2)
            }
            .scrollIndicators(.never)
            HStack(spacing: 6) {
                WDIconButton(symbol: "plus", label: "New Request") { model.add() }
                WDIconButton(symbol: "plus.square.on.square", label: "Duplicate Request") { model.duplicate() }
                WDIconButton(symbol: "trash", label: "Delete Request", tint: WDStyle.danger) { confirmDelete() }
                Spacer()
            }
            .padding(.horizontal, 4).padding(.bottom, 4)
        }
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private func confirmDelete() {
        guard let r = model.selected else { return }
        navigation.confirmation = PendingConfirmation(title: "Delete “\(r.name)”?", message: "The saved request and any keys stored for it are removed.", confirmTitle: "Delete") {
            model.deleteSelected()
        }
    }

    private func methodColor(_ m: String) -> Color {
        switch m { case "GET": WDStyle.good; case "POST": WDStyle.accent; case "DELETE": WDStyle.danger; default: WDStyle.warn }
    }

    // MARK: Editor

    private var requestBinding: Binding<WDAPIRequest> {
        Binding(get: { model.selected ?? WDAPIRequest() }, set: { model.selected = $0 })
    }

    private var editor: some View {
        let req = requestBinding
        return VStack(spacing: 8) {
            HStack(spacing: 6) {
                Menu {
                    ForEach(["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD"], id: \.self) { m in Button(m) { req.wrappedValue.method = m } }
                } label: { Text(req.wrappedValue.method).font(.system(size: 12, weight: .bold, design: .monospaced)).frame(width: 50) }
                .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("api-method").accessibilityValue(req.wrappedValue.method)
                WDField(prompt: "https://api.example.com/items?q={{SEARCH}}", text: req.url, mono: true, identifier: "api-url")
                    .onSubmit { model.send() }
                if model.sending {
                    WDButton(title: "Cancel", symbol: "xmark", tint: WDStyle.danger, id: "api-cancel") { model.cancel() }
                } else {
                    WDButton(title: "Send", symbol: "paperplane.fill", prominent: true, id: "api-send") { model.send() }
                        .keyboardShortcut(.return, modifiers: .command)
                }
            }
            HStack(spacing: 8) {
                WDSegmented(options: [(WDReqTab.headers, "Headers"), (.body, "Body"), (.auth, "Auth")], selection: $reqTab, identifier: "api-reqtab")
                Spacer(minLength: 4)
                WDField(prompt: "Request name", text: req.name, identifier: "api-name").frame(width: 170)
            }
            requestPane(req).frame(height: 84)
            Divider().opacity(0.4)
            responsePane(req.wrappedValue)
        }
    }

    @ViewBuilder private func requestPane(_ req: Binding<WDAPIRequest>) -> some View {
        switch reqTab {
        case .headers:
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(req.headers) { $h in
                        HStack(spacing: 6) {
                            Toggle("", isOn: $h.enabled).labelsHidden().toggleStyle(.checkbox)
                            WDField(prompt: "Header", text: $h.key, mono: true, identifier: "api-hkey").frame(width: 130)
                            if WDAPIModel.sensitiveHeaders.contains(h.key.lowercased()) {
                                SecureField("Value (kept in Keychain)", text: $h.value).textFieldStyle(.plain).font(.system(size: 12.5, design: .monospaced))
                                    .padding(.horizontal, 10).padding(.vertical, 6).background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            } else {
                                WDField(prompt: "Value", text: $h.value, mono: true, identifier: "api-hval")
                            }
                            Button { req.wrappedValue.headers.removeAll { $0.id == h.id } } label: { Image(systemName: "minus.circle").foregroundStyle(WDStyle.tertiary) }
                                .buttonStyle(.plain).accessibilityLabel("Remove header")
                        }
                    }
                    HStack {
                        WDButton(title: "Add header", symbol: "plus", id: "api-add-header") { req.wrappedValue.headers.append(WDKV()) }
                        Menu {
                            Button("Accept: application/json") { req.wrappedValue.headers.append(WDKV(key: "Accept", value: "application/json")) }
                            Button("Content-Type: application/json") { req.wrappedValue.headers.append(WDKV(key: "Content-Type", value: "application/json")) }
                        } label: { Text("Common") }.menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize()
                        Spacer()
                    }
                }
            }
            .scrollIndicators(.never)
        case .body:
            VStack(spacing: 6) {
                HStack {
                    WDSegmented(options: [("none", "None"), ("json", "JSON"), ("form", "Form"), ("text", "Text")], selection: req.bodyKind, identifier: "api-body-kind")
                    if req.wrappedValue.bodyKind == "form" { Text("one key=value per line").font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary) }
                    if ["GET", "HEAD"].contains(req.wrappedValue.method) && req.wrappedValue.bodyKind != "none" {
                        Text("GET requests don't send a body").font(.system(size: 10.5)).foregroundStyle(WDStyle.warn)
                    }
                    Spacer()
                }
                if req.wrappedValue.bodyKind != "none" {
                    WDCodeEditor(text: req.body, language: req.wrappedValue.bodyKind == "json" ? .json : .plain, identifier: "api-body", fontSize: 11.5)
                        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    Spacer()
                }
            }
        case .auth:
            VStack(alignment: .leading, spacing: 6) {
                WDSegmented(options: [("none", "None"), ("bearer", "Bearer"), ("basic", "Basic"), ("apikey", "API key")], selection: req.authKind, identifier: "api-auth-kind")
                switch req.wrappedValue.authKind {
                case "bearer": secret(req, prompt: "Token or {{API_TOKEN}}")
                case "basic":
                    WDField(prompt: "User name", text: req.authName, identifier: "api-auth-user")
                    secret(req, prompt: "Password")
                case "apikey":
                    WDField(prompt: "Header name, e.g. X-API-Key", text: req.authName, mono: true, identifier: "api-auth-header")
                    secret(req, prompt: "Key or {{API_KEY}}")
                default: Text("Secrets you type here are stored in the macOS Keychain, never in the saved file.").font(.system(size: 11)).foregroundStyle(WDStyle.tertiary)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func secret(_ req: Binding<WDAPIRequest>, prompt: String) -> some View {
        SecureField(prompt + " (kept in Keychain)", text: req.authSecret).textFieldStyle(.plain).font(.system(size: 12.5, design: .monospaced))
            .padding(.horizontal, 10).padding(.vertical, 6).background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityIdentifier("api-secret")
    }

    // MARK: Response

    @ViewBuilder private func responsePane(_ req: WDAPIRequest) -> some View {
        if model.sending {
            VStack { ProgressView("Waiting for the server…").controlSize(.small) }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let r = model.response {
            if let error = r.error {
                WDEmpty(symbol: "exclamationmark.triangle", title: "Request failed", message: error)
            } else {
                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        WDBadge(text: "\(r.status) \(r.statusText)", tint: r.status < 300 ? WDStyle.good : r.status < 400 ? WDStyle.accent : r.status < 500 ? WDStyle.warn : WDStyle.danger)
                            .accessibilityIdentifier("api-status")
                        Text(String(format: "%.0f ms", r.seconds * 1000) + " · " + ByteCountFormatter.string(fromByteCount: Int64(r.size), countStyle: .file) + (r.truncated ? " (cut at 5 MB)" : ""))
                            .font(.system(size: 11)).foregroundStyle(WDStyle.secondary)
                        Spacer()
                        WDSegmented(options: [(WDRespTab.body, "Body"), (.tree, "Tree"), (.headers, "Headers"), (.code, "Code")], selection: $respTab, identifier: "api-resptab")
                    }
                    responseBody(r, req)
                }
            }
        } else {
            WDEmpty(symbol: "paperplane", title: "Send a request", message: "Press Send (⌘↩). The response shows up here with a JSON viewer and ready-made fetch code.")
        }
    }

    private func parsedJSON(_ r: WDAPIResponse) -> WDJSONValue? {
        guard let text = r.text?.wdTrimmed, text.hasPrefix("{") || text.hasPrefix("[") || text.hasPrefix("\"") else { return nil }
        if case .success(let v) = WDJSON.parse(text) { return v }
        return nil
    }

    @ViewBuilder private func responseBody(_ r: WDAPIResponse, _ req: WDAPIRequest) -> some View {
        let json = parsedJSON(r)
        switch respTab {
        case .body:
            if !r.isTextual || r.text == nil {
                WDEmpty(symbol: "doc.zipper", title: "Binary response", message: "\(r.contentType.isEmpty ? "Unknown type" : r.contentType), \(ByteCountFormatter.string(fromByteCount: Int64(r.size), countStyle: .file)).")
            } else if let json {
                WDCodeBlock(text: WDJSON.print(json), language: .json)
            } else {
                WDCodeBlock(text: r.text ?? "", language: r.contentType.contains("html") ? .html : .plain)
            }
        case .tree:
            if let json { WDJSONTree(value: json) } else { WDEmpty(symbol: "curlybraces", title: "Not JSON", message: "The tree view works on JSON responses.") }
        case .headers:
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(r.headers.enumerated()), id: \.offset) { _, h in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(h.0).font(.system(size: 11, weight: .semibold, design: .monospaced)).frame(width: 150, alignment: .leading).lineLimit(1)
                            Text(h.1).font(.system(size: 11, design: .monospaced)).foregroundStyle(WDStyle.secondary).textSelection(.enabled)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(8)
            }
            .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        case .code:
            VStack(spacing: 6) {
                WDSegmented(options: [(WDCodeKind.asyncFetch, "fetch · async/await"), (.thenFetch, "fetch · .then"), (.curl, "cURL")], selection: $codeKind, identifier: "api-codekind")
                    .frame(maxWidth: .infinity, alignment: .leading)
                WDCodeBlock(text: snippet(req, json), language: codeKind == .curl ? .plain : .js).accessibilityIdentifier("api-snippet")
            }
        }
    }

    private func snippet(_ req: WDAPIRequest, _ json: WDJSONValue?) -> String {
        switch codeKind {
        case .asyncFetch: WDAPISnippets.fetchAsync(req, response: json)
        case .thenFetch: WDAPISnippets.fetchThen(req, response: json)
        case .curl: WDAPISnippets.curl(req, variables: model.variables)
        }
    }
}

// MARK: - Variables

struct WDVariablesEditor: View {
    @Bindable var model: WDAPIModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Variables").font(.headline)
            Text("Use {{NAME}} in URLs, headers and bodies. Names containing KEY, TOKEN, SECRET or PASSWORD are stored in the Keychain. In code snippets they become import.meta.env.VITE_NAME.")
                .font(.system(size: 11)).foregroundStyle(WDStyle.secondary).frame(width: 340, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(spacing: 4) {
                    ForEach($model.variables) { $v in
                        HStack(spacing: 6) {
                            WDField(prompt: "NAME", text: $v.name, mono: true, identifier: "api-var-name").frame(width: 120)
                            if v.isSecret {
                                SecureField("value", text: $v.value).textFieldStyle(.plain).font(.system(size: 12.5, design: .monospaced))
                                    .padding(.horizontal, 10).padding(.vertical, 6).background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            } else {
                                WDField(prompt: "value", text: $v.value, mono: true, identifier: "api-var-value")
                            }
                            Button { model.variables.removeAll { $0.id == v.id } } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain).accessibilityLabel("Remove variable")
                        }
                    }
                }
            }
            .frame(maxHeight: 180)
            HStack {
                WDButton(title: "Add variable", symbol: "plus", id: "api-add-var") { model.variables.append(WDAPIVariable()) }
                Spacer()
            }
        }
        .padding(14)
        .frame(width: 360)
        .onDisappear { model.persist() }
    }
}

// MARK: - JSON tree

struct WDJSONTree: View {
    let value: WDJSONValue
    @State private var expanded: Set<String> = [""]
    @Environment(LauncherNavigation.self) private var navigation

    private struct Row: Identifiable {
        let id: String
        let path: String
        let depth: Int
        let label: String
        let value: WDJSONValue?
        let note: String?
    }

    private func rows() -> [Row] {
        var out: [Row] = []
        func add(_ v: WDJSONValue, label: String, path: String, depth: Int) {
            out.append(Row(id: path.isEmpty ? "$root" : path, path: path, depth: depth, label: label, value: v, note: nil))
            guard expanded.contains(path) else { return }
            switch v {
            case .object(let members):
                for m in members.prefix(500) { add(m.value, label: m.key, path: WDJSON.childPath(path, key: m.key), depth: depth + 1) }
                if members.count > 500 { out.append(Row(id: path + "#more", path: path, depth: depth + 1, label: "", value: nil, note: "… \(members.count - 500) more keys not shown")) }
            case .array(let items):
                for (i, item) in items.prefix(500).enumerated() { add(item, label: "\(i)", path: WDJSON.childPath(path, index: i), depth: depth + 1) }
                if items.count > 500 { out.append(Row(id: path + "#more", path: path, depth: depth + 1, label: "", value: nil, note: "… \(items.count - 500) more items not shown")) }
            default: break
            }
        }
        add(value, label: "root", path: "", depth: 0)
        return out
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows()) { row in
                    if let v = row.value {
                        HStack(spacing: 5) {
                            Image(systemName: v.childCount > 0 ? (expanded.contains(row.path) ? "chevron.down" : "chevron.right") : "circle.fill")
                                .font(.system(size: v.childCount > 0 ? 9 : 4, weight: .bold)).foregroundStyle(WDStyle.tertiary).frame(width: 12)
                            Text(row.label).font(.system(size: 11.5, weight: .semibold, design: .monospaced)).foregroundStyle(WDHighlighter.propertyColor)
                            valueView(v)
                            Spacer(minLength: 4)
                            Button { wdCopy(row.path.isEmpty ? "data" : "data" + (row.path.hasPrefix("[") ? row.path : "." + row.path), navigation, message: "Path copied") } label: {
                                Image(systemName: "link").font(.system(size: 9))
                            }.buttonStyle(.plain).foregroundStyle(WDStyle.tertiary).help("Copy the JavaScript path").accessibilityLabel("Copy path of \(row.label)")
                        }
                        .padding(.leading, CGFloat(row.depth) * 14 + 6).padding(.vertical, 2)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if v.childCount > 0 { if expanded.contains(row.path) { expanded.remove(row.path) } else { expanded.insert(row.path) } }
                            else { wdCopy(plain(v), navigation, message: "Value copied") }
                        }
                    } else if let note = row.note {
                        Text(note).font(.system(size: 11)).foregroundStyle(WDStyle.tertiary).padding(.leading, CGFloat(row.depth) * 14 + 24)
                    }
                }
            }
            .padding(6)
        }
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
        .accessibilityIdentifier("json-tree")
    }

    private func plain(_ v: WDJSONValue) -> String {
        switch v { case .string(let s): s; case .number(let n): n; case .bool(let b): b ? "true" : "false"; case .null: "null"; default: WDJSON.print(v) }
    }

    @ViewBuilder private func valueView(_ v: WDJSONValue) -> some View {
        switch v {
        case .string(let s): Text(WDJSON.escape(String(s.prefix(160)))).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(WDHighlighter.stringColor).lineLimit(1)
        case .number(let n): Text(n).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(WDHighlighter.numberColor)
        case .bool(let b): Text(b ? "true" : "false").font(.system(size: 11.5, design: .monospaced)).foregroundStyle(WDHighlighter.keywordColor)
        case .null: Text("null").font(.system(size: 11.5, design: .monospaced)).foregroundStyle(WDHighlighter.keywordColor)
        default: Text(WDJSON.summary(v)).font(.system(size: 11, design: .monospaced)).foregroundStyle(WDStyle.secondary)
        }
    }
}
