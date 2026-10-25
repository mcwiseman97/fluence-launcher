import Foundation

/// JavaScript run inside the page being audited. Each script returns a JSON string.
enum WDAuditScripts {
    /// Installed before the page runs, so the layout and paint observers see everything.
    static let observers = #"""
    (() => {
      window.__flPerf = { lcp: 0, cls: 0, longTasks: 0, longTaskTime: 0 };
      try { new PerformanceObserver((l) => { for (const e of l.getEntries()) window.__flPerf.lcp = e.startTime; }).observe({ type: 'largest-contentful-paint', buffered: true }); } catch {}
      try { new PerformanceObserver((l) => { for (const e of l.getEntries()) if (!e.hadRecentInput) window.__flPerf.cls += e.value; }).observe({ type: 'layout-shift', buffered: true }); } catch {}
      try { new PerformanceObserver((l) => { for (const e of l.getEntries()) { window.__flPerf.longTasks++; window.__flPerf.longTaskTime += Math.max(0, e.duration - 50); } }).observe({ type: 'longtask', buffered: true }); } catch {}
      window.__flHighlight = (sel) => {
        document.querySelectorAll('[data-fl-hl]').forEach((n) => { n.style.outline = n.dataset.flHl; n.removeAttribute('data-fl-hl'); });
        if (!sel) return;
        let el = null; try { el = document.querySelector(sel); } catch {}
        if (!el) return;
        el.setAttribute('data-fl-hl', el.style.outline || '');
        el.style.outline = '3px solid #f43f5e';
        el.style.outlineOffset = '2px';
        el.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'smooth' });
      };
    })();
    """#

    /// Accessibility, run against the real rendered page.
    static let accessibility = #"""
    const out = [];
    const add = (severity, rule, message, el, wcag, fix) => {
      if (out.length > 400) return;
      out.push({ severity, rule, message, wcag: wcag || '', fix: fix || '', selector: el ? path(el) : '', html: el ? el.outerHTML.slice(0, 160) : '' });
    };
    function path(el) {
      if (!el || el.nodeType !== 1) return '';
      const parts = [];
      let n = el;
      while (n && n.nodeType === 1 && parts.length < 5) {
        if (n.id && /^[A-Za-z][\w-]*$/.test(n.id)) { parts.unshift('#' + n.id); break; }
        let s = n.localName;
        const cls = (typeof n.className === 'string' ? n.className : '').trim().split(/\s+/).filter((c) => /^[A-Za-z_][\w-]*$/.test(c)).slice(0, 2);
        if (cls.length) s += '.' + cls.join('.');
        const sib = n.parentElement ? Array.from(n.parentElement.children).filter((c) => c.localName === n.localName) : [];
        if (sib.length > 1) s += ':nth-of-type(' + (sib.indexOf(n) + 1) + ')';
        parts.unshift(s);
        n = n.parentElement;
      }
      return parts.join(' > ');
    }
    const visible = (el) => {
      const s = getComputedStyle(el);
      if (s.display === 'none' || s.visibility === 'hidden' || parseFloat(s.opacity) === 0) return false;
      const r = el.getBoundingClientRect();
      return r.width > 0 && r.height > 0;
    };
    const textOf = (el) => (el.innerText || el.textContent || '').trim();
    function nameOf(el) {
      const lb = el.getAttribute('aria-labelledby');
      if (lb) { const t = lb.split(/\s+/).map((id) => { const x = document.getElementById(id); return x ? textOf(x) : ''; }).join(' ').trim(); if (t) return t; }
      const al = (el.getAttribute('aria-label') || '').trim(); if (al) return al;
      if (el.labels && el.labels.length) { const t = Array.from(el.labels).map(textOf).join(' ').trim(); if (t) return t; }
      const t = textOf(el); if (t) return t;
      const img = el.querySelector('img[alt]:not([alt=""]), svg[aria-label], svg title'); if (img) return img.getAttribute('alt') || img.getAttribute('aria-label') || img.textContent || 'x';
      if (el.tagName === 'INPUT' && ['submit', 'button', 'reset'].includes(el.type)) return el.value || el.type;
      if (el.tagName === 'IMG') return el.getAttribute('alt') || '';
      return (el.getAttribute('title') || '').trim();
    }
    // Document
    const html = document.documentElement;
    if (!(html.getAttribute('lang') || '').trim()) add('error', 'html-lang', 'The page has no lang attribute', html, '3.1.1', 'Add lang="en" to <html>.');
    if (!document.title.trim()) add('error', 'title', 'The page has no title', null, '2.4.2', 'Add a descriptive <title>.');
    if (!document.querySelector('meta[name=viewport]')) add('warning', 'viewport', 'No viewport meta tag', null, '1.4.10', 'Add <meta name="viewport" content="width=device-width, initial-scale=1">.');
    else if (/user-scalable\s*=\s*(no|0)|maximum-scale\s*=\s*1(\.0)?\b/.test(document.querySelector('meta[name=viewport]').content)) add('error', 'zoom', 'Pinch-zoom is disabled', document.querySelector('meta[name=viewport]'), '1.4.4', 'Remove user-scalable=no and maximum-scale.');
    if (!document.querySelector('main, [role=main]')) add('warning', 'landmark-main', 'No <main> landmark', null, '2.4.1', 'Wrap the primary content in <main>.');
    if (document.querySelectorAll('main, [role=main]').length > 1) add('error', 'landmark-main-dup', 'More than one main landmark', document.querySelectorAll('main, [role=main]')[1], '1.3.1', 'Keep a single <main>.');
    // Headings
    const heads = Array.from(document.querySelectorAll('h1,h2,h3,h4,h5,h6,[role=heading]')).filter(visible);
    if (!heads.some((h) => h.tagName === 'H1')) add('warning', 'h1', 'The page has no <h1>', null, '2.4.6', 'Give the page one h1 that names its topic.');
    let last = 0;
    for (const h of heads) {
      const lvl = h.tagName.length === 2 ? Number(h.tagName[1]) : Number(h.getAttribute('aria-level') || 2);
      if (!textOf(h)) add('error', 'heading-empty', 'Empty heading', h, '2.4.6', 'Add text or remove the heading.');
      if (last && lvl > last + 1) add('warning', 'heading-order', 'Heading level skips from h' + last + ' to h' + lvl, h, '1.3.1', 'Use h' + (last + 1) + ' here.');
      last = lvl;
    }
    // Images
    for (const img of document.images) {
      if (!visible(img) && !img.closest('picture')) continue;
      if (!img.hasAttribute('alt') && img.getAttribute('role') !== 'presentation' && img.getAttribute('aria-hidden') !== 'true') add('error', 'img-alt', 'Image has no alt attribute', img, '1.1.1', 'Describe the image, or use alt="" if it is decorative.');
      else if (/\.(png|jpe?g|gif|webp|svg|avif)$/i.test(img.alt) || /^(img|dsc|image)[_-]?\d*/i.test(img.alt)) add('warning', 'img-alt-filename', 'Alt text looks like a file name', img, '1.1.1', 'Describe what the image shows.');
    }
    // Links, buttons and controls
    for (const a of document.querySelectorAll('a[href]')) {
      if (!visible(a)) continue;
      const n = nameOf(a);
      if (!n) add('error', 'link-name', 'Link has no accessible name', a, '2.4.4', 'Add link text or an aria-label.');
      else if (/^(click here|here|read more|more|learn more|link|this)$/i.test(n)) add('warning', 'link-vague', 'Vague link text “' + n + '”', a, '2.4.4', 'Say where the link goes.');
    }
    for (const b of document.querySelectorAll('button, [role=button], input[type=button], input[type=submit], input[type=image]')) {
      if (visible(b) && !nameOf(b)) add('error', 'button-name', 'Button has no accessible name', b, '4.1.2', 'Add text inside the button or an aria-label.');
    }
    for (const c of document.querySelectorAll('input:not([type=hidden]):not([type=submit]):not([type=button]):not([type=reset]):not([type=image]), select, textarea')) {
      if (!visible(c)) continue;
      if (!nameOf(c)) add('error', 'label', 'Form control has no label', c, '1.3.1', 'Add a <label for> (placeholders are not labels).');
      const t = (c.type || '').toLowerCase();
      if (['email', 'password', 'tel'].includes(t) && !c.hasAttribute('autocomplete')) add('info', 'autocomplete', 'No autocomplete on a ' + t + ' field', c, '1.3.5', 'Add an autocomplete token such as email or current-password.');
    }
    for (const f of document.querySelectorAll('iframe')) if (!(f.getAttribute('title') || '').trim()) add('error', 'iframe-title', 'iframe has no title', f, '4.1.2', 'Add a title describing the embedded content.');
    for (const v of document.querySelectorAll('video, audio')) {
      if (v.autoplay && !v.muted) add('warning', 'autoplay', 'Media autoplays with sound', v, '1.4.2', 'Remove autoplay or mute it.');
      if (v.tagName === 'VIDEO' && !v.querySelector('track[kind=captions], track[kind=subtitles]')) add('info', 'captions', 'Video has no captions track', v, '1.2.2', 'Add <track kind="captions">.');
    }
    for (const t of document.querySelectorAll('table')) if (visible(t) && !t.querySelector('th')) add('warning', 'table-th', 'Table has no header cells', t, '1.3.1', 'Mark headers with <th scope>.');
    // IDs and ARIA
    const seen = {};
    for (const el of document.querySelectorAll('[id]')) { if (seen[el.id]) add('error', 'dup-id', 'Duplicate id “' + el.id + '”', el, '4.1.1', 'Make each id unique.'); seen[el.id] = true; }
    for (const el of document.querySelectorAll('[aria-labelledby],[aria-describedby],[aria-controls]')) {
      for (const attr of ['aria-labelledby', 'aria-describedby', 'aria-controls']) {
        const v = el.getAttribute(attr); if (!v) continue;
        for (const id of v.split(/\s+/)) if (!document.getElementById(id)) add('error', 'aria-ref', attr + ' points to a missing id “' + id + '”', el, '4.1.2', 'Fix the id or remove the attribute.');
      }
    }
    const roles = new Set('alert alertdialog application article banner button cell checkbox columnheader combobox complementary contentinfo definition dialog directory document feed figure form grid gridcell group heading img link list listbox listitem log main marquee math menu menubar menuitem menuitemcheckbox menuitemradio navigation none note option presentation progressbar radio radiogroup region row rowgroup rowheader scrollbar search searchbox separator slider spinbutton status switch tab table tablist tabpanel term textbox timer toolbar tooltip tree treegrid treeitem'.split(' '));
    for (const el of document.querySelectorAll('[role]')) { const r = el.getAttribute('role').trim().split(/\s+/)[0]; if (!roles.has(r)) add('error', 'aria-role', 'Invalid role “' + r + '”', el, '4.1.2', 'Use a valid ARIA role, or a native element.'); }
    const focusableSel = 'a[href], button, input:not([type=hidden]), select, textarea, [tabindex]:not([tabindex="-1"]), summary, [contenteditable=true]';
    for (const h of document.querySelectorAll('[aria-hidden=true]')) if (h.matches(focusableSel) || h.querySelector(focusableSel)) add('error', 'aria-hidden-focus', 'aria-hidden content contains something focusable', h, '4.1.2', 'Remove aria-hidden, or make the content unfocusable (inert).');
    for (const el of document.querySelectorAll('[tabindex]')) if (Number(el.getAttribute('tabindex')) > 0) add('warning', 'tabindex', 'tabindex above 0 changes the natural tab order', el, '2.4.3', 'Use tabindex="0" or "-1" and fix the DOM order.');
    for (const el of document.querySelectorAll('[onclick]')) if (!el.matches('a[href], button, input, select, textarea, summary, [tabindex], [role=button], [role=link]')) add('error', 'click-no-keyboard', 'Clickable <' + el.localName + '> cannot be reached with the keyboard', el, '2.1.1', 'Use a <button>, or add role, tabindex and key handlers.');
    // Target size (WCAG 2.2, 24 x 24 CSS pixels)
    for (const el of document.querySelectorAll('button, input:not([type=hidden]), select, textarea, [role=button], a[href]')) {
      if (!visible(el)) continue;
      const cs = getComputedStyle(el);
      if (el.tagName === 'A' && cs.display === 'inline') continue;
      const r = el.getBoundingClientRect();
      if ((r.width < 24 || r.height < 24) && !['checkbox', 'radio'].includes(el.type)) add('warning', 'target-size', 'Small click target (' + Math.round(r.width) + ' × ' + Math.round(r.height) + ' px)', el, '2.5.8', 'Make interactive elements at least 24 × 24 px (44 × 44 is better on touch).');
    }
    // Contrast
    const parse = (c) => {
      let m = c.match(/^rgba?\(([^)]+)\)$/);
      if (m) { const p = m[1].split(/[ ,\/]+/).filter(Boolean).map((x) => x.endsWith('%') ? parseFloat(x) * 2.55 : parseFloat(x)); return { r: p[0], g: p[1], b: p[2], a: p.length > 3 ? (String(m[1]).includes('%') && p[3] > 1 ? p[3] / 2.55 : p[3]) : 1 }; }
      m = c.match(/^color\(srgb ([^)]+)\)$/);
      if (m) { const p = m[1].split(/[ \/]+/).filter(Boolean).map(parseFloat); return { r: p[0] * 255, g: p[1] * 255, b: p[2] * 255, a: p.length > 3 ? p[3] : 1 }; }
      return null;
    };
    const lum = (c) => { const f = (v) => { v /= 255; return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); }; return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b); };
    const over = (top, bottom) => ({ r: top.r * top.a + bottom.r * (1 - top.a), g: top.g * top.a + bottom.g * (1 - top.a), b: top.b * top.a + bottom.b * (1 - top.a), a: 1 });
    function backdrop(el) {
      const layers = [];
      for (let n = el; n && n.nodeType === 1; n = n.parentElement) {
        const s = getComputedStyle(n);
        if (s.backgroundImage && s.backgroundImage !== 'none') return null;
        const c = parse(s.backgroundColor);
        if (c && c.a > 0) { layers.push(c); if (c.a >= 1) break; }
      }
      let base = { r: 255, g: 255, b: 255, a: 1 };
      for (const l of layers.reverse()) base = over(l, base);
      return base;
    }
    let contrastCount = 0, unknown = 0;
    for (const el of document.querySelectorAll('body *')) {
      if (contrastCount > 60) break;
      if (!Array.from(el.childNodes).some((n) => n.nodeType === 3 && n.textContent.trim())) continue;
      if (!visible(el)) continue;
      if (el.matches('script, style, noscript') || el.disabled) continue;
      const s = getComputedStyle(el);
      const fg0 = parse(s.color); if (!fg0) continue;
      const bg = backdrop(el);
      if (!bg) { unknown++; continue; }
      const fg = fg0.a < 1 ? over(fg0, bg) : fg0;
      const l1 = lum(fg), l2 = lum(bg);
      const ratio = (Math.max(l1, l2) + 0.05) / (Math.min(l1, l2) + 0.05);
      const px = parseFloat(s.fontSize), bold = parseInt(s.fontWeight) >= 700;
      const large = px >= 24 || (px >= 18.66 && bold);
      const need = large ? 3 : 4.5;
      if (ratio < need) { contrastCount++; add('error', 'contrast', 'Low contrast ' + ratio.toFixed(2) + ':1 (needs ' + need + ':1)', el, '1.4.3', 'Text ' + s.color + ' on ' + 'rgb(' + Math.round(bg.r) + ', ' + Math.round(bg.g) + ', ' + Math.round(bg.b) + ')' + '. Darken the text or lighten the background.'); }
    }
    if (unknown) add('info', 'contrast-unknown', unknown + ' text element' + (unknown === 1 ? ' sits' : 's sit') + ' on gradients or images', null, '1.4.3', 'Contrast could not be measured automatically. Check them by eye.');
    // Tab order
    const tabbable = Array.from(document.querySelectorAll(focusableSel)).filter(visible).sort((a, b) => {
      const ta = Number(a.getAttribute('tabindex')) || 0, tb = Number(b.getAttribute('tabindex')) || 0;
      return (ta > 0 ? ta : 1e9) - (tb > 0 ? tb : 1e9) || 0;
    }).slice(0, 80).map((el) => ({ name: nameOf(el).slice(0, 60) || '(no name)', tag: el.localName + (el.type ? '[' + el.type + ']' : ''), selector: path(el) }));
    return JSON.stringify({ issues: out, tabOrder: tabbable });
    """#

    /// Performance, from the browser's own timing data.
    static let performance = #"""
    const perf = window.__flPerf || {};
    const nav = performance.getEntriesByType('navigation')[0] || {};
    const fcpEntry = performance.getEntriesByName('first-contentful-paint')[0];
    const res = performance.getEntriesByType('resource').map((r) => ({
      name: r.name, type: r.initiatorType, size: r.encodedBodySize || r.transferSize || 0, duration: Math.round(r.duration), blocking: r.renderBlockingStatus === 'blocking'
    }));
    const kind = (r) => /\.(js|mjs)(\?|$)/.test(r.name) || r.type === 'script' ? 'js' : /\.css(\?|$)/.test(r.name) || r.type === 'css' || r.type === 'link' && /css/.test(r.name) ? 'css' : /\.(png|jpe?g|gif|webp|avif|svg|ico)(\?|$)/i.test(r.name) || r.type === 'img' ? 'img' : /\.(woff2?|ttf|otf)(\?|$)/i.test(r.name) ? 'font' : 'other';
    const byKind = {};
    for (const r of res) { const k = kind(r); r.kind = k; byKind[k] = byKind[k] || { count: 0, bytes: 0 }; byKind[k].count++; byKind[k].bytes += r.size; }
    const docSize = nav.encodedBodySize || nav.transferSize || 0;
    const viewportH = window.innerHeight;
    const images = Array.from(document.images).map((img) => {
      const r = img.getBoundingClientRect();
      return { src: img.currentSrc || img.src, natural: [img.naturalWidth, img.naturalHeight], shown: [Math.round(r.width), Math.round(r.height)], lazy: img.loading === 'lazy', below: r.top > viewportH * 1.2, hasSize: img.hasAttribute('width') && img.hasAttribute('height'), complete: img.complete };
    });
    const scripts = Array.from(document.querySelectorAll('script[src]')).map((s) => ({ src: s.src, async: s.async, defer: s.defer, module: s.type === 'module', head: !!s.closest('head') }));
    let depth = 0; const walk = (n, d) => { depth = Math.max(depth, d); for (const c of n.children) walk(c, d + 1); }; walk(document.documentElement, 1);
    const sheets = document.querySelectorAll('link[rel=stylesheet]').length;
    const inlineStyle = Array.from(document.querySelectorAll('style')).reduce((s, n) => s + n.textContent.length, 0);
    return JSON.stringify({
      timing: { dcl: Math.round(nav.domContentLoadedEventEnd || 0), load: Math.round(nav.loadEventEnd || 0), ttfb: Math.round(nav.responseStart || 0), fcp: Math.round(fcpEntry ? fcpEntry.startTime : 0), lcp: Math.round(perf.lcp || 0), cls: Math.round((perf.cls || 0) * 1000) / 1000, longTaskTime: Math.round(perf.longTaskTime || 0) },
      docSize, byKind, resources: res.sort((a, b) => b.size - a.size).slice(0, 30), requests: res.length + 1,
      images, scripts, dom: { nodes: document.getElementsByTagName('*').length, depth }, sheets, inlineStyle
    });
    """#

    /// Metadata and search basics.
    static let basics = #"""
    const q = (s) => document.querySelector(s);
    const meta = (n) => (q('meta[name="' + n + '"]') || {}).content || '';
    const prop = (n) => (q('meta[property="' + n + '"]') || {}).content || '';
    return JSON.stringify({
      title: document.title, description: meta('description'), lang: document.documentElement.lang, canonical: (q('link[rel=canonical]') || {}).href || '',
      viewport: meta('viewport'), robots: meta('robots'), themeColor: meta('theme-color'), charset: !!q('meta[charset]'),
      og: { title: prop('og:title'), description: prop('og:description'), image: prop('og:image'), url: prop('og:url') },
      twitterCard: meta('twitter:card'), icon: !!q('link[rel~=icon]'), manifest: !!q('link[rel=manifest]'),
      h1: Array.from(document.querySelectorAll('h1')).map((h) => (h.innerText || '').trim()).slice(0, 5),
      words: (document.body.innerText || '').trim().split(/\s+/).filter(Boolean).length,
      links: { total: document.querySelectorAll('a[href]').length, external: Array.from(document.querySelectorAll('a[href]')).filter((a) => a.host && a.host !== location.host).length,
               noRel: Array.from(document.querySelectorAll('a[target=_blank]')).filter((a) => !/noopener|noreferrer/.test(a.rel)).length },
      mixedContent: location.protocol === 'https:' ? Array.from(document.querySelectorAll('[src^="http:"],[href^="http:"]')).length : 0,
      https: location.protocol === 'https:' || location.hostname === 'localhost' || location.hostname === '127.0.0.1'
    });
    """#
}
