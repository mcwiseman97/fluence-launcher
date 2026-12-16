import AppKit

/// AppleScript commands (see App/Resources/FluenceDock.sdef). Scripting runs on the main thread.
private func onMain<T: Sendable>(_ body: @MainActor () -> T) -> T { MainActor.assumeIsolated { body() } }

@objc(FDScriptSwitchProfile) final class FDScriptSwitchProfile: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let name = (directParameter as? String) ?? ""
        let ok: Bool = onMain {
            let store = FDStore.shared
            guard let p = store.profiles.first(where: { $0.enabled && $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return false }
            store.activeProfileID = p.id
            return true
        }
        return ok
    }
}

@objc(FDScriptNextProfile) final class FDScriptNextProfile: NSScriptCommand {
    override func performDefaultImplementation() -> Any? { onMain { FDStore.shared.cycleProfile() }; return nil }
}

@objc(FDScriptListProfiles) final class FDScriptListProfiles: NSScriptCommand {
    override func performDefaultImplementation() -> Any? { let r: String = onMain { FDStore.shared.profiles.filter(\.enabled).map(\.name).joined(separator: "\n") }; return r }
}

@objc(FDScriptListWindows) final class FDScriptListWindows: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let r: String = onMain {
            var lines: [String] = []
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != getpid() {
                for w in FDWindowService.windows(for: app, settings: FDStore.shared.s) { lines.append("\(app.localizedName ?? "App"): \(w.title)") }
            }
            return lines.joined(separator: "\n")
        }
        return r
    }
}

@objc(FDScriptHideActive) final class FDScriptHideActive: NSScriptCommand {
    override func performDefaultImplementation() -> Any? { _ = onMain { NSWorkspace.shared.frontmostApplication?.hide() }; return nil }
}

@objc(FDScriptShowSwitcher) final class FDScriptShowSwitcher: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        onMain {
            var wins: [FDWindow] = []
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != getpid() {
                wins += FDWindowService.windows(for: app, settings: FDStore.shared.s)
            }
            FDController.shared.features.previews.showList(wins, settings: FDStore.shared.s, mode: .switcher, selected: wins.first?.id)
            FDController.shared.features.previews.scheduleHide(after: 8)
        }
        return nil
    }
}

@objc(FDScriptToggleHidden) final class FDScriptToggleHidden: NSScriptCommand {
    override func performDefaultImplementation() -> Any? { onMain { FDController.shared.toggleHiddenManually() }; return nil }
}

@objc(FDScriptControlCenter) final class FDScriptControlCenter: NSScriptCommand {
    override func performDefaultImplementation() -> Any? { onMain { FDController.shared.toggleControlCenter() }; return nil }
}
