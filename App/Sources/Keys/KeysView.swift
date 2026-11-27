import AppKit
import SwiftUI

extension LauncherTool {
    @MainActor static let keys = LauncherTool(
        id: "keys", title: "Keys",
        summary: "A private license manager: app, download link, email and key in one place, with one-click copy. Keys are kept in the macOS Keychain",
        symbol: "key.fill", tint: .orange,
        keywords: ["keys", "license", "licence", "license key", "serial", "serial number", "activation", "product key", "registration", "software", "passwords"],
        screen: { dismiss in AnyView(KeysView(embedded: true, dismiss: dismiss)) },
        options: { AnyView(KeysOptions()) }
    )

    @MainActor static let keysWindow = LauncherTool(
        id: "keys-window", title: "Keys Window", summary: "Open Keys in its own window so you can keep it beside other apps",
        symbol: "macwindow", tint: .orange,
        keywords: ["keys window", "license window", "open keys", "pop out keys"],
        hasSettingsPage: false,
        screen: { _ in AnyView(EmptyView()) },
        directAction: { KeysWindow.show() }
    )
}

@MainActor
enum KeysWindow {
    private static let window = ToolWindow(
        title: "Keys", size: NSSize(width: 760, height: 640), minSize: NSSize(width: 520, height: 420),
        autosaveName: "FluenceKeysWindow"
    ) { close in AnyView(KeysView(embedded: false, dismiss: close).environment(\.wdWindowed, true)) }

    static func show() { window.show() }
}

struct KeysOptions: View {
    var body: some View {
        Section("How it works") {
            Label("Add an app with its download link, the email you used and the license key. Each of the three has its own copy button.", systemImage: "doc.on.doc")
            Label("Keys are hidden until you press the eye. A copied key leaves the pasteboard after \(Int(KeysPasteboard.clearAfter)) seconds and is hidden from clipboard managers.", systemImage: "eye.slash")
        }
        Section("Your data") {
            Label("Key values are stored only in the macOS Keychain on this Mac (never synced, never in a file). The app name, link, email and prices are saved in Application Support/Fluence Launcher/Keys, readable only by you.", systemImage: "lock.shield")
        }
    }
}

// MARK: - Screen

struct KeysView: View {
    let embedded: Bool
    let dismiss: () -> Void
    @State private var store = KeysStore.shared
    @State private var query = ""
    @State private var editing: KeyEditor?
    @State private var revealed: [UUID: String] = [:]
    @State private var confirmDelete: KeyItem?
    @State private var flash: String?
    @FocusState private var searchFocused: Bool

    private var shown: [KeyItem] { store.filtered(query) }

    var body: some View {
        Group {
            if let editing {
                KeyEditForm(editor: editing, embedded: embedded) { saved in
                    self.editing = nil
                    if saved { show("Saved") }
                }
            } else {
                list
            }
        }
        .padding(embedded ? 14 : 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { store.acquire() }
        .onDisappear { revealed = [:]; editing = nil; store.release() }
        .confirmationDialog("Delete this license?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }), presenting: confirmDelete) { item in
            Button("Delete “\(item.app)”", role: .destructive) { revealed[item.id] = nil; store.delete(item); show("Deleted") }
        } message: { _ in Text("The saved key is removed from the Keychain. This can't be undone.") }
    }

    private func show(_ text: String) {
        flash = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { if flash == text { flash = nil } }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if !store.items.isEmpty { summaryStrip }
            searchField
            if store.failed {
                notice("keys.json couldn't be read, so Keys is read-only. The file was left untouched.", symbol: "exclamationmark.triangle.fill", tint: WDStyle.danger)
            }
            if shown.isEmpty { emptyState } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(shown) { item in
                            KeyCard(item: item, revealed: revealed[item.id], onToggleReveal: { toggleReveal(item) },
                                    onCopy: { copy($0, label: $1, secret: $2) },
                                    onEdit: { edit(item) }, onDelete: { confirmDelete = item })
                        }
                    }
                    .padding(.bottom, 8)
                }
                .scrollIndicators(.never)
            }
        }
        .overlay(alignment: .bottom) {
            if let flash {
                Text(flash).font(.system(size: 12, weight: .semibold)).padding(.horizontal, 14).padding(.vertical, 7)
                    .background(.regularMaterial, in: Capsule()).overlay(Capsule().strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                    .padding(.bottom, 10).transition(.opacity).accessibilityIdentifier("keys-flash")
            }
        }
        .animation(.easeOut(duration: 0.15), value: flash)
    }

    private var header: some View {
        HStack(spacing: 8) {
            if embedded { BackButton() }
            VStack(alignment: .leading, spacing: 1) {
                Text("Keys").font(.title3.weight(.semibold))
                Text(subtitle).font(.caption).foregroundStyle(WDStyle.secondary).lineLimit(1).accessibilityIdentifier("keys-subtitle")
            }
            Spacer(minLength: 6)
            if embedded { OpenInWindowButton(title: "Open Keys", identifier: "keys-open-window") { KeysWindow.show() } }
            Button { edit(nil) } label: { Label("Add", systemImage: "plus") }
                .buttonStyle(WDChipStyle(prominent: true)).disabled(store.failed)
                .keyboardShortcut("n", modifiers: .command)
                .accessibilityIdentifier("keys-add")
        }
    }

    private var subtitle: String {
        guard store.loaded else { return "Opening…" }
        guard !store.items.isEmpty else { return "Nothing saved yet" }
        return wdPlural(store.items.count, "license") + (store.totalSpent > 0 ? " · " + KeysStore.money(store.totalSpent) + " paid" : "")
    }

    private var summaryStrip: some View {
        HStack(spacing: 0) {
            stat("I paid", KeysStore.money(store.totalSpent), id: "paid")
            Divider().frame(height: 26)
            stat("Retail value", KeysStore.money(store.totalRetail), id: "retail")
            Divider().frame(height: 26)
            stat("Saved", KeysStore.money(store.totalSaved), id: "saved", tint: store.totalSaved > 0 ? WDStyle.good : nil)
            Divider().frame(height: 26)
            stat("Licenses", "\(store.items.count)", id: "count")
        }
        .padding(.vertical, 9)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private func stat(_ title: String, _ value: String, id: String, tint: Color? = nil) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.system(size: 16, weight: .semibold)).foregroundStyle(tint ?? Color.primary).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(title).font(.system(size: 11)).foregroundStyle(WDStyle.secondary)
        }
        .frame(maxWidth: .infinity).accessibilityElement(children: .combine).accessibilityIdentifier("keys-stat-" + id)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(WDStyle.tertiary)
            TextField("Search by app, link or email", text: $query)
                .textFieldStyle(.plain).focused($searchFocused).accessibilityIdentifier("keys-search")
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(WDStyle.tertiary) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12).frame(height: 36)
        .background(WDStyle.cardFill, in: Capsule()).overlay(Capsule().strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: query.isEmpty ? "key.fill" : "magnifyingglass").font(.system(size: 34, weight: .light)).foregroundStyle(WDStyle.tertiary)
            Text(query.isEmpty ? "Keep your licenses in one place" : "No matches").font(.headline)
            Text(query.isEmpty ? "Add an app with its download link, email and key." : "Try another app name, link or email.")
                .font(.callout).foregroundStyle(WDStyle.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func notice(_ text: String, symbol: String, tint: Color) -> some View {
        Label(text, systemImage: symbol).font(.caption).foregroundStyle(tint)
    }

    // MARK: Actions

    private func copy(_ text: String, label: String, secret: Bool) {
        KeysPasteboard.copy(text, secret: secret)
        show(secret ? "\(label) copied · clears in \(Int(KeysPasteboard.clearAfter))s" : "\(label) copied")
    }

    private func toggleReveal(_ item: KeyItem) {
        if revealed[item.id] != nil { revealed[item.id] = nil } else { revealed[item.id] = KeysVault.secret(item.id) ?? "" }
    }

    private func edit(_ item: KeyItem?) {
        guard !store.failed else { return }
        editing = KeyEditor(item: item)
    }
}

// MARK: - Card

private struct KeyCard: View {
    let item: KeyItem
    let revealed: String?
    let onToggleReveal: () -> Void
    let onCopy: (_ text: String, _ label: String, _ secret: Bool) -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "key.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(.orange)
                    .frame(width: 30, height: 30).background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.app).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    if let note = item.note, !note.isEmpty { Text(note).font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary).lineLimit(1) }
                }
                Spacer(minLength: 6)
                HStack(spacing: 2) {
                    iconButton("pencil", "Edit", id: "edit", action: onEdit)
                    iconButton("trash", "Delete", id: "delete", tint: WDStyle.danger, action: onDelete)
                }
                .opacity(hovering ? 1 : 0.55)
            }
            VStack(spacing: 6) {
                field("Link", symbol: "link", text: item.link, id: "link") {
                    onCopy(item.link, "Link", false)
                } open: { KeysStore.url(for: item.link).map { NSWorkspace.shared.open($0) } }
                field("Email", symbol: "envelope", text: item.email, id: "email") { onCopy(item.email, "Email", false) }
                keyRow
            }
            detailChips
        }
        .padding(12)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(item.app)
        .accessibilityIdentifier("keys-card-" + item.app)
    }

    private func iconButton(_ symbol: String, _ label: String, id: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(tint ?? WDStyle.secondary)
                .frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label).accessibilityIdentifier("keys-\(id)-" + item.app)
    }

    private func rowLabel(_ title: String, _ symbol: String) -> some View {
        HStack(spacing: 5) { Image(systemName: symbol).font(.system(size: 10.5)); Text(title).font(.system(size: 11.5, weight: .medium)) }
            .foregroundStyle(WDStyle.secondary).frame(width: 64, alignment: .leading)
    }

    private func copyButton(label: String, id: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "doc.on.doc").font(.system(size: 11.5, weight: .medium))
                .frame(width: 28, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.35)
        .help("Copy \(label.lowercased())").accessibilityLabel("Copy \(label.lowercased())")
        .accessibilityIdentifier("keys-copy-\(id)-" + item.app)
    }

    private func field(_ title: String, symbol: String, text: String, id: String, copy: @escaping () -> Void, open: (() -> Void?)? = nil) -> some View {
        HStack(spacing: 6) {
            rowLabel(title, symbol)
            if let open, !text.isEmpty, KeysStore.url(for: text) != nil {
                Button { _ = open() } label: {
                    Text(text).font(.system(size: 12.5)).foregroundStyle(WDStyle.accent).lineLimit(1).truncationMode(.middle)
                }
                .buttonStyle(.plain).help("Open in your browser")
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(text.isEmpty ? "—" : text).font(.system(size: 12.5)).foregroundStyle(text.isEmpty ? WDStyle.tertiary : Color.primary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            copyButton(label: title, id: id, enabled: !text.isEmpty, action: copy)
        }
        .frame(height: 24)
    }

    private var keyRow: some View {
        HStack(spacing: 6) {
            rowLabel("Key", "key")
            Text(shown).font(.system(size: 12.5, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(revealed == nil ? WDStyle.secondary : Color.primary)
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onToggleReveal) {
                Image(systemName: revealed == nil ? "eye" : "eye.slash").font(.system(size: 11.5, weight: .medium))
                    .frame(width: 28, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(revealed == nil ? "Show key" : "Hide key")
            .accessibilityLabel(revealed == nil ? "Show key" : "Hide key").accessibilityIdentifier("keys-reveal-" + item.app)
            copyButton(label: "Key", id: "key") {
                guard let value = revealed ?? KeysVault.secret(item.id), !value.isEmpty else { return }
                onCopy(value, "Key", true)
            }
        }
        .frame(height: 24)
    }

    enum SupportState { case none, lifetime, active, soon, ended }

    static func supportState(_ item: KeyItem) -> SupportState {
        if item.lifetime == true { return .lifetime }
        guard let end = item.supportUntil else { return .none }
        let today = Calendar.current.startOfDay(for: Date())
        let last = Calendar.current.startOfDay(for: end)
        if last < today { return .ended }
        let days = Calendar.current.dateComponents([.day], from: today, to: last).day ?? 0
        return days <= 30 ? .soon : .active
    }

    @ViewBuilder private var detailChips: some View {
        let state = Self.supportState(item)
        if item.price != nil || item.retail != nil || item.devices != nil || state != .none {
            HStack(spacing: 6) {
                if let price = item.price { chip("creditcard", "Paid " + KeysStore.money(price), WDStyle.secondary) }
                if let retail = item.retail { chip("tag", "Retail " + KeysStore.money(retail), WDStyle.secondary) }
                switch state {
                case .lifetime: chip("infinity", "Lifetime support", WDStyle.good)
                case .active: chip("checkmark.seal", "Supported until " + (item.supportUntil?.formatted(date: .abbreviated, time: .omitted) ?? ""), WDStyle.good)
                case .soon: chip("clock.badge.exclamationmark", "Ends " + (item.supportUntil?.formatted(date: .abbreviated, time: .omitted) ?? ""), WDStyle.warn)
                case .ended: chip("xmark.seal", "Ended " + (item.supportUntil?.formatted(date: .abbreviated, time: .omitted) ?? ""), WDStyle.danger)
                case .none: EmptyView()
                }
                if let n = item.devices { chip("laptopcomputer.and.iphone", n == 1 ? "1 device" : "\(n) devices", WDStyle.secondary) }
                Spacer(minLength: 0)
            }
        }
    }

    private func chip(_ symbol: String, _ text: String, _ tint: Color) -> some View {
        HStack(spacing: 4) { Image(systemName: symbol).font(.system(size: 10)); Text(text).font(.system(size: 11.5, weight: .medium)).lineLimit(1) }
            .foregroundStyle(tint).padding(.horizontal, 9).padding(.vertical, 4)
            .background(tint.opacity(0.12), in: Capsule())
    }

    private var shown: String {
        guard let revealed else { return "••••••••••••" }
        return revealed.isEmpty ? "No key saved" : revealed
    }
}

// MARK: - Editor

@MainActor
@Observable
final class KeyEditor {
    let existing: KeyItem?
    var app: String
    var link: String
    var email: String
    var key = ""
    var price: String
    var retail: String
    var devices: String
    var note: String
    var lifetime: Bool
    var hasEnd: Bool
    var supportUntil: Date
    var showKey = false
    var error: String?

    init(item: KeyItem?) {
        existing = item
        app = item?.app ?? ""; link = item?.link ?? ""; email = item?.email ?? ""
        price = item?.price.map { $0.formatted(.number.precision(.fractionLength(0...2)).grouping(.never)) } ?? ""
        retail = item?.retail.map { $0.formatted(.number.precision(.fractionLength(0...2)).grouping(.never)) } ?? ""
        devices = item?.devices.map(String.init) ?? ""
        note = item?.note ?? ""
        lifetime = item?.lifetime == true
        hasEnd = item?.supportUntil != nil
        supportUntil = item?.supportUntil ?? Calendar.current.date(byAdding: .year, value: 1, to: Date()) ?? Date()
        if let item { key = KeysVault.secret(item.id) ?? "" }
    }

    var canSave: Bool { !app.trimmingCharacters(in: .whitespaces).isEmpty }
}

private struct KeyEditForm: View {
    @Bindable var editor: KeyEditor
    let embedded: Bool
    let done: (_ saved: Bool) -> Void
    @FocusState private var focus: Field?
    private enum Field { case app, link, email, key, price, retail, devices, note }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(editor.existing == nil ? "New license" : "Edit license").font(.title3.weight(.semibold))
                    Spacer()
                }
                VStack(spacing: 10) {
                    row("App", "App name", $editor.app, .app, id: "app")
                    row("Download", "Link, e.g. example.com/download", $editor.link, .link, id: "link")
                    row("Email", "Email you used", $editor.email, .email, id: "email")
                    HStack(spacing: 8) {
                        Text("Key").font(.system(size: 12, weight: .medium)).foregroundStyle(WDStyle.secondary).frame(width: 70, alignment: .leading)
                        Group {
                            if editor.showKey { TextField("License key", text: $editor.key) } else { SecureField("License key", text: $editor.key) }
                        }
                        .textFieldStyle(.plain).font(.system(size: 13, design: .monospaced)).focused($focus, equals: .key).accessibilityIdentifier("keys-field-key")
                        Button { editor.showKey.toggle() } label: { Image(systemName: editor.showKey ? "eye.slash" : "eye").frame(width: 24, height: 22) }
                            .buttonStyle(.plain).accessibilityLabel(editor.showKey ? "Hide key" : "Show key")
                    }
                    .padding(.horizontal, 12).frame(height: 38).background(fieldBackground)
                }
                VStack(spacing: 10) {
                    row("I paid", "What you paid, e.g. 29.99", $editor.price, .price, id: "price")
                    row("Retail", "Normal list price", $editor.retail, .retail, id: "retail")
                    row("Devices", "How many devices it covers", $editor.devices, .devices, id: "devices")
                    row("Note", "Anything else to remember", $editor.note, .note, id: "note")
                    HStack(spacing: 10) {
                        Text("Support").font(.system(size: 12, weight: .medium)).foregroundStyle(WDStyle.secondary).frame(width: 70, alignment: .leading)
                        Toggle("Lifetime", isOn: $editor.lifetime).toggleStyle(.checkbox).accessibilityIdentifier("keys-field-lifetime")
                        if !editor.lifetime {
                            Toggle("Ends on", isOn: $editor.hasEnd).toggleStyle(.checkbox).accessibilityIdentifier("keys-field-hasend")
                            if editor.hasEnd { DatePicker("", selection: $editor.supportUntil, displayedComponents: .date).labelsHidden().accessibilityIdentifier("keys-field-end") }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).frame(height: 38).background(fieldBackground)
                }
                if let message = editor.error { Text(message).font(.caption).foregroundStyle(WDStyle.danger) }
                HStack {
                    Spacer()
                    Button("Cancel") { done(false) }.buttonStyle(WDChipStyle()).keyboardShortcut(.cancelAction).accessibilityIdentifier("keys-cancel")
                    Button("Save") { save() }.buttonStyle(WDChipStyle(prominent: true)).disabled(!editor.canSave)
                        .keyboardShortcut(.return, modifiers: .command).accessibilityIdentifier("keys-save")
                }
            }
            .padding(.bottom, 8)
        }
        .scrollIndicators(.never)
        .onAppear { focus = .app }
        .onDisappear { editor.key = "" }
    }

    private var fieldBackground: some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous).fill(WDStyle.cardFill)
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private func row(_ title: String, _ prompt: String, _ text: Binding<String>, _ field: Field, id: String) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(WDStyle.secondary).frame(width: 70, alignment: .leading)
            TextField(prompt, text: text).textFieldStyle(.plain).font(.system(size: 13)).focused($focus, equals: field)
                .accessibilityIdentifier("keys-field-" + id).onSubmit { if field == .app { focus = .link } else if field == .link { focus = .email } else if field == .email { focus = .key } }
        }
        .padding(.horizontal, 12).frame(height: 38).background(fieldBackground)
    }

    private func number(_ text: String) -> Double?? {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        if t.isEmpty { return .some(nil) }
        guard let v = Double(t), v >= 0, v.isFinite else { return nil }
        return .some(v)
    }

    private func save() {
        var item = editor.existing ?? KeyItem(app: "", link: "", email: "")
        item.app = editor.app; item.link = editor.link; item.email = editor.email
        guard let paid = number(editor.price) else { editor.error = "The price should be a number, like 29.99."; return }
        guard let retail = number(editor.retail) else { editor.error = "The retail price should be a number, like 29.99."; return }
        let deviceText = editor.devices.trimmingCharacters(in: .whitespaces)
        if !deviceText.isEmpty, !(Int(deviceText).map { $0 > 0 } ?? false) { editor.error = "Devices should be a whole number."; return }
        let note = editor.note.trimmingCharacters(in: .whitespacesAndNewlines)
        item.note = note.isEmpty ? nil : note
        item.price = paid; item.retail = retail
        item.devices = deviceText.isEmpty ? nil : Int(deviceText)
        item.lifetime = editor.lifetime ? true : nil
        item.supportUntil = (!editor.lifetime && editor.hasEnd) ? editor.supportUntil : nil
        // An edit with an empty key box keeps the stored key.
        let secret: String? = editor.key.isEmpty ? nil : editor.key
        if KeysStore.shared.save(item, secret: secret) { done(true) }
        else { editor.error = "Couldn't save. Check that the Keychain is unlocked and try again." }
    }
}
