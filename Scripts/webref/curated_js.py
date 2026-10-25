from common import E

JS = [
E("const-let", "const and let", "js", "const let var declare variable block scope reassign immutable",
  "Use const by default and let when you must reassign. Both are block-scoped; var is function-scoped and hoisted.",
  wf=["let-const"], mdn="Web/JavaScript/Reference/Statements/const",
  ex=[("Usage", "js", """const tax = 0.08;          // never reassigned
let total = 0;             // reassigned
for (const item of cart) total += item.price;""")]),
E("arrow-functions", "Arrow functions", "js", "arrow function => callback this lexical short syntax lambda",
  "A shorter function syntax that doesn't have its own this. Great for callbacks, less so for object methods.",
  mdn="Web/JavaScript/Reference/Functions/Arrow_functions",
  ex=[("Forms", "js", """const double = (n) => n * 2;
const getName = (user) => user.name;
const toObj = (id) => ({ id });          // wrap an object literal in parentheses
button.addEventListener("click", () => console.log("hi"));""")]),
E("template-literals", "Template literals", "js", "template literal backtick string interpolation multiline concatenation ${}",
  "Backticks give you interpolation and multi-line strings.",
  wf=["template-literals"], mdn="Web/JavaScript/Reference/Template_literals",
  ex=[("Usage", "js", """const name = "Ada";
const html = `
  <li class="item">
    <h3>${name}</h3>
    <p>Total: $${(19.99 * 2).toFixed(2)}</p>
  </li>`;""")],
  note="Never put untrusted data in innerHTML with template literals. Use textContent or escape it first."),
E("destructuring", "Destructuring", "js", "destructuring object array unpack extract rename default values parameters",
  "Pull values out of objects and arrays in one line, with renaming and defaults.",
  wf=["destructuring"], mdn="Web/JavaScript/Reference/Operators/Destructuring",
  ex=[("Objects and arrays", "js", """const { name, price = 0, tags: [first] } = product;
const [a, b] = [1, 2];
const { data: items } = await response.json();     // rename
function show({ title, author = "Unknown" }) {}    // in parameters""")]),
E("spread-rest", "Spread and rest (...)", "js", "spread rest ... copy merge array object clone arguments parameters",
  "Spread expands an array or object; rest collects the remaining items.",
  wf=["spread"], mdn="Web/JavaScript/Reference/Operators/Spread_syntax",
  ex=[("Usage", "js", """const copy = [...items, newItem];
const merged = { ...defaults, ...options };
const without = items.filter((i) => i.id !== id);
function sum(...nums) { return nums.reduce((a, b) => a + b, 0); }""")]),
E("optional-chaining", "Optional chaining ?. and nullish ??", "js", "optional chaining ?. nullish coalescing ?? default undefined null safe access",
  "?. stops at null or undefined instead of throwing. ?? falls back only for null/undefined, unlike || which also replaces 0 and an empty string.",
  wf=["nullish-coalescing"], mdn="Web/JavaScript/Reference/Operators/Optional_chaining",
  ex=[("Usage", "js", """const city = user?.address?.city ?? "Unknown";
const count = cart.count ?? 0;          // 0 stays 0
button?.addEventListener("click", run);
list.at?.(-1);""")]),
E("logical-assignment", "Logical assignment: ||=  &&=  ??=", "js", "logical assignment ||= &&= ??= default conditional update",
  "Combine a check and an assignment in one operator.",
  wf=["logical-assignments"], mdn="Web/JavaScript/Reference/Operators/Nullish_coalescing_assignment",
  ex=[("Usage", "js", """options.retries ??= 3;       // only if null or undefined
user.name ||= "Guest";       // if falsy
cache.value &&= refresh(cache.value);""")]),
E("modules", "ES modules: import and export", "js", "modules import export esm type=module default named dynamic import vite bundle",
  "Split code into files with import/export. Browsers and Vite both support them natively.",
  wf=["js-modules"], mdn="Web/JavaScript/Guide/Modules",
  ex=[("Files", "js", """// cart.js
export const TAX = 0.08;
export function total(items) { return items.reduce((s, i) => s + i.price, 0) * (1 + TAX); }
export default class Cart {}

// main.js
import Cart, { total, TAX } from "./cart.js";
const { initMap } = await import("./map.js");   // load on demand""")],
  note="Use a script tag with type=\"module\" in HTML. Relative imports need the file extension in the browser."),
E("async-await", "async / await", "js", "async await promise asynchronous then fetch sequential parallel top-level await",
  "Write asynchronous code that reads top to bottom. Wrap awaits in try/catch.",
  wf=["async-await", "top-level-await"], mdn="Web/JavaScript/Reference/Statements/async_function",
  ex=[("Pattern", "js", """async function load() {
  try {
    const response = await fetch("/api/items");
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    return await response.json();
  } catch (error) {
    console.error("Could not load", error);
    return [];
  }
}"""), ("In parallel", "js", """const [user, orders] = await Promise.all([getUser(), getOrders()]);""")]),
E("fetch-json", "fetch: GET and POST JSON", "js", "fetch http request api get post json headers body ajax xhr response ok",
  "fetch returns a promise that only rejects on network failure. Always check response.ok.",
  wf=["fetch"], mdn="Web/API/Fetch_API/Using_Fetch",
  ex=[("GET", "js", """const response = await fetch("https://api.example.com/items?limit=10");
if (!response.ok) throw new Error(`HTTP ${response.status}`);
const items = await response.json();"""), ("POST JSON", "js", """const response = await fetch("/api/orders", {
  method: "POST",
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify({ sku: "tent-2", qty: 1 }),
});
const result = await response.json();""")],
  note="Calling a different origin needs the server to allow it with CORS headers. You can't fix a CORS error from the browser; use a server or a proxy."),
E("abort-timeout", "Cancel or time out a fetch", "js", "abortcontroller abort timeout signal cancel fetch debounce search type ahead",
  "Pass an AbortSignal to cancel a request, or AbortSignal.timeout() to give up after a time.",
  wf=["aborting", "abortsignal-timeout"], mdn="Web/API/AbortController",
  ex=[("Timeout", "js", """const response = await fetch(url, { signal: AbortSignal.timeout(5000) });"""), ("Cancel the previous request", "js", """let controller;
async function search(q) {
  controller?.abort();
  controller = new AbortController();
  try {
    const r = await fetch(`/search?q=${encodeURIComponent(q)}`, { signal: controller.signal });
    return await r.json();
  } catch (e) { if (e.name !== "AbortError") throw e; }
}""")]),
E("promise-combinators", "Promise.all, allSettled, any, race", "js", "promise all allSettled any race withResolvers parallel concurrent",
  "Run promises together: all fails fast, allSettled reports every result, any takes the first success, race the first to finish.",
  wf=["promise-allsettled", "promise-any", "promise-withresolvers"], mdn="Web/JavaScript/Reference/Global_Objects/Promise",
  ex=[("allSettled", "js", """const results = await Promise.allSettled(urls.map((u) => fetch(u)));
const ok = results.filter((r) => r.status === "fulfilled").map((r) => r.value);""")]),
E("array-methods", "map, filter, reduce, find, some, every", "js", "array map filter reduce find findIndex some every forEach transform list loop",
  "The core array methods replace most manual loops. Each returns a new value without changing the original array (except sort, push, splice).",
  wf=["array-iteration-methods", "array-find"], mdn="Web/JavaScript/Reference/Global_Objects/Array",
  ex=[("Usage", "js", """const prices = items.map((i) => i.price);
const cheap = items.filter((i) => i.price < 20);
const total = items.reduce((sum, i) => sum + i.price, 0);
const tent = items.find((i) => i.name === "Tent");     // first match or undefined
const hasStove = items.some((i) => i.name === "Stove");
const allPacked = items.every((i) => i.packed);""")]),
E("array-new-methods", "at, findLast, toSorted, toReversed, with", "js", "array at findLast toSorted toReversed toSpliced with immutable copy sort without mutating negative index",
  "Newer array methods avoid mutating the original and make common tasks clearer.",
  wf=["array-at", "array-findlast", "array-by-copy"], mdn="Web/JavaScript/Reference/Global_Objects/Array/toSorted",
  ex=[("Usage", "js", """items.at(-1);                                 // last item
items.findLast((i) => i.packed);
const sorted = items.toSorted((a, b) => a.price - b.price);   // original untouched
const updated = items.with(2, newItem);                       // replace index 2, return a copy""")]),
E("includes-flat", "includes, flat, flatMap, Array.from", "js", "includes indexOf flat flatMap Array.from unique set range length convert iterable nodelist",
  "Handy helpers for membership tests, flattening and turning iterables into arrays.",
  wf=["array-includes", "array-flat", "array-from"], mdn="Web/JavaScript/Reference/Global_Objects/Array/includes",
  ex=[("Usage", "js", """["a", "b"].includes("a");                       // true
const unique = [...new Set(tags)];
const range = Array.from({ length: 5 }, (_, i) => i + 1);   // [1,2,3,4,5]
const els = [...document.querySelectorAll(".item")];       // NodeList to array""")]),
E("object-helpers", "Object.entries, fromEntries, groupBy", "js", "object entries keys values fromEntries groupBy hasOwn iterate loop transform map",
  "Turn objects into arrays and back to transform them, and group lists by a key.",
  wf=["array-group", "object-hasown"], mdn="Web/JavaScript/Reference/Global_Objects/Object",
  ex=[("Usage", "js", """const prices = { tent: 120, stove: 45 };
const withTax = Object.fromEntries(Object.entries(prices).map(([k, v]) => [k, v * 1.08]));
const byType = Object.groupBy(products, (p) => p.type);     // { tents: [...], packs: [...] }
Object.hasOwn(prices, "tent");""")]),
E("structured-clone", "structuredClone: deep copy", "js", "structuredClone deep copy clone object JSON parse stringify nested",
  "Deep-copy plain data (including Dates, Maps and Sets) without JSON tricks.",
  wf=["structured-clone"], mdn="Web/API/Window/structuredClone",
  ex=[("Usage", "js", """const copy = structuredClone(state);   // not for functions or DOM nodes""")]),
E("json", "JSON.parse and JSON.stringify", "js", "json parse stringify serialize deserialize error try catch indent reviver",
  "Convert between text and objects. parse throws on invalid JSON, so wrap it in try/catch.",
  mdn="Web/JavaScript/Reference/Global_Objects/JSON",
  ex=[("Usage", "js", """const text = JSON.stringify(cart, null, 2);     // pretty-printed
try { const data = JSON.parse(raw); } catch { console.warn("Bad JSON"); }""")]),
E("localstorage", "localStorage: save data in the browser", "js", "localStorage sessionStorage save cart persist storage cookies json favorites settings",
  "Store small strings per origin. Wrap values in JSON.stringify/parse and guard against missing or corrupt data.",
  wf=["localstorage"], mdn="Web/API/Window/localStorage",
  ex=[("Cart helpers", "js", """export function getCart() {
  try { return JSON.parse(localStorage.getItem("cart")) ?? []; }
  catch { return []; }
}
export function saveCart(cart) {
  localStorage.setItem("cart", JSON.stringify(cart));
}""")],
  note="Don't store secrets or personal data in localStorage. Any script on the page can read it."),
E("url-search-params", "URL and URLSearchParams", "js", "url URLSearchParams query string parameters encode build searchParams location",
  "Build and read URLs safely instead of concatenating strings.",
  wf=["url"], mdn="Web/API/URL",
  ex=[("Usage", "js", """const url = new URL("https://api.example.com/search");
url.searchParams.set("q", "tent & stove");     // encoded for you
url.searchParams.set("limit", 10);
fetch(url);

const params = new URLSearchParams(location.search);
const id = params.get("product");""")]),
E("formdata", "FormData: read a form", "js", "FormData form submit read values entries fromEntries serialize fetch body",
  "Collect all fields of a form (including files) with one constructor.",
  wf=["fetch-formdata"], mdn="Web/API/FormData",
  ex=[("Submit handler", "js", """form.addEventListener("submit", async (event) => {
  event.preventDefault();
  const data = new FormData(form);
  const values = Object.fromEntries(data);          // { email: "...", ... }
  await fetch("/api/subscribe", { method: "POST", body: data });
});""")]),
E("constraint-validation-api", "Form validation with JavaScript", "js", "validation checkValidity reportValidity setCustomValidity validity validationMessage form constraint",
  "Use the Constraint Validation API to read the browser's validation state and show your own messages.",
  wf=["constraint-validation"], mdn="Web/API/Constraint_validation",
  ex=[("Custom messages", "js", """const email = form.elements.email;

email.addEventListener("input", () => {
  email.setCustomValidity("");                       // clear first
  if (email.validity.typeMismatch) email.setCustomValidity("Enter an email like name@example.com");
  error.textContent = email.validationMessage;
});

form.addEventListener("submit", (e) => {
  if (!form.checkValidity()) { e.preventDefault(); form.reportValidity(); }
});""")]),
E("event-listeners", "addEventListener, options and delegation", "js", "event listener click addEventListener delegation once passive signal remove target currentTarget bubbling",
  "Attach handlers in JavaScript, not in HTML attributes. Delegate to a parent for dynamic lists.",
  wf=["events"], mdn="Web/API/EventTarget/addEventListener",
  ex=[("Delegation", "js", """list.addEventListener("click", (event) => {
  const button = event.target.closest("button[data-remove]");
  if (!button) return;
  removeItem(button.dataset.remove);
});"""), ("Options", "js", """el.addEventListener("click", run, { once: true });
window.addEventListener("scroll", onScroll, { passive: true });
const ac = new AbortController();
el.addEventListener("click", run, { signal: ac.signal });   // ac.abort() removes it""")]),
E("dom-selecting", "querySelector, closest, matches", "js", "dom select querySelector querySelectorAll getElementById closest matches find element",
  "querySelector takes any CSS selector. closest walks up; matches tests an element.",
  mdn="Web/API/Document/querySelector",
  ex=[("Usage", "js", """const form = document.querySelector("#signup");
const buttons = document.querySelectorAll("button.add");
buttons.forEach((b) => b.addEventListener("click", add));
const card = event.target.closest(".card");""")]),
E("dom-update", "Create and update DOM safely", "js", "dom create element append replaceChildren textContent innerHTML classList toggle attributes insert remove",
  "Prefer textContent and createElement over innerHTML for data you didn't write.",
  mdn="Web/API/Element/append",
  ex=[("Usage", "js", """const li = document.createElement("li");
li.textContent = item.name;               // safe: no HTML parsing
li.classList.toggle("done", item.done);
list.append(li);
list.replaceChildren(...items.map(renderItem));   // swap all children
el.hidden = true;
el.setAttribute("aria-expanded", "true");""")]),
E("intersection-observer", "IntersectionObserver", "js", "intersection observer lazy load infinite scroll reveal in view visible scroll animate",
  "Know when elements enter the viewport, for lazy loading, scroll reveals and infinite scroll, without scroll listeners.",
  wf=["intersection-observer"], mdn="Web/API/Intersection_Observer_API",
  ex=[("Reveal on scroll", "js", """const observer = new IntersectionObserver((entries) => {
  for (const entry of entries) {
    if (entry.isIntersecting) { entry.target.classList.add("visible"); observer.unobserve(entry.target); }
  }
}, { threshold: 0.2 });
document.querySelectorAll(".reveal").forEach((el) => observer.observe(el));""")]),
E("resize-mutation-observers", "ResizeObserver and MutationObserver", "js", "resize observer mutation observer watch size change dom change",
  "Watch an element's size or the DOM for changes.",
  wf=["resize-observer", "mutationobserver"], mdn="Web/API/ResizeObserver",
  ex=[("ResizeObserver", "js", """new ResizeObserver(([entry]) => console.log(entry.contentRect.width)).observe(box);""")]),
E("classes", "Classes and private fields", "js", "class constructor extends static private # field getter setter method object oriented",
  "Class syntax with # private fields keeps internals private.",
  wf=["class-syntax"], mdn="Web/JavaScript/Reference/Classes",
  ex=[("Usage", "js", """class Cart {
  #items = [];
  static fromJSON(json) { const c = new Cart(); c.#items = JSON.parse(json); return c; }
  add(item) { this.#items.push(item); return this; }
  get total() { return this.#items.reduce((s, i) => s + i.price, 0); }
}""")]),
E("custom-elements", "Web components: custom elements", "js", "custom element web component customElements define shadow dom template reusable tag class HTMLElement",
  "Define your own HTML tags with a class and customElements.define(). The name must contain a hyphen.",
  wf=["autonomous-custom-elements", "shadow-dom"], mdn="Web/API/Web_components/Using_custom_elements",
  ex=[("Usage", "js", """class RatingStars extends HTMLElement {
  connectedCallback() {
    const n = Number(this.getAttribute("value") ?? 0);
    this.textContent = "★".repeat(n) + "☆".repeat(5 - n);
  }
}
customElements.define("rating-stars", RatingStars);
// <rating-stars value="4"></rating-stars>""")]),
E("intl", "Intl: format numbers, dates, lists", "js", "intl NumberFormat DateTimeFormat RelativeTimeFormat currency date time format locale plural list",
  "Format for the user's locale instead of hand-writing strings.",
  wf=["intl", "intl-relative-time-format", "intl-list-format"], mdn="Web/JavaScript/Reference/Global_Objects/Intl",
  ex=[("Usage", "js", """new Intl.NumberFormat("en-US", { style: "currency", currency: "USD" }).format(1234.5);   // $1,234.50
new Intl.DateTimeFormat("en-US", { dateStyle: "medium" }).format(new Date());
new Intl.RelativeTimeFormat("en", { numeric: "auto" }).format(-1, "day");                 // yesterday
new Intl.ListFormat("en", { type: "conjunction" }).format(["tent", "stove", "lantern"]);""")]),
E("dates", "Working with dates", "js", "date time temporal parse iso timezone utc format toISOString getTime difference days",
  "Parse ISO strings, compute differences in milliseconds, and format with Intl. Temporal is the newer replacement.",
  wf=["date", "temporal"], mdn="Web/JavaScript/Reference/Global_Objects/Date",
  ex=[("Usage", "js", """const d = new Date("2026-10-21T09:00:00Z");
d.toISOString();                               // store this
const days = Math.round((end - start) / 86_400_000);
const tomorrow = new Date(Date.now() + 24 * 60 * 60 * 1000);""")]),
E("timers-raf", "setTimeout, setInterval, requestAnimationFrame", "js", "setTimeout setInterval requestAnimationFrame debounce throttle timer delay animation loop clearTimeout",
  "Timers run later; requestAnimationFrame runs before the next paint, the right place for animation work.",
  wf=["settimeout", "setinterval", "request-animation-frame"], mdn="Web/API/Window/setTimeout",
  ex=[("Debounce", "js", """function debounce(fn, ms = 300) {
  let id;
  return (...args) => { clearTimeout(id); id = setTimeout(() => fn(...args), ms); };
}
input.addEventListener("input", debounce((e) => search(e.target.value)));"""), ("Animation loop", "js", """function tick(time) { draw(time); requestAnimationFrame(tick); }
requestAnimationFrame(tick);""")]),
E("regex-modern", "Regular expressions: named groups, matchAll", "js", "regex regexp named group matchAll replaceAll test match flags lookbehind sticky",
  "Use named groups for readable results and matchAll to iterate every match.",
  wf=["regexp", "string-matchall", "string-replaceall"], mdn="Web/JavaScript/Guide/Regular_expressions",
  ex=[("Usage", "js", """const re = /(?<year>\\d{4})-(?<month>\\d{2})-(?<day>\\d{2})/g;
for (const m of "2026-10-21 and 2027-01-02".matchAll(re)) console.log(m.groups.year, m.index);
"a-b-c".replaceAll("-", "_");
/^[\\w.+-]+@\\w+\\.\\w+$/.test(email);""")]),
E("string-methods", "String helpers", "js", "string includes startsWith endsWith padStart repeat trim slice at split replaceAll normalize",
  "Modern string methods replace most indexOf and regex tricks.",
  wf=["string-includes", "string-startsends-with", "string-pad", "string-trim-startend", "string-at"], mdn="Web/JavaScript/Reference/Global_Objects/String",
  ex=[("Usage", "js", """"Hello".includes("ell");   "Hello".startsWith("He");
"7".padStart(2, "0");      // "07"
"  hi  ".trim();           "abc".at(-1);        "a,b,c".split(",");""")]),
E("set-map", "Set and Map", "js", "set map unique collection key value dictionary union intersection weak",
  "Set stores unique values; Map stores key/value pairs with any key type. Set methods like union are now available.",
  wf=["set", "map", "set-methods"], mdn="Web/JavaScript/Reference/Global_Objects/Set",
  ex=[("Usage", "js", """const tags = new Set(["a", "b", "a"]);     // size 2
const stock = new Map([["tent", 12]]);
stock.set("stove", 4);
const both = new Set([1, 2]).union(new Set([2, 3]));""")]),
E("error-handling", "Errors: try/catch, throw, Error cause", "js", "error try catch finally throw custom error cause handling exception",
  "Throw Error objects (not strings), catch where you can respond, and chain the original with cause.",
  wf=["error-cause"], mdn="Web/JavaScript/Reference/Statements/try...catch",
  ex=[("Usage", "js", """try {
  await save();
} catch (error) {
  throw new Error("Could not save the order", { cause: error });
} finally {
  spinner.hidden = true;
}""")]),
E("clipboard", "Copy to the clipboard", "js", "clipboard copy paste writeText readText navigator share button",
  "navigator.clipboard.writeText needs a user gesture and a secure context (https or localhost).",
  wf=["async-clipboard"], mdn="Web/API/Clipboard_API",
  ex=[("Usage", "js", """button.addEventListener("click", async () => {
  await navigator.clipboard.writeText(code.textContent);
  button.textContent = "Copied";
});""")]),
E("random-uuid", "crypto.randomUUID", "js", "uuid random id crypto unique identifier getRandomValues",
  "Generate a unique id without a library. For random numbers in security-sensitive code use crypto.getRandomValues, not Math.random.",
  mdn="Web/API/Crypto/randomUUID",
  ex=[("Usage", "js", """const id = crypto.randomUUID();   // "36b8f84d-df4e-4d49-b662-bcde71a8764f\"""")]),
E("vite-env", "Vite: environment variables", "js", "vite env environment variables import.meta.env VITE_ .env api key secret process.env",
  "Vite exposes variables that start with VITE_ as import.meta.env.VITE_NAME, from .env files. They are bundled into your client code, so anyone can read them.",
  mdn=None,
  ex=[(".env and use", "js", """// .env  (add this file to .gitignore!)
// VITE_WEATHER_KEY=abc123

const key = import.meta.env.VITE_WEATHER_KEY;
const url = `https://api.example.com/weather?appid=${key}`;
console.log(import.meta.env.MODE, import.meta.env.DEV);""")],
  note="Real secrets never belong in front-end code. If a key must stay private, call the API from a server and keep the key there."),
E("vite-multipage", "Vite: multi-page sites and proxy", "js", "vite multi page rollupOptions input config proxy server cors alias base build",
  "List every HTML entry in vite.config.js for a multi-page build, and proxy API calls in dev to avoid CORS errors.",
  ex=[("vite.config.js", "js", """import { resolve } from "node:path";
import { defineConfig } from "vite";

export default defineConfig({
  server: { proxy: { "/api": "http://localhost:3000" } },
  build: {
    rollupOptions: {
      input: {
        main: resolve(import.meta.dirname, "index.html"),
        cart: resolve(import.meta.dirname, "cart/index.html"),
      },
    },
  },
});""")]),
E("fetch-error-ui", "Show loading and error states", "js", "loading spinner error state fetch ui try catch finally hidden aria-busy empty state",
  "Every request has three outcomes: loading, success and failure. Make all three visible.",
  mdn="Web/API/Fetch_API/Using_Fetch",
  ex=[("Pattern", "js", """async function showProducts() {
  list.setAttribute("aria-busy", "true");
  status.textContent = "Loading…";
  try {
    const items = await getProducts();
    status.textContent = items.length ? "" : "No products found.";
    list.replaceChildren(...items.map(renderItem));
  } catch (error) {
    status.textContent = "Couldn't load products. Try again.";
  } finally {
    list.removeAttribute("aria-busy");
  }
}""")]),
E("web-storage-cart", "Cart pattern: state, storage, render", "js", "cart shopping cart add remove quantity localStorage render list total sleepoutside",
  "Keep one source of truth (an array), save it on every change, and re-render from it.",
  wf=["localstorage"], mdn="Web/API/Window/localStorage",
  ex=[("Pattern", "js", """const KEY = "so-cart";
const load = () => JSON.parse(localStorage.getItem(KEY) ?? "[]");
const save = (cart) => localStorage.setItem(KEY, JSON.stringify(cart));

export function addToCart(product) {
  const cart = load();
  const line = cart.find((i) => i.id === product.id);
  if (line) line.qty += 1; else cart.push({ ...product, qty: 1 });
  save(cart);
  render(cart);
}""")]),
]
