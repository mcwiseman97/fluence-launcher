from common import E

CSS = [
E("center-anything", "Center something (horizontally and vertically)", "css", "center centre middle vertically horizontally align place-items margin auto flex grid how div box element text",
  "Grid with place-items is the shortest way to center. For a single element inside a block, margin-inline: auto centers horizontally.",
  wf=["grid", "flexbox"], mdn="Web/CSS/place-items",
  ex=[("Grid: two lines", "css", """.parent {
  display: grid;
  place-items: center;
  min-height: 100dvh;
}"""), ("Flexbox", "css", """.parent {
  display: flex;
  justify-content: center;
  align-items: center;
}"""), ("Horizontal only", "css", """.child { max-width: 40rem; margin-inline: auto; }""")]),
E("flexbox", "Flexbox: one-dimensional layout", "css", "flex flexbox row column justify-content align-items wrap gap flex-grow navbar toolbar",
  "Flexbox lays items out along one axis. Use it for navbars, toolbars, rows of buttons and centering.",
  wf=["flexbox", "flexbox-gap"], mdn="Web/CSS/CSS_flexible_box_layout/Basic_concepts_of_flexbox",
  ex=[("Navbar", "css", """.nav {
  display: flex;
  align-items: center;
  gap: 1rem;
}
.nav .spacer { margin-inline-start: auto; }   /* push the rest to the right */"""), ("Wrapping cards", "css", """.cards { display: flex; flex-wrap: wrap; gap: 1rem; }
.cards > * { flex: 1 1 14rem; }   /* grow, shrink, min ~14rem */""")]),
E("grid", "CSS Grid: two-dimensional layout", "css", "grid layout columns rows template areas fr repeat gap page layout columns",
  "Grid places items in rows and columns at once. Use it for page layouts and card galleries.",
  wf=["grid"], mdn="Web/CSS/CSS_grid_layout/Basic_concepts_of_grid_layout",
  ex=[("Sidebar layout", "css", """.layout {
  display: grid;
  grid-template-columns: 16rem 1fr;
  gap: 1.5rem;
}"""), ("Named areas", "css", """.page {
  display: grid;
  grid-template-columns: 1fr 3fr;
  grid-template-areas:
    "header header"
    "nav    main"
    "footer footer";
}
header { grid-area: header; }
nav { grid-area: nav; }
main { grid-area: main; }
footer { grid-area: footer; }""")]),
E("grid-auto-fit", "Responsive grid without media queries", "css", "responsive grid auto-fit auto-fill minmax cards gallery columns repeat fluid",
  "repeat(auto-fit, minmax(…, 1fr)) makes as many columns as fit and wraps automatically.",
  wf=["grid"], mdn="Web/CSS/repeat",
  ex=[("Card grid", "css", """.cards {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(min(100%, 16rem), 1fr));
  gap: 1rem;
}""")],
  note="min(100%, 16rem) stops the minimum from overflowing very narrow screens."),
E("gap", "gap: spacing between flex and grid items", "css", "gap row-gap column-gap spacing space between items margin",
  "gap spaces items without margin hacks. It works in grid, flexbox and multi-column layouts.",
  wf=["flexbox-gap"], mdn="Web/CSS/gap",
  ex=[("Usage", "css", """.row { display: flex; gap: 1rem 2rem; }   /* row-gap column-gap */""")]),
E("subgrid", "Subgrid", "css", "subgrid grid align nested card rows tracks",
  "A grid item can adopt its parent's tracks so nested content lines up across cards.",
  wf=["subgrid"], mdn="Web/CSS/CSS_grid_layout/Subgrid",
  ex=[("Aligned card rows", "css", """.cards { display: grid; grid-template-columns: repeat(3, 1fr); gap: 1rem; }
.card {
  display: grid;
  grid-row: span 3;
  grid-template-rows: subgrid;   /* title, body and button rows line up */
}""")]),
E("css-nesting", "Native CSS nesting", "css", "nesting nested & ampersand sass scss preprocessor child hover media",
  "Write child and state rules inside their parent, no Sass needed. Use & for the parent selector.",
  wf=["nesting"], mdn="Web/CSS/CSS_nesting",
  ex=[("Nested rules", "css", """.card {
  padding: 1rem;

  h2 { margin: 0; }
  &:hover { background: #f5f5ff; }
  &.featured { border: 2px solid gold; }
  .btn { padding: 0.5rem 1rem; }
  @media (width >= 40rem) { padding: 2rem; }
}""")],
  note="Nested type selectors like h2 work directly now. You can nest @media and @supports inside a rule."),
E("custom-properties", "CSS custom properties (variables)", "css", "variables custom properties var -- root theme token design system dynamic",
  "Define --names on :root and read them with var(). They cascade, can be changed in JavaScript, and make theming easy.",
  wf=["custom-properties"], mdn="Web/CSS/Using_CSS_custom_properties",
  ex=[("Theme", "css", """:root {
  --accent: #4f46e5;
  --space: 1rem;
}
.btn { background: var(--accent); padding: var(--space); }
.btn.danger { --accent: crimson; }          /* override locally */
.card { padding: var(--space, 1rem); }      /* fallback value */"""), ("Set from JavaScript", "js", """document.documentElement.style.setProperty("--accent", "tomato");""")]),
E("property-at-rule", "@property: typed custom properties", "css", "@property registered custom property animate gradient syntax inherits initial-value",
  "Registering a custom property gives it a type, so the browser can animate it (for example gradient angles).",
  wf=["registered-custom-properties"], mdn="Web/CSS/@property",
  ex=[("Animatable angle", "css", """@property --angle {
  syntax: "<angle>";
  inherits: false;
  initial-value: 0deg;
}
.spin { background: conic-gradient(from var(--angle), red, blue, red); animation: turn 3s linear infinite; }
@keyframes turn { to { --angle: 360deg; } }""")]),
E("clamp-fluid-type", "clamp(), min(), max(): fluid sizing", "css", "clamp min max fluid typography responsive font size width viewport vw rem calc",
  "clamp(min, preferred, max) lets a value grow with the viewport between two limits: fluid type without media queries.",
  wf=["min-max-clamp", "calc"], mdn="Web/CSS/clamp",
  ex=[("Fluid heading", "css", """h1 { font-size: clamp(1.75rem, 1rem + 3vw, 3rem); }
.container { width: min(100% - 2rem, 70rem); margin-inline: auto; }""")],
  note="Mix rem with vw in the preferred value so text still responds to the user's font-size setting."),
E("logical-properties", "Logical properties: margin-inline, padding-block, inset", "css", "logical properties margin-inline padding-block inset start end rtl writing mode left right top bottom",
  "Logical properties follow the writing direction, so layouts flip correctly for right-to-left languages.",
  wf=["logical-properties"], mdn="Web/CSS/CSS_logical_properties_and_values",
  ex=[("Mapping", "css", """.box {
  margin-inline: auto;        /* margin-left + margin-right */
  padding-block: 1rem;        /* padding-top + padding-bottom */
  border-inline-start: 4px solid;  /* border-left in LTR */
  inset: 0;                   /* top, right, bottom, left */
  inline-size: 20rem;         /* width */
  block-size: 10rem;          /* height */
}""")]),
E("aspect-ratio", "aspect-ratio", "css", "aspect ratio 16/9 square video image padding-top hack responsive embed",
  "Keep a box at a fixed shape with one declaration. No padding-top hack.",
  wf=["aspect-ratio"], mdn="Web/CSS/aspect-ratio",
  ex=[("Video and avatar", "css", """.video { aspect-ratio: 16 / 9; width: 100%; }
.avatar { aspect-ratio: 1; width: 4rem; border-radius: 50%; object-fit: cover; }""")]),
E("object-fit", "object-fit: crop or fit images", "css", "object-fit object-position cover contain image video crop stretch thumbnail",
  "Control how an image or video fills its box. cover crops to fill; contain fits inside.",
  wf=["object-fit", "object-position"], mdn="Web/CSS/object-fit",
  ex=[("Thumbnails", "css", """.thumb { width: 100%; aspect-ratio: 4 / 3; object-fit: cover; object-position: center top; }""")]),
E("has-selector", "The :has() parent selector", "css", "has parent selector relational conditional style based on child form validity",
  "Select an element based on what it contains. This finally makes a parent selector possible.",
  wf=["has"], mdn="Web/CSS/:has",
  ex=[("Examples", "css", """.card:has(img) { padding: 0; }
label:has(input:invalid) { color: crimson; }
form:has(:user-invalid) .submit { opacity: 0.5; }
body:has(dialog[open]) { overflow: hidden; }   /* stop background scrolling */""")]),
E("is-where", ":is() and :where()", "css", "is where selector list group specificity shorter forgiving",
  ":is() groups selectors to shorten rules. :where() does the same with zero specificity, ideal for resets and defaults.",
  wf=["is", "where"], mdn="Web/CSS/:is",
  ex=[("Usage", "css", """:is(h1, h2, h3):hover { color: var(--accent); }
:where(ul, ol) { padding-inline-start: 1.25rem; }   /* easy to override */""")]),
E("focus-visible", ":focus-visible", "css", "focus focus-visible outline keyboard accessibility ring tab :focus-within",
  ":focus-visible styles focus only when the browser decides it helps (keyboard use), so mouse users don't see rings on buttons.",
  wf=["focus-visible", "focus-within"], mdn="Web/CSS/:focus-visible",
  ex=[("Accessible focus ring", "css", """:focus-visible {
  outline: 3px solid #4f46e5;
  outline-offset: 2px;
}
.field:focus-within { border-color: #4f46e5; }   /* parent of the focused input */""")],
  note="Never remove outlines without providing a replacement."),
E("user-invalid", ":user-valid and :user-invalid", "css", "user-invalid user-valid invalid valid form validation css pseudo class after interaction",
  "Style validation state only after the user interacts, unlike :invalid which matches on page load.",
  wf=["form-validity-pseudos"], mdn="Web/CSS/:user-invalid",
  ex=[("Form feedback", "css", """input:user-invalid { border-color: crimson; }
input:user-valid { border-color: seagreen; }""")]),
E("container-queries", "Container queries", "css", "container query @container component responsive card size container-type cqw",
  "Style a component based on the size of its container instead of the viewport, so components adapt wherever you place them.",
  wf=["container-queries"], mdn="Web/CSS/CSS_containment/Container_queries",
  ex=[("Card layout", "css", """.card-wrap { container-type: inline-size; }

.card { display: grid; gap: 0.5rem; }
@container (width > 30rem) {
  .card { grid-template-columns: 8rem 1fr; }
}""")]),
E("media-query-range", "Media queries: range syntax", "css", "media query range syntax min-width max-width responsive breakpoint width >= <",
  "Write breakpoints as comparisons: (width >= 48rem). Clearer than min-width/max-width pairs.",
  wf=["media-query-range-syntax"], mdn="Web/CSS/CSS_media_queries/Using_media_queries",
  ex=[("Syntax", "css", """@media (width >= 48rem) { .layout { grid-template-columns: 1fr 3fr; } }
@media (40rem <= width < 64rem) { .tablet-only { display: block; } }
@media (hover: hover) and (pointer: fine) { .tooltip { display: block; } }""")]),
E("dark-mode", "Dark mode: color-scheme and light-dark()", "css", "dark mode prefers-color-scheme color-scheme light-dark theme night",
  "Declare color-scheme so built-in controls match, then pick colors with light-dark(), or use the prefers-color-scheme media query.",
  wf=["light-dark", "color-scheme", "prefers-color-scheme"], mdn="Web/CSS/color_value/light-dark",
  ex=[("light-dark()", "css", """:root { color-scheme: light dark; }
body {
  background: light-dark(#ffffff, #111827);
  color: light-dark(#111827, #f9fafb);
}"""), ("Media query", "css", """@media (prefers-color-scheme: dark) {
  :root { --bg: #111827; --text: #f9fafb; }
}""")]),
E("reduced-motion", "Respect prefers-reduced-motion", "css", "prefers-reduced-motion animation accessibility motion vestibular reduce transition",
  "Some people get sick from large movements. Provide calmer alternatives when the user asks for reduced motion.",
  wf=["prefers-reduced-motion"], mdn="Web/CSS/@media/prefers-reduced-motion",
  ex=[("Safe default", "css", """@media (prefers-reduced-motion: reduce) {
  *, *::before, *::after {
    animation-duration: 0.01ms !important;
    animation-iteration-count: 1 !important;
    transition-duration: 0.01ms !important;
    scroll-behavior: auto !important;
  }
}"""), ("Opt in to motion", "css", """@media (prefers-reduced-motion: no-preference) {
  .hero { animation: float 4s ease-in-out infinite; }
}""")]),
E("color-mix", "color-mix() and modern color", "css", "color-mix oklch oklab hsl rgb relative color lighten darken tint shade mix palette",
  "Mix, lighten and darken colors in CSS. Mixing in oklch gives smoother, more even results than rgb.",
  wf=["color-mix", "oklab", "relative-color"], mdn="Web/CSS/color_value/color-mix",
  ex=[("Mix", "css", """.btn:hover { background: color-mix(in oklch, var(--accent) 85%, black); }
.tint { background: color-mix(in srgb, var(--accent) 10%, white); }"""), ("Relative color", "css", """.soft { background: oklch(from var(--accent) l c h / 0.15); }""")]),
E("modern-color-syntax", "rgb() and hsl() without commas", "css", "rgb hsl alpha slash space separated rgba hsla color syntax opacity",
  "Modern color functions use spaces and a slash for alpha. rgba() and hsla() are just aliases now.",
  wf=["rgb"], mdn="Web/CSS/color_value/rgb",
  ex=[("Syntax", "css", """color: rgb(0 0 0 / 50%);
color: hsl(220 90% 56% / 0.8);
color: oklch(62% 0.2 277);""")]),
E("transitions", "Transitions", "css", "transition animate hover smooth property duration easing timing function",
  "Animate between two states. Transition only transform and opacity when you can: they are cheap for the browser.",
  wf=["transitions"], mdn="Web/CSS/CSS_transitions/Using_CSS_transitions",
  ex=[("Hover lift", "css", """.card {
  transition: transform 0.25s ease, box-shadow 0.25s ease;
}
.card:hover { transform: translateY(-4px); box-shadow: 0 12px 24px rgb(0 0 0 / 0.15); }""")]),
E("keyframe-animations", "@keyframes animations", "css", "keyframes animation animate loop spin pulse fade slide infinite fill-mode",
  "Define named steps with @keyframes, then apply them with the animation shorthand.",
  wf=["animations-css"], mdn="Web/CSS/CSS_animations/Using_CSS_animations",
  ex=[("Fade in and spin", "css", """@keyframes fade-in { from { opacity: 0; translate: 0 0.5rem; } }
.toast { animation: fade-in 0.4s ease-out both; }

@keyframes spin { to { rotate: 360deg; } }
.spinner { animation: spin 0.8s linear infinite; }""")],
  note="Omit the 'to' keyframe and the browser animates to the element's normal style."),
E("easing-linear", "Easing: cubic-bezier() and linear()", "css", "easing timing function cubic-bezier linear() spring bounce ease-in-out steps",
  "cubic-bezier() shapes one curve. linear() takes many points, so you can write springs and bounces in plain CSS.",
  wf=["cubic-bezier-easing", "linear-easing", "steps-easing"], mdn="Web/CSS/easing-function",
  ex=[("Examples", "css", """.a { transition: transform 0.4s cubic-bezier(0.34, 1.56, 0.64, 1); }   /* overshoot */
.b { transition: transform 0.6s linear(0, 0.4, 0.9, 1.08, 0.98, 1); }      /* spring-ish */""")],
  note="Use the Easing tab in CSS Tools to design curves visually."),
E("individual-transforms", "translate, rotate, scale properties", "css", "translate rotate scale transform individual properties animate independently",
  "Transforms are separate properties now, so you can animate one without rewriting the others.",
  wf=["individual-transforms"], mdn="Web/CSS/translate",
  ex=[("Usage", "css", """.icon { translate: 0 -4px; rotate: 10deg; scale: 1.1; }
.icon:hover { scale: 1.25; }   /* no need to repeat translate/rotate */""")]),
E("starting-style", "@starting-style: animate on insert", "css", "starting-style entry animation display none popover dialog appear transition fade",
  "Gives an element a starting style so it can transition when it first renders, with no JavaScript trick.",
  wf=["starting-style", "transition-behavior"], mdn="Web/CSS/@starting-style",
  ex=[("Fade a popover in and out", "css", """[popover] {
  opacity: 1;
  transition: opacity 0.3s, display 0.3s allow-discrete, overlay 0.3s allow-discrete;

  @starting-style { opacity: 0; }
}
[popover]:not(:popover-open) { opacity: 0; }""")]),
E("view-transitions", "View Transitions", "css", "view transition animate page navigation morph startViewTransition spa shared element",
  "Animate between DOM states (and, across pages, navigations) with a snapshot crossfade you can customise in CSS.",
  wf=["view-transitions", "cross-document-view-transitions"], mdn="Web/API/View_Transition_API",
  ex=[("SPA", "js", """document.startViewTransition(() => {
  updateTheDOM();
});"""), ("Name an element to morph it", "css", """.hero-image { view-transition-name: hero; }""")]),
E("scroll-driven-animations", "Scroll-driven animations", "css", "scroll timeline view timeline animation-timeline parallax progress bar reveal scroll",
  "Tie an animation's progress to scrolling, without JavaScript. Great for reading-progress bars and reveal effects.",
  wf=["scroll-driven-animations"], mdn="Web/CSS/CSS_scroll-driven_animations",
  ex=[("Reading progress", "css", """.progress {
  position: fixed; inset: 0 0 auto 0; height: 4px; background: #4f46e5;
  transform-origin: 0 50%;
  animation: grow auto linear;
  animation-timeline: scroll();
}
@keyframes grow { from { scale: 0 1; } to { scale: 1 1; } }""")]),
E("cascade-layers", "@layer: control the cascade", "css", "layer cascade specificity order reset base utilities override framework",
  "Layers let you decide which group of styles wins regardless of selector specificity.",
  wf=["cascade-layers"], mdn="Web/CSS/@layer",
  ex=[("Order", "css", """@layer reset, base, components, utilities;

@layer base { a { color: var(--accent); } }
@layer utilities { .hidden { display: none; } }""")]),
E("scope-at-rule", "@scope", "css", "scope @scope donut component style boundary limit selectors",
  "Limit a rule's reach to a part of the DOM, with an optional lower boundary.",
  wf=["scope"], mdn="Web/CSS/@scope",
  ex=[("Scoped to a card", "css", """@scope (.card) to (.card-footer) {
  a { color: crimson; }
}""")]),
E("scroll-snap", "Scroll snap", "css", "scroll snap carousel slider gallery scroll-snap-type scroll-snap-align horizontal",
  "Make a scroll container stop neatly on children, for carousels and galleries.",
  wf=["scroll-snap"], mdn="Web/CSS/CSS_scroll_snap",
  ex=[("Carousel", "css", """.track {
  display: flex; gap: 1rem; overflow-x: auto;
  scroll-snap-type: x mandatory;
  overscroll-behavior-x: contain;
}
.track > * { flex: 0 0 80%; scroll-snap-align: center; }""")]),
E("sticky", "position: sticky", "css", "sticky position header table heading scroll stick top",
  "Sticks to an edge while its container is in view. Needs an offset like top: 0, and no ancestor with overflow hidden.",
  wf=["sticky-positioning"], mdn="Web/CSS/position",
  ex=[("Sticky header", "css", """.site-header { position: sticky; top: 0; background: Canvas; z-index: 10; }""")]),
E("inset-shorthand", "inset and absolute positioning", "css", "inset top right bottom left absolute fixed overlay cover position shorthand",
  "inset: 0 replaces four declarations. Combine with position: absolute to cover a parent.",
  wf=["absolute-positioning", "logical-properties"], mdn="Web/CSS/inset",
  ex=[("Overlay", "css", """.overlay { position: absolute; inset: 0; background: rgb(0 0 0 / 0.4); }""")]),
E("viewport-units", "Viewport units: dvh, svh, lvh", "css", "viewport units vh dvh svh lvh mobile address bar full height 100vh",
  "On phones 100vh includes the area behind the browser toolbar. Use dvh (dynamic), svh (smallest) or lvh (largest).",
  wf=["viewport-unit-variants", "viewport-units"], mdn="Web/CSS/length#relative_length_units_based_on_viewport",
  ex=[("Full-height section", "css", """.hero { min-height: 100dvh; }""")]),
E("text-wrap", "text-wrap: balance and pretty", "css", "text-wrap balance pretty headings widows orphans line breaks typography",
  "balance evens out line lengths in short blocks like headings; pretty avoids single-word last lines in paragraphs.",
  wf=["text-wrap-balance", "text-wrap-pretty"], mdn="Web/CSS/text-wrap",
  ex=[("Usage", "css", """h1, h2, blockquote { text-wrap: balance; }
p { text-wrap: pretty; }""")]),
E("line-clamp", "Truncate text: ellipsis and line-clamp", "css", "line-clamp ellipsis truncate text-overflow overflow lines clamp multiline",
  "Cut text with an ellipsis after one line (text-overflow) or several (line-clamp).",
  wf=["line-clamp", "text-overflow"], mdn="Web/CSS/line-clamp",
  ex=[("One line", "css", """.one { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }"""), ("Three lines", "css", """.three { display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 3; line-clamp: 3; overflow: hidden; }""")]),
E("accent-color", "accent-color", "css", "accent-color checkbox radio range progress form control color style brand",
  "Tint native checkboxes, radios, sliders and progress bars with your brand color in one line.",
  wf=["accent-color"], mdn="Web/CSS/accent-color",
  ex=[("Usage", "css", """:root { accent-color: #4f46e5; }""")]),
E("field-sizing", "field-sizing: auto-growing inputs", "css", "field-sizing content textarea auto grow resize input height width",
  "A textarea or input can grow to fit its content with field-sizing: content.",
  wf=["field-sizing"], mdn="Web/CSS/field-sizing",
  ex=[("Auto-growing textarea", "css", """textarea { field-sizing: content; min-height: 3lh; max-height: 12lh; }""")]),
E("anchor-positioning", "Anchor positioning", "css", "anchor positioning tooltip popover dropdown position-anchor anchor() attach",
  "Attach a tooltip or menu to another element in pure CSS, with automatic fallback positions.",
  wf=["anchor-positioning"], mdn="Web/CSS/CSS_anchor_positioning",
  ex=[("Tooltip", "css", """.trigger { anchor-name: --tip; }
.tooltip {
  position: fixed; position-anchor: --tip;
  position-area: top;
  position-try-fallbacks: flip-block;
}""")]),
E("box-sizing-reset", "A small modern reset", "css", "reset normalize box-sizing margin base styles starter defaults",
  "A few lines remove most layout surprises: border-box sizing, responsive media and inherited form fonts.",
  wf=["box-sizing"], mdn="Web/CSS/box-sizing",
  ex=[("Reset", "css", """*, *::before, *::after { box-sizing: border-box; }
body { margin: 0; line-height: 1.5; }
img, picture, video, svg { display: block; max-width: 100%; height: auto; }
input, button, textarea, select { font: inherit; }
@media (prefers-reduced-motion: no-preference) { html { scroll-behavior: smooth; } }""")]),
E("system-fonts", "Font stacks and font-display", "css", "font family system-ui stack font-face font-display swap woff2 typography variable fonts",
  "system-ui is a fast, native-looking stack. For web fonts use WOFF2 and font-display: swap.",
  wf=["font-display", "font-family-system"], mdn="Web/CSS/@font-face",
  ex=[("Stack", "css", """body { font-family: system-ui, -apple-system, "Segoe UI", Roboto, sans-serif; }"""), ("@font-face", "css", """@font-face {
  font-family: "Inter";
  src: url("/fonts/inter.woff2") format("woff2");
  font-weight: 100 900;      /* variable font */
  font-display: swap;
}""")]),
E("scrollbar-gutter", "scrollbar-gutter and overscroll", "css", "scrollbar gutter overscroll-behavior layout shift scroll chaining color width",
  "Reserve space for the scrollbar so layout doesn't jump, and stop scroll chaining out of modals.",
  wf=["scrollbar-gutter", "overscroll-behavior", "scrollbar-color"], mdn="Web/CSS/scrollbar-gutter",
  ex=[("Usage", "css", """html { scrollbar-gutter: stable; }
.modal { overscroll-behavior: contain; }""")]),
E("backdrop-filter", "backdrop-filter (glass effect)", "css", "backdrop-filter blur glass frosted translucent filter liquid glass",
  "Blur what is behind an element. Pair it with a translucent background.",
  wf=["backdrop-filter"], mdn="Web/CSS/backdrop-filter",
  ex=[("Frosted bar", "css", """.bar { background: rgb(255 255 255 / 0.6); backdrop-filter: blur(12px) saturate(1.4); }""")]),
E("content-visibility", "content-visibility: skip offscreen rendering", "css", "content-visibility auto performance render skip long page contain-intrinsic-size",
  "Let the browser skip layout and paint for offscreen sections of a long page.",
  wf=["content-visibility"], mdn="Web/CSS/content-visibility",
  ex=[("Usage", "css", """.section { content-visibility: auto; contain-intrinsic-size: auto 600px; }""")]),
E("supports", "@supports: feature queries", "css", "supports feature query fallback progressive enhancement detect",
  "Apply styles only if the browser understands a declaration or selector.",
  wf=["css-supports"], mdn="Web/CSS/@supports",
  ex=[("Usage", "css", """@supports (display: grid) and (gap: 1rem) { .layout { display: grid; } }
@supports selector(:has(a)) { .card:has(a) { cursor: pointer; } }""")]),
E("marker-backdrop", "::marker, ::backdrop, ::placeholder, ::selection", "css", "pseudo element marker backdrop placeholder selection first-letter style list bullet",
  "Style parts of an element that used to need extra markup.",
  mdn="Web/CSS/Pseudo-elements",
  ex=[("Examples", "css", """li::marker { color: var(--accent); }
input::placeholder { color: GrayText; }
::selection { background: #fde68a; }
p::first-letter { font-size: 2em; float: left; }""")]),
E("clip-mask", "clip-path and masks", "css", "clip-path mask shape polygon circle inset crop reveal blob",
  "Cut elements into shapes with clip-path, or fade them with mask-image.",
  wf=["clip-path", "masks"], mdn="Web/CSS/clip-path",
  ex=[("Shapes", "css", """.circle { clip-path: circle(50%); }
.fade { mask-image: linear-gradient(to bottom, black 60%, transparent); }""")]),
E("css-counters", "Counters and numbered lists", "css", "counter counter-reset counter-increment numbering headings list ::before content",
  "Number headings or steps automatically with CSS counters.",
  wf=["counters"], mdn="Web/CSS/CSS_counter_styles/Using_CSS_counters",
  ex=[("Numbered steps", "css", """ol.steps { counter-reset: step; list-style: none; }
ol.steps li::before { counter-increment: step; content: counter(step) ". "; font-weight: 700; }""")]),
E("hyphens-wrap", "Long words: overflow-wrap and hyphens", "css", "overflow-wrap word-break hyphens long word url break wrap overflow text",
  "Stop long words and URLs from breaking layouts.",
  wf=["overflow-wrap", "hyphens"], mdn="Web/CSS/overflow-wrap",
  ex=[("Usage", "css", """.prose { overflow-wrap: anywhere; hyphens: auto; }   /* set lang on <html> for hyphens */""")]),
]
