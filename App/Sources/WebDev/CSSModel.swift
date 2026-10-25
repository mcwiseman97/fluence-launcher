import Foundation
import Observation

struct WDPaletteEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var hex: String
}

struct WDCSSState: Codable {
    var html: String
    var css: String
    var color = "#4F46E5"
    var foreground = "#1D1D1F"
    var background = "#FFFFFF"
    var palette: [WDPaletteEntry] = []
    var prefix = "color"
    var easing = "cubic-bezier(0.34, 1.56, 0.64, 1)"
}

enum WDCSSDefaults {
    static let html = """
    <main class="stage">
      <article class="card">
        <h2>Hover me</h2>
        <p>Edit the CSS and the preview updates as you type.</p>
        <button class="btn">Press me</button>
      </article>
    </main>
    """

    static let css = """
    :root {
      --ease: cubic-bezier(0.34, 1.56, 0.64, 1);
      --accent: #4f46e5;
    }

    * { box-sizing: border-box; }

    body {
      margin: 0;
      min-height: 100vh;
      display: grid;
      place-items: center;
      font-family: system-ui, sans-serif;
      background: #f5f5f7;
      color: #1d1d1f;
    }

    .card {
      width: min(80%, 320px);
      padding: 1.5rem;
      border-radius: 1rem;
      background: white;
      box-shadow: 0 8px 30px rgb(0 0 0 / 0.12);
      transition: transform 0.4s var(--ease), box-shadow 0.4s var(--ease);

      &:hover {
        transform: translateY(-6px) scale(1.02);
        box-shadow: 0 18px 40px rgb(0 0 0 / 0.18);
      }

      h2 { margin: 0 0 0.5rem; }
      p { margin: 0 0 1rem; color: #555; }

      .btn {
        padding: 0.6rem 1rem;
        border: 0;
        border-radius: 0.6rem;
        background: var(--accent);
        color: white;
        font: inherit;
        cursor: pointer;
        transition: scale 0.2s var(--ease), filter 0.2s;

        &:hover { filter: brightness(1.1); }
        &:active { scale: 0.95; }
      }
    }
    """
}

@MainActor
@Observable
final class WDCSSModel {
    static let shared = WDCSSModel()
    private let file = WDJSONFile<WDCSSState>(name: "css-state.json", fallback: WDCSSState(html: WDCSSDefaults.html, css: WDCSSDefaults.css))
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    var state: WDCSSState { didSet { scheduleSave() } }

    init() { state = file.load() }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [state, file] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            file.save(state)
        }
    }

    var color: WDColor {
        get { WDColor(css: state.color) ?? WDColor(hex6: 0x4F46E5) }
        set { state.color = newValue.hex }
    }
    var foreground: WDColor {
        get { WDColor(css: state.foreground) ?? WDColor(hex6: 0x1D1D1F) }
        set { state.foreground = newValue.hex }
    }
    var background: WDColor {
        get { WDColor(css: state.background) ?? WDColor(hex6: 0xFFFFFF) }
        set { state.background = newValue.hex }
    }

    /// Sets (or adds) a custom property in the playground's :root.
    func setRootVariable(_ name: String, _ value: String) {
        let pattern = "\(NSRegularExpression.escapedPattern(for: name))\\s*:[^;]+;"
        if let range = state.css.range(of: pattern, options: .regularExpression) {
            state.css.replaceSubrange(range, with: "\(name): \(value);")
        } else if let root = state.css.range(of: ":root\\s*\\{", options: .regularExpression) {
            state.css.insert(contentsOf: "\n  \(name): \(value);", at: root.upperBound)
        } else {
            state.css = ":root {\n  \(name): \(value);\n}\n\n" + state.css
        }
    }

    func prependToCSS(_ block: String) {
        state.css = block.wdTrimmed + "\n\n" + state.css
    }

    func previewDocument(html: String? = nil, css: String? = nil) -> String {
        let safeCSS = (css ?? state.css).replacingOccurrences(of: "</style", with: "<\\/style", options: .caseInsensitive)
        return """
        <!doctype html><html lang="en"><head><meta charset="utf-8">\
        <meta name="viewport" content="width=device-width, initial-scale=1">\
        <style>\(safeCSS)</style></head><body>\(html ?? state.html)</body></html>
        """
    }
}
