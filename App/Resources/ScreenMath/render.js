// Renders a model's Markdown answer with LaTeX. Everything the model writes is treated as untrusted text: raw HTML is
// escaped, the result goes through an allowlist, and only KaTeX's own output (trust off) is added afterwards.
(function () {
  "use strict";
  var out = document.getElementById("out");
  var pending = null, scheduled = false, streaming = false;

  var TAGS = { P:1, BR:1, STRONG:1, EM:1, DEL:1, CODE:1, PRE:1, UL:1, OL:1, LI:1, BLOCKQUOTE:1, H1:1, H2:1, H3:1, H4:1, H5:1, H6:1,
               TABLE:1, THEAD:1, TBODY:1, TR:1, TH:1, TD:1, HR:1, A:1, SPAN:1, DIV:1, SUP:1, SUB:1 };

  function escapeHTML(s) {
    return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
  }

  marked.use({
    gfm: true,
    breaks: false,
    renderer: {
      html: function (a) { return escapeHTML(typeof a === "object" ? a.text : a); },
      image: function (a, b, c) {
        var alt = typeof a === "object" ? (a.text || "") : (c || "");
        return escapeHTML(alt);
      }
    }
  });

  function sanitize(html) {
    var template = document.createElement("template");
    template.innerHTML = html;
    (function walk(node) {
      Array.prototype.slice.call(node.childNodes).forEach(function (child) {
        if (child.nodeType === 3) return;
        if (child.nodeType !== 1 || !TAGS[child.tagName]) { child.remove(); return; }
        Array.prototype.slice.call(child.attributes).forEach(function (attr) {
          var name = attr.name.toLowerCase();
          if (child.tagName === "A" && name === "href" && /^https?:\/\//i.test(attr.value)) return;
          if (name === "align" && /^(left|right|center)$/i.test(attr.value)) return;
          child.removeAttribute(attr.name);
        });
        walk(child);
      });
    })(template.content);
    return template.innerHTML;
  }

  function render(source) {
    var stash = [], math = [];
    var text = source;
    // Hold back a display formula that is still being written, so half a formula never shows as raw symbols.
    var open = text.match(/\$\$/g);
    if (open && open.length % 2 === 1) text = text.slice(0, text.lastIndexOf("$$"));
    var bracket = text.lastIndexOf("\\[");
    if (bracket > text.lastIndexOf("\\]")) text = text.slice(0, bracket);

    text = text.replace(/```[\s\S]*?(```|$)|`[^`\n]+`/g, function (m) { stash.push(m); return "zzcode" + (stash.length - 1) + "zz"; });

    function holdMath(tex, display) { math.push({ tex: tex, display: display }); return "zzmath" + (math.length - 1) + "zz"; }
    text = text.replace(/\$\$([\s\S]+?)\$\$/g, function (m, t) { return holdMath(t, true); });
    text = text.replace(/\\\[([\s\S]+?)\\\]/g, function (m, t) { return holdMath(t, true); });
    text = text.replace(/\\\(([\s\S]+?)\\\)/g, function (m, t) { return holdMath(t, false); });
    text = text.replace(/(^|[^\\$\d])\$(?!\s)([^$\n]+?)(?<!\s)\$(?!\d)/g, function (m, pre, t) { return pre + holdMath(t, false); });

    text = text.replace(/zzcode(\d+)zz/g, function (m, i) { return stash[+i]; });

    var html = sanitize(marked.parse(text));
    html = html.replace(/zzmath(\d+)zz/g, function (m, i) {
      var item = math[+i];
      if (!item) return "";
      try {
        return katex.renderToString(item.tex.trim(), { displayMode: item.display, throwOnError: false, trust: false, strict: "ignore",
                                                        maxSize: 20, maxExpand: 500, output: "html" });
      } catch (e) {
        return "<code>" + escapeHTML(item.tex) + "</code>";
      }
    });
    out.innerHTML = html;
    if (streaming) {
      var last = out.lastElementChild;
      if (last) last.classList.add("cursor");
    }
    Array.prototype.forEach.call(out.querySelectorAll("a"), function (a) {
      a.addEventListener("click", function (event) {
        event.preventDefault();
        window.webkit.messageHandlers.link.postMessage(a.getAttribute("href") || "");
      });
    });
  }

  function flush() {
    scheduled = false;
    if (pending === null) return;
    var text = pending;
    pending = null;
    var atBottom = (window.innerHeight + window.scrollY) >= (document.body.scrollHeight - 24);
    render(text);
    if (streaming && atBottom) window.scrollTo(0, document.body.scrollHeight);
  }

  window.fluenceSet = function (text, isStreaming) {
    pending = text;
    streaming = !!isStreaming;
    if (!scheduled) { scheduled = true; requestAnimationFrame(flush); }
  };
  window.fluenceTheme = function (name) { document.documentElement.setAttribute("data-theme", name); };
  window.fluenceScrollTop = function () { window.scrollTo(0, 0); };
  window.webkit.messageHandlers.ready.postMessage("ready");
})();
