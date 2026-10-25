import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Saves the document as a web page or a PDF. Both are built from a fresh render of the text, so they never show a preview
/// that is a keystroke behind, and neither contains a script.
@MainActor
enum MarkdownExport {
    static func renderedPage(for c: MarkdownController, forPrint: Bool) -> String {
        let options = MDOptions(baseDirectory: c.fileURL?.deletingLastPathComponent(), allowRemoteImages: c.remoteImagesAllowed,
                                embedLocalImages: MDPrefs.bool(MDPrefs.localImagesKey, true))
        let output = MarkdownEngine.render(c.text, options: options)
        let width = MarkdownPage.Width(rawValue: UserDefaults.standard.string(forKey: MDPrefs.widthKey) ?? "") ?? .comfortable
        let serif = UserDefaults.standard.bool(forKey: MDPrefs.serifKey)
        let title = output.title ?? c.fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
        return MarkdownPage.exportDocument(title: title, output: output, includeProperties: MDPrefs.bool(MDPrefs.exportPropertiesKey, false),
                                           remoteImages: c.remoteImagesAllowed, width: forPrint ? .full : width, serif: serif, forcedLight: forPrint)
    }

    private static func baseName(_ c: MarkdownController) -> String {
        c.fileURL?.deletingPathExtension().lastPathComponent ?? (c.output.title.map { $0.replacingOccurrences(of: "/", with: "-") } ?? "Untitled")
    }

    // MARK: HTML

    static func exportHTML(_ c: MarkdownController) async {
        let page = renderedPage(for: c, forPrint: false)
        let name = baseName(c) + ".html"
        let folder = c.fileURL?.deletingLastPathComponent()
        let ok: Bool? = await MDDialogs.run {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.html]
            panel.nameFieldStringValue = name
            panel.canCreateDirectories = true
            if let folder { panel.directoryURL = folder }
            panel.message = "Export the document as a web page. Pictures from next to the file are included in it."
            guard panel.runModal() == .OK, let url = panel.url else { return nil }
            return (try? Data(page.utf8).write(to: url, options: .atomic)) != nil
        }
        if let ok { c.navigation?.show(ok ? "Exported the web page" : "Couldn’t export the web page") }
    }

    static func copyHTML(_ c: MarkdownController) {
        let options = MDOptions(baseDirectory: c.fileURL?.deletingLastPathComponent(), allowRemoteImages: c.remoteImagesAllowed,
                                embedLocalImages: MDPrefs.bool(MDPrefs.localImagesKey, true))
        let body = MarkdownEngine.render(c.text, options: options).html
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(body, forType: .string)
        pasteboard.setString(body, forType: .html)
        c.navigation?.show("Copied the HTML")
    }

    // MARK: PDF

    static func exportPDF(_ c: MarkdownController) async {
        let page = renderedPage(for: c, forPrint: true)
        let name = baseName(c) + ".pdf"
        let folder = c.fileURL?.deletingLastPathComponent()
        let url: URL? = await MDDialogs.run {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = name
            panel.canCreateDirectories = true
            if let folder { panel.directoryURL = folder }
            panel.message = "Export the document as a PDF."
            return panel.runModal() == .OK ? panel.url : nil
        }
        guard let url else { return }
        let ok = await writePDF(html: page, to: url)
        c.navigation?.show(ok ? "Exported the PDF" : "Couldn’t export the PDF")
    }

    static func paperSize() -> NSSize {
        switch UserDefaults.standard.string(forKey: MDPrefs.paperKey) {
        case "letter": return NSSize(width: 612, height: 792)
        case "a4": return NSSize(width: 595.28, height: 841.89)
        default: return Locale.current.region?.identifier == "US" || Locale.current.region?.identifier == "CA" ? NSSize(width: 612, height: 792) : NSSize(width: 595.28, height: 841.89)
        }
    }

    /// Prints the page to a file with the print system, so text stays text, pages break between lines and links keep working.
    static func writePDF(html: String, to url: URL) async -> Bool {
        let paper = paperSize()
        let margin: CGFloat = 54
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: paper.width - margin * 2, height: paper.height - margin * 2), configuration: configuration)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: paper.width, height: paper.height), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        let loader = PrintLoader()
        web.navigationDelegate = loader
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            loader.finished = { continuation.resume() }
            web.loadHTMLString(html, baseURL: URL(string: "https://preview.invalid/"))
        }
        try? await Task.sleep(for: .milliseconds(150))

        try? FileManager.default.removeItem(at: url)
        let info = NSPrintInfo(dictionary: [.jobDisposition: NSPrintInfo.JobDisposition.save, .jobSavingURL: url])
        info.paperSize = paper
        info.topMargin = margin; info.bottomMargin = margin; info.leftMargin = margin; info.rightMargin = margin
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        let operation = web.printOperation(with: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        operation.view?.frame = NSRect(x: 0, y: 0, width: paper.width - margin * 2, height: paper.height - margin * 2)
        var runner: PrintRunner?
        let finished: Bool = await withCheckedContinuation { continuation in
            let r = PrintRunner { continuation.resume(returning: $0) }
            runner = r
            operation.runModal(for: window, delegate: r, didRun: #selector(PrintRunner.operationDidRun(_:success:contextInfo:)), contextInfo: nil)
        }
        withExtendedLifetime(runner) {}
        window.close()
        guard finished, let document = PDFDocument(url: url), document.pageCount > 0 else { return false }
        return true
    }

    private final class PrintLoader: NSObject, WKNavigationDelegate {
        var finished: (() -> Void)?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished?(); finished = nil }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finished?(); finished = nil }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finished?(); finished = nil }
    }

    private final class PrintRunner: NSObject {
        let done: (Bool) -> Void
        init(done: @escaping (Bool) -> Void) { self.done = done }
        @objc func operationDidRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) { done(success) }
    }
}
