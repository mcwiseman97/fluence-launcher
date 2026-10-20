import AppKit
import DiskArbitration
import Observation
import Security
import SwiftUI
import UserNotifications

/// Installs an app from a disk image the moment you open it: mounts the .dmg, finds the app, checks it is signed and
/// accepted by Gatekeeper, copies it to Applications, ejects the image and (optionally) trashes the .dmg. On by default.
///
/// It only reacts to a volume mounting (no polling), and only to volumes that came from a disk image. A disk with more
/// than one app, an installer package, or no app at its top level is left mounted with a notice. An app that is unsigned,
/// has a broken signature, or is rejected by Gatekeeper is never installed without asking (or at all, by setting).
/// An app being replaced goes to the Trash, never deleted.
@MainActor
@Observable
final class DMGAutoInstall {
    static let shared = DMGAutoInstall()

    static let enabledKey = "dmgInstallEnabled"
    static let existingKey = "dmgInstallExisting"
    static let untrustedKey = "dmgInstallUntrusted"
    static let ejectKey = "dmgInstallEject"
    static let trashKey = "dmgInstallTrashDMG"
    static let logKey = "dmgInstallLog"

    enum ExistingPolicy: String, CaseIterable, Identifiable {
        case ask, replace, skip
        var id: String { rawValue }
        var title: String {
            switch self {
            case .ask: "Ask me"
            case .replace: "Replace it (old one goes to the Trash)"
            case .skip: "Leave it alone"
            }
        }
    }

    enum UntrustedPolicy: String, CaseIterable, Identifiable {
        case ask, refuse
        var id: String { rawValue }
        var title: String {
            switch self {
            case .ask: "Ask me first"
            case .refuse: "Never install them"
            }
        }
    }

    /// One thing the installer did, newest first in the Settings log.
    struct Record: Codable, Identifiable, Equatable {
        enum Outcome: String, Codable { case installed, replaced, skipped, refused, failed, left }
        var id = UUID()
        var name: String
        var version: String?
        var outcome: Outcome
        var detail: String
        var path: String?
        var date: Date
    }

    private(set) var log: [Record] = []
    private(set) var busy = false

    // MARK: Test hooks (command line only)

    /// `--dmginstall-dest <folder>`: install here instead of /Applications (testing only).
    static let destination: URL = {
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--dmginstall-dest"), arguments.indices.contains(index + 1) {
            return URL(filePath: arguments[index + 1], directoryHint: .isDirectory)
        }
        return URL(filePath: "/Applications", directoryHint: .isDirectory)
    }()

    /// `--dmginstall-answers <yes|no>`: answer every confirmation without showing it (testing only).
    private static let autoAnswer: Bool? = {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--dmginstall-answers"), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1] == "yes"
    }()

    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var handling: Set<String> = []
    @ObservationIgnored private var queue: Task<Void, Never>?

    private init() {
        log = UserDefaults.standard.data(forKey: Self.logKey).flatMap { try? JSONDecoder().decode([Record].self, from: $0) } ?? []
    }

    var isEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }
    var isRunning: Bool { observer != nil }

    private var existingPolicy: ExistingPolicy {
        UserDefaults.standard.string(forKey: Self.existingKey).flatMap(ExistingPolicy.init) ?? .ask
    }
    private var untrustedPolicy: UntrustedPolicy {
        UserDefaults.standard.string(forKey: Self.untrustedKey).flatMap(UntrustedPolicy.init) ?? .ask
    }
    private var shouldEject: Bool { UserDefaults.standard.object(forKey: Self.ejectKey) as? Bool ?? true }
    private var shouldTrashImage: Bool { UserDefaults.standard.object(forKey: Self.trashKey) as? Bool ?? true }

    // MARK: Lifecycle

    /// Starts or stops listening to match the setting. Nothing runs while it is off or while nothing mounts.
    func sync() {
        if isEnabled, observer == nil {
            observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { note in
                guard let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
                MainActor.assumeIsolated { DMGAutoInstall.shared.volumeMounted(url) }
            }
        } else if !isEnabled, let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            self.observer = nil
        }
    }

    func clearLog() {
        log = []
        UserDefaults.standard.removeObject(forKey: Self.logKey)
    }

    private func append(_ record: Record) {
        log.insert(record, at: 0)
        if log.count > 30 { log.removeLast(log.count - 30) }
        if let data = try? JSONEncoder().encode(log) { UserDefaults.standard.set(data, forKey: Self.logKey) }
    }

    // MARK: Mount handling

    private func volumeMounted(_ volume: URL) {
        let key = volume.resolvingSymlinksInPath().path
        guard !handling.contains(key), Self.isDiskImageVolume(volume) else { return }
        handling.insert(key)
        // One disk image at a time, so two prompts never stack.
        let previous = queue
        queue = Task { [weak self] in
            await previous?.value
            await self?.process(volume: volume)
            self?.handling.remove(key)
        }
    }

    /// Whether the volume is backed by a disk image (the cheap DiskArbitration check; `imagePath` confirms it).
    nonisolated static func isDiskImageVolume(_ volume: URL) -> Bool {
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, volume as CFURL),
              let info = DADiskCopyDescription(disk) as? [String: Any] else { return false }
        let model = info[kDADiskDescriptionDeviceModelKey as String] as? String
        let proto = info[kDADiskDescriptionDeviceProtocolKey as String] as? String
        return model == "Disk Image" || proto == "Virtual Interface"
    }

    /// The .dmg a mounted volume came from, from `hdiutil info`. Nil when it can't be told.
    nonisolated static func imagePath(for volume: URL) async -> String? {
        let target = volume.resolvingSymlinksInPath().path
        guard let result = await run("/usr/bin/hdiutil", ["info", "-plist"], timeout: 15), result.status == 0,
              let plist = try? PropertyListSerialization.propertyList(from: result.output, format: nil) as? [String: Any],
              let images = plist["images"] as? [[String: Any]] else { return nil }
        for image in images {
            let entities = image["system-entities"] as? [[String: Any]] ?? []
            let mounts = entities.compactMap { $0["mount-point"] as? String }.map { URL(filePath: $0).resolvingSymlinksInPath().path }
            if mounts.contains(target) { return image["image-path"] as? String }
        }
        return nil
    }

    // MARK: The install

    enum Found {
        case app(URL)
        case ambiguous(String)
    }

    /// What the disk image holds: one app (alone, or beside an Applications shortcut), or a reason it is unclear.
    nonisolated static func findApp(in volume: URL) -> Found? {
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isPackageKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: volume, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return nil }
        var apps: [URL] = [], packages: [URL] = []
        for item in items {
            let values = try? item.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink == true { continue }   // the Applications shortcut; never followed
            switch item.pathExtension.lowercased() {
            case "app": apps.append(item)
            case "pkg", "mpkg": packages.append(item)
            default: break
            }
        }
        if apps.count > 1 { return .ambiguous(String(localized: "It holds more than one app.")) }
        if apps.count == 1, !packages.isEmpty { return .ambiguous(String(localized: "It holds an app and an installer package.")) }
        if let app = apps.first { return .app(app) }
        if !packages.isEmpty { return .ambiguous(String(localized: "It holds an installer package, which needs the macOS installer.")) }
        return .ambiguous(String(localized: "There is no app at its top level."))
    }

    private func process(volume: URL) async {
        busy = true
        defer { busy = false }
        guard let image = await Self.imagePath(for: volume) else { return }   // not a disk image after all
        let imageName = URL(filePath: image).lastPathComponent
        guard let found = Self.findApp(in: volume) else { return }
        let source: URL
        switch found {
        case .ambiguous(let reason):
            finish(.left, name: imageName, detail: reason + " " + String(localized: "Left open."), symbol: "questionmark.diamond.fill", tint: .orange)
            return
        case .app(let url): source = url
        }

        let info = Bundle(url: source)?.infoDictionary ?? [:]
        let name = source.deletingPathExtension().lastPathComponent
        let version = (info["CFBundleShortVersionString"] as? String) ?? (info["CFBundleVersion"] as? String)
        let bundleID = info["CFBundleIdentifier"] as? String
        let target = Self.destination.appending(path: source.lastPathComponent, directoryHint: .isDirectory)

        // The app is already where it would go (for example a disk image of the Applications folder itself).
        if source.resolvingSymlinksInPath().path.hasPrefix(Self.destination.resolvingSymlinksInPath().path + "/") {
            finish(.skipped, name: name, version: version, detail: String(localized: "Already in Applications."), symbol: "checkmark.circle", tint: .secondary)
            return
        }

        // 1. Trust: a valid signature and a Gatekeeper pass, or the user's say-so.
        let trust = await Self.evaluateTrust(of: source)
        if !trust.isTrusted {
            if untrustedPolicy == .refuse {
                finish(.refused, name: name, version: version, detail: trust.reason + " " + String(localized: "Not installed."), symbol: "exclamationmark.shield.fill", tint: .red)
                return
            }
            let go = confirm(title: String(localized: "Install “\(name)” anyway?"),
                             message: trust.reason + "\n\n" + String(localized: "macOS can't vouch for this app. Only install it if you trust where it came from."),
                             action: String(localized: "Install Anyway"), cancel: String(localized: "Don't Install"), caution: true)
            guard go else {
                finish(.refused, name: name, version: version, detail: trust.reason + " " + String(localized: "You chose not to install it."), symbol: "exclamationmark.shield.fill", tint: .orange)
                return
            }
        }

        // 2. An app that is already there.
        let fm = FileManager.default
        var replacing = false
        if fm.fileExists(atPath: target.path) {
            let old = Bundle(url: target)?.infoDictionary ?? [:]
            let oldVersion = (old["CFBundleShortVersionString"] as? String) ?? (old["CFBundleVersion"] as? String)
            let sameApp = (old["CFBundleIdentifier"] as? String) == bundleID
            let order = Self.compare(version, oldVersion)
            if existingPolicy == .skip {
                finish(.skipped, name: name, version: version, detail: String(localized: "Already installed, so it was left alone."), symbol: "checkmark.circle", tint: .secondary)
                return
            }
            if sameApp, order == .orderedSame, existingPolicy == .replace {
                finish(.skipped, name: name, version: version, detail: String(localized: "This version is already installed."), symbol: "checkmark.circle", tint: .secondary)
                return
            }
            // "Replace it" still asks before downgrading, or before overwriting a different app of the same name.
            if existingPolicy == .ask || !sameApp || order == .orderedAscending {
                var message = String(localized: "“\(name)” is already in Applications")
                if let oldVersion { message += String(localized: " (version \(oldVersion))") }
                message += ". " + String(localized: "The old one will go to the Trash.")
                if !sameApp { message += "\n\n" + String(localized: "The installed app has a different identifier, so it may be a different app with the same name.") }
                if sameApp, order == .orderedAscending { message += "\n\n" + String(localized: "This is an older version than the one installed.") }
                let title = version.map { String(localized: "Replace “\(name)” with version \($0)?") } ?? String(localized: "Replace “\(name)”?")
                guard confirm(title: title, message: message, action: String(localized: "Replace"), cancel: String(localized: "Cancel"), caution: false) else {
                    finish(.skipped, name: name, version: version, detail: String(localized: "You chose not to replace the installed app."), symbol: "xmark.circle", tint: .secondary)
                    return
                }
            }
            if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL?.resolvingSymlinksInPath() == target.resolvingSymlinksInPath() }) {
                finish(.failed, name: name, version: version, detail: String(localized: "The installed copy is running. Quit it and open the disk image again."), symbol: "exclamationmark.triangle.fill", tint: .orange)
                return
            }
            replacing = true
        }

        // 3. Copy, check the copy, swap it in.
        do {
            try await Self.install(source: source, to: target, replacing: replacing)
        } catch {
            finish(.failed, name: name, version: version, detail: (error as? InstallError)?.message ?? error.localizedDescription,
                   symbol: "exclamationmark.triangle.fill", tint: .red)
            return
        }

        // 4. Tidy up: eject, then the .dmg to the Trash.
        var detail = replacing ? String(localized: "Replaced the old version (now in the Trash).") : String(localized: "Installed in Applications.")
        if shouldEject {
            if await eject(volume) {
                if shouldTrashImage {
                    do { try fm.trashItem(at: URL(filePath: image), resultingItemURL: nil); detail += " " + String(localized: "The disk image is in the Trash.") }
                    catch { detail += " " + String(localized: "Couldn't trash the disk image.") }
                }
            } else {
                detail += " " + String(localized: "Couldn't eject the disk image; it's still open.")
            }
        }
        finish(replacing ? .replaced : .installed, name: name, version: version, detail: detail, path: target.path,
               symbol: "arrow.down.app.fill", tint: .green)
    }

    /// Detaches the whole disk image (an APFS image has a container behind the volume that `NSWorkspace`'s eject leaves attached).
    private func eject(_ volume: URL) async -> Bool {
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(1.5)) }   // Finder or Spotlight may still be reading it
            if let result = await Self.run("/usr/bin/hdiutil", ["detach", volume.path], timeout: 30), result.status == 0 { return true }
        }
        return (try? NSWorkspace.shared.unmountAndEjectDevice(at: volume)) != nil
    }

    // MARK: Trust

    struct Trust {
        var signatureValid: Bool
        var gatekeeperAccepted: Bool
        var reason: String
        var isTrusted: Bool { signatureValid && gatekeeperAccepted }
    }

    nonisolated static func evaluateTrust(of app: URL) async -> Trust {
        let signature = checkSignature(app)
        guard signature.valid else { return Trust(signatureValid: false, gatekeeperAccepted: false, reason: signature.reason) }
        let assessed = await run("/usr/sbin/spctl", ["--assess", "--type", "execute", "--verbose=2", app.path], timeout: 60)
        if assessed?.status == 0 { return Trust(signatureValid: true, gatekeeperAccepted: true, reason: "") }
        let text = assessed.map { String(decoding: $0.error + $0.output, as: UTF8.self) } ?? ""
        let why: String
        if text.contains("source=Unnotarized Developer ID") { why = String(localized: "It is signed but was never notarized by Apple.") }
        else if text.contains("no usable signature") { why = String(localized: "It isn't signed.") }
        else { why = String(localized: "Gatekeeper rejected it.") }
        return Trust(signatureValid: true, gatekeeperAccepted: false, reason: why)
    }

    nonisolated static func checkSignature(_ app: URL) -> (valid: Bool, reason: String) {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            return (false, String(localized: "Its code signature couldn't be read."))
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        var error: Unmanaged<CFError>?
        let status = SecStaticCodeCheckValidityWithErrors(code, flags, nil, &error)
        switch status {
        case errSecSuccess: return (true, "")
        case errSecCSUnsigned: return (false, String(localized: "It isn't signed."))
        default: return (false, String(localized: "Its code signature is broken or has been tampered with."))
        }
    }

    // MARK: Copy

    struct InstallError: Error { var message: String }

    /// Copies next to the target, checks the copy, moves the old app to the Trash, then renames the copy into place.
    /// If the swap fails, the old app is put back.
    nonisolated static func install(source: URL, to target: URL, replacing: Bool) async throws {
        let fm = FileManager.default
        let folder = target.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: folder.path) else {
            throw InstallError(message: String(localized: "You can't write to \(folder.path)."))
        }
        let staging = folder.appending(path: ".\(target.lastPathComponent).fluence-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        let copy = await run("/usr/bin/ditto", [source.path, staging.path], timeout: 600)
        guard let copy, copy.status == 0 else {
            try? fm.removeItem(at: staging)
            let detail = copy.map { String(decoding: $0.error, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            throw InstallError(message: String(localized: "The copy failed.") + (detail.isEmpty ? "" : " " + detail))
        }
        // The copy must be as intact as the original.
        guard checkSignature(staging).valid || !checkSignature(source).valid else {
            try? fm.removeItem(at: staging)
            throw InstallError(message: String(localized: "The copy didn't verify, so it was discarded."))
        }
        var trashed: URL?
        if replacing {
            var result: NSURL?
            do { try fm.trashItem(at: target, resultingItemURL: &result) } catch {
                try? fm.removeItem(at: staging)
                throw InstallError(message: String(localized: "Couldn't move the old version to the Trash."))
            }
            trashed = result as URL?
        }
        do {
            try fm.moveItem(at: staging, to: target)
        } catch {
            try? fm.removeItem(at: staging)
            if let trashed { try? fm.moveItem(at: trashed, to: target) }
            throw InstallError(message: String(localized: "Couldn't put the new version in place; the old one was restored."))
        }
    }

    nonisolated static func compare(_ a: String?, _ b: String?) -> ComparisonResult {
        guard let a, let b else { return .orderedSame }
        return a.compare(b, options: .numeric)
    }

    // MARK: Feedback

    private func finish(_ outcome: Record.Outcome, name: String, version: String? = nil, detail: String, path: String? = nil, symbol: String, tint: Color) {
        append(Record(name: name, version: version, outcome: outcome, detail: detail, path: path, date: Date()))
        let headline: String
        switch outcome {
        case .installed: headline = String(localized: "Installed \(name)")
        case .replaced: headline = String(localized: "Updated \(name)")
        case .skipped: headline = String(localized: "Skipped \(name)")
        case .refused: headline = String(localized: "Didn't install \(name)")
        case .failed: headline = String(localized: "Couldn't install \(name)")
        case .left: headline = String(localized: "\(name) left open")
        }
        if CommandLine.arguments.contains("--dmginstall-print") { print("dmginstall: \(outcome.rawValue) | \(name) | \(detail)") }
        if NotchPreferences.shared.data.enabled {
            NotchActivityCenter.shared.flash(symbol: symbol, text: headline, tint: tint, duration: outcome == .installed || outcome == .replaced ? 3 : 4.5)
        } else {
            notify(title: headline, body: detail)
        }
    }

    private func notify(title: String, body: String) {
        guard !CommandLine.arguments.contains("--skip-notification-prompt") else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    private func confirm(title: String, message: String, action: String, cancel: String, caution: Bool) -> Bool {
        if let answer = Self.autoAnswer { return answer }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = caution ? .warning : .informational
        // For an untrusted app the safe answer is the default button, so a stray Return never installs it.
        if caution {
            alert.addButton(withTitle: cancel)
            alert.addButton(withTitle: action).hasDestructiveAction = true
        } else {
            alert.addButton(withTitle: action)
            alert.addButton(withTitle: cancel)
        }
        NSApp.activate()
        return alert.runModal() == (caution ? .alertSecondButtonReturn : .alertFirstButtonReturn)
    }

    // MARK: Processes

    struct Output { var status: Int32; var output: Data; var error: Data }

    /// Runs a command-line tool off the main thread. Nil if it couldn't start or ran past the timeout.
    nonisolated static func run(_ path: String, _ arguments: [String], timeout: TimeInterval) async -> Output? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(filePath: path)
                process.arguments = arguments
                let out = Pipe(), err = Pipe()
                process.standardOutput = out
                process.standardError = err
                do { try process.run() } catch { continuation.resume(returning: nil); return }
                let timedOut = Flag()
                let watchdog = DispatchWorkItem { timedOut.set(); process.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
                // Drain stderr on its own thread so neither pipe can fill and stall the tool.
                let errBox = DataBox()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async { errBox.data = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                process.waitUntilExit()
                watchdog.cancel()
                continuation.resume(returning: timedOut.value ? nil : Output(status: process.terminationStatus, output: data, error: errBox.data))
            }
        }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        func set() { lock.lock(); flag = true; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    }

    private final class DataBox: @unchecked Sendable { var data = Data() }
}
