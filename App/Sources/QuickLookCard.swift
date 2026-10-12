import AppKit
import QuickLookUI
import SwiftUI

/// A file's Quick Look preview, shown over the launcher. Esc or ⌘Y closes it.
struct QuickLookCard: View {
    let url: URL
    let close: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 0) {
                    Text(url.lastPathComponent).font(.headline).lineLimit(1)
                    Text(url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
                Spacer()
                Button { NSWorkspace.shared.activateFileViewerSelecting([url]); close() } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.plain).help("Show in Finder").accessibilityLabel("Show in Finder")
                Button(action: close) { Image(systemName: "xmark.circle.fill").font(.title3) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Close preview")
                    .accessibilityIdentifier("quicklook-close")
            }
            QuickLookRepresentable(url: url)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityIdentifier("quicklook-preview")
        }
        .padding(14)
        .background { FrostedSurface(cornerRadius: 24) }
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
    }
}

private struct QuickLookRepresentable: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.autostarts = true
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) as URL? != url { view.previewItem = url as NSURL }
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) {
        view.close()
    }
}
