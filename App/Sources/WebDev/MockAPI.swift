import Foundation
import Network
import SwiftUI

// MARK: - Definitions

struct WDMockRoute: Codable, Identifiable, Hashable {
    var id = UUID()
    var method = "GET"
    var path = "/api/hello"
    var status = 200
    var body = "{\n  \"message\": \"Hello from the mock API\"\n}"
    var delayMs = 0
    var failPercent = 0
    var enabled = true
}

struct WDMockResource: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = "items"
    /// The starting data, a JSON array. The live copy changes as requests come in.
    var seed = "[\n  { \"id\": 1, \"name\": \"Example\" }\n]"
    var delayMs = 0
    var failPercent = 0
}

struct WDMockState: Codable {
    var port = 4010
    var cors = true
    var routes: [WDMockRoute] = []
    var resources: [WDMockResource] = []
}

struct WDMockLog: Identifiable {
    let id = UUID()
    var time: Date
    var method: String
    var path: String
    var status: Int
    var ms: Int
    var body: String
}

enum WDMockPresets {
    static let products = WDMockResource(name: "products", seed: """
    [
      { "id": 1, "name": "Marmot Ajax 3-Person Tent", "brand": "Marmot", "category": "tents", "price": 199.99, "image": "/images/ajax.jpg", "description": "Roomy three-season tent with two doors." },
      { "id": 2, "name": "Talus 4-Person Tent", "brand": "Cedar Ridge", "category": "tents", "price": 149.99, "image": "/images/talus.jpg", "description": "Freestanding, easy to pitch." },
      { "id": 3, "name": "Alpine Guide Pack 65L", "brand": "Osprey", "category": "backpacks", "price": 249.0, "image": "/images/pack.jpg", "description": "Internal frame pack for multi-day trips." },
      { "id": 4, "name": "Cold Weather Sleeping Bag", "brand": "Kelty", "category": "sleeping-bags", "price": 129.5, "image": "/images/bag.jpg", "description": "Rated to 15 degrees F." }
    ]
    """)
    static let users = WDMockResource(name: "users", seed: """
    [
      { "id": 1, "name": "Ada Lovelace", "email": "ada@example.com", "role": "admin" },
      { "id": 2, "name": "Grace Hopper", "email": "grace@example.com", "role": "member" },
      { "id": 3, "name": "Alan Turing", "email": "alan@example.com", "role": "member" }
    ]
    """)
    static let todos = WDMockResource(name: "todos", seed: """
    [
      { "id": 1, "title": "Read the module", "done": true },
      { "id": 2, "title": "Finish the team activity", "done": false },
      { "id": 3, "title": "Submit the assignment", "done": false }
    ]
    """)
    static let weather = WDMockRoute(method: "GET", path: "/api/weather", status: 200, body: """
    {
      "name": "{{query.city}}",
      "main": { "temp": 18.4, "feels_like": 17.1, "humidity": 52 },
      "weather": [ { "id": 800, "main": "Clear", "description": "clear sky", "icon": "01d" } ]
    }
    """)
    static let notFound = WDMockRoute(method: "GET", path: "/api/missing", status: 404, body: "{ \"error\": \"Not found\" }")
}

// MARK: - Engine (runs off the main thread)

final class WDMockEngine: @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [WDMockRoute] = []
    private var cors = true
    private var data: [String: [Any]] = [:]
    private var delays: [String: (Int, Int)] = [:]
    var onChange: (@Sendable ([String: String]) -> Void)?

    func configure(_ state: WDMockState, liveData: [String: String]) {
        lock.lock(); defer { lock.unlock() }
        routes = state.routes.filter(\.enabled)
        cors = state.cors
        data = [:]; delays = [:]
        for r in state.resources {
            let text = liveData[r.name] ?? r.seed
            if let d = text.data(using: .utf8), let arr = try? JSONSerialization.jsonObject(with: d) as? [Any] { data[r.name] = arr }
            delays[r.name] = (r.delayMs, r.failPercent)
        }
    }

    func reset(_ resource: WDMockResource) {
        lock.lock(); defer { lock.unlock() }
        if let d = resource.seed.data(using: .utf8), let arr = try? JSONSerialization.jsonObject(with: d) as? [Any] { data[resource.name] = arr }
    }

    func snapshot(_ name: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard let arr = data[name], let d = try? JSONSerialization.data(withJSONObject: arr, options: [.prettyPrinted, .sortedKeys]) else { return nil }
        return String(data: d, encoding: .utf8)
    }

    struct Request { var method: String; var path: String; var query: [String: String]; var headers: [String: String]; var body: Data }
    struct Response { var status: Int; var body: Data; var delayMs: Int; var headers: [String: String] = [:] }

    func respond(_ req: Request) -> Response {
        lock.lock()
        let corsOn = cors
        let routes = self.routes
        lock.unlock()
        var response: Response
        if req.method == "OPTIONS" {
            response = Response(status: 204, body: Data(), delayMs: 0)
        } else {
            response = resolve(req, routes: routes)
        }
        if corsOn {
            response.headers["Access-Control-Allow-Origin"] = "*"
            response.headers["Access-Control-Allow-Methods"] = "GET, POST, PUT, PATCH, DELETE, OPTIONS"
            response.headers["Access-Control-Allow-Headers"] = req.headers["access-control-request-headers"] ?? "*"
            response.headers["Access-Control-Expose-Headers"] = "X-Total-Count"
        }
        return response
    }

    private func json(_ status: Int, _ object: Any, delay: Int = 0, headers: [String: String] = [:]) -> Response {
        let raw = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .fragmentsAllowed])) ?? Data("null".utf8)
        return Response(status: status, body: Data(Self.tidyNumbers(String(decoding: raw, as: UTF8.self)).utf8), delayMs: delay, headers: headers)
    }

    private func resolve(_ req: Request, routes: [WDMockRoute]) -> Response {
        let parts = req.path.split(separator: "/").map(String.init)
        // Fixed routes first.
        for route in routes where route.method == "ANY" || route.method == req.method {
            let pattern = route.path.split(separator: "/").map(String.init)
            guard pattern.count == parts.count else { continue }
            var params: [String: String] = [:]
            var ok = true
            for (p, v) in zip(pattern, parts) {
                if p.hasPrefix(":") { params[String(p.dropFirst())] = v.removingPercentEncoding ?? v } else if p != v { ok = false; break }
            }
            guard ok else { continue }
            if route.failPercent > 0, Int.random(in: 0..<100) < route.failPercent { return json(500, ["error": "Simulated failure"], delay: route.delayMs) }
            var body = route.body
            for (k, v) in params { body = body.replacingOccurrences(of: "{{\(k)}}", with: Self.escape(v)) }
            for (k, v) in req.query { body = body.replacingOccurrences(of: "{{query.\(k)}}", with: Self.escape(v)) }
            body = body.replacingOccurrences(of: #"\{\{query\.[A-Za-z0-9_]+\}\}"#, with: "", options: .regularExpression)
            return Response(status: route.status, body: Data(body.utf8), delayMs: route.delayMs)
        }
        // Collections: /api/<name> and /api/<name>/<id>
        if parts.count >= 2, parts[0] == "api" {
            let name = parts[1]
            lock.lock(); let known = data[name] != nil; let (delay, fail) = delays[name] ?? (0, 0); lock.unlock()
            if known {
                if fail > 0, Int.random(in: 0..<100) < fail { return json(500, ["error": "Simulated failure"], delay: delay) }
                return collection(name, id: parts.count > 2 ? parts[2] : nil, req, delay: delay)
            }
        }
        if parts.isEmpty { return json(200, ["mock": "Fluence Mock API", "collections": lockedNames(), "routes": routes.map { "\($0.method) \($0.path)" }]) }
        return json(404, ["error": "No mock endpoint for \(req.method) \(req.path)", "collections": lockedNames(), "routes": routes.map { "\($0.method) \($0.path)" }])
    }

    private func lockedNames() -> [String] { lock.lock(); defer { lock.unlock() }; return data.keys.sorted() }

    /// Foundation prints 199.99 as 199.99000000000001; show the number the way it was written.
    private static func tidyNumbers(_ json: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"-?\d+\.\d{13,}"#) else { return json }
        var out = json
        for m in re.matches(in: json, range: NSRange(location: 0, length: (json as NSString).length)).reversed() {
            let text = (json as NSString).substring(with: m.range)
            if let d = Double(text) { out = (out as NSString).replacingCharacters(in: m.range, with: String(format: "%.15g", d)) }
        }
        return out
    }

    private static func escape(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }

    private func idString(_ item: Any) -> String? {
        guard let d = item as? [String: Any], let id = d["id"] else { return nil }
        return "\(id)"
    }

    private func collection(_ name: String, id: String?, _ req: Request, delay: Int) -> Response {
        lock.lock(); defer { lock.unlock() }
        var arr = data[name] ?? []
        func save() { data[name] = arr; onChange?([name: (try? JSONSerialization.data(withJSONObject: arr, options: [.prettyPrinted, .sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"]) }
        let bodyObject = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any]
        if let id {
            guard let index = arr.firstIndex(where: { idString($0) == id }) else { return json(404, ["error": "\(name) \(id) not found"], delay: delay) }
            switch req.method {
            case "GET": return json(200, arr[index], delay: delay)
            case "PUT", "PATCH":
                guard var update = bodyObject else { return json(400, ["error": "Send a JSON object"], delay: delay) }
                if req.method == "PATCH", var current = arr[index] as? [String: Any] { for (k, v) in update { current[k] = v }; update = current }
                update["id"] = (arr[index] as? [String: Any])?["id"] ?? id
                arr[index] = update; save()
                return json(200, update, delay: delay)
            case "DELETE": arr.remove(at: index); save(); return json(200, [String: String](), delay: delay)
            default: return json(405, ["error": "Method not allowed"], delay: delay)
            }
        }
        switch req.method {
        case "GET":
            var list = arr
            let reserved: Set<String> = ["q", "_limit", "_page", "_sort", "_order"]
            if let q = req.query["q"]?.lowercased(), !q.isEmpty {
                list = list.filter { item in (item as? [String: Any])?.values.contains { "\($0)".lowercased().contains(q) } ?? false }
            }
            for (k, v) in req.query where !reserved.contains(k) { list = list.filter { ($0 as? [String: Any])?[k].map { "\($0)" == v } ?? false } }
            if let sort = req.query["_sort"] {
                let desc = req.query["_order"] == "desc"
                list.sort { a, b in
                    let l = (a as? [String: Any])?[sort], r = (b as? [String: Any])?[sort]
                    if let x = l as? Double, let y = r as? Double { return desc ? x > y : x < y }
                    return desc ? "\(l ?? "")" > "\(r ?? "")" : "\(l ?? "")" < "\(r ?? "")"
                }
            }
            let total = list.count
            if let limit = req.query["_limit"].flatMap(Int.init), limit > 0 {
                let page = max(1, req.query["_page"].flatMap(Int.init) ?? 1)
                list = Array(list.dropFirst((page - 1) * limit).prefix(limit))
            }
            return json(200, list, delay: delay, headers: ["X-Total-Count": String(total)])
        case "POST":
            guard var item = bodyObject else { return json(400, ["error": "Send a JSON object"], delay: delay) }
            if item["id"] == nil { item["id"] = (arr.compactMap { ($0 as? [String: Any])?["id"] as? Int }.max() ?? 0) + 1 }
            arr.append(item); save()
            return json(201, item, delay: delay)
        default: return json(405, ["error": "Method not allowed"], delay: delay)
        }
    }
}

// MARK: - Server

@MainActor
@Observable
final class WDMockServer {
    static let shared = WDMockServer()
    enum Status: Equatable { case stopped, running, failed(String) }

    var state: WDMockState { didSet { scheduleSave() } }
    var status: Status = .stopped
    var log: [WDMockLog] = []
    var liveData: [String: String] = [:]
    var selection: Selection?
    enum Selection: Hashable { case route(UUID), resource(UUID) }
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private let engine = WDMockEngine()
    @ObservationIgnored private let queue = DispatchQueue(label: "fluence.mockapi")
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    private let file = WDJSONFile<WDMockState>(name: "mock-api.json", fallback: WDMockState(routes: [WDMockPresets.weather], resources: [WDMockPresets.products]))

    init() {
        state = file.load()
        selection = state.resources.first.map { .resource($0.id) } ?? state.routes.first.map { .route($0.id) }
        engine.onChange = { [weak self] changed in Task { @MainActor in self?.liveData.merge(changed) { $1 } } }
    }

    var baseURL: String { "http://localhost:\(state.port)" }
    var running: Bool { status == .running }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [state, file] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { file.save(state) }
        }
        if running { engine.configure(state, liveData: liveData) }
    }

    func start() {
        guard !running, (1024...65535).contains(state.port) else { if !(1024...65535).contains(state.port) { status = .failed("Use a port between 1024 and 65535.") }; return }
        engine.configure(state, liveData: liveData)
        do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: UInt16(state.port))!)   // this Mac only
            let l = try NWListener(using: params)
            l.stateUpdateHandler = { [weak self] s in
                Task { @MainActor in
                    switch s {
                    case .ready: self?.status = .running
                    case .failed(let e): self?.status = .failed(e.localizedDescription.contains("in use") ? "Port \(self?.state.port ?? 0) is already in use." : e.localizedDescription); self?.listener?.cancel(); self?.listener = nil
                    default: break
                    }
                }
            }
            l.newConnectionHandler = { [engine, queue, weak self] conn in
                Self.handle(conn, engine: engine, queue: queue) { entry in Task { @MainActor in self?.record(entry) } }
            }
            listener = l
            l.start(queue: queue)
        } catch {
            status = .failed("Couldn't start: \(error.localizedDescription)")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        status = .stopped
    }

    func resetData(_ r: WDMockResource) {
        engine.reset(r)
        liveData[r.name] = nil
    }

    func liveText(_ r: WDMockResource) -> String { liveData[r.name] ?? engine.snapshot(r.name) ?? r.seed }

    private func record(_ entry: WDMockLog) {
        log.insert(entry, at: 0)
        if log.count > 200 { log.removeLast() }
    }

    // MARK: HTTP

    nonisolated private static func handle(_ conn: NWConnection, engine: WDMockEngine, queue: DispatchQueue, log: @escaping @Sendable (WDMockLog) -> Void) {
        conn.start(queue: queue)
        var buffer = Data()
        func read() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if let data { buffer.append(data) }
                if buffer.count > 1_200_000 { conn.cancel(); return }
                if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                    let lines = head.components(separatedBy: "\r\n")
                    var headers: [String: String] = [:]
                    for l in lines.dropFirst() { if let c = l.firstIndex(of: ":") { headers[l[..<c].lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces) } }
                    let length = Int(headers["content-length"] ?? "0") ?? 0
                    let bodyStart = end.upperBound
                    if buffer.count - bodyStart >= length {
                        respond(lines.first ?? "", headers, Data(buffer[bodyStart..<min(buffer.count, bodyStart + length)]))
                        return
                    }
                }
                if isComplete || error != nil { conn.cancel(); return }
                read()
            }
        }
        func respond(_ requestLine: String, _ headers: [String: String], _ body: Data) {
            let started = Date()
            let tokens = requestLine.split(separator: " ")
            guard tokens.count >= 2 else { conn.cancel(); return }
            let method = String(tokens[0]).uppercased()
            let target = String(tokens[1])
            let comps = URLComponents(string: "http://x" + target)
            var query: [String: String] = [:]
            for item in comps?.queryItems ?? [] { query[item.name] = item.value ?? "" }
            let path = comps?.percentEncodedPath.removingPercentEncoding ?? target
            let response = engine.respond(.init(method: method, path: path, query: query, headers: headers, body: body))
            let send = {
                var head = "HTTP/1.1 \(response.status) \(WDAPIModel.statusName(response.status))\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(response.body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n"
                for (k, v) in response.headers { head += "\(k): \(v.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: ""))\r\n" }
                head += "\r\n"
                conn.send(content: Data(head.utf8) + response.body, completion: .contentProcessed { _ in conn.cancel() })
                log(WDMockLog(time: Date(), method: method, path: target, status: response.status, ms: Int(Date().timeIntervalSince(started) * 1000), body: String(decoding: body.prefix(400), as: UTF8.self)))
            }
            if response.delayMs > 0 { queue.asyncAfter(deadline: .now() + .milliseconds(min(response.delayMs, 30_000)), execute: send) } else { send() }
        }
        read()
    }
}

// MARK: - Screen

struct WDMockScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation
    @State private var server = WDMockServer.shared
    @State private var side: Side = .editor
    enum Side: String { case editor, log }

    var body: some View {
        @Bindable var server = server
        WDPage(title: "Mock API", subtitle: "A local fake backend for building fetch code") {
            HStack(spacing: 6) {
                if case .failed(let message) = server.status { Text(message).font(.system(size: 11)).foregroundStyle(WDStyle.danger).lineLimit(1) }
                if server.running { WDBadge(text: "running on :\(server.state.port)", tint: WDStyle.good) }
                WDButton(title: server.running ? "Stop" : "Start", symbol: server.running ? "stop.fill" : "play.fill", prominent: !server.running, tint: server.running ? WDStyle.danger : nil, id: "mock-toggle") {
                    if server.running { server.stop() } else { server.start() }
                }
            }
        } content: {
            HStack(alignment: .top, spacing: 8) {
                list.frame(width: 220)
                VStack(spacing: 6) {
                    HStack {
                        WDSegmented(options: [(Side.editor, "Endpoint"), (.log, "Requests (\(server.log.count))")], selection: $side, identifier: "mock-side")
                        Spacer()
                        if server.running { WDButton(title: server.baseURL, symbol: "doc.on.doc", id: "mock-copy-url") { wdCopy(server.baseURL, navigation, message: "URL copied") } }
                    }
                    if side == .editor { editor } else { logView }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: List

    private var list: some View {
        @Bindable var server = server
        return VStack(spacing: 6) {
            HStack(spacing: 6) {
                Text("Port").font(.system(size: 11)).foregroundStyle(WDStyle.secondary)
                TextField("4010", value: $server.state.port, format: .number.grouping(.never)).textFieldStyle(.plain).font(.system(size: 12, design: .monospaced))
                    .padding(.horizontal, 8).padding(.vertical, 4).frame(width: 64).background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .disabled(server.running).accessibilityIdentifier("mock-port")
                Toggle("CORS", isOn: $server.state.cors).toggleStyle(.checkbox).font(.system(size: 11.5)).fixedSize().help("Allow requests from your dev server's address")
            }
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(server.state.resources) { r in
                        row(.resource(r.id), title: "/api/" + r.name, subtitle: "collection · GET POST PUT PATCH DELETE", symbol: "tray.full")
                    }
                    ForEach(server.state.routes) { r in
                        row(.route(r.id), title: r.path, subtitle: "\(r.method) → \(r.status)" + (r.enabled ? "" : " (off)"), symbol: "arrow.triangle.branch")
                    }
                }
            }
            .scrollIndicators(.never)
            HStack(spacing: 6) {
                Menu {
                    Section("Collection (full CRUD)") {
                        Button("Products (camping gear)") { add(resource: WDMockPresets.products) }
                        Button("Users") { add(resource: WDMockPresets.users) }
                        Button("Todos") { add(resource: WDMockPresets.todos) }
                        Button("Empty collection") { add(resource: WDMockResource()) }
                    }
                    Section("Route") {
                        Button("Weather (uses ?city=)") { add(route: WDMockPresets.weather) }
                        Button("A 404 response") { add(route: WDMockPresets.notFound) }
                        Button("Blank route") { add(route: WDMockRoute()) }
                    }
                } label: { Label("Add endpoint", systemImage: "plus") }
                .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("mock-add")
                Spacer()
            }
        }
        .padding(6)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private func row(_ sel: WDMockServer.Selection, title: String, subtitle: String, symbol: String) -> some View {
        Button { server.selection = sel } label: {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(WDStyle.accent).frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 12, weight: .semibold, design: .monospaced)).lineLimit(1)
                    Text(subtitle).font(.system(size: 10)).foregroundStyle(WDStyle.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(server.selection == sel ? WDStyle.accent.opacity(0.2) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("mock-endpoint-" + title)
    }

    private func add(resource: WDMockResource) {
        var r = resource; r.id = UUID()
        if server.state.resources.contains(where: { $0.name == r.name }) { r.name += "2" }
        server.state.resources.append(r); server.selection = .resource(r.id)
    }
    private func add(route: WDMockRoute) {
        var r = route; r.id = UUID()
        server.state.routes.append(r); server.selection = .route(r.id)
    }

    // MARK: Editor

    @ViewBuilder private var editor: some View {
        if case .route(let id)? = server.selection, let i = server.state.routes.firstIndex(where: { $0.id == id }) {
            routeEditor(i)
        } else if case .resource(let id)? = server.selection, let i = server.state.resources.firstIndex(where: { $0.id == id }) {
            resourceEditor(i)
        } else {
            WDEmpty(symbol: "server.rack", title: "No endpoint selected", message: "Add a collection (like products) or a single route, then press Start.")
        }
    }

    private func jsonStatus(_ text: String) -> some View {
        Group {
            switch WDJSON.parse(text) {
            case .success: WDBadge(text: "valid JSON", tint: WDStyle.good)
            case .failure(let e): WDBadge(text: e.description, tint: WDStyle.danger)
            }
        }
    }

    private func routeEditor(_ i: Int) -> some View {
        @Bindable var server = server
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Menu {
                    ForEach(["GET", "POST", "PUT", "PATCH", "DELETE", "ANY"], id: \.self) { m in Button(m) { server.state.routes[i].method = m } }
                } label: { Text(server.state.routes[i].method).font(.system(size: 12, weight: .bold, design: .monospaced)).frame(width: 46) }
                .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize()
                WDField(prompt: "/api/items/:id", text: $server.state.routes[i].path, mono: true, identifier: "mock-route-path")
                Toggle("On", isOn: $server.state.routes[i].enabled).toggleStyle(.checkbox).fixedSize()
                WDIconButton(symbol: "trash", label: "Delete Route", tint: WDStyle.danger) { let id = server.state.routes[i].id; server.state.routes.remove(at: i); if server.selection == .route(id) { server.selection = nil } }
            }
            HStack(spacing: 10) {
                HStack(spacing: 4) { Text("Status").font(.system(size: 11)).foregroundStyle(WDStyle.secondary); TextField("200", value: $server.state.routes[i].status, format: .number.grouping(.never)).textFieldStyle(.plain).font(.system(size: 12, design: .monospaced)).frame(width: 40) }
                HStack(spacing: 4) { Text("Delay ms").font(.system(size: 11)).foregroundStyle(WDStyle.secondary); TextField("0", value: $server.state.routes[i].delayMs, format: .number.grouping(.never)).textFieldStyle(.plain).font(.system(size: 12, design: .monospaced)).frame(width: 46) }
                HStack(spacing: 4) { Text("Fail %").font(.system(size: 11)).foregroundStyle(WDStyle.secondary); TextField("0", value: $server.state.routes[i].failPercent, format: .number.grouping(.never)).textFieldStyle(.plain).font(.system(size: 12, design: .monospaced)).frame(width: 30) }
                jsonStatus(server.state.routes[i].body)
            }
            WDCodeEditor(text: $server.state.routes[i].body, language: .json, identifier: "mock-route-body", fontSize: 11.5)
                .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            Text("Use :name in the path and {{name}} or {{query.city}} in the body.").font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary)
        }
    }

    private func resourceEditor(_ i: Int) -> some View {
        @Bindable var server = server
        let r = server.state.resources[i]
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("/api/").font(.system(size: 12, design: .monospaced)).foregroundStyle(WDStyle.secondary)
                WDField(prompt: "products", text: $server.state.resources[i].name, mono: true, identifier: "mock-resource-name").frame(width: 150)
                Spacer()
                WDButton(title: "Use in API Tester", symbol: "paperplane", id: "mock-to-api") { sendToTester(r) }
                WDIconButton(symbol: "trash", label: "Delete Collection", tint: WDStyle.danger) { let id = r.id; server.state.resources.remove(at: i); if server.selection == .resource(id) { server.selection = nil } }
            }
            HStack(spacing: 10) {
                HStack(spacing: 4) { Text("Delay ms").font(.system(size: 11)).foregroundStyle(WDStyle.secondary); TextField("0", value: $server.state.resources[i].delayMs, format: .number.grouping(.never)).textFieldStyle(.plain).font(.system(size: 12, design: .monospaced)).frame(width: 46) }
                HStack(spacing: 4) { Text("Fail %").font(.system(size: 11)).foregroundStyle(WDStyle.secondary); TextField("0", value: $server.state.resources[i].failPercent, format: .number.grouping(.never)).textFieldStyle(.plain).font(.system(size: 12, design: .monospaced)).frame(width: 30) }
                jsonStatus(r.seed)
                Spacer()
                if server.running { WDButton(title: "Reset data", symbol: "arrow.counterclockwise", id: "mock-reset") { server.resetData(r) } }
            }
            WDLabel("Starting data (a JSON array)")
            WDCodeEditor(text: $server.state.resources[i].seed, language: .json, identifier: "mock-seed", fontSize: 11.5)
                .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            Text("GET /api/\(r.name)?q=&_limit=&_page=&_sort=&_order=  ·  GET/PUT/PATCH/DELETE /api/\(r.name)/:id  ·  POST /api/\(r.name). Changes live in memory until you stop the server.")
                .font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sendToTester(_ r: WDMockResource) {
        let api = WDAPIModel.shared
        var req = WDAPIRequest(name: "Mock: \(r.name)", method: "GET", url: "\(server.baseURL)/api/\(r.name)")
        req.headers = [WDKV(key: "Accept", value: "application/json")]
        api.requests.append(req)
        api.selectedID = req.id
        api.scheduleSave()
        navigation.path.append(.tool("wd-api"))
    }

    // MARK: Log

    private var logView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 3) {
                if server.log.isEmpty { Text(server.running ? "Waiting for requests…" : "Start the server, then call it from your code.").font(.system(size: 12)).foregroundStyle(WDStyle.secondary).padding(10) }
                ForEach(server.log) { e in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(e.method).font(.system(size: 10.5, weight: .bold, design: .monospaced)).foregroundStyle(WDStyle.accent).frame(width: 46, alignment: .leading)
                            Text(e.path).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 4)
                            WDBadge(text: "\(e.status)", tint: e.status < 300 ? WDStyle.good : e.status < 500 ? WDStyle.warn : WDStyle.danger)
                            Text("\(e.ms) ms").font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary)
                        }
                        if !e.body.isEmpty { Text(e.body).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WDStyle.secondary).lineLimit(3) }
                    }
                    .padding(7).frame(maxWidth: .infinity, alignment: .leading)
                    .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityIdentifier("mock-log-entry")
                }
            }
        }
        .scrollIndicators(.never)
    }
}
