import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

/// Runs Smart Rename's engine, file operations, journal and readers on scratch files and logs PASS / FAIL for each.
/// It uses its own journal inside the folder it is given, so nothing real is read or written.
@MainActor
enum SmartRenameSelfTest {
    static func run(in folder: URL) {
        let fm = FileManager.default
        var failures = 0
        func log(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { failures += 1 }
            NSLog("smart-rename-selftest: %@ %@ %@", ok ? "PASS" : "FAIL", name, detail)
        }
        try? fm.removeItem(at: folder)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        func make(_ name: String, in dir: URL? = nil, text: String? = nil) -> URL {
            let url = (dir ?? folder).appendingPathComponent(name)
            try? (text ?? name).write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        func file(_ url: URL) -> RenameFile { SmartRenameModel.describe(url)! }
        func names(_ rows: [RenameRow]) -> [String] { rows.map(\.newName) }

        // --- Pattern, counter, case, sanitising (pure)
        let a = make("Holiday Photo.JPG"), b = make("notes.txt"), c = make("report final.pdf")
        var settings = RenameSettings()
        settings.pattern = "Trip {n:3}"
        var rows = RenamePlanner.plan(files: [a, b, c].map(file), settings: settings, excluded: [])
        log("counter pads", names(rows) == ["Trip 001.JPG", "Trip 002.txt", "Trip 003.pdf"], names(rows).joined(separator: ","))
        settings.counterStart = 10; settings.counterStep = 5; settings.pattern = "{n}-{name}"
        rows = RenamePlanner.plan(files: [a, b].map(file), settings: settings, excluded: [])
        log("counter start and step", names(rows) == ["10-Holiday Photo.JPG", "15-notes.txt"], names(rows).joined(separator: ","))
        settings = RenameSettings(); settings.nameCase = .kebab; settings.extensionCase = .lower
        rows = RenamePlanner.plan(files: [a, c].map(file), settings: settings, excluded: [])
        log("kebab and lower extension", names(rows) == ["holiday-photo.jpg", "report-final.pdf"], names(rows).joined(separator: ","))
        settings.nameCase = .title
        rows = RenamePlanner.plan(files: [file(c)], settings: settings, excluded: [])
        log("title case", names(rows) == ["Report Final.pdf"], names(rows).joined(separator: ","))
        settings = RenameSettings(); settings.find = "photo"; settings.replace = "pic"
        rows = RenamePlanner.plan(files: [file(a)], settings: settings, excluded: [])
        log("find and replace is case-insensitive", names(rows) == ["Holiday pic.JPG"], names(rows).joined(separator: ","))
        settings.matchCase = true
        rows = RenamePlanner.plan(files: [file(a)], settings: settings, excluded: [])
        log("match case respected", rows[0].status == .unchanged, "\(rows[0].status)")
        settings = RenameSettings(); settings.useRegex = true; settings.find = #"(\w+) (\w+)"#; settings.replace = "$2 $1"
        rows = RenamePlanner.plan(files: [file(a)], settings: settings, excluded: [])
        log("regex with groups", names(rows) == ["Photo Holiday.JPG"], names(rows).joined(separator: ","))
        settings.find = "(unclosed"
        log("bad regex reported", RenamePlanner.problem(in: settings) != nil)
        settings.find = "(a+)+$"; settings.replace = ""
        let slow = make(String(repeating: "a", count: 40) + "b.txt")
        let started = Date()
        rows = RenamePlanner.plan(files: [file(slow)], settings: settings, excluded: [], deadline: Date().addingTimeInterval(0.4))
        let elapsed = Date().timeIntervalSince(started)
        log("catastrophic regex is stopped", elapsed < 3 && { if case .problem = rows[0].status { true } else { false } }(), String(format: "%.2fs %@", elapsed, "\(rows[0].status)"))
        log("sanitize", RenamePlanner.sanitize("a/b:c\u{0007}d ", hidden: false) == "a-b-cd" && RenamePlanner.sanitize("..hidden", hidden: false) == "hidden" && RenamePlanner.sanitize(".env", hidden: true) == ".env")
        log("long names clamp", RenamePlanner.clamp(stem: String(repeating: "é", count: 200), ext: "txt").utf8.count + 4 <= 255)
        log("unknown tokens spotted", RenameTokens.unknown(in: "{name} {nope} {date:yyyy}") == ["nope"])

        // --- Dates, EXIF
        let photo = folder.appendingPathComponent("IMG_0001.jpg")
        let image = NSImage(size: NSSize(width: 64, height: 48), flipped: false) { rect in NSColor.orange.setFill(); rect.fill(); return true }
        if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let cg = rep.cgImage,
           let dest = CGImageDestinationCreateWithURL(photo as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
            let props: [CFString: Any] = [
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2024:03:09 14:22:05", kCGImagePropertyExifLensModel: "Test Lens 35mm"],
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Apple", kCGImagePropertyTIFFModel: "Apple iPhone 15 Pro"],
            ]
            CGImageDestinationAddImage(dest, cg, props as CFDictionary)
            CGImageDestinationFinalize(dest)
        }
        Task {
            var photoFile = file(photo)
            photoFile.meta = await RenameMetadataReader.read(photo)
            settings = RenameSettings(); settings.pattern = "{taken:yyyy-MM-dd HH.mm.ss} {camera}"
            rows = RenamePlanner.plan(files: [photoFile], settings: settings, excluded: [])
            log("EXIF date and camera", names(rows) == ["2024-03-09 14.22.05 Apple iPhone 15 Pro.jpg"], names(rows).joined(separator: ","))
            settings.pattern = "{size} {lens}"
            rows = RenamePlanner.plan(files: [photoFile], settings: settings, excluded: [])
            log("dimensions and lens", names(rows) == ["64x48 Test Lens 35mm.jpg"], names(rows).joined(separator: ","))
            var plain = file(b)
            plain.meta = await RenameMetadataReader.read(b)
            settings.pattern = "{taken}"
            rows = RenamePlanner.plan(files: [plain], settings: settings, excluded: [])
            log("missing metadata is a problem, not a guess", { if case .problem = rows[0].status { true } else { false } }(), "\(rows[0].status)")
            settings.pattern = "{date:yyyy}"
            rows = RenamePlanner.plan(files: [plain], settings: settings, excluded: [])
            log("date falls back to created", rows[0].status == .ready, names(rows).joined(separator: ","))

            // --- OCR
            let scan = folder.appendingPathComponent("scan0007.png")
            let canvas = NSImage(size: NSSize(width: 1000, height: 400), flipped: false) { rect in
                NSColor.white.setFill(); rect.fill()
                let big: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 72), .foregroundColor: NSColor.black]
                let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor.darkGray]
                "Quarterly Invoice".draw(at: NSPoint(x: 60, y: 260), withAttributes: big)
                "Payment due within thirty days of receipt".draw(at: NSPoint(x: 60, y: 150), withAttributes: small)
                return true
            }
            if let tiff = canvas.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) { try? rep.representation(using: .png, properties: [:])?.write(to: scan) }
            let ocrStarted = Date()
            let text = await Task.detached { RenameMetadataReader.readText(scan) }.value
            log("OCR timing", Date().timeIntervalSince(ocrStarted) < 6, String(format: "first read %.2fs", Date().timeIntervalSince(ocrStarted)))
            let blank = Date()
            _ = await Task.detached { RenameMetadataReader.readText(photo) }.value
            log("OCR on a blank photo", Date().timeIntervalSince(blank) < 3, String(format: "%.2fs", Date().timeIntervalSince(blank)))
            let again = Date()
            _ = await Task.detached { RenameMetadataReader.readText(scan) }.value
            log("OCR timing (warm)", Date().timeIntervalSince(again) < 3, String(format: "second read %.2fs", Date().timeIntervalSince(again)))
            log("OCR reads the title line", text?.title?.lowercased().contains("invoice") == true, text?.title ?? "nil")
            var scanFile = file(scan)
            scanFile.meta.ocrTitle = text?.title; scanFile.meta.ocrText = text?.all; scanFile.meta.ocrDone = true
            settings = RenameSettings(); settings.pattern = "{text}"
            rows = RenamePlanner.plan(files: [scanFile], settings: settings, excluded: [])
            log("OCR name", rows[0].newName.lowercased().contains("quarterly invoice") && rows[0].newName.hasSuffix(".png"), rows[0].newName)
            settings.pattern = "{words:2}"
            rows = RenamePlanner.plan(files: [scanFile], settings: settings, excluded: [])
            log("OCR words", rows[0].newName.lowercased().hasPrefix("quarterly"), rows[0].newName)

            // --- Conflicts and file operations, in their own folder
            let work = folder.appendingPathComponent("work")
            try? fm.createDirectory(at: work, withIntermediateDirectories: true)
            let journalURL = folder.appendingPathComponent("journal.json")
            let journal = RenameJournal(url: journalURL)
            let model = SmartRenameModel(journal: journal, persist: false)

            @MainActor func apply(_ files: [URL], _ configure: (inout RenameSettings) -> Void) async -> (rows: [RenameRow], outcome: RenameFileOps.Outcome, batch: UUID?) {
                var s = RenameSettings(); configure(&s)
                let planned = RenamePlanner.plan(files: files.map(file), settings: s, excluded: [])
                let jobs = planned.filter { $0.status.willRename }.map {
                    RenameFileOps.Job(from: $0.file.url, to: $0.file.folder.appendingPathComponent($0.newName), identity: $0.file.identity)
                }
                let id = jobs.isEmpty ? nil : journal.begin(jobs.map { RenameRecord(from: $0.from.path, to: $0.to.path, identity: $0.identity) })
                let outcome = RenameFileOps.run(jobs, journal: { _ in })
                if let id { journal.finish(id, records: outcome.done) }
                return (planned, outcome, id)
            }
            func list() -> [String] { ((try? fm.contentsOfDirectory(atPath: work.path)) ?? []).sorted() }

            // duplicates get numbers; nothing is overwritten
            let w1 = make("one.txt", in: work, text: "ONE"), w2 = make("two.txt", in: work, text: "TWO"), w3 = make("three.txt", in: work, text: "THREE")
            var result = await apply([w1, w2, w3]) { $0.pattern = "same" }
            log("duplicate names are numbered", list() == ["same 2.txt", "same 3.txt", "same.txt"], list().joined(separator: ","))
            log("contents travel with the files", (try? String(contentsOf: work.appendingPathComponent("same.txt"))) == "ONE" && (try? String(contentsOf: work.appendingPathComponent("same 3.txt"))) == "THREE")

            // undo restores everything, including from a fresh journal read (as after a relaunch)
            let reopened = RenameJournal(url: journalURL)
            log("journal persists", reopened.batches.first?.records.count == 3, "\(reopened.batches.count) batches")
            if let batch = reopened.batches.first {
                let undone = RenameFileOps.undo(batch.records)
                reopened.settle(batch.id, remaining: undone.left)
                log("undo after relaunch", list() == ["one.txt", "three.txt", "two.txt"] && undone.left.isEmpty, list().joined(separator: ","))
            }
            log("journal empties after undo", RenameJournal(url: journalURL).batches.isEmpty)

            // a target that exists is never replaced
            _ = make("taken.txt", in: work, text: "KEEP")
            result = await apply([w1], { $0.pattern = "taken"; $0.numberDuplicates = false })
            log("existing file blocks the row", { if case .conflict = result.rows[0].status { true } else { false } }(), "\(result.rows[0].status)")
            log("existing file untouched", (try? String(contentsOf: work.appendingPathComponent("taken.txt"))) == "KEEP" && fm.fileExists(atPath: w1.path))
            result = await apply([w1], { $0.pattern = "taken" })
            log("existing name is numbered", result.rows[0].newName == "taken 2.txt" && fm.fileExists(atPath: work.appendingPathComponent("taken 2.txt").path), result.rows[0].newName)
            // a name that appears after the preview is caught at the last moment
            let w1b = work.appendingPathComponent("taken 2.txt")
            let race = RenameFileOps.run([.init(from: w1b, to: work.appendingPathComponent("taken.txt"), identity: RenameFileOps.identity(of: w1b.path))], journal: { _ in })
            log("race: no overwrite", race.done.isEmpty && (try? String(contentsOf: work.appendingPathComponent("taken.txt"))) == "KEEP", race.skipped.first?.reason ?? "")

            // swaps and chains
            let sa = make("a.txt", in: work, text: "A"), sb = make("b.txt", in: work, text: "B")
            var swap = RenameFileOps.run([.init(from: sa, to: work.appendingPathComponent("b.txt"), identity: nil), .init(from: sb, to: work.appendingPathComponent("a.txt"), identity: nil)], journal: { _ in })
            log("swap a and b", swap.done.count == 2 && (try? String(contentsOf: sa)) == "B" && (try? String(contentsOf: sb)) == "A", "\(swap.skipped.map(\.reason))")
            let sc = work.appendingPathComponent("c.txt")
            swap = RenameFileOps.run([.init(from: sa, to: sb, identity: nil), .init(from: sb, to: sc, identity: nil)], journal: { _ in })
            log("chain a→b, b→c", swap.done.count == 2 && (try? String(contentsOf: sc)) == "A" && (try? String(contentsOf: sb)) == "B", "\(swap.skipped.map(\.reason))")
            // the plan itself allows a chain: planning a numbered set where names move into each other
            let n1 = make("1.txt", in: work, text: "n1"), n2 = make("2.txt", in: work, text: "n2")
            result = await apply([n1, n2]) { $0.pattern = "{n}"; $0.counterStart = 2 }
            log("renumbering 1,2 → 2,3 works without clashes", result.outcome.done.count == 2 && (try? String(contentsOf: work.appendingPathComponent("2.txt"))) == "n1" && (try? String(contentsOf: work.appendingPathComponent("3.txt"))) == "n2", "\(list())")

            // case-only change
            let cs = make("Camera.TXT", in: work, text: "CS")
            result = await apply([cs]) { $0.nameCase = .lower; $0.extensionCase = .lower }
            log("case-only rename", list().contains("camera.txt") && !list().contains("Camera.TXT"), list().joined(separator: ","))

            // validation
            log("system paths refused", RenameFileOps.blockReason(for: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")) != nil && RenameFileOps.blockReason(for: URL(fileURLWithPath: "/Applications/Safari.app/Contents/Info.plist")) != nil)
            let bad = RenameFileOps.run([.init(from: cs, to: work.appendingPathComponent("sub/escape.txt"), identity: nil)], journal: { _ in })
            log("names cannot leave the folder", bad.done.isEmpty && !bad.skipped.isEmpty, bad.skipped.first?.reason ?? "")
            let moved = RenameFileOps.run([.init(from: work.appendingPathComponent("camera.txt"), to: folder.appendingPathComponent("camera.txt"), identity: nil)], journal: { _ in })
            log("files stay in their folder", moved.done.isEmpty, moved.skipped.first?.reason ?? "")
            let swapped = make("swap.txt", in: work, text: "x")
            let wrong = RenameFileOps.run([.init(from: swapped, to: work.appendingPathComponent("swap2.txt"), identity: FileIdentity(device: 1, inode: 1))], journal: { _ in })
            log("a swapped-out file is refused", wrong.done.isEmpty, wrong.skipped.first?.reason ?? "")

            // undo skips files that changed
            let u1 = make("u1.txt", in: work, text: "u1"), u2 = make("u2.txt", in: work, text: "u2")
            result = await apply([u1, u2]) { $0.pattern = "undo-{n}" }
            try? fm.removeItem(at: work.appendingPathComponent("undo-2.txt"))
            if let id = result.batch, let batch = journal.batches.first(where: { $0.id == id }) {
                let undone = RenameFileOps.undo(batch.records)
                log("undo leaves changed files alone", undone.restored.count == 1 && undone.left.count == 1 && fm.fileExists(atPath: u1.path), "\(undone.skipped.map(\.reason))")
            }

            // the model, end to end
            let m1 = make("m1.txt", in: work, text: "m1"), m2 = make("m2.txt", in: work, text: "m2")
            model.add([m1, m2])
            model.settings.pattern = "model-{n:2}"
            try? await Task.sleep(for: .milliseconds(400))
            log("model plans", model.rows.map(\.newName) == ["model-01.txt", "model-02.txt"], model.rows.map(\.newName).joined(separator: ","))
            model.apply()
            try? await Task.sleep(for: .milliseconds(600))
            log("model renames", fm.fileExists(atPath: work.appendingPathComponent("model-01.txt").path) && model.banner?.kind == .success, model.banner?.text ?? "nil")
            if let batch = model.lastBatch { model.undo(batch) }
            try? await Task.sleep(for: .milliseconds(600))
            log("model undoes", fm.fileExists(atPath: m1.path) && fm.fileExists(atPath: m2.path), list().joined(separator: ","))

            NSLog("smart-rename-selftest: DONE failures=%d", failures)
            NSApp.terminate(nil)
        }
    }
}

/// Test runs: `--smart-rename-window <files…>` shows the screen in an ordinary window (the launcher panel closes the
/// moment another app takes focus, which makes it hard to drive), with those files loaded.
@MainActor
enum SmartRenameTestWindow {
    private static var window: NSWindow?

    static func show(paths: [String], navigation: LauncherNavigation) {
        SmartRenameModel.shared.add(paths.map { URL(fileURLWithPath: $0) })
        let root = SmartRenameScreen(dismiss: {})
            .environment(navigation)
            .padding(24)
            .frame(width: 720 + 48, height: 460 + 48)
            .background(.regularMaterial)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 768, height: 508), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Smart Rename test"
        window.contentView = NSHostingView(rootView: root)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        Self.window = window
    }

    /// Test runs: `--smart-rename-script <folder>` (with the window) walks through patterns, conflicts, a rename and an
    /// undo, saving a picture of the window after each step.
    static func script(into folder: URL) {
        Task {
            try? await Task.sleep(for: .seconds(3))
            let model = SmartRenameModel.shared
            @MainActor func snap(_ name: String) {
                guard let view = window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: rep)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
                NSLog("smart-rename-script: %@ rows=%@", name, model.rows.map { $0.oldName + "→" + $0.newName + "[" + "\($0.status)" + "]" }.joined(separator: " | "))
            }
            @MainActor func step(_ name: String, wait: Double = 1.2, _ change: () -> Void) async {
                change()
                try? await Task.sleep(for: .seconds(wait))
                snap(name)
            }
            await step("1-exif") { model.settings.pattern = "{taken:yyyy-MM-dd HH.mm.ss} {n:2}" }
            await step("2-ocr", wait: 0.5) { model.settings.pattern = "{date:yyyy-MM-dd} {text}" }
            let ocrStart = Date()
            while model.ocrProgress != nil, Date().timeIntervalSince(ocrStart) < 40 { try? await Task.sleep(for: .milliseconds(200)) }
            NSLog("smart-rename-script: OCR took %.1fs", Date().timeIntervalSince(ocrStart))
            await step("2b-ocr-done", wait: 0.8) {}
            await step("3-kebab") { model.settings.pattern = "{name}"; model.settings.nameCase = .kebab }
            await step("4-conflict") { model.settings.nameCase = .asIs; model.settings.pattern = "same"; model.settings.numberDuplicates = false }
            await step("5-numbered") { model.settings.numberDuplicates = true }
            await step("6-regex") { model.settings.pattern = "{name}"; model.settings.useRegex = true; model.settings.find = "(\\w+) (\\w+)"; model.settings.replace = "$2-$1" }
            await step("7-left-out") { model.settings.useRegex = false; model.settings.find = ""; model.settings.pattern = "File {n:3}"; if let first = model.rows.first { model.toggle(first.id) } }
            await step("8-renamed", wait: 2) { model.apply() }
            await step("9-undone", wait: 2) { if let batch = model.lastBatch { model.undo(batch) } }
            NSLog("smart-rename-script: DONE")
        }
    }
}
