import Foundation

/// The pages the preview and the exports are made of. No script is ever part of a page: the preview is updated from the
/// app, and an exported file works the same in any browser with scripts switched off.
enum MarkdownPage {
    enum Width: String, CaseIterable {
        case comfortable, wide, full
        var css: String { switch self { case .comfortable: "46rem"; case .wide: "64rem"; case .full: "none" } }
        var title: String { switch self { case .comfortable: "Comfortable"; case .wide: "Wide"; case .full: "Full width" } }
    }

    static let css = #"""
    :root{color-scheme:light dark;--fg:#1d1d1f;--muted:#6e6e73;--bg:#ffffff;--soft:rgba(0,0,0,.045);--line:rgba(0,0,0,.11);--accent:#0a64d8;--accent-soft:rgba(10,100,216,.10);--mark:#fff3a3;
    --note:#0a64d8;--tip:#1a7f37;--important:#8250df;--warning:#9a6700;--caution:#cf222e;
    --tk-c:#6a737d;--tk-s:#b4372a;--tk-n:#1f6fb2;--tk-k:#8a2bb5;--tk-f:#6639ba;--tk-t:#0b7a5b;--tk-a:#953800;--tk-p:#0550ae;
    --measure:46rem;--font:-apple-system,BlinkMacSystemFont,"SF Pro Text","Helvetica Neue",sans-serif;--mono:ui-monospace,"SF Mono",Menlo,monospace;--size:16px}
    @media (prefers-color-scheme:dark){:root:not([data-theme=light]){--fg:#f2f2f4;--muted:#a1a1a8;--bg:#1c1c1e;--soft:rgba(255,255,255,.07);--line:rgba(255,255,255,.14);--accent:#64a8ff;--accent-soft:rgba(100,168,255,.16);--mark:#6b5d12;
    --note:#64a8ff;--tip:#56d364;--important:#bc8cff;--warning:#e3b341;--caution:#ff7b72;
    --tk-c:#7f8a99;--tk-s:#f2a27b;--tk-n:#79c0ff;--tk-k:#d2a8ff;--tk-f:#d2a8ff;--tk-t:#7ee787;--tk-a:#ffa657;--tk-p:#79c0ff}}
    :root[data-theme=dark]{color-scheme:dark;--fg:#f2f2f4;--muted:#a1a1a8;--bg:#1c1c1e;--soft:rgba(255,255,255,.07);--line:rgba(255,255,255,.14);--accent:#64a8ff;--accent-soft:rgba(100,168,255,.16);--mark:#6b5d12;
    --note:#64a8ff;--tip:#56d364;--important:#bc8cff;--warning:#e3b341;--caution:#ff7b72;
    --tk-c:#7f8a99;--tk-s:#f2a27b;--tk-n:#79c0ff;--tk-k:#d2a8ff;--tk-f:#d2a8ff;--tk-t:#7ee787;--tk-a:#ffa657;--tk-p:#79c0ff}
    :root[data-theme=light]{color-scheme:light}
    *{box-sizing:border-box}
    html{-webkit-text-size-adjust:100%}
    body{margin:0;background:var(--bg);color:var(--fg);font:var(--size)/1.65 var(--font);-webkit-font-smoothing:antialiased;text-rendering:optimizeLegibility}
    body.app{background:transparent;padding:22px 26px 56px}
    body.page{padding:48px 32px 72px}
    #doc{max-width:var(--measure);margin:0 auto;overflow-wrap:break-word}
    body.serif #doc{font-family:"New York",Charter,"Iowan Old Style",Georgia,serif}
    #doc>:first-child{margin-top:0}
    #doc[contenteditable=true]{outline:none;caret-color:var(--accent)}
    #doc[contenteditable=true] pre[contenteditable]{outline:none}
    h1,h2,h3,h4,h5,h6{font-family:var(--font);line-height:1.25;font-weight:650;margin:1.9em 0 .55em;letter-spacing:-.012em}
    h1{font-size:2em;letter-spacing:-.022em;padding-bottom:.3em;border-bottom:1px solid var(--line);margin-top:1.2em}
    h2{font-size:1.55em;padding-bottom:.25em;border-bottom:1px solid var(--line)}
    h3{font-size:1.25em}h4{font-size:1.05em}h5{font-size:.95em}h6{font-size:.9em;color:var(--muted)}
    p{margin:0 0 1em}
    a{color:var(--accent);text-decoration:none;border-bottom:1px solid transparent}
    a:hover{border-bottom-color:currentColor}
    strong{font-weight:650}
    del{color:var(--muted)}
    mark{background:var(--mark);color:inherit;padding:0 .2em;border-radius:3px}
    hr{border:0;border-top:1px solid var(--line);margin:2.2em 0}
    ul,ol{margin:0 0 1em;padding-left:1.6em}
    li{margin:.25em 0}
    li>p{margin:.4em 0}
    li>ul,li>ol{margin:.25em 0}
    ul.tasks{list-style:none;padding-left:.2em}
    li.task input{margin:0 .55em 0 0;vertical-align:-1px;accent-color:var(--accent)}
    li.task input:checked+*,li.task:has(input:checked){color:var(--muted)}
    blockquote{margin:0 0 1em;padding:.1em 1.1em;border-left:3px solid var(--line);color:var(--muted)}
    blockquote>:last-child{margin-bottom:0}
    .alert{margin:0 0 1em;padding:.7em 1.1em;border-radius:10px;border-left:4px solid var(--note);background:color-mix(in srgb,var(--note) 10%,transparent)}
    .alert>:last-child{margin-bottom:0}
    .alert-title{font-weight:650;margin:0 0 .3em;color:var(--note);font-size:.92em;text-transform:uppercase;letter-spacing:.04em}
    .alert-tip{--note:var(--tip)}.alert-important{--note:var(--important)}.alert-warning{--note:var(--warning)}.alert-caution{--note:var(--caution)}
    code{font:.88em var(--mono);background:var(--soft);padding:.15em .38em;border-radius:5px}
    .code{position:relative;margin:0 0 1.1em;border-radius:10px;background:var(--soft);border:1px solid var(--line);overflow:hidden}
    .code[data-lang]::before{content:attr(data-lang);position:absolute;top:6px;right:10px;font:600 10.5px var(--font);text-transform:uppercase;letter-spacing:.06em;color:var(--muted);opacity:.8}
    pre{margin:0;padding:14px 16px;overflow-x:auto;line-height:1.5;tab-size:4}
    pre code{background:none;padding:0;border-radius:0;font-size:.86em;white-space:pre}
    .tk-c{color:var(--tk-c);font-style:italic}.tk-s{color:var(--tk-s)}.tk-n{color:var(--tk-n)}.tk-k{color:var(--tk-k)}.tk-f{color:var(--tk-f)}.tk-t{color:var(--tk-t)}.tk-a{color:var(--tk-a)}.tk-p{color:var(--tk-p)}
    kbd{font:.82em var(--mono);padding:.12em .45em;border:1px solid var(--line);border-bottom-width:2px;border-radius:5px;background:var(--soft)}
    .table-wrap{overflow-x:auto;margin:0 0 1.1em;border:1px solid var(--line);border-radius:10px}
    table{border-collapse:collapse;width:100%;font-size:.95em}
    th,td{overflow-wrap:anywhere;padding:.5em .85em;text-align:left;border-bottom:1px solid var(--line);vertical-align:top}
    th{font-weight:650;background:var(--soft)}
    tbody tr:last-child td{border-bottom:0}
    tbody tr:nth-child(even) td{background:color-mix(in srgb,var(--soft) 55%,transparent)}
    img{max-width:100%;height:auto;border-radius:6px}
    figure{margin:0 0 1em}figcaption{color:var(--muted);font-size:.9em}
    details{margin:0 0 1em;padding:.4em .9em;border:1px solid var(--line);border-radius:10px}
    summary{cursor:default;font-weight:600}
    .blocked-img{display:inline-block;padding:.2em .65em;border:1px dashed var(--line);border-radius:7px;color:var(--muted);font-size:.9em}
    .props{margin:0 0 1.6em;padding:.8em 1em;border:1px solid var(--line);border-radius:12px;background:var(--soft);font:13.5px/1.5 var(--font)}
    .props dl{margin:0;display:grid;grid-template-columns:max-content 1fr;gap:.35em 1.1em}
    .props dt{color:var(--muted);font-weight:600}
    .props dd{margin:0;overflow-wrap:anywhere}
    .chip{display:inline-block;margin:0 .3em .2em 0;padding:0 .6em;border-radius:99px;background:var(--accent-soft);color:var(--accent);font-size:.92em}
    ::selection{background:var(--accent-soft)}
    @media print{
    body,body.page{background:#fff;color:#000;padding:0;font-size:11.5pt}
    :root{--fg:#000;--bg:#fff;--soft:#f3f3f5;--line:#d4d4d8;--muted:#555;--accent:#0a4fb0;--tk-c:#6a737d;--tk-s:#b4372a;--tk-n:#1f6fb2;--tk-k:#8a2bb5;--tk-f:#6639ba;--tk-t:#0b7a5b;--tk-a:#953800;--tk-p:#0550ae;color-scheme:light}
    #doc{max-width:none}
    h1,h2,h3,h4{break-after:avoid}
    pre,.code,blockquote,.alert,.table-wrap,figure,tr,img{break-inside:avoid}
    pre{white-space:pre-wrap;overflow:visible}
    a{color:var(--accent)}
    .table-wrap{overflow:visible}}
    """#

    /// The properties card shown above the text when the file has front matter.
    static func propertiesHTML(_ properties: [MDProperty]) -> String {
        guard !properties.isEmpty else { return "" }
        var html = "<section class=\"props\"><dl>"
        for property in properties {
            html += "<dt>\(MarkdownEngine.escape(property.key))</dt><dd>"
            let parts = property.value.components(separatedBy: ", ")
            let listLike = parts.count > 1 && ["tags", "categories", "keywords", "authors", "aliases", "labels", "topics"].contains(property.key.lowercased())
            if listLike { html += parts.map { "<span class=\"chip\">\(MarkdownEngine.escape($0))</span>" }.joined() }
            else { html += MarkdownEngine.escape(property.value) }
            html += "</dd>"
        }
        return html + "</dl></section>"
    }

    /// The CSP lets nothing run and loads only what is asked for: pictures that came from the file's folder, plus
    /// `https` pictures after they were allowed.
    static func policy(remoteImages: Bool) -> String {
        "default-src 'none'; style-src 'unsafe-inline'; img-src data:\(remoteImages ? " https:" : ""); base-uri 'none'; form-action 'none'"
    }

    static func themeAttribute(dark: Bool?) -> String {
        guard let dark else { return "" }
        return " data-theme=\"\(dark ? "dark" : "light")\""
    }

    /// The empty shell the live preview is loaded with; the document is placed into `#doc` from the app.
    static func previewShell(dark: Bool, remoteImages: Bool, width: Width, serif: Bool, fontSize: Int) -> String {
        """
        <!doctype html><html lang="en"\(themeAttribute(dark: dark))><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(policy(remoteImages: remoteImages))">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>\(css)</style><style id="user">:root{--measure:\(width.css);--size:\(fontSize)px}</style></head>
        <body class="app\(serif ? " serif" : "")"><article id="doc"></article></body></html>
        """
    }

    /// A complete, self-contained document for export: styles inline, images embedded, no script.
    static func exportDocument(title: String, output: MDOutput, includeProperties: Bool, remoteImages: Bool, width: Width = .comfortable, serif: Bool = false, forcedLight: Bool = false) -> String {
        let body = (includeProperties ? propertiesHTML(output.properties) : "") + output.html
        return """
        <!doctype html>
        <html lang="en"\(themeAttribute(dark: forcedLight ? false : nil))>
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(policy(remoteImages: remoteImages))">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <meta name="generator" content="Fluence Launcher">
        <title>\(MarkdownEngine.escape(title))</title>
        <style>\(css)</style>
        <style>:root{--measure:\(width.css)}</style>
        </head>
        <body class="page\(serif ? " serif" : "")">
        <article id="doc">
        \(body)
        </article>
        </body>
        </html>
        """
    }
}
