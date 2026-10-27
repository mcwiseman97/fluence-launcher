extension WDDemoCatalog {
    static let data: [WDDemo] = [
        WDDemo(id: "array-tour", title: "Array methods tour", blurb: "map, filter, find, some, every, reduce, flatMap and friends on one small data set.",
               category: .data, level: .simple, tags: ["array", "map", "filter", "reduce", "find"], js: #"""
        const gear = [
          { name: "Tent", price: 120, packed: true, tags: ["shelter", "big"] },
          { name: "Stove", price: 45, packed: false, tags: ["cooking"] },
          { name: "Lantern", price: 22, packed: true, tags: ["light"] },
          { name: "Hammock", price: 60, packed: false, tags: ["shelter", "sleep"] },
        ];

        console.log("names:", gear.map((item) => item.name));
        console.log("packed:", gear.filter((item) => item.packed).map((item) => item.name));
        console.log("first over $50:", gear.find((item) => item.price > 50)?.name);
        console.log("any unpacked?", gear.some((item) => !item.packed), "| all cheap?", gear.every((item) => item.price < 100));
        console.log("total price:", gear.reduce((sum, item) => sum + item.price, 0));
        console.log("all tags:", gear.flatMap((item) => item.tags));
        console.log("last item:", gear.at(-1).name, "| index of Stove:", gear.findIndex((item) => item.name === "Stove"));
        console.table(gear.map(({ name, price }) => ({ name, price })));
        """#),

        WDDemo(id: "sorting", title: "Sort without surprises", blurb: "Numbers, names with accents, multiple keys, and sorting without changing the original.",
               category: .data, level: .simple, tags: ["sort", "toSorted", "localeCompare", "Intl.Collator", "array"], js: #"""
        // The default sort compares as text!
        console.log([10, 9, 1, 100].sort());                        // [1, 10, 100, 9]
        console.log([10, 9, 1, 100].sort((a, b) => a - b));         // numeric

        // Accented and mixed-case text
        const names = ["Zoë", "adam", "Émile", "Bob", "Álvaro"];
        console.log(names.toSorted());                              // wrong: by character code
        console.log(names.toSorted((a, b) => a.localeCompare(b)));  // right: by language rules

        // Natural order for strings with numbers
        const files = ["file10", "file2", "file1"];
        console.log(files.toSorted(new Intl.Collator(undefined, { numeric: true }).compare));

        // More than one key
        const people = [
          { name: "Ada", team: "B", age: 36 },
          { name: "Grace", team: "A", age: 45 },
          { name: "Linus", team: "B", age: 28 },
          { name: "Alan", team: "A", age: 41 },
        ];
        const sorted = people.toSorted((a, b) => a.team.localeCompare(b.team) || b.age - a.age);   // team, then oldest first
        console.log(sorted.map((p) => `${p.team} ${p.name} ${p.age}`));
        console.log("original untouched:", people[0].name);   // toSorted returns a copy
        """#),

        WDDemo(id: "group-count", title: "Group, count and de-duplicate", blurb: "Object.groupBy, Map, Set and reduce for the everyday data-wrangling jobs.",
               category: .data, level: .moderate, tags: ["groupBy", "Set", "Map", "reduce", "unique", "count"], js: #"""
        const orders = [
          { id: 1, city: "Boise", total: 40 },
          { id: 2, city: "Rexburg", total: 15 },
          { id: 3, city: "Boise", total: 75 },
          { id: 4, city: "Provo", total: 20 },
          { id: 5, city: "Rexburg", total: 60 },
        ];

        // Group into arrays
        const byCity = Object.groupBy(orders, (order) => order.city);
        console.log(Object.keys(byCity), byCity.Boise.length);

        // Total per group
        const totals = Object.fromEntries(
          Object.entries(byCity).map(([city, list]) => [city, list.reduce((sum, o) => sum + o.total, 0)])
        );
        console.log("revenue:", totals);

        // Count occurrences with a Map
        const words = "the cat and the hat and the bat".split(" ");
        const counts = new Map();
        for (const word of words) counts.set(word, (counts.get(word) ?? 0) + 1);
        console.log("counts:", counts);
        console.log("most common:", [...counts].sort((a, b) => b[1] - a[1])[0]);

        // Remove duplicates with a Set
        console.log("unique:", [...new Set(words)]);
        """#),

        WDDemo(id: "set-math", title: "Set operations", blurb: "Union, intersection and difference of two groups using Set and spread.",
               category: .data, level: .moderate, tags: ["Set", "union", "intersection", "difference", "spread"], js: #"""
        const campers = new Set(["Ada", "Grace", "Linus", "Alan"]);
        const hikers = new Set(["Grace", "Alan", "Margaret", "Dennis"]);

        const union = new Set([...campers, ...hikers]);
        const both = new Set([...campers].filter((name) => hikers.has(name)));
        const onlyCampers = new Set([...campers].filter((name) => !hikers.has(name)));
        const either = new Set([...onlyCampers, ...[...hikers].filter((name) => !campers.has(name))]);

        console.log("everyone:", [...union]);
        console.log("do both:", [...both]);
        console.log("only camp:", [...onlyCampers]);
        console.log("one or the other, not both:", [...either]);
        console.log("is Ada a hiker?", hikers.has("Ada"), "| sizes:", campers.size, hikers.size);

        // Newer engines also have these built in:
        if (typeof campers.intersection === "function") console.log("built-in intersection:", [...campers.intersection(hikers)]);
        """#),

        WDDemo(id: "destructuring", title: "Destructuring, spread and rest", blurb: "Pull values out of objects and arrays, copy and merge them, and collect the rest.",
               category: .data, level: .simple, tags: ["destructuring", "spread", "rest", "default values", "syntax"], js: #"""
        const user = { id: 7, name: "Ada", address: { city: "London", zip: "N1" }, roles: ["admin", "dev"] };

        // Pull out values; rename; give defaults; reach into nested objects
        const { name, role = "guest", address: { city }, roles: [firstRole, ...otherRoles] } = user;
        console.log(name, role, city, firstRole, otherRoles);

        // Rest collects what is left over
        const { id, ...withoutId } = user;
        console.log(id, Object.keys(withoutId));

        // Spread copies and merges (later wins)
        const updated = { ...user, name: "Ada Lovelace", address: { ...user.address, zip: "SW1" } };
        console.log(updated.name, updated.address, "| original:", user.address.zip);

        // Swap without a temp variable
        let a = 1, b = 2;
        [a, b] = [b, a];
        console.log(a, b);

        // Parameters can destructure too
        function describe({ name, roles = [] } = {}, ...extras) {
          return `${name} has ${roles.length} role(s) and ${extras.length} extra argument(s)`;
        }
        console.log(describe(user, 1, 2));
        console.log(Math.max(...[3, 9, 4]));
        """#),

        WDDemo(id: "json-advanced", title: "JSON with dates and secrets", blurb: "Use a replacer to hide fields and a reviver to turn date strings back into Dates.",
               category: .data, level: .moderate, tags: ["JSON", "replacer", "reviver", "Date", "serialization"], js: #"""
        const account = {
          user: "ada",
          password: "hunter2",
          created: new Date(Date.UTC(2026, 0, 15, 9, 30)),
          tags: new Set(["a", "b"]),
          note: undefined,
        };

        // Replacer: drop secrets and convert types JSON can't handle
        const json = JSON.stringify(account, (key, value) => {
          if (key === "password") return undefined;                // omitted
          if (value instanceof Set) return [...value];
          return value;
        }, 2);
        console.log(json);

        // Reviver: turn ISO date strings back into Date objects
        const isoDate = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z$/;
        const parsed = JSON.parse(json, (key, value) => (typeof value === "string" && isoDate.test(value) ? new Date(value) : value));
        console.log(parsed.created instanceof Date, parsed.created.getUTCFullYear());

        // Define toJSON to control how your own objects serialize
        class Money {
          constructor(cents) { this.cents = cents; }
          toJSON() { return (this.cents / 100).toFixed(2); }
        }
        console.log(JSON.stringify({ price: new Money(1999) }));

        // JSON.parse throws on bad input
        try { JSON.parse("{ bad json }"); } catch (error) { console.warn(error.name + ":", error.message); }
        """#),

        WDDemo(id: "array-helpers", title: "Handy array helpers", blurb: "chunk, zip, range, unique-by, and flatten: small utilities you can paste anywhere.",
               category: .data, level: .moderate, tags: ["utilities", "chunk", "zip", "range", "flat", "helpers"], js: #"""
        const range = (start, end, step = 1) =>
          Array.from({ length: Math.max(0, Math.ceil((end - start) / step)) }, (_, i) => start + i * step);

        const chunk = (items, size) =>
          Array.from({ length: Math.ceil(items.length / size) }, (_, i) => items.slice(i * size, i * size + size));

        const zip = (...lists) => Array.from({ length: Math.min(...lists.map((l) => l.length)) }, (_, i) => lists.map((l) => l[i]));

        const uniqueBy = (items, key) => [...new Map(items.map((item) => [key(item), item])).values()];

        const sum = (items) => items.reduce((a, b) => a + b, 0);

        console.log("range:", range(0, 10, 3));
        console.log("chunk:", chunk(range(1, 8), 3));
        console.log("zip:", zip(["a", "b", "c"], [1, 2, 3], [true, false, true]));
        console.log("uniqueBy:", uniqueBy([{ id: 1, v: "a" }, { id: 2, v: "b" }, { id: 1, v: "c" }], (x) => x.id));
        console.log("flat:", [1, [2, [3, [4]]]].flat(Infinity));
        console.log("average:", sum([4, 8, 15, 16, 23, 42]) / 6);
        console.log("sample:", range(0, 5).map((i) => i ** 2));
        """#),
    ]
}
