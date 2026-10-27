extension WDDemoCatalog {
    static let dom: [WDDemo] = [
        WDDemo(id: "safe-elements", title: "Build elements safely", blurb: "textContent keeps user input as text; innerHTML runs it as code. See the difference.",
               category: .dom, level: .simple, tags: ["security", "xss", "createElement", "textContent", "innerHTML"],
               html: #"""
        <p>Pretend a user typed this as their name:</p>
        <code id="payload"></code>
        <h3>Safe: textContent</h3><div id="safe"></div>
        <h3>Unsafe: innerHTML</h3><div id="unsafe"></div>
        """#,
               css: "code { display: block; background: #f3f4f6; padding: .5rem; border-radius: 8px; } h3 { margin-bottom: .2rem; } #unsafe { color: #b91c1c; }",
               js: #"""
        const username = '<b>Mallory</b><img src="x" onerror="console.warn(\'script ran from user input!\')">';
        document.querySelector("#payload").textContent = username;

        // Safe: the text is shown exactly as typed, tags and all
        const safe = document.createElement("span");
        safe.textContent = `Hello, ${username}`;
        document.querySelector("#safe").append(safe);

        // Unsafe: the browser parses the text as HTML, so the onerror handler runs
        document.querySelector("#unsafe").innerHTML = `Hello, ${username}`;

        console.log("Rule of thumb: textContent or createElement for anything that came from a user or an API.");
        """#),

        WDDemo(id: "template-cards", title: "Clone cards from a <template>", blurb: "Define markup once in HTML and stamp out copies filled with data.",
               category: .dom, level: .moderate, tags: ["template", "cloneNode", "cards", "render"],
               html: #"""
        <template id="card">
          <article class="card">
            <h3 class="name"></h3>
            <p class="price"></p>
            <button type="button">Add to cart</button>
          </article>
        </template>
        <div id="grid"></div>
        """#,
               css: "#grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(9rem, 1fr)); gap: .75rem; } .card { border: 1px solid #e5e7eb; border-radius: 12px; padding: .75rem; } .card h3 { margin: 0 0 .25rem; } .price { margin: 0 0 .5rem; color: #4b5563; } .card.out { opacity: .55; }",
               js: #"""
        const template = document.querySelector("#card");
        const grid = document.querySelector("#grid");
        const money = new Intl.NumberFormat("en-US", { style: "currency", currency: "USD" });

        const products = [
          { name: "Tent", price: 120, inStock: true },
          { name: "Stove", price: 45, inStock: true },
          { name: "Lantern", price: 22, inStock: false },
        ];

        grid.append(...products.map((product) => {
          const card = template.content.cloneNode(true);       // a fresh copy of the template's contents
          card.querySelector(".name").textContent = product.name;
          card.querySelector(".price").textContent = money.format(product.price);
          const button = card.querySelector("button");
          button.disabled = !product.inStock;
          button.textContent = product.inStock ? "Add to cart" : "Sold out";
          card.querySelector(".card").classList.toggle("out", !product.inStock);
          return card;
        }));
        """#),

        WDDemo(id: "event-propagation", title: "Capture, bubble and delegate", blurb: "See the order events travel through nested elements, and how stopPropagation changes it.",
               category: .dom, level: .moderate, tags: ["events", "bubbling", "capture", "stopPropagation", "delegation"],
               html: #"<div id="outer"><div id="middle"><button id="inner" type="button">Click me</button></div></div>"#,
               css: "#outer { padding: 1.2rem; background: #dbeafe; } #middle { padding: 1.2rem; background: #bfdbfe; } button { padding: .4rem .8rem; }",
               js: #"""
        const outer = document.querySelector("#outer");
        const middle = document.querySelector("#middle");
        const inner = document.querySelector("#inner");

        for (const [name, el] of [["outer", outer], ["middle", middle], ["inner", inner]]) {
          el.addEventListener("click", () => console.log(`bubble  → ${name}`));
          el.addEventListener("click", () => console.log(`capture → ${name}`), { capture: true });
        }

        console.log("— click the button —");
        inner.click();

        console.log("— now middle stops propagation —");
        middle.addEventListener("click", (event) => event.stopPropagation(), { once: true });
        inner.click();

        // Delegation: one listener on the parent handles clicks from any child
        outer.addEventListener("click", (event) => {
          const button = event.target.closest("button");
          if (button) console.log("delegated handler saw:", button.id);
        });
        """#),

        WDDemo(id: "accordion", title: "Accessible accordion", blurb: "Toggle panels with classList, dataset and aria-expanded, using real buttons.",
               category: .dom, level: .simple, tags: ["accordion", "aria", "classList", "dataset", "accessibility"],
               html: #"""
        <div id="faq">
          <h3><button aria-expanded="false" aria-controls="p1">What is the DOM?</button></h3>
          <div id="p1" hidden>The Document Object Model is the browser's live tree of your page that JavaScript can read and change.</div>
          <h3><button aria-expanded="false" aria-controls="p2">What is event delegation?</button></h3>
          <div id="p2" hidden>Listening on a parent element so one handler covers all of its children.</div>
          <h3><button aria-expanded="false" aria-controls="p3">Why use real buttons?</button></h3>
          <div id="p3" hidden>They are focusable and respond to Enter and Space without any extra code.</div>
        </div>
        """#,
               css: "h3 { margin: 0; } h3 button { width: 100%; text-align: left; padding: .6rem .8rem; border: 0; border-bottom: 1px solid #e5e7eb; background: none; font: 600 1rem system-ui; cursor: pointer; } h3 button::after { content: '+'; float: right; } h3 button[aria-expanded=true]::after { content: '–'; } #faq div { padding: .6rem .8rem; color: #374151; }",
               js: #"""
        const faq = document.querySelector("#faq");

        faq.addEventListener("click", (event) => {
          const button = event.target.closest("button[aria-controls]");
          if (!button) return;

          const open = button.getAttribute("aria-expanded") === "true";
          button.setAttribute("aria-expanded", String(!open));
          document.getElementById(button.getAttribute("aria-controls")).hidden = open;
        });

        faq.querySelector("button").click();   // start with the first panel open
        """#),

        WDDemo(id: "intersection-reveal", title: "Reveal on scroll", blurb: "Fade items in as they scroll into view with IntersectionObserver, no scroll listener.",
               category: .dom, level: .moderate, tags: ["IntersectionObserver", "scroll", "lazy", "performance", "animation"],
               html: #"<p>Scroll down ↓</p><section id="cards"></section><p id="info"></p>"#,
               css: ".item { height: 6rem; margin: 1rem 0; border-radius: 12px; background: #c7d2fe; display: grid; place-items: center; font-weight: 600; opacity: 0; transform: translateY(24px); transition: opacity .5s, transform .5s; } .item.visible { opacity: 1; transform: none; } @media (prefers-reduced-motion: reduce) { .item { transition: none; } }",
               js: #"""
        const cards = document.querySelector("#cards");
        const info = document.querySelector("#info");
        let revealed = 0;

        for (let i = 1; i <= 12; i++) {
          const item = document.createElement("div");
          item.className = "item";
          item.textContent = `Card ${i}`;
          cards.append(item);
        }

        const observer = new IntersectionObserver((entries) => {
          for (const entry of entries) {
            if (!entry.isIntersecting) continue;
            entry.target.classList.add("visible");
            observer.unobserve(entry.target);        // reveal once, then stop watching
            info.textContent = `${++revealed} of 12 revealed`;
          }
        }, { threshold: 0.2 });

        cards.querySelectorAll(".item").forEach((item) => observer.observe(item));
        """#),

        WDDemo(id: "mutation-observer", title: "Watch the DOM change", blurb: "Get told whenever children, attributes or text are added, removed or changed.",
               category: .dom, level: .advanced, tags: ["MutationObserver", "observer", "dom", "reactive"],
               html: #"<ul id="list"><li>one</li></ul><button id="add" type="button">Add item</button> <button id="remove" type="button">Remove last</button>"#,
               css: "button { padding: .35rem .8rem; }",
               js: #"""
        const list = document.querySelector("#list");

        const observer = new MutationObserver((records) => {
          for (const record of records) {
            if (record.type === "childList") {
              if (record.addedNodes.length) console.log("added:", [...record.addedNodes].map((n) => n.textContent).join(", "));
              if (record.removedNodes.length) console.log("removed:", [...record.removedNodes].map((n) => n.textContent).join(", "));
            } else if (record.type === "attributes") {
              console.log(`attribute "${record.attributeName}" changed on`, record.target.textContent);
            }
          }
        });

        observer.observe(list, { childList: true, subtree: true, attributes: true });

        let n = 1;
        document.querySelector("#add").addEventListener("click", () => {
          const li = document.createElement("li");
          li.textContent = `item ${++n}`;
          list.append(li);
        });
        document.querySelector("#remove").addEventListener("click", () => list.lastElementChild?.remove());

        // Changes made from code are reported too
        document.querySelector("#add").click();
        list.firstElementChild.setAttribute("data-flag", "yes");
        """#),

        WDDemo(id: "dialog", title: "Modal dialog", blurb: "The built-in <dialog> element: focus trapping, Escape to close and a returned value for free.",
               category: .dom, level: .simple, tags: ["dialog", "modal", "form", "accessibility", "showModal"],
               html: #"""
        <button id="open" type="button">Delete project…</button>
        <p id="result"></p>
        <dialog id="confirm">
          <form method="dialog">
            <h3>Delete this project?</h3>
            <p>This can't be undone.</p>
            <menu>
              <button value="cancel">Cancel</button>
              <button value="delete" class="danger">Delete</button>
            </menu>
          </form>
        </dialog>
        """#,
               css: "dialog { border: 0; border-radius: 14px; padding: 1.2rem 1.4rem; box-shadow: 0 20px 50px #0004; } dialog::backdrop { background: #0006; } menu { display: flex; gap: .5rem; justify-content: flex-end; padding: 0; } button { padding: .4rem .9rem; } .danger { background: #b91c1c; color: white; border: 0; border-radius: 6px; }",
               js: #"""
        const dialog = document.querySelector("#confirm");
        const result = document.querySelector("#result");

        document.querySelector("#open").addEventListener("click", () => dialog.showModal());

        // The value of the button that closed the dialog arrives in returnValue
        dialog.addEventListener("close", () => {
          result.textContent = dialog.returnValue === "delete" ? "Deleted." : "Cancelled.";
        });

        // Clicking the dim backdrop closes it too
        dialog.addEventListener("click", (event) => {
          if (event.target === dialog) dialog.close("cancel");
        });
        """#),

        WDDemo(id: "drag-sort", title: "Drag to reorder a list", blurb: "Sort items with the drag-and-drop events, plus Alt+Arrow keys for keyboard users.",
               category: .dom, level: .advanced, tags: ["drag and drop", "sortable", "keyboard", "accessibility"],
               html: #"""
        <p>Drag items, or focus one and press Alt+↑ / Alt+↓.</p>
        <ul id="list">
          <li draggable="true" tabindex="0">Plan the trip</li>
          <li draggable="true" tabindex="0">Pack the tent</li>
          <li draggable="true" tabindex="0">Buy snacks</li>
          <li draggable="true" tabindex="0">Charge the camera</li>
        </ul>
        """#,
               css: "ul { list-style: none; padding: 0; max-width: 20rem; } li { padding: .6rem .8rem; margin: .3rem 0; background: #e0e7ff; border-radius: 10px; cursor: grab; } li.dragging { opacity: .4; } li:focus-visible { outline: 3px solid #4f46e5; }",
               js: #"""
        const list = document.querySelector("#list");
        let dragging = null;

        list.addEventListener("dragstart", (event) => {
          dragging = event.target.closest("li");
          dragging.classList.add("dragging");
          event.dataTransfer.effectAllowed = "move";
        });

        list.addEventListener("dragover", (event) => {
          if (!dragging) return;
          event.preventDefault();                                  // allow dropping here
          const after = [...list.querySelectorAll("li:not(.dragging)")]
            .find((li) => event.clientY < li.getBoundingClientRect().top + li.offsetHeight / 2);
          list.insertBefore(dragging, after ?? null);              // null puts it last
        });

        list.addEventListener("dragend", () => {
          dragging?.classList.remove("dragging");
          dragging = null;
          console.log("order:", [...list.children].map((li) => li.textContent));
        });

        list.addEventListener("keydown", (event) => {
          const li = event.target.closest("li");
          if (!li || !event.altKey) return;
          if (event.key === "ArrowUp" && li.previousElementSibling) {
            li.previousElementSibling.before(li);
          } else if (event.key === "ArrowDown" && li.nextElementSibling) {
            li.nextElementSibling.after(li);
          } else {
            return;
          }
          li.focus();
          event.preventDefault();
        });
        """#),

        WDDemo(id: "custom-element", title: "Custom element with Shadow DOM", blurb: "Build your own <rating-stars> tag with encapsulated styles, attributes and events.",
               category: .dom, level: .advanced, tags: ["web components", "customElements", "shadow dom", "class", "CustomEvent"],
               html: #"<rating-stars value="3"></rating-stars><p id="out"></p>"#,
               css: "p { font: 600 .95rem system-ui; }",
               js: #"""
        class RatingStars extends HTMLElement {
          static observedAttributes = ["value", "max"];
          #root = this.attachShadow({ mode: "open" });          // styles inside can't leak out, or in

          get value() { return Number(this.getAttribute("value") ?? 0); }
          set value(v) { this.setAttribute("value", v); }
          get max() { return Number(this.getAttribute("max") ?? 5); }

          connectedCallback() {
            this.#root.addEventListener("click", (event) => {
              const star = event.target.closest("[data-n]");
              if (!star) return;
              this.value = Number(star.dataset.n);
              this.dispatchEvent(new CustomEvent("rate", { detail: this.value, bubbles: true }));
            });
            this.#render();
          }

          attributeChangedCallback() {
            if (this.isConnected) this.#render();
          }

          #render() {
            const stars = Array.from({ length: this.max }, (_, i) =>
              `<button data-n="${i + 1}" class="${i < this.value ? "" : "off"}" aria-label="${i + 1} stars">★</button>`);
            this.#root.innerHTML = `<style>
              button { all: unset; cursor: pointer; font-size: 2rem; color: #f5b301; }
              button.off { color: #d1d5db; }
              button:focus-visible { outline: 2px solid #4f46e5; }
            </style>${stars.join("")}`;
          }
        }

        customElements.define("rating-stars", RatingStars);

        document.addEventListener("rate", (event) => {
          document.querySelector("#out").textContent = `You rated it ${event.detail} / 5`;
        });
        document.querySelector("rating-stars").value = 4;
        """#),

        WDDemo(id: "keyboard-shortcuts", title: "Keyboard shortcuts", blurb: "Match key combinations like Ctrl+K without firing while the user is typing in a field.",
               category: .dom, level: .moderate, tags: ["keyboard", "shortcuts", "KeyboardEvent", "events"],
               html: #"""
        <p>Click here, then try <kbd>Ctrl</kbd>+<kbd>K</kbd>, <kbd>/</kbd> or <kbd>Esc</kbd>. Typing in the box is ignored.</p>
        <input aria-label="Notes" placeholder="Type here: shortcuts are off">
        <ol id="log"></ol>
        """#,
               css: "kbd { background: #f3f4f6; border: 1px solid #d1d5db; border-bottom-width: 2px; border-radius: 5px; padding: 0 .35rem; } input { padding: .35rem .6rem; } ol { padding-left: 1.2rem; color: #374151; }",
               js: #"""
        const shortcuts = new Map([
          ["ctrl+k", "Open search"],
          ["ctrl+shift+p", "Open command palette"],
          ["/", "Focus the filter"],
          ["escape", "Close everything"],
        ]);

        function describe(event) {
          const parts = [];
          if (event.ctrlKey || event.metaKey) parts.push("ctrl");   // Cmd on Mac counts as Ctrl here
          if (event.altKey) parts.push("alt");
          if (event.shiftKey) parts.push("shift");
          parts.push(event.key.toLowerCase());
          return parts.join("+");
        }

        document.addEventListener("keydown", (event) => {
          const typing = event.target instanceof Element && event.target.matches("input, textarea, select, [contenteditable]");
          if (typing && event.key !== "Escape") return;

          const action = shortcuts.get(describe(event));
          if (!action) return;

          event.preventDefault();                                   // e.g. stop the browser's own Ctrl+K
          const item = document.createElement("li");
          item.textContent = `${describe(event)} → ${action}`;
          document.querySelector("#log").prepend(item);
        });

        // Simulate two shortcuts so there is something to see
        document.body.dispatchEvent(new KeyboardEvent("keydown", { key: "k", ctrlKey: true, bubbles: true }));
        document.body.dispatchEvent(new KeyboardEvent("keydown", { key: "/", bubbles: true }));
        """#),
    ]

    static let asynchronous: [WDDemo] = [
        WDDemo(id: "event-loop", title: "Event loop order", blurb: "Why promises run before setTimeout(…, 0): synchronous code, then microtasks, then timers.",
               category: .async, level: .simple, tags: ["event loop", "microtask", "promise", "setTimeout", "order"], js: #"""
        console.log("sync 1: script start");

        setTimeout(() => console.log("macrotask: setTimeout 0 ms"), 0);

        Promise.resolve().then(() => console.log("microtask 1: promise.then"));
        queueMicrotask(() => console.log("microtask 2: queueMicrotask"));

        (async () => {
          console.log("sync 2: inside an async function, before its first await");
          await null;
          console.log("microtask 3: after await");
        })();

        console.log("sync 3: script end");
        """#),

        WDDemo(id: "sequential-vs-parallel", title: "Sequential vs parallel awaits", blurb: "Await in a row and the waits add up; start them together and they overlap.",
               category: .async, level: .moderate, tags: ["Promise.all", "Promise.race", "await", "performance", "timing"], js: #"""
        const sleep = (ms, value) => new Promise((resolve) => setTimeout(() => resolve(value), ms));

        async function timed(label, task) {
          const start = performance.now();
          const result = await task();
          console.log(`${label}: ${Math.round(performance.now() - start)} ms →`, result);
        }

        await timed("sequential", async () => {
          const a = await sleep(300, "A");    // waits 300 ms…
          const b = await sleep(300, "B");    // …then another 300 ms
          return [a, b];
        });

        await timed("parallel (Promise.all)", () => Promise.all([sleep(300, "A"), sleep(300, "B")]));

        await timed("first one wins (Promise.race)", () => Promise.race([sleep(500, "slow"), sleep(100, "fast")]));
        """#),

        WDDemo(id: "settled-timeout", title: "allSettled and timeouts", blurb: "Wait for every task even if some fail, and give up on the slow ones.",
               category: .async, level: .moderate, tags: ["Promise.allSettled", "timeout", "race", "error handling"], js: #"""
        const sleep = (ms, value) => new Promise((resolve) => setTimeout(() => resolve(value), ms));

        function withTimeout(promise, ms) {
          const timeout = new Promise((_, reject) => setTimeout(() => reject(new Error(`timed out after ${ms} ms`)), ms));
          return Promise.race([promise, timeout]);
        }

        const results = await Promise.allSettled([
          sleep(100, "loaded profile"),
          Promise.reject(new Error("settings request failed")),
          withTimeout(sleep(1000, "loaded (too slow)"), 200),
        ]);

        results.forEach((result, i) => {
          if (result.status === "fulfilled") console.log(i, "✓", result.value);
          else console.warn(i, "✕", result.reason.message);
        });
        """#),

        WDDemo(id: "abort", title: "Cancel work with AbortController", blurb: "Stop a running async loop on demand, or automatically after a timeout.",
               category: .async, level: .advanced, tags: ["AbortController", "AbortSignal", "cancel", "timeout", "fetch"], js: #"""
        function cancellableSleep(ms, signal) {
          return new Promise((resolve, reject) => {
            if (signal.aborted) return reject(signal.reason);
            const id = setTimeout(resolve, ms);
            signal.addEventListener("abort", () => {
              clearTimeout(id);
              reject(signal.reason);
            }, { once: true });
          });
        }

        const controller = new AbortController();

        const task = (async () => {
          for (let step = 1; step <= 10; step++) {
            await cancellableSleep(100, controller.signal);
            console.log("step", step);
          }
        })();

        setTimeout(() => controller.abort(new Error("user pressed cancel")), 350);

        try {
          await task;
        } catch (error) {
          console.warn("stopped:", error.message);
        }

        // AbortSignal.timeout() makes a signal that aborts by itself
        try {
          await cancellableSleep(1000, AbortSignal.timeout(100));
        } catch (error) {
          console.warn("timed out:", error.name);
        }
        """#),

        WDDemo(id: "async-generators", title: "Async generators and for await", blurb: "Consume a paged data source one page at a time, as soon as each arrives.",
               category: .async, level: .advanced, tags: ["async generator", "for await", "iteration", "pagination"], js: #"""
        const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

        // Pretend each page is a network request
        async function* pages(total, size) {
          for (let start = 0; start < total; start += size) {
            await sleep(120);
            yield Array.from({ length: Math.min(size, total - start) }, (_, i) => start + i + 1);
          }
        }

        for await (const page of pages(10, 4)) {
          console.log("page:", page);
        }

        // Stop early: breaking out of the loop stops the generator, so no more "requests" are made
        for await (const page of pages(100, 5)) {
          console.log("first page only:", page);
          break;
        }
        """#),

        WDDemo(id: "concurrency-pool", title: "Limit concurrent tasks", blurb: "Run a long list of async jobs, but only a few at a time.",
               category: .async, level: .advanced, tags: ["concurrency", "pool", "Promise.all", "queue", "rate limit"], js: #"""
        async function pool(items, limit, worker) {
          const results = new Array(items.length);
          let next = 0;

          // `limit` runners each pull the next unclaimed item until none are left
          const runners = Array.from({ length: Math.min(limit, items.length) }, async () => {
            while (next < items.length) {
              const index = next++;
              results[index] = await worker(items[index], index);
            }
          });

          await Promise.all(runners);
          return results;
        }

        let active = 0;
        let peak = 0;

        const squares = await pool([1, 2, 3, 4, 5, 6, 7, 8], 3, async (n) => {
          active++;
          peak = Math.max(peak, active);
          await new Promise((resolve) => setTimeout(resolve, 100 + n * 10));
          active--;
          return n * n;
        });

        console.log("results keep their order:", squares);
        console.log("most jobs running at once:", peak);
        """#),

        WDDemo(id: "fetch-json", title: "Fetch JSON the right way", blurb: "Check response.ok, set a timeout, run requests in parallel and handle failure. Needs internet.",
               category: .async, level: .moderate, tags: ["fetch", "api", "json", "async", "error handling", "network"], network: true, js: #"""
        async function getJSON(url, { timeout = 5000 } = {}) {
          const response = await fetch(url, { signal: AbortSignal.timeout(timeout) });
          if (!response.ok) throw new Error(`HTTP ${response.status} for ${url}`);   // fetch only rejects on network errors
          return response.json();
        }

        try {
          const [todo, user] = await Promise.all([
            getJSON("https://jsonplaceholder.typicode.com/todos/1"),
            getJSON("https://jsonplaceholder.typicode.com/users/1"),
          ]);
          console.log("todo:", todo.title);
          console.log("owner:", user.name, `<${user.email}>`);
        } catch (error) {
          console.error("request failed:", error.message);
        }
        """#),
    ]
}
