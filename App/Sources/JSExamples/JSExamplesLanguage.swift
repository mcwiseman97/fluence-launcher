extension WDDemoCatalog {
    static let language: [WDDemo] = [
        WDDemo(id: "closures", title: "Closures", blurb: "Functions that remember the variables around them: counters, private state and factories.",
               category: .language, level: .simple, tags: ["closure", "scope", "function", "private", "factory"], js: #"""
        function makeCounter(start = 0) {
          let count = start;                  // only the functions below can reach this
          return {
            increment: () => ++count,
            decrement: () => --count,
            get value() { return count; },
          };
        }

        const a = makeCounter();
        const b = makeCounter(100);
        a.increment(); a.increment();
        b.decrement();
        console.log("a:", a.value, "| b:", b.value);      // independent counters
        console.log("count is hidden:", typeof count);

        // The classic loop gotcha: var shares one variable, let makes one per iteration
        const withVar = [], withLet = [];
        for (var i = 0; i < 3; i++) withVar.push(() => i);
        for (let j = 0; j < 3; j++) withLet.push(() => j);
        console.log("var:", withVar.map((fn) => fn()), "| let:", withLet.map((fn) => fn()));

        // A function factory
        const multiplier = (factor) => (n) => n * factor;
        console.log([1, 2, 3].map(multiplier(10)));
        """#),

        WDDemo(id: "optional-chaining", title: "Optional chaining and nullish values", blurb: "?., ??, ??= and || compared, so missing data never crashes your code.",
               category: .language, level: .simple, tags: ["optional chaining", "nullish", "default", "undefined", "null"], js: #"""
        const settings = { theme: "", volume: 0, user: { profile: null } };

        // ?. stops at null/undefined instead of throwing
        console.log(settings.user.profile?.name);                 // undefined
        console.log(settings.user.profile?.address.city);         // still undefined: the rest is skipped
        console.log(settings.save?.());                           // call a method only if it exists
        console.log(settings.list?.[0]);                          // index only if it exists

        // ?? only replaces null/undefined; || replaces anything falsy
        console.log("theme ||:", settings.theme || "light");      // "light" (empty string counts as falsy)
        console.log("theme ??:", JSON.stringify(settings.theme ?? "light"));   // "" is kept
        console.log("volume ||:", settings.volume || 50);         // 50: surprising for 0
        console.log("volume ??:", settings.volume ?? 50);         // 0: what you meant

        // Assign only when missing
        settings.language ??= "en";
        settings.volume ||= 10;
        console.log(settings);
        """#),

        WDDemo(id: "this-binding", title: "this, call, apply and bind", blurb: "Why a method loses its object when passed around, and three ways to fix it.",
               category: .language, level: .moderate, tags: ["this", "bind", "call", "apply", "arrow function", "method"], js: #"""
        const camper = {
          nickname: "Ada",
          hello() { return `Hi, I'm ${this?.nickname}`; },
          helloArrow: () => typeof this,
          later() { return [1].map(() => this.nickname); },       // arrow functions keep the surrounding this
        };

        console.log(camper.hello());                           // this = camper

        const loose = camper.hello;                            // pulled off the object
        console.log(loose());                                  // this is lost → "Hi, I'm undefined"

        console.log(loose.call({ nickname: "Grace" }));            // call: set this for one call
        console.log(loose.apply({ nickname: "Linus" }, []));       // apply: same, arguments as an array
        const bound = loose.bind({ nickname: "Alan" });            // bind: a new function with this fixed
        console.log(bound());

        console.log(camper.later());                           // ["Ada"]

        // Callbacks need the same care
        class Button {
          label = "Save";
          handleClick = () => `clicked ${this.label}`;         // class field arrow: always bound
          handleBroken() { return `clicked ${this?.label}`; }
        }
        const { handleClick, handleBroken } = new Button();
        console.log(handleClick(), "|", handleBroken());
        """#),

        WDDemo(id: "classes", title: "Classes with private fields", blurb: "Private state, getters, static methods and inheritance with modern class syntax.",
               category: .language, level: .moderate, tags: ["class", "private", "extends", "static", "getter", "inheritance"], js: #"""
        class Account {
          #balance = 0;                                // truly private: not reachable from outside
          static #count = 0;

          constructor(owner) {
            this.owner = owner;
            Account.#count++;
          }

          deposit(amount) {
            if (!(amount > 0)) throw new RangeError("Deposit must be positive");
            this.#balance += amount;
            return this;                               // allows chaining
          }

          get balance() { return this.#balance; }
          static get total() { return Account.#count; }

          toString() { return `${this.owner}: $${this.#balance.toFixed(2)}`; }
        }

        class Savings extends Account {
          constructor(owner, rate) {
            super(owner);
            this.rate = rate;
          }
          addInterest() { return this.deposit(this.balance * this.rate); }
        }

        const acct = new Savings("Ada", 0.05);
        acct.deposit(100).deposit(50).addInterest();
        console.log(String(acct));
        console.log("balance:", acct.balance, "| accounts made:", Account.total);
        console.log("is an Account?", acct instanceof Account);
        console.log("reading the private field from outside:", acct["#balance"]);   // undefined

        try { acct.deposit(-5); } catch (error) { console.warn(error.name + ":", error.message); }
        """#),

        WDDemo(id: "custom-errors", title: "Custom errors and error causes", blurb: "Create your own error types, chain the original cause and handle each kind differently.",
               category: .language, level: .moderate, tags: ["Error", "try catch", "cause", "instanceof", "finally"], js: #"""
        class ValidationError extends Error {
          constructor(field, message) {
            super(message);
            this.name = "ValidationError";
            this.field = field;
          }
        }

        class NetworkError extends Error {
          name = "NetworkError";
        }

        function parseAge(input) {
          const age = Number(input);
          if (!Number.isInteger(age)) throw new ValidationError("age", `"${input}" is not a whole number`);
          if (age < 0 || age > 150) throw new ValidationError("age", "age must be between 0 and 150");
          return age;
        }

        for (const input of ["42", "abc", "200"]) {
          try {
            console.log("age:", parseAge(input));
          } catch (error) {
            if (error instanceof ValidationError) console.warn(`${error.name} on ${error.field}: ${error.message}`);
            else throw error;                                  // not ours: don't swallow it
          } finally {
            console.log("(checked", input + ")");
          }
        }

        // Wrap a low-level error and keep the original as `cause`
        try {
          try {
            JSON.parse("{oops");
          } catch (inner) {
            throw new NetworkError("Could not read the server's reply", { cause: inner });
          }
        } catch (error) {
          console.error(`${error.name}: ${error.message}`);
          console.error("caused by", error.cause.name);
        }
        """#),

        WDDemo(id: "regex-tools", title: "Regular expressions", blurb: "Named groups, matchAll, replace with a function, lookahead and the sticky flag.",
               category: .language, level: .moderate, tags: ["regex", "RegExp", "matchAll", "named groups", "replace", "string"], js: #"""
        const log = "2026-07-04 ERROR disk full (code 28) | 2026-07-05 WARN slow query (code 7)";

        // Named capture groups + matchAll
        const pattern = /(?<date>\d{4}-\d{2}-\d{2}) (?<level>[A-Z]+) (?<msg>[^(]+)\(code (?<code>\d+)\)/g;
        for (const match of log.matchAll(pattern)) {
          const { date, level, msg, code } = match.groups;
          console.log({ date, level, msg: msg.trim(), code: Number(code) });
        }

        // Replace with a function
        console.log("price: 5 and 12".replace(/\d+/g, (n) => `$${(Number(n) * 1.1).toFixed(2)}`));

        // Reuse captured groups in the replacement
        console.log("Lovelace, Ada".replace(/(?<last>\w+), (?<first>\w+)/, "$<first> $<last>"));

        // Lookahead: add thousands separators
        console.log("1234567.89".replace(/\B(?=(\d{3})+(?!\d))/g, ","));

        // Test a whole string with anchors; `test` with the g flag remembers its position!
        const looksLikeEmail = (s) => /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(s);
        console.log(looksLikeEmail("ada@example.com"), looksLikeEmail("nope@"));

        console.log("snake_case_to_camel".replace(/_(\w)/g, (_, c) => c.toUpperCase()));
        console.log("camelCaseToWords".replace(/([a-z])([A-Z])/g, "$1 $2").toLowerCase());
        """#),

        WDDemo(id: "proxy-reactive", title: "Reactive objects with Proxy", blurb: "Intercept reads and writes to build a tiny auto-updating state, the idea behind many frameworks.",
               category: .language, level: .advanced, tags: ["Proxy", "Reflect", "reactive", "state", "metaprogramming"],
               html: #"<p>Count: <strong id="out"></strong></p><button id="inc" type="button">+1</button> <button id="reset" type="button">Reset</button>"#,
               css: "button { padding: .35rem .9rem; } strong { font-size: 1.6rem; }",
               js: #"""
        // Wrap an object so every write calls onChange
        function reactive(target, onChange) {
          return new Proxy(target, {
            get(obj, key, receiver) {
              return Reflect.get(obj, key, receiver);
            },
            set(obj, key, value, receiver) {
              const old = obj[key];
              const ok = Reflect.set(obj, key, value, receiver);
              if (old !== value) onChange(key, value, old);
              return ok;
            },
            deleteProperty(obj, key) {
              const ok = Reflect.deleteProperty(obj, key);
              onChange(key, undefined, obj[key]);
              return ok;
            },
          });
        }

        const out = document.querySelector("#out");
        const state = reactive({ count: 0 }, (key, value, old) => {
          console.log(`${key}: ${old} → ${value}`);
          out.textContent = state.count;               // the view updates itself
        });

        document.querySelector("#inc").addEventListener("click", () => { state.count++; });
        document.querySelector("#reset").addEventListener("click", () => { state.count = 0; });

        state.count = 1;                               // set once to render
        state.count++;
        """#),

        WDDemo(id: "iterators", title: "Iterators and generators", blurb: "Make your own objects work with for…of and spread, and produce infinite sequences lazily.",
               category: .language, level: .advanced, tags: ["iterator", "generator", "Symbol.iterator", "lazy", "yield"], js: #"""
        // A custom iterable
        class Playlist {
          #songs = [];
          add(...songs) { this.#songs.push(...songs); return this; }
          *[Symbol.iterator]() { yield* this.#songs; }        // a generator method makes it iterable
        }

        const list = new Playlist().add("Intro", "Verse", "Chorus");
        for (const song of list) console.log("song:", song);
        console.log([...list], Array.from(list).length);

        // Infinite sequences are fine because values are produced on demand
        function* naturals(start = 1) {
          for (let n = start; ; n++) yield n;
        }
        function* take(n, iterable) {
          let i = 0;
          for (const value of iterable) {
            if (i++ >= n) return;
            yield value;
          }
        }
        function* filter(predicate, iterable) {
          for (const value of iterable) if (predicate(value)) yield value;
        }

        const evens = filter((n) => n % 2 === 0, naturals());
        console.log("first 5 even numbers:", [...take(5, evens)]);

        // Two-way: generators can receive values
        function* accumulator() {
          let total = 0;
          while (true) total += yield total;
        }
        const acc = accumulator();
        acc.next();
        console.log(acc.next(5).value, acc.next(10).value, acc.next(1).value);
        """#),

        WDDemo(id: "functional", title: "Currying, compose and pipe", blurb: "Build small functions and snap them together: the functional toolkit in a few lines.",
               category: .language, level: .advanced, tags: ["functional", "curry", "compose", "pipe", "higher-order"], js: #"""
        const pipe = (...fns) => (input) => fns.reduce((value, fn) => fn(value), input);          // left to right
        const compose = (...fns) => (input) => fns.reduceRight((value, fn) => fn(value), input);   // right to left

        function curry(fn) {
          return function curried(...args) {
            return args.length >= fn.length ? fn(...args) : (...more) => curried(...args, ...more);
          };
        }

        const add = curry((a, b, c) => a + b + c);
        console.log(add(1)(2)(3), add(1, 2)(3), add(1)(2, 3));

        const trim = (s) => s.trim();
        const lower = (s) => s.toLowerCase();
        const words = (s) => s.split(/\s+/);
        const capitalize = (w) => w[0].toUpperCase() + w.slice(1);
        const join = (sep) => (items) => items.join(sep);
        const map = curry((fn, items) => items.map(fn));

        const slugify = pipe(trim, lower, words, join("-"));
        const titleCase = pipe(trim, lower, words, map(capitalize), join(" "));

        console.log(slugify("  Hello Big World  "));
        console.log(titleCase("  the QUICK brown fox "));
        console.log(compose((x) => x + 1, (x) => x * 2)(5), "=== (5 * 2) + 1");

        // Once: run a function a single time
        const once = (fn) => { let done = false, result; return (...a) => (done ? result : ((done = true), (result = fn(...a)))); };
        const init = once(() => { console.log("initialising…"); return 42; });
        console.log(init(), init());
        """#),

        WDDemo(id: "tagged-templates", title: "Tagged template literals", blurb: "Write a tag function that auto-escapes HTML in interpolated values: safe by default.",
               category: .language, level: .advanced, tags: ["template literal", "tagged template", "escape", "html", "security"], js: #"""
        const escapeHTML = (value) =>
          String(value).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);

        // A tag function receives the fixed strings and the interpolated values separately
        function html(strings, ...values) {
          return strings.reduce((result, string, i) => {
            const value = values[i - 1];
            const safe = Array.isArray(value) ? value.join("") : escapeHTML(value ?? "");
            return result + safe + string;
          });
        }

        const comment = '<script>alert("hacked")</script> & more';
        console.log(html`<p class="comment">${comment}</p>`);

        const items = ["Tent", "Stove & Pot", "<Lantern>"];
        console.log(html`<ul>${items.map((item) => `<li>${escapeHTML(item)}</li>`)}</ul>`);

        // Another use: simple translations or formatting
        const money = (strings, ...values) =>
          strings.reduce((out, s, i) => out + s + (i < values.length ? "$" + Number(values[i]).toFixed(2) : ""), "");
        console.log(money`Total: ${12.5} plus tax ${1.1}`);

        // strings.raw keeps backslashes untouched
        const raw = (strings) => strings.raw[0];
        console.log(raw`C:\new\table`);
        """#),
    ]
}
