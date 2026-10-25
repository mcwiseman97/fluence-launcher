from common import E

HTML = [
E("html-boilerplate", "HTML page boilerplate", "html", "doctype lang charset viewport starter skeleton template head meta title",
  "The minimum a modern page needs: doctype, language, encoding, a viewport tag and a title.",
  mdn="Learn_web_development/Core/Structuring_content/Webpage_metadata",
  ex=[("Starter", "html", """<!doctype html>
<html lang="en">
  <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Page title</title>
  </head>
  <body>
    <h1>Hello</h1>
  </body>
</html>""")],
  note="lang is what screen readers use to choose a voice. Without the viewport tag, phones show a zoomed-out desktop layout."),
E("semantic-landmarks", "Semantic page layout: header, nav, main, footer", "html", "semantic landmarks header nav main footer aside section article layout div",
  "Landmark elements give assistive technology and search engines the structure of the page. Prefer them to generic divs.",
  wf=["main", "nav", "header-footer", "article", "section", "aside"], mdn="Web/HTML/Element/main",
  ex=[("Layout", "html", """<body>
  <header>
    <a href="/">Site name</a>
    <nav aria-label="Main">
      <ul><li><a href="/" aria-current="page">Home</a></li><li><a href="/about">About</a></li></ul>
    </nav>
  </header>
  <main>
    <article>
      <h1>Article title</h1>
      <p>…</p>
    </article>
    <aside aria-label="Related">…</aside>
  </main>
  <footer><p>&copy; 2026</p></footer>
</body>""")],
  note="One <main> per page. Give repeated landmarks (two <nav>s) an aria-label so they can be told apart."),
E("headings", "Headings: one h1 and no skipped levels", "html", "heading h1 h2 h3 outline structure accessibility order",
  "Headings are the page's outline. Use one h1, then h2…h6 in order. Choose the level for structure, and size it with CSS.",
  wf=["headings"], mdn="Web/HTML/Element/Heading_Elements"),
E("button-vs-link", "Button or link?", "html", "button anchor a link click action navigate href onclick",
  "Links (<a href>) go somewhere. Buttons do something. Using the right one gives you keyboard support and the right screen reader role for free.",
  wf=["button", "a"], mdn="Web/HTML/Element/button",
  ex=[("Right element for the job", "html", """<a href="/cart">View cart</a>
<button type="button" id="add">Add to cart</button>
<button type="submit">Place order</button>""")],
  note="Always set type on buttons inside forms. The default is submit."),
E("form-basics", "Accessible form fields", "html", "form label input for id name placeholder accessibility fieldset legend",
  "Every control needs a visible <label>. Placeholders are hints, not labels. Name attributes decide what is submitted.",
  wf=["label", "form", "fieldset"], mdn="Web/HTML/Element/label",
  ex=[("Label + input", "html", """<form action="/subscribe" method="post">
  <p>
    <label for="email">Email address</label>
    <input id="email" name="email" type="email" autocomplete="email" required>
  </p>
  <button type="submit">Subscribe</button>
</form>"""), ("Group radios", "html", """<fieldset>
  <legend>Size</legend>
  <label><input type="radio" name="size" value="s"> Small</label>
  <label><input type="radio" name="size" value="l"> Large</label>
</fieldset>""")]),
E("input-types", "Input types: email, tel, url, number, date, search", "html", "input type email tel url number date time range color search password keyboard mobile",
  "The type attribute gives built-in validation, the right mobile keyboard and better autofill. Don't use type=text for everything.",
  wf=["input-email-tel-url", "input-number", "input-date-time", "input-range", "input-color"], mdn="Web/HTML/Element/input",
  ex=[("Common types", "html", """<input type="email" name="email" autocomplete="email">
<input type="tel" name="phone" autocomplete="tel" inputmode="tel">
<input type="url" name="site">
<input type="number" name="qty" min="1" max="10" step="1">
<input type="date" name="when" min="2026-01-01">
<input type="search" name="q">""")],
  note="type=number is for quantities. For zip codes or card numbers use inputmode=\"numeric\" with type=text."),
E("form-validation-attrs", "Built-in form validation attributes", "html", "validation required pattern minlength maxlength min max step novalidate form error",
  "required, pattern, minlength/maxlength and min/max validate in the browser with no JavaScript. Add a title or custom message to explain a pattern.",
  wf=["constraint-validation", "form-validity-pseudos"], mdn="Learn_web_development/Extensions/Forms/Form_validation",
  ex=[("Attributes", "html", """<input name="zip" required pattern="[0-9]{5}" title="Five digits" inputmode="numeric">
<input type="password" name="pw" required minlength="8" autocomplete="new-password">
<input type="number" name="age" min="13" max="120">"""), ("Style invalid fields after interaction", "css", """input:user-invalid { outline: 2px solid crimson; }
input:user-valid { outline: 2px solid seagreen; }""")],
  note=":user-invalid only matches after the user has interacted, which avoids red fields on page load."),
E("autocomplete", "autocomplete tokens", "html", "autocomplete autofill name email address password one-time-code credit card",
  "autocomplete tells browsers and password managers what a field is. It is an accessibility requirement (WCAG 1.3.5) for personal data.",
  wf=["autofill"], mdn="Web/HTML/Attributes/autocomplete",
  ex=[("Tokens", "html", """<input name="name" autocomplete="name">
<input name="email" type="email" autocomplete="email">
<input name="pw" type="password" autocomplete="new-password">   <!-- or current-password -->
<input name="code" autocomplete="one-time-code" inputmode="numeric">
<input name="street" autocomplete="street-address">""")]),
E("datalist", "datalist: suggestions for an input", "html", "datalist autocomplete suggestions options list combobox",
  "<datalist> gives a text input a list of suggested values without JavaScript. Users can still type anything.",
  wf=["datalist"], mdn="Web/HTML/Element/datalist",
  ex=[("Suggestions", "html", """<label for="city">City</label>
<input id="city" list="cities">
<datalist id="cities">
  <option value="Rexburg">
  <option value="Idaho Falls">
</datalist>""")]),
E("details-summary", "details and summary: disclosure widget", "html", "details summary accordion collapse expand toggle faq disclosure",
  "A native, keyboard-accessible show/hide widget. Give several details the same name to make an exclusive accordion.",
  wf=["details", "details-name"], mdn="Web/HTML/Element/details",
  ex=[("Accordion", "html", """<details name="faq" open>
  <summary>What is Vite?</summary>
  <p>A fast dev server and build tool.</p>
</details>
<details name="faq">
  <summary>What is Baseline?</summary>
  <p>A label for web features that work across the main browsers.</p>
</details>""")]),
E("dialog", "dialog: modal and non-modal dialogs", "html", "dialog modal popup showModal close backdrop lightbox confirm",
  "The native <dialog> element handles focus trapping, Escape to close, and the backdrop. Open it with showModal().",
  wf=["dialog"], mdn="Web/HTML/Element/dialog",
  ex=[("Open and close", "html", """<button id="open">Open</button>
<dialog id="dlg">
  <form method="dialog">
    <p>Delete this item?</p>
    <button value="cancel">Cancel</button>
    <button value="ok">Delete</button>
  </form>
</dialog>
<script>
  const dlg = document.querySelector("#dlg");
  document.querySelector("#open").addEventListener("click", () => dlg.showModal());
  dlg.addEventListener("close", () => console.log(dlg.returnValue));
</script>"""), ("Style the backdrop", "css", """dialog::backdrop { background: rgb(0 0 0 / 0.5); }""")]),
E("popover", "popover attribute", "html", "popover tooltip menu dropdown popovertarget toggle top layer",
  "Make any element a light-dismiss popup with the popover attribute and a popovertarget button. No JavaScript needed.",
  wf=["popover"], mdn="Web/API/Popover_API",
  ex=[("Menu", "html", """<button popovertarget="menu">Menu</button>
<div id="menu" popover>
  <a href="/a">One</a>
  <a href="/b">Two</a>
</div>""")],
  note="Popovers appear in the top layer, so no z-index fights. For modal behaviour use <dialog> instead."),
E("template-element", "template: reusable HTML", "html", "template clone content render list cardinality cloneNode importNode fragment",
  "<template> holds inert markup that you clone with JavaScript. It is the clean way to render lists without string concatenation.",
  wf=["template"], mdn="Web/HTML/Element/template",
  ex=[("Render a list", "html", """<ul id="list"></ul>
<template id="row">
  <li><strong class="name"></strong> <span class="role"></span></li>
</template>
<script>
  const people = [{ name: "Ada", role: "Engineer" }, { name: "Grace", role: "Admiral" }];
  const row = document.querySelector("#row");
  document.querySelector("#list").append(...people.map((p) => {
    const li = row.content.cloneNode(true);
    li.querySelector(".name").textContent = p.name;
    li.querySelector(".role").textContent = p.role;
    return li;
  }));
</script>""")],
  note="Set text with textContent, not innerHTML, so API data can't inject markup."),
E("responsive-images", "Responsive images: srcset, sizes, picture", "html", "img srcset sizes picture source responsive retina webp avif art direction",
  "Give the browser several image sizes and let it choose. Use <picture> for different formats or crops.",
  wf=["srcset", "picture", "avif", "webp"], mdn="Web/HTML/Guides/Responsive_images",
  ex=[("srcset + sizes", "html", """<img src="tent-800.jpg"
     srcset="tent-400.jpg 400w, tent-800.jpg 800w, tent-1600.jpg 1600w"
     sizes="(min-width: 60rem) 50vw, 100vw"
     alt="A green two-person tent at dusk" width="800" height="600">"""), ("Formats", "html", """<picture>
  <source srcset="tent.avif" type="image/avif">
  <source srcset="tent.webp" type="image/webp">
  <img src="tent.jpg" alt="A green two-person tent at dusk" width="800" height="600">
</picture>""")]),
E("lazy-loading", "Lazy-load images and iframes", "html", "loading lazy images iframe performance defer offscreen decoding async fetchpriority",
  "loading=\"lazy\" defers offscreen images. Never lazy-load the main hero image. Add width and height to avoid layout shift.",
  wf=["loading-lazy", "fetch-priority"], mdn="Web/HTML/Reference/Elements/img#loading",
  ex=[("Lazy below the fold", "html", """<img src="gallery-1.jpg" alt="…" width="600" height="400" loading="lazy" decoding="async">
<img src="hero.jpg" alt="…" width="1200" height="600" fetchpriority="high">""")]),
E("img-alt", "Writing alt text", "html", "alt text image accessibility decorative empty alt description figure",
  "Describe what the image communicates, not that it is an image. Use alt=\"\" for decoration so screen readers skip it.",
  wf=["alt-text-generated-content"], mdn="Web/HTML/Reference/Elements/img#alt",
  ex=[("Informative vs decorative", "html", """<img src="stove.jpg" alt="Camp stove boiling water on a rock">
<img src="divider.svg" alt="">""")]),
E("figure", "figure and figcaption", "html", "figure figcaption caption image code quote diagram",
  "Wrap self-contained media (images, charts, code) with a caption in <figure>.",
  wf=["figure"], mdn="Web/HTML/Element/figure",
  ex=[("Captioned image", "html", """<figure>
  <img src="map.png" alt="Trail map of the loop" width="600" height="400">
  <figcaption>The 5-mile loop trail.</figcaption>
</figure>""")]),
E("accessible-table", "Accessible data tables", "html", "table th caption scope thead tbody data accessibility grid",
  "Use tables for tabular data only. Mark headers with <th scope>, add a <caption>, and style layout with CSS.",
  wf=["table"], mdn="Web/HTML/Element/table",
  ex=[("Table", "html", """<table>
  <caption>Inventory</caption>
  <thead><tr><th scope="col">Item</th><th scope="col">Stock</th></tr></thead>
  <tbody>
    <tr><th scope="row">Tent</th><td>12</td></tr>
    <tr><th scope="row">Stove</th><td>4</td></tr>
  </tbody>
</table>""")]),
E("script-loading", "Loading scripts: defer and type=module", "html", "script defer async module load order domcontentloaded blocking",
  "Use defer (or type=\"module\", which is deferred by default) so scripts don't block rendering and run after the DOM is parsed.",
  wf=["js-modules", "blocking-render"], mdn="Web/HTML/Element/script",
  ex=[("Recommended", "html", """<script type="module" src="/src/main.js"></script>
<script defer src="legacy.js"></script>""")],
  note="You don't need DOMContentLoaded handlers in a deferred or module script: the DOM is ready."),
E("resource-hints", "preconnect and preload", "html", "preload preconnect dns-prefetch modulepreload resource hints performance fonts",
  "Hints tell the browser to start work early: connect to an API host, or fetch a critical font or image.",
  wf=["link-rel-preconnect", "link-rel-preload", "modulepreload"], mdn="Web/HTML/Attributes/rel/preload",
  ex=[("In <head>", "html", """<link rel="preconnect" href="https://api.example.com">
<link rel="preload" href="/fonts/inter.woff2" as="font" type="font/woff2" crossorigin>""")]),
E("data-attributes", "data-* attributes and dataset", "html", "data attribute dataset custom store state html js id",
  "Store small bits of data on elements with data-*, read them with element.dataset (camelCased).",
  wf=["dataset"], mdn="Web/HTML/How_to/Use_data_attributes",
  ex=[("HTML + JS", "html", """<button data-product-id="42" data-price="19.99">Add</button>
<script>
  document.querySelector("button").addEventListener("click", (e) => {
    const { productId, price } = e.currentTarget.dataset;   // strings
    console.log(productId, Number(price));
  });
</script>""")]),
E("aria-basics", "ARIA: use it last", "html", "aria role label labelledby describedby live current expanded hidden accessibility",
  "Prefer native elements. Use ARIA to fill gaps: aria-label for unnamed controls, aria-current for the active link, aria-live for updates, aria-expanded for toggles.",
  wf=["aria-attribute-reflection"], mdn="Web/Accessibility/ARIA",
  ex=[("Common cases", "html", """<button aria-label="Close" type="button">✕</button>
<a href="/cart" aria-current="page">Cart</a>
<button aria-expanded="false" aria-controls="panel">Details</button>
<div id="status" role="status" aria-live="polite"></div>""")],
  note="No ARIA is better than bad ARIA. A <button> never needs role=\"button\"."),
E("inert", "inert attribute", "html", "inert disable focus background modal ignore interaction",
  "inert makes an element and its descendants unfocusable and unclickable. Handy for the page behind a custom modal.",
  wf=["inert"], mdn="Web/HTML/Global_attributes/inert"),
E("hidden-until-found", "hidden=until-found", "html", "hidden until-found find in page collapsed content search",
  "Content hidden with hidden=\"until-found\" is revealed when the browser's find-in-page matches it.",
  wf=["hidden-until-found"], mdn="Web/HTML/Global_attributes/hidden"),
E("search-element", "The search element", "html", "search landmark form role=search",
  "<search> is a landmark for a site search region, replacing role=\"search\" on a form or div.",
  mdn="Web/HTML/Element/search",
  ex=[("Search", "html", """<search>
  <form action="/find">
    <label for="q">Search</label>
    <input id="q" name="q" type="search">
    <button>Go</button>
  </form>
</search>""")]),
E("time-element", "time, mark, abbr: inline semantics", "html", "time datetime mark abbr dfn kbd code small inline semantic",
  "Small inline elements add meaning: <time datetime>, <mark> for highlights, <abbr title>, <kbd>, <code>.",
  wf=["time", "mark", "abbr"], mdn="Web/HTML/Element/time",
  ex=[("Examples", "html", """<p>Posted <time datetime="2026-10-21">Oct 21, 2026</time>. Press <kbd>Ctrl</kbd>+<kbd>S</kbd>.</p>""")]),
E("progress-meter", "progress and meter", "html", "progress meter bar gauge loading value max",
  "<progress> shows task completion; <meter> shows a value within a known range (disk usage, a rating).",
  wf=["progress", "meter"], mdn="Web/HTML/Element/progress",
  ex=[("Usage", "html", """<label>Upload <progress max="100" value="60">60%</progress></label>
<label>Battery <meter min="0" max="100" low="20" optimum="100" value="85">85%</meter></label>""")]),
E("video-audio", "video and audio", "html", "video audio media controls track captions poster autoplay muted playsinline",
  "Always provide controls and captions. Autoplay only works muted.",
  wf=["video", "audio", "text-tracks"], mdn="Web/HTML/Element/video",
  ex=[("Video with captions", "html", """<video controls poster="cover.jpg" preload="metadata" width="640">
  <source src="clip.webm" type="video/webm">
  <source src="clip.mp4" type="video/mp4">
  <track kind="captions" src="clip.en.vtt" srclang="en" label="English" default>
</video>""")]),
E("target-blank", "Links that open in a new tab", "html", "target _blank rel noopener noreferrer security new tab external link",
  "Modern browsers treat target=\"_blank\" as noopener already. Warn users with visible text, and add rel=\"noreferrer\" if you don't want to send the referrer.",
  mdn="Web/HTML/Element/a#target",
  ex=[("External link", "html", """<a href="https://developer.mozilla.org" target="_blank" rel="noopener noreferrer">MDN (opens in a new tab)</a>""")]),
E("meta-description", "Page metadata for sharing and search", "html", "meta description og open graph theme-color favicon canonical social share seo",
  "A unique title and description feed search results; Open Graph tags control how links look when shared.",
  wf=["meta-theme-color"], mdn="Web/HTML/Element/meta",
  ex=[("Head tags", "html", """<meta name="description" content="Camping gear for every season.">
<meta name="theme-color" content="#4f46e5">
<meta property="og:title" content="Sleep Outside">
<meta property="og:image" content="https://example.com/share.jpg">
<link rel="icon" href="/favicon.svg" type="image/svg+xml">""")]),
E("skip-link", "Skip link", "html", "skip link navigation keyboard accessibility bypass main content",
  "A first-in-page link that lets keyboard users jump past the navigation straight to main content (WCAG 2.4.1).",
  mdn="Web/Accessibility/Guides/Understanding_WCAG/Keyboard",
  ex=[("Markup + CSS", "html", """<a class="skip" href="#main">Skip to main content</a>
...
<main id="main" tabindex="-1">…</main>

<style>
  .skip { position: absolute; inset-inline-start: 1rem; translate: 0 -200%; }
  .skip:focus { translate: 0 1rem; }
</style>""")]),
]
