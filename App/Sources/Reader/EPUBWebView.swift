import AppKit
import SwiftUI
import WebKit

/// Serves a book's files to WebKit from the open ZIP, under `fluence-book://book/<path>`. Nothing is written to disk and
/// only paths that exist in the archive are answered.
@MainActor
final class BookSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "fluence-book"
    let book: EPUBBook
    private var stopped = Set<ObjectIdentifier>()

    init(book: EPUBBook) { self.book = book }

    static func url(for path: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme; components.host = "book"
        components.percentEncodedPath = "/" + path.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }.joined(separator: "/")
        return components.url
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, url.host == "book" else { fail(task, 404); return }
        let decoded = url.path.removingPercentEncoding ?? url.path
        let path = decoded.hasPrefix("/") ? String(decoded.dropFirst()) : decoded
        guard let safe = ZipArchive.resolve(path, relativeTo: ""), book.archive.has(safe) else { fail(task, 404); return }
        let id = ObjectIdentifier(task)
        let book = self.book
        Task { @MainActor [weak self] in
            let data = await Task.detached(priority: .userInitiated) { try? book.archive.read(safe, maxSize: 60 * 1_048_576) }.value
            guard let self else { return }
            if self.stopped.remove(id) != nil { return }
            guard let data else { self.fail(task, 500); return }
            let mime = book.mime(for: safe)
            var headers = ["Content-Type": mime + (mime.hasPrefix("text/") ? "; charset=utf-8" : ""), "Content-Length": String(data.count),
                           "Cache-Control": "no-store"]
            // Whatever the book's own markup says, nothing in it may run script or reach the network.
            headers["Content-Security-Policy"] = "default-src 'self' fluence-book: data: blob:; script-src 'none'; connect-src 'none'; style-src 'self' fluence-book: 'unsafe-inline'; font-src 'self' fluence-book: data:; img-src 'self' fluence-book: data:"
            if let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) {
                task.didReceive(response)
                task.didReceive(data)
                task.didFinish()
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { stopped.insert(ObjectIdentifier(task)) }

    private func fail(_ task: WKURLSchemeTask, _ code: Int) {
        if let url = task.request.url, let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "0"]) {
            task.didReceive(response); task.didReceive(Data()); task.didFinish()
        } else { task.didFailWithError(URLError(.badURL)) }
    }
}

/// The page-side half of the reader. It runs in its own content world, so it can read the book's DOM but the book's
/// own scripts (which are switched off anyway) could never reach it.
///
/// Paging: the chapter is laid out in CSS columns exactly one window wide, and a page turn slides the body sideways by
/// one window. Where you are is stored as the character offset of the first visible text, so a different font, margin
/// or window size lands on the same sentence.
enum ReaderScript {
    static let source = #"""
    (function(){
      if (window.__fl) return;
      const FL = { cfg: { paged: false, margin: 56, vpad: 40, columns: 0, anim: 'slide', css: '' }, page: 0, pages: 1, anchor: 0, busy: false };
      const post = (m) => { try { window.webkit.messageHandlers.fluence.postMessage(m); } catch(e) {} };
      const body = () => document.body;
      FL.style = function(css){
        let s = document.getElementById('fl-style');
        if (!s) { s = document.createElement('style'); s.id = 'fl-style'; (document.head || document.documentElement).appendChild(s); }
        s.textContent = css;
      };
      FL.metrics = function(){
        const c = FL.cfg, W = window.innerWidth, H = window.innerHeight;
        const cols = c.columns === 0 ? (W > 1100 ? 2 : 1) : c.columns;
        const hpad = Math.max(20, Math.min(c.margin, Math.floor(W / 4)));
        const vpad = c.vpad || 40, g = 2 * hpad;
        const cw = Math.max(120, (W - 2 * hpad - (cols - 1) * g) / cols);
        return { W: W, H: H, cols: cols, hpad: hpad, vpad: vpad, g: g, cw: cw };
      };
      function rangeAt(off){
        const w = document.createTreeWalker(body(), NodeFilter.SHOW_TEXT); let pos = 0, n;
        while ((n = w.nextNode())) {
          const len = n.nodeValue.length;
          if (pos + len > off) { const r = document.createRange(); const o = Math.max(0, Math.min(len - 1, off - pos)); r.setStart(n, o); r.setEnd(n, Math.min(len, o + 1)); return r; }
          pos += len;
        }
        return null;
      }
      function offsetOfPoint(x, y){
        let r = null;
        if (document.caretRangeFromPoint) r = document.caretRangeFromPoint(x, y);
        if (!r || !body().contains(r.startContainer)) return null;
        const pre = document.createRange(); pre.selectNodeContents(body()); pre.setEnd(r.startContainer, r.startOffset);
        return pre.toString().length;
      }
      FL.firstOffset = function(){
        const m = FL.metrics();
        const xs = FL.cfg.paged ? [m.hpad + 8] : [Math.floor(m.W / 2), m.hpad + 8];
        const ys = FL.cfg.paged ? [m.vpad + 6, m.vpad + 24, m.vpad + 48, m.vpad + 90] : [30, 60, 100];
        for (const y of ys) for (const x of xs) { const o = offsetOfPoint(x, y); if (o !== null) return o; }
        return FL.anchor;
      };
      FL.pageOfOffset = function(off){
        const r = rangeAt(off); if (!r) return FL.page;
        const rect = r.getClientRects()[0] || r.getBoundingClientRect(); const m = FL.metrics();
        const abs = rect.left + FL.page * m.W;
        return Math.max(0, Math.min(FL.pages - 1, Math.floor((abs + 1) / m.W)));
      };
      function report(extra, sticky){
        // After a reflow the anchor stays where the reader was, rather than sliding to the start of the page.
        const o = (sticky === undefined || sticky === null) ? FL.firstOffset() : sticky; FL.anchor = o;
        post(Object.assign({ t: FL.cfg.paged ? 'page' : 'scroll', page: FL.page, pages: FL.pages, f: FL.progress(), offset: o }, extra || {}));
      }
      FL.progress = function(){
        if (FL.cfg.paged) return FL.pages <= 1 ? 1 : FL.page / (FL.pages - 1);
        const d = document.documentElement, max = d.scrollHeight - window.innerHeight;
        return max <= 1 ? 1 : Math.min(1, Math.max(0, window.scrollY / max));
      };
      FL.setPage = function(n, animate, sticky){
        const m = FL.metrics(); n = Math.max(0, Math.min(FL.pages - 1, n)); FL.page = n;
        const b = body(), x = -n * m.W, anim = FL.cfg.anim;
        if (!animate || anim === 'none' || anim === 'flip') { b.style.transition = 'none'; b.style.transform = 'translateX(' + x + 'px)'; b.style.opacity = '1'; void b.offsetWidth; }
        else if (anim === 'fade') {
          b.style.transition = 'opacity .09s ease'; b.style.opacity = '0';
          setTimeout(function(){ b.style.transition = 'none'; b.style.transform = 'translateX(' + x + 'px)'; void b.offsetWidth; b.style.transition = 'opacity .12s ease'; b.style.opacity = '1'; report(); }, 90);
          return;
        } else { b.style.transition = 'transform .24s cubic-bezier(.2,.7,.2,1)'; b.style.transform = 'translateX(' + x + 'px)'; }
        report(null, sticky);
      };
      FL.layoutCSS = function(){
        const c = FL.cfg, m = FL.metrics();
        if (!c.paged) return 'html:not(.fl-paged) body{max-width:' + (c.textWidth || 780) + 'px !important;margin:0 auto !important;padding:48px ' + m.hpad + 'px 140px ' + m.hpad + 'px !important;}';
        return 'html.fl-paged{overflow:hidden !important;height:' + m.H + 'px !important;width:' + m.W + 'px !important;}' +
          'html.fl-paged body{box-sizing:border-box !important;width:' + m.W + 'px !important;height:' + m.H + 'px !important;margin:0 !important;padding:' + m.vpad + 'px ' + m.hpad + 'px !important;max-width:none !important;column-width:' + m.cw + 'px !important;column-gap:' + m.g + 'px !important;column-fill:auto !important;overflow:visible !important;}' +
          'html.fl-paged img, html.fl-paged svg, html.fl-paged video{max-height:' + (m.H - 2 * m.vpad) + 'px !important;max-width:100% !important;width:auto !important;object-fit:contain;break-inside:avoid;}' +
          'html.fl-paged figure, html.fl-paged tr, html.fl-paged pre, html.fl-paged blockquote{break-inside:avoid;}';
      };
      FL.relayout = function(anchor){
        const c = FL.cfg, root = document.documentElement;
        const keep = (anchor === undefined || anchor === null) ? FL.anchor : anchor;
        root.classList.toggle('fl-paged', !!c.paged);
        let el = document.getElementById('fl-layout');
        if (!el) { el = document.createElement('style'); el.id = 'fl-layout'; (document.head || root).appendChild(el); }
        el.textContent = FL.layoutCSS();
        const m = FL.metrics();
        if (c.paged) {
          body().style.transition = 'none'; body().style.transform = 'translateX(0px)'; body().style.opacity = '1'; void body().offsetWidth;
          FL.pages = Math.max(1, Math.ceil((body().scrollWidth - 2) / m.W));
          FL.page = 0; FL.pages = Math.max(1, Math.ceil((body().scrollWidth - 2) / m.W));
          FL.setPage(FL.pageOfOffset(keep || 0), false, keep || 0);
        } else {
          body().style.transform = ''; body().style.transition = ''; FL.pages = 1; FL.page = 0;
          const r = rangeAt(keep || 0);
          if (r && keep) { const rect = r.getBoundingClientRect(); window.scrollTo(0, Math.max(0, window.scrollY + rect.top - 30)); } else window.scrollTo(0, 0);
          report();
        }
        post({ t: 'layout', pages: FL.pages, page: FL.page });
      };
      FL.configure = function(cfg, anchor){ FL.cfg = Object.assign(FL.cfg, cfg); FL.style(FL.cfg.css || ''); FL.relayout(anchor === undefined ? null : anchor); return FL.pages; };
      FL.turn = function(dir){
        if (FL.cfg.paged) {
          const next = FL.page + dir;
          if (next < 0) return { moved: false, atStart: true, atEnd: false, page: FL.page, pages: FL.pages };
          if (next > FL.pages - 1) return { moved: false, atEnd: true, atStart: false, page: FL.page, pages: FL.pages };
          FL.setPage(next, true);
          return { moved: true, atStart: next === 0, atEnd: next === FL.pages - 1, page: next, pages: FL.pages };
        }
        const before = window.scrollY; window.scrollBy(0, dir * window.innerHeight * 0.88);
        const d = document.documentElement, max = d.scrollHeight - window.innerHeight;
        return { moved: Math.abs(window.scrollY - before) > 1, atEnd: window.scrollY >= max - 2, atStart: window.scrollY <= 1, page: 0, pages: 1 };
      };
      FL.nudge = function(px){ if (FL.cfg.paged) return FL.turn(px > 0 ? 1 : -1); window.scrollBy(0, px); return { moved: true }; };
      FL.goFraction = function(f){
        if (FL.cfg.paged) { FL.setPage(Math.round(f * (FL.pages - 1)), false); return FL.progress(); }
        const d = document.documentElement, max = d.scrollHeight - window.innerHeight; window.scrollTo(0, Math.max(0, max) * f); return FL.progress();
      };
      FL.goOffset = function(off){
        if (FL.cfg.paged) { FL.setPage(FL.pageOfOffset(off), false); return FL.progress(); }
        const r = rangeAt(off); if (r) { const rect = r.getBoundingClientRect(); window.scrollTo(0, Math.max(0, window.scrollY + rect.top - window.innerHeight * 0.3)); }
        return FL.progress();
      };
      FL.gotoId = function(id){
        const el = document.getElementById(id) || document.getElementsByName(id)[0]; if (!el) return false;
        if (FL.cfg.paged) { const m = FL.metrics(); const rect = el.getBoundingClientRect(); FL.setPage(Math.floor((rect.left + FL.page * m.W + 1) / m.W), false); }
        else el.scrollIntoView({ block: 'start' });
        return true;
      };
      FL.apply = function(list){
        function wrap(start, end, id, color){
          const w = document.createTreeWalker(body(), NodeFilter.SHOW_TEXT);
          let pos = 0, n; const todo = [];
          while ((n = w.nextNode())) {
            const len = n.nodeValue.length, s = pos, e = pos + len; pos = e;
            if (e <= start) continue; if (s >= end) break;
            todo.push([n, Math.max(start, s) - s, Math.min(end, e) - s]);
          }
          for (const [node, a, b] of todo) {
            let target = node;
            if (b < node.nodeValue.length) node.splitText(b);
            if (a > 0) target = node.splitText(a);
            const m = document.createElement('mark');
            m.className = 'fl-hl fl-c' + color; m.dataset.id = id;
            target.parentNode.insertBefore(m, target); m.appendChild(target);
          }
        }
        document.querySelectorAll('mark.fl-hl').forEach(m => { const p = m.parentNode; while (m.firstChild) p.insertBefore(m.firstChild, m); p.removeChild(m); p.normalize(); });
        const text = body().textContent || '';
        let skipped = 0;
        for (const h of list) {
          let s = h.start, e = h.end;
          if (h.quote && text.substring(s, e) !== h.quote) {
            const at = text.indexOf(h.quote, Math.max(0, s - 400));
            if (at < 0) { skipped++; continue; }
            s = at; e = at + h.quote.length;
          }
          wrap(s, e, h.id, h.color);
        }
        return skipped;
      };
      FL.selection = function(){
        const sel = window.getSelection();
        if (!sel || sel.rangeCount === 0 || sel.isCollapsed) return null;
        const r = sel.getRangeAt(0);
        if (!body().contains(r.commonAncestorContainer)) return null;
        const pre = document.createRange(); pre.selectNodeContents(body()); pre.setEnd(r.startContainer, r.startOffset);
        const start = pre.toString().length, text = r.toString();
        if (!text.trim()) return null;
        const rect = r.getBoundingClientRect();
        return { start: start, end: start + text.length, text: text, x: rect.left, y: rect.top, w: rect.width, h: rect.height };
      };
      FL.clearSelection = function(){ const s = window.getSelection(); if (s) s.removeAllRanges(); };
      // Scrolling mode helpers kept for jumping inside a long page.
      FL.scrollTo = function(f){ return FL.goFraction(f); };
      let ticking = false;
      window.addEventListener('scroll', function(){ if (FL.cfg.paged) { window.scrollTo(0, 0); return; } if (ticking) return; ticking = true; setTimeout(function(){ ticking = false; report(); }, 120); }, { passive: true });
      let resizeTimer = null;
      window.addEventListener('resize', function(){ clearTimeout(resizeTimer); resizeTimer = setTimeout(function(){ FL.relayout(FL.anchor); }, 140); });
      let selTimer = null;
      document.addEventListener('selectionchange', function(){ clearTimeout(selTimer); selTimer = setTimeout(function(){ post({ t: 'sel', sel: FL.selection() }); }, 280); });
      function isNoteRef(a){
        const type = (a.getAttribute('epub:type') || a.getAttribute('role') || '') + ' ' + (a.className || '');
        if (/noteref|footnote|endnote/i.test(type)) return true;
        const t = (a.textContent || '').trim();
        return t.length <= 4 && /^[\[(]?[\d*†‡§#a-z]{1,3}[\])]?$/i.test(t) && a.getAttribute('href') && a.getAttribute('href').indexOf('#') >= 0;
      }
      document.addEventListener('click', function(e){
        const m = e.target.closest && e.target.closest('mark.fl-hl');
        if (m && window.getSelection().isCollapsed) { post({ t: 'hl', id: m.dataset.id, x: e.clientX, y: e.clientY }); return; }
        const a = e.target.closest && e.target.closest('a[href]');
        if (a) { e.preventDefault(); post({ t: 'link', href: a.getAttribute('href'), note: isNoteRef(a), text: (a.textContent || '').trim().slice(0, 40), x: e.clientX, y: e.clientY }); return; }
        if (!window.getSelection().isCollapsed) return;
        post({ t: 'tap', x: e.clientX / window.innerWidth, y: e.clientY / window.innerHeight });
      });
      window.__fl = FL;
      post({ t: 'ready' });
    })();
    """#
}

final class ReaderWebView: WKWebView {
    override var acceptsFirstResponder: Bool { true }
    override func scrollWheel(with event: NSEvent) { super.scrollWheel(with: event) }
}

struct EPUBWebHost: NSViewRepresentable {
    let session: EPUBSession

    func makeCoordinator() -> Coordinator { Coordinator(session) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false     // the book's own scripts never run
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.setURLSchemeHandler(session.handler, forURLScheme: BookSchemeHandler.scheme)
        let world = session.world
        configuration.userContentController.add(context.coordinator, contentWorld: world, name: "fluence")
        configuration.userContentController.addUserScript(WKUserScript(source: ReaderScript.source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world))
        let view = ReaderWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        view.allowsMagnification = false
        session.web = view
        context.coordinator.web = view
        Task { @MainActor in
            await session.installRules(on: view)
            session.start()
        }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.navigationDelegate = nil
        view.configuration.userContentController.removeAllScriptMessageHandlers()
        view.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let session: EPUBSession
        weak var web: WKWebView?
        init(_ session: EPUBSession) { self.session = session }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["t"] as? String else { return }
            switch type {
            case "scroll", "page": session.positionChanged(body)
            case "layout": session.layoutChanged(pages: body["pages"] as? Int ?? 1)
            case "sel": session.selectionChanged(body["sel"] as? [String: Any])
            case "hl": if let id = (body["id"] as? String).flatMap(UUID.init(uuidString:)) { session.highlightClicked(id, x: body["x"] as? Double ?? 0, y: body["y"] as? Double ?? 0) }
            case "tap": session.tapped(x: body["x"] as? Double ?? 0.5)
            case "link": session.linkClicked(href: body["href"] as? String ?? "", note: body["note"] as? Bool ?? false, text: body["text"] as? String ?? "", x: body["x"] as? Double ?? 0, y: body["y"] as? Double ?? 0)
            default: break
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else { return .cancel }
            switch url.scheme?.lowercased() {
            case BookSchemeHandler.scheme, "about": return .allow
            case "http", "https", "mailto":
                if navigationAction.navigationType == .linkActivated { NSWorkspace.shared.open(url) }
                return .cancel
            default: return .cancel
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            session.chapterDidLoad(url: webView.url)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            session.loadFailed(error.localizedDescription)
        }
    }
}
