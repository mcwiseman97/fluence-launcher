extension WDDemoCatalog {
    static let practical: [WDDemo] = [
        WDDemo(id: "debounce", title: "Debounce a function", blurb: "Wait until the user stops typing before doing the expensive work.",
               category: .practical, level: .moderate, tags: ["timer", "performance", "search", "closure"], js: #"""
        function debounce(fn, delay = 300) {
          let timer;
          return (...args) => {
            clearTimeout(timer);
            timer = setTimeout(() => fn(...args), delay);
          };
        }

        const search = debounce((text) => console.log("searching for:", text), 300);

        // Four quick "keystrokes": only the last one fires
        for (const text of ["j", "ja", "jav", "java"]) search(text);
        console.log("called 4 times; the search runs once, 300 ms after the last call");
        """#),

        WDDemo(id: "throttle", title: "Throttle a noisy event", blurb: "Handle a scroll or mousemove event at most once every interval.",
               category: .practical, level: .moderate, tags: ["timer", "performance", "scroll", "closure"], js: #"""
        function throttle(fn, interval = 200) {
          let last = 0;
          return (...args) => {
            const now = performance.now();
            if (now - last >= interval) {
              last = now;
              fn(...args);
            }
          };
        }

        const onScroll = throttle((n) => console.log("handled event", n), 200);

        let n = 0;
        const id = setInterval(() => {
          onScroll(++n);
          if (n === 30) {
            clearInterval(id);
            console.log("30 events fired, but the handler ran at most every 200 ms");
          }
        }, 20);
        """#),

        WDDemo(id: "local-storage", title: "Remember a setting", blurb: "Save and load a value with localStorage and JSON, safely.",
               category: .practical, level: .simple, tags: ["localStorage", "json", "persist", "form"],
               html: #"""
        <label>Your name <input id="name"></label>
        <button id="save" type="button">Save</button>
        <button id="clear" type="button">Clear</button>
        <p id="status"></p>
        """#,
               css: "label { display: inline-grid; gap: .25rem; } button { padding: .35rem .8rem; }",
               js: #"""
        const KEY = "profile";
        const input = document.querySelector("#name");
        const status = document.querySelector("#status");

        function load() {
          try {
            return JSON.parse(localStorage.getItem(KEY)) ?? {};
          } catch {
            return {};   // corrupted or blocked storage should never break the page
          }
        }

        input.value = load().name ?? "";
        status.textContent = input.value ? `Welcome back, ${input.value}!` : "Nothing saved yet.";

        document.querySelector("#save").addEventListener("click", () => {
          localStorage.setItem(KEY, JSON.stringify({ name: input.value.trim() }));
          status.textContent = `Saved "${input.value.trim()}". (Reload and it comes back.)`;
        });

        document.querySelector("#clear").addEventListener("click", () => {
          localStorage.removeItem(KEY);
          input.value = "";
          status.textContent = "Cleared.";
        });
        """#),

        WDDemo(id: "intl", title: "Format numbers, dates and lists", blurb: "Currency, compact numbers, dates, relative time and plurals with the built-in Intl API.",
               category: .practical, level: .simple, tags: ["intl", "format", "currency", "date", "locale"], js: #"""
        const price = 1234567.891;
        console.log(new Intl.NumberFormat("en-US", { style: "currency", currency: "USD" }).format(price));
        console.log(new Intl.NumberFormat("de-DE", { style: "currency", currency: "EUR" }).format(price));
        console.log(new Intl.NumberFormat("en", { notation: "compact" }).format(price));
        console.log(new Intl.NumberFormat("en", { style: "unit", unit: "kilometer-per-hour" }).format(88));

        const date = new Date(Date.UTC(2026, 6, 4, 15, 30));
        console.log(new Intl.DateTimeFormat("en-US", { dateStyle: "full", timeStyle: "short", timeZone: "UTC" }).format(date));
        console.log(new Intl.DateTimeFormat("fr-FR", { dateStyle: "long", timeZone: "UTC" }).format(date));

        const rtf = new Intl.RelativeTimeFormat("en", { numeric: "auto" });
        console.log(rtf.format(-1, "day"), "|", rtf.format(3, "hour"), "|", rtf.format(2, "week"));

        console.log(new Intl.ListFormat("en", { type: "conjunction" }).format(["tent", "stove", "lantern"]));

        const ordinals = new Intl.PluralRules("en", { type: "ordinal" });
        const suffix = { one: "st", two: "nd", few: "rd", other: "th" };
        console.log([1, 2, 3, 4, 11, 22, 103].map((n) => n + suffix[ordinals.select(n)]).join(", "));
        """#),

        WDDemo(id: "url-parse", title: "Read and build URLs", blurb: "Take a URL apart, change its query string and resolve relative links.",
               category: .practical, level: .simple, tags: ["url", "query string", "searchParams", "links"], js: #"""
        const url = new URL("https://shop.example.com:8080/products/tents?color=green&size=2&size=4#reviews");
        console.log(url.hostname, url.port, url.pathname, url.hash);

        const params = url.searchParams;
        console.log(params.get("color"), params.getAll("size"));

        params.set("color", "red");
        params.append("sort", "price");
        params.delete("size");
        console.log(url.href);
        console.log(Object.fromEntries(params));

        console.log(new URL("../cart?item=7", url).href);                 // resolve a relative link
        console.log(new URLSearchParams({ q: "camp stove", page: 2 }).toString());   // build a query string
        console.log(URL.canParse("not a url"), URL.canParse("https://example.com"));
        """#),

        WDDemo(id: "form-data", title: "Read a form into an object", blurb: "Handle submit without a page reload and turn the fields into a plain object.",
               category: .practical, level: .simple, tags: ["form", "FormData", "submit", "json"],
               html: #"""
        <form id="signup">
          <label>Name <input name="name" value="Ada" required></label>
          <label>Email <input name="email" type="email" value="ada@example.com" required></label>
          <label><input name="news" type="checkbox" checked> Send me the newsletter</label>
          <button>Submit</button>
        </form>
        <pre id="out"></pre>
        """#,
               css: "form { display: grid; gap: .5rem; max-width: 18rem; } label { display: grid; gap: .2rem; } label:has(input[type=checkbox]) { display: flex; gap: .4rem; } pre { background: #f3f4f6; padding: .6rem; border-radius: 8px; }",
               js: #"""
        const form = document.querySelector("#signup");
        const out = document.querySelector("#out");

        form.addEventListener("submit", (event) => {
          event.preventDefault();                          // stay on the page
          const data = Object.fromEntries(new FormData(form));
          data.news = form.elements.news.checked;          // unchecked boxes are left out of FormData
          out.textContent = JSON.stringify(data, null, 2);
          console.log("submitted", data);
        });

        form.requestSubmit();   // runs validation first, exactly like pressing Submit
        """#),

        WDDemo(id: "todo-list", title: "To-do list that remembers", blurb: "Add, check off and delete tasks with one delegated listener and localStorage.",
               category: .practical, level: .moderate, tags: ["todo", "localStorage", "event delegation", "dom", "app"],
               html: #"""
        <form id="add">
          <input id="text" placeholder="Add a task" aria-label="New task" required>
          <button>Add</button>
        </form>
        <ul id="list"></ul>
        <p id="count"></p>
        """#,
               css: "ul { list-style: none; padding: 0; max-width: 22rem; } li { display: flex; justify-content: space-between; padding: .35rem 0; border-bottom: 1px solid #e5e7eb; } li.done label { text-decoration: line-through; color: #9ca3af; } li button { border: 0; background: none; cursor: pointer; color: #b91c1c; }",
               js: #"""
        const KEY = "todos";
        const list = document.querySelector("#list");
        const count = document.querySelector("#count");
        const input = document.querySelector("#text");

        let todos = JSON.parse(localStorage.getItem(KEY) ?? "null") ?? [
          { id: 1, text: "Read about event delegation", done: true },
          { id: 2, text: "Build a to-do list", done: false },
        ];

        const save = () => localStorage.setItem(KEY, JSON.stringify(todos));

        function render() {
          list.replaceChildren(...todos.map((todo) => {
            const li = document.createElement("li");
            li.dataset.id = todo.id;
            li.classList.toggle("done", todo.done);

            const label = document.createElement("label");
            const box = document.createElement("input");
            box.type = "checkbox";
            box.checked = todo.done;
            label.append(box, " ", todo.text);       // text is never parsed as HTML

            const remove = document.createElement("button");
            remove.type = "button";
            remove.textContent = "✕";
            remove.ariaLabel = `Delete ${todo.text}`;

            li.append(label, remove);
            return li;
          }));
          count.textContent = `${todos.filter((t) => !t.done).length} of ${todos.length} left`;
        }

        document.querySelector("#add").addEventListener("submit", (event) => {
          event.preventDefault();
          todos.push({ id: Date.now(), text: input.value.trim(), done: false });
          input.value = "";
          save();
          render();
        });

        // One listener for every item, even ones that don't exist yet
        list.addEventListener("click", (event) => {
          const id = Number(event.target.closest("li")?.dataset.id);
          if (event.target.matches("button")) {
            todos = todos.filter((t) => t.id !== id);
          } else if (event.target.matches("input[type=checkbox]")) {
            todos.find((t) => t.id === id).done = event.target.checked;
          } else {
            return;
          }
          save();
          render();
        });

        render();
        """#),

        WDDemo(id: "live-filter", title: "Filter a list as you type", blurb: "Show only the items that match what is typed, with a live count.",
               category: .practical, level: .simple, tags: ["search", "filter", "input", "list"],
               html: #"""
        <label>Filter gear <input id="q" type="search" placeholder="try: ck"></label>
        <p id="status" aria-live="polite"></p>
        <ul id="list">
          <li>Tent</li><li>Backpack</li><li>Lantern</li><li>Sleeping bag</li>
          <li>Camp stove</li><li>Hammock</li><li>Water filter</li><li>Trekking poles</li>
        </ul>
        """#,
               css: "input { padding: .35rem .6rem; } li { padding: .2rem 0; }",
               js: #"""
        const input = document.querySelector("#q");
        const items = [...document.querySelectorAll("#list li")];
        const status = document.querySelector("#status");

        input.addEventListener("input", () => {
          const q = input.value.trim().toLowerCase();
          let shown = 0;
          for (const li of items) {
            const match = li.textContent.toLowerCase().includes(q);
            li.hidden = !match;
            if (match) shown++;
          }
          status.textContent = `${shown} of ${items.length} shown`;
        });

        input.value = "ck";
        input.dispatchEvent(new Event("input"));
        """#),

        WDDemo(id: "password-meter", title: "Password strength meter", blurb: "Score a password against simple rules and show which ones are met.",
               category: .practical, level: .moderate, tags: ["validation", "regex", "meter", "form", "accessibility"],
               html: #"""
        <label>Password <input id="pw" type="text" autocomplete="off"></label>
        <p><meter id="meter" min="0" max="5" low="2" high="4" optimum="5" value="0"></meter> <strong id="label"></strong></p>
        <ul id="rules"></ul>
        """#,
               css: "ul { list-style: none; padding: 0; } li { color: #9ca3af; } li.ok { color: #15803d; } meter { width: 12rem; } input { padding: .35rem .6rem; }",
               js: #"""
        const input = document.querySelector("#pw");
        const meter = document.querySelector("#meter");
        const label = document.querySelector("#label");
        const list = document.querySelector("#rules");

        const rules = [
          ["8 or more characters", (s) => s.length >= 8],
          ["a lowercase letter", (s) => /[a-z]/.test(s)],
          ["an uppercase letter", (s) => /[A-Z]/.test(s)],
          ["a number", (s) => /\d/.test(s)],
          ["a symbol", (s) => /[^\w\s]/.test(s)],
        ];
        const names = ["Too weak", "Weak", "Fair", "Good", "Strong", "Excellent"];

        function update() {
          const results = rules.map(([text, test]) => [text, test(input.value)]);
          const score = results.filter(([, ok]) => ok).length;
          meter.value = score;
          label.textContent = input.value ? names[score] : "Type a password";
          list.replaceChildren(...results.map(([text, ok]) => {
            const li = document.createElement("li");
            li.textContent = `${ok ? "✓" : "○"} ${text}`;
            li.className = ok ? "ok" : "";
            return li;
          }));
        }

        input.addEventListener("input", update);
        input.value = "Camp-fire7";
        update();
        """#),

        WDDemo(id: "countdown", title: "Countdown to a date", blurb: "A live days/hours/minutes/seconds timer that stays accurate.",
               category: .practical, level: .simple, tags: ["date", "timer", "setInterval", "clock"],
               html: #"<h2 id="out" aria-live="off"></h2><p>until January 1st</p>"#,
               css: "h2 { font: 600 2rem ui-monospace, monospace; }",
               js: #"""
        const target = new Date(new Date().getFullYear() + 1, 0, 1);
        const out = document.querySelector("#out");
        const pad = (n) => String(n).padStart(2, "0");

        function tick() {
          // Recompute from the clock each time: setInterval drifts, Date.now() doesn't.
          const total = Math.max(0, Math.floor((target - Date.now()) / 1000));
          const days = Math.floor(total / 86400);
          const hours = Math.floor((total % 86400) / 3600);
          const minutes = Math.floor((total % 3600) / 60);
          out.textContent = `${days}d ${pad(hours)}h ${pad(minutes)}m ${pad(total % 60)}s`;
        }

        tick();
        setInterval(tick, 1000);
        """#),

        WDDemo(id: "sortable-table", title: "Sortable table", blurb: "Click a column header to sort text or numbers, with aria-sort for screen readers.",
               category: .practical, level: .moderate, tags: ["table", "sort", "localeCompare", "accessibility"],
               html: #"""
        <table>
          <thead><tr><th>Item</th><th>Category</th><th data-type="number">Price</th></tr></thead>
          <tbody>
            <tr><td>Tent</td><td>Shelter</td><td>120</td></tr>
            <tr><td>Stove</td><td>Cooking</td><td>45</td></tr>
            <tr><td>Lantern</td><td>Light</td><td>22</td></tr>
            <tr><td>Hammock</td><td>Shelter</td><td>60</td></tr>
            <tr><td>Water filter</td><td>Water</td><td>35</td></tr>
          </tbody>
        </table>
        """#,
               css: "table { border-collapse: collapse; } th, td { padding: .4rem .9rem; text-align: left; border-bottom: 1px solid #e5e7eb; } th { cursor: pointer; user-select: none; } th[aria-sort=ascending]::after { content: ' ▲'; } th[aria-sort=descending]::after { content: ' ▼'; }",
               js: #"""
        const table = document.querySelector("table");
        const tbody = table.tBodies[0];
        let sortedColumn = null;
        let direction = 1;

        table.tHead.addEventListener("click", (event) => {
          const th = event.target.closest("th");
          if (!th) return;

          const column = th.cellIndex;
          direction = sortedColumn === column ? -direction : 1;
          sortedColumn = column;

          const numeric = th.dataset.type === "number";
          const rows = [...tbody.rows].sort((a, b) => {
            const x = a.cells[column].textContent;
            const y = b.cells[column].textContent;
            return direction * (numeric ? x - y : x.localeCompare(y));
          });
          tbody.append(...rows);   // appending existing rows moves them

          for (const cell of table.tHead.rows[0].cells) cell.removeAttribute("aria-sort");
          th.setAttribute("aria-sort", direction === 1 ? "ascending" : "descending");
        });

        table.tHead.rows[0].cells[2].click();   // start sorted by price
        """#),

        WDDemo(id: "dark-mode", title: "Dark mode toggle", blurb: "Follow the system setting, let the user override it, and remember the choice.",
               category: .practical, level: .simple, tags: ["theme", "dark mode", "matchMedia", "localStorage", "css variables"],
               html: #"""
        <h2>Theme switcher</h2>
        <p>This page follows your system theme until you choose one.</p>
        <button id="toggle" type="button" aria-pressed="false"></button>
        """#,
               css: #"""
        :root { color-scheme: light; --bg: #ffffff; --text: #1f2937; background: var(--bg); color: var(--text); }
        :root[data-theme="dark"] { color-scheme: dark; --bg: #16181d; --text: #e5e7eb; }
        body { margin: 0; padding: 1rem; }
        button { padding: .5rem 1rem; font-size: 1rem; }
        """#,
               js: #"""
        const root = document.documentElement;
        const button = document.querySelector("#toggle");
        const dark = matchMedia("(prefers-color-scheme: dark)");

        let theme = localStorage.getItem("theme") ?? (dark.matches ? "dark" : "light");

        function apply() {
          root.dataset.theme = theme;
          button.setAttribute("aria-pressed", theme === "dark");
          button.textContent = theme === "dark" ? "☀️ Switch to light" : "🌙 Switch to dark";
        }

        button.addEventListener("click", () => {
          theme = theme === "dark" ? "light" : "dark";
          localStorage.setItem("theme", theme);       // an explicit choice beats the system setting
          apply();
        });

        dark.addEventListener("change", (event) => {
          if (!localStorage.getItem("theme")) {       // only follow the system if the user hasn't chosen
            theme = event.matches ? "dark" : "light";
            apply();
          }
        });

        apply();
        """#),

        WDDemo(id: "memoize", title: "Memoize slow functions", blurb: "Cache results so the same call is only computed once.",
               category: .practical, level: .moderate, tags: ["cache", "Map", "performance", "closure", "recursion"], js: #"""
        function memoize(fn) {
          const cache = new Map();
          return (...args) => {
            const key = JSON.stringify(args);
            if (cache.has(key)) return cache.get(key);
            const value = fn(...args);
            cache.set(key, value);
            return value;
          };
        }

        // A deliberately slow function: busy-waits for 50 ms
        const slowSquare = (n) => {
          const end = performance.now() + 50;
          while (performance.now() < end);
          return n * n;
        };

        const fast = memoize(slowSquare);
        for (const n of [12, 12, 7, 12]) {
          const start = performance.now();
          const result = fast(n);
          console.log(`square(${n}) = ${result} in ${(performance.now() - start).toFixed(1)} ms`);
        }

        // Memoizing a recursive function turns exponential work into linear work
        const fib = memoize((n) => (n < 2 ? n : fib(n - 1) + fib(n - 2)));
        console.log("fib(50) =", fib(50));
        """#),

        WDDemo(id: "retry-backoff", title: "Retry with exponential backoff", blurb: "Try a flaky async task again, waiting longer after each failure.",
               category: .practical, level: .advanced, tags: ["async", "retry", "error handling", "cause", "network"], js: #"""
        const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

        async function retry(task, { retries = 4, base = 100 } = {}) {
          for (let attempt = 1; ; attempt++) {
            try {
              return await task(attempt);
            } catch (error) {
              if (attempt > retries) {
                throw new Error(`gave up after ${attempt} attempts`, { cause: error });
              }
              const delay = base * 2 ** (attempt - 1) + Math.random() * 20;   // 100, 200, 400… plus jitter
              console.warn(`attempt ${attempt} failed (${error.message}); retrying in ${Math.round(delay)} ms`);
              await sleep(delay);
            }
          }
        }

        const flaky = async (attempt) => {
          if (attempt < 3) throw new Error("503 Service Unavailable");
          return { ok: true, attempt };
        };

        console.log("result:", await retry(flaky));

        try {
          await retry(async () => { throw new Error("server is down"); }, { retries: 2, base: 50 });
        } catch (error) {
          console.error(error.message, "| cause:", error.cause.message);
        }
        """#),

        WDDemo(id: "event-emitter", title: "Publish / subscribe event bus", blurb: "A tiny event emitter with on, once, off and an unsubscribe function.",
               category: .practical, level: .advanced, tags: ["class", "events", "pub/sub", "private fields", "Set", "Map"], js: #"""
        class Emitter {
          #handlers = new Map();

          on(event, handler) {
            if (!this.#handlers.has(event)) this.#handlers.set(event, new Set());
            this.#handlers.get(event).add(handler);
            return () => this.off(event, handler);          // call the result to unsubscribe
          }

          off(event, handler) {
            this.#handlers.get(event)?.delete(handler);
          }

          once(event, handler) {
            const stop = this.on(event, (...args) => {
              stop();
              handler(...args);
            });
            return stop;
          }

          emit(event, ...args) {
            for (const handler of [...(this.#handlers.get(event) ?? [])]) handler(...args);   // copy: handlers may unsubscribe
          }
        }

        const bus = new Emitter();
        const unsubscribe = bus.on("cart:add", (item) => console.log("cart got", item));
        bus.once("cart:add", (item) => console.log("first item only:", item));

        bus.emit("cart:add", "tent");
        bus.emit("cart:add", "stove");
        unsubscribe();
        bus.emit("cart:add", "lantern");   // nobody is listening any more
        console.log("done: 'lantern' was not logged");
        """#),
    ]
}
