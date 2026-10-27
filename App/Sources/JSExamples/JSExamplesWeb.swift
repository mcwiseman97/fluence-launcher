extension WDDemoCatalog {
    static let webAPIs: [WDDemo] = [
        WDDemo(id: "web-crypto", title: "Hashing and random IDs", blurb: "SHA-256 hashes, UUIDs and secure random numbers with the Web Crypto API.",
               category: .webAPIs, level: .moderate, tags: ["crypto", "sha-256", "uuid", "hash", "random", "TextEncoder"], js: #"""
        const toHex = (buffer) => [...new Uint8Array(buffer)].map((b) => b.toString(16).padStart(2, "0")).join("");

        async function sha256(text) {
          const bytes = new TextEncoder().encode(text);
          return toHex(await crypto.subtle.digest("SHA-256", bytes));
        }

        console.log("sha256('hello'):", await sha256("hello"));
        console.log("sha256('hello!'):", await sha256("hello!"));   // one character changes everything

        console.log("uuid:", crypto.randomUUID());
        console.log("random bytes:", [...crypto.getRandomValues(new Uint8Array(8))]);

        // Math.random() is fine for games; use crypto for anything security related
        const pick = crypto.getRandomValues(new Uint32Array(1))[0] % 100;
        console.log("secure random 0–99:", pick);
        """#),

        WDDemo(id: "blob-encoding", title: "Text, bytes and Blobs", blurb: "Encode text to UTF-8, build a Blob and an object URL, and convert to Base64.",
               category: .webAPIs, level: .moderate, tags: ["Blob", "TextEncoder", "unicode", "base64", "file", "URL.createObjectURL"], js: #"""
        const text = "Héllo, wörld! 👋";
        const bytes = new TextEncoder().encode(text);

        console.log("characters:", [...text].length, "| UTF-8 bytes:", bytes.length);
        console.log("decoded back:", new TextDecoder().decode(bytes));

        const blob = new Blob([JSON.stringify({ hello: "world" }, null, 2)], { type: "application/json" });
        console.log("blob:", blob.type, blob.size, "bytes");
        console.log("blob text:", await blob.text());

        const url = URL.createObjectURL(blob);       // a temporary link to in-memory data
        console.log("object URL:", url.startsWith("blob:"));
        URL.revokeObjectURL(url);                    // always release it when finished

        console.log("base64:", btoa(String.fromCharCode(...bytes)));
        """#),

        WDDemo(id: "match-media", title: "Ask the browser about itself", blurb: "Check dark mode, reduced motion, pointer type, viewport size and language.",
               category: .webAPIs, level: .simple, tags: ["matchMedia", "media queries", "navigator", "viewport", "accessibility"], js: #"""
        const queries = {
          "prefers dark mode": "(prefers-color-scheme: dark)",
          "prefers reduced motion": "(prefers-reduced-motion: reduce)",
          "can hover": "(hover: hover)",
          "has a fine pointer": "(pointer: fine)",
          "viewport at least 40rem wide": "(width >= 40rem)",
          "landscape": "(orientation: landscape)",
        };

        for (const [label, query] of Object.entries(queries)) {
          console.log(label.padEnd(30), matchMedia(query).matches);
        }

        console.log("language:", navigator.language, "| online:", navigator.onLine);
        console.log("viewport:", innerWidth, "×", innerHeight, "| pixel ratio:", devicePixelRatio);
        console.log("time zone:", Intl.DateTimeFormat().resolvedOptions().timeZone);
        """#),

        WDDemo(id: "performance-bench", title: "Measure how fast code is", blurb: "Compare loops with performance.now(), marks and measures.",
               category: .webAPIs, level: .simple, tags: ["performance", "benchmark", "timing", "loops", "measure"], js: #"""
        const numbers = Array.from({ length: 300_000 }, (_, i) => i);

        function bench(label, fn, runs = 20) {
          fn();                                         // warm up
          const start = performance.now();
          for (let i = 0; i < runs; i++) fn();
          const average = (performance.now() - start) / runs;
          console.log(`${label.padEnd(12)} ${average.toFixed(2)} ms per run`);
        }

        bench("for loop", () => { let sum = 0; for (let i = 0; i < numbers.length; i++) sum += numbers[i]; return sum; });
        bench("for…of", () => { let sum = 0; for (const n of numbers) sum += n; return sum; });
        bench("reduce", () => numbers.reduce((sum, n) => sum + n, 0));
        bench("forEach", () => { let sum = 0; numbers.forEach((n) => { sum += n; }); return sum; });

        performance.mark("start");
        numbers.map((n) => n * 2).filter((n) => n % 3 === 0);
        performance.mark("end");
        const measure = performance.measure("map+filter", "start", "end");
        console.log(`${measure.name}: ${measure.duration.toFixed(2)} ms`);
        """#),

        WDDemo(id: "web-worker", title: "Heavy work in a Web Worker", blurb: "Count primes on a background thread while the page stays responsive.",
               category: .webAPIs, level: .advanced, tags: ["worker", "thread", "performance", "postMessage", "Blob"], js: #"""
        // The worker's code, as text. Normally this lives in its own file.
        const source = `
          self.onmessage = ({ data: limit }) => {
            const composite = new Uint8Array(limit + 1);
            let count = 0;
            for (let i = 2; i <= limit; i++) {
              if (composite[i]) continue;
              count++;
              for (let j = i * i; j <= limit; j += i) composite[j] = 1;
            }
            self.postMessage(count);
          };`;

        const worker = new Worker(URL.createObjectURL(new Blob([source], { type: "text/javascript" })));

        let ticks = 0;
        const heartbeat = setInterval(() => { ticks++; }, 10);   // would stall if the page were busy

        worker.onmessage = ({ data }) => {
          clearInterval(heartbeat);
          console.log("primes below 5 million:", data);
          console.log("page stayed responsive: timer ticked", ticks, "times meanwhile");
          worker.terminate();
        };
        worker.onerror = (event) => console.error("worker failed:", event.message);

        worker.postMessage(5_000_000);
        console.log("work started on another thread…");
        """#),

        WDDemo(id: "resize-observer", title: "React to an element's size", blurb: "ResizeObserver reports size changes of any element, not just the window.",
               category: .webAPIs, level: .moderate, tags: ["ResizeObserver", "layout", "responsive", "observer"],
               html: #"<div id="box">Drag the corner to resize me</div><p id="size"></p>"#,
               css: "#box { resize: both; overflow: auto; width: 14rem; height: 6rem; padding: .75rem; border: 2px dashed #6366f1; border-radius: 12px; background: #eef2ff; max-width: 100%; } #box.small { background: #fef3c7; } #size { font: 600 .95rem ui-monospace, monospace; }",
               js: #"""
        const box = document.querySelector("#box");
        const label = document.querySelector("#size");

        const observer = new ResizeObserver(([entry]) => {
          const { width, height } = entry.contentRect;
          label.textContent = `${Math.round(width)} × ${Math.round(height)} px`;
          box.classList.toggle("small", width < 200);          // a container-style breakpoint in JS
        });

        observer.observe(box);

        setTimeout(() => { box.style.width = "10rem"; }, 300);  // changes from code are reported too
        """#),

        WDDemo(id: "canvas-paint", title: "Drawing with the canvas", blurb: "A tiny paint program using pointer events, pointer capture and a 2D context.",
               category: .webAPIs, level: .moderate, tags: ["canvas", "pointer events", "drawing", "2d context", "paint"],
               html: #"""
        <canvas id="pad" width="480" height="260" aria-label="Drawing area"></canvas>
        <p>
          <input id="color" type="color" value="#4f46e5" aria-label="Color">
          <input id="size" type="range" min="1" max="30" value="6" aria-label="Brush size">
          <button id="clear" type="button">Clear</button>
        </p>
        """#,
               css: "canvas { max-width: 100%; border: 1px solid #d1d5db; border-radius: 10px; touch-action: none; cursor: crosshair; background: white; } button { padding: .3rem .8rem; }",
               js: #"""
        const canvas = document.querySelector("#pad");
        const ctx = canvas.getContext("2d");
        const color = document.querySelector("#color");
        const size = document.querySelector("#size");
        ctx.lineCap = ctx.lineJoin = "round";

        let drawing = false;
        let last = null;

        // Convert from CSS pixels to canvas pixels (they differ when the canvas is scaled)
        function point(event) {
          const rect = canvas.getBoundingClientRect();
          return {
            x: (event.clientX - rect.left) * (canvas.width / rect.width),
            y: (event.clientY - rect.top) * (canvas.height / rect.height),
          };
        }

        canvas.addEventListener("pointerdown", (event) => {
          drawing = true;
          last = point(event);
          canvas.setPointerCapture(event.pointerId);        // keep getting events outside the canvas
        });

        canvas.addEventListener("pointermove", (event) => {
          if (!drawing) return;
          const next = point(event);
          ctx.strokeStyle = color.value;
          ctx.lineWidth = Number(size.value);
          ctx.beginPath();
          ctx.moveTo(last.x, last.y);
          ctx.lineTo(next.x, next.y);
          ctx.stroke();
          last = next;
        });

        const stop = () => { drawing = false; };
        canvas.addEventListener("pointerup", stop);
        canvas.addEventListener("pointercancel", stop);
        document.querySelector("#clear").addEventListener("click", () => ctx.clearRect(0, 0, canvas.width, canvas.height));

        // A starter doodle: a spiral
        ctx.strokeStyle = "#a5b4fc";
        ctx.lineWidth = 3;
        ctx.beginPath();
        for (let t = 0; t < 40; t += 0.1) ctx.lineTo(240 + t * 5 * Math.cos(t), 130 + t * 3 * Math.sin(t));
        ctx.stroke();
        """#),
    ]

    static let animation: [WDDemo] = [
        WDDemo(id: "bouncing-balls", title: "Bouncing balls", blurb: "A requestAnimationFrame loop with delta time, so speed is the same on any display.",
               category: .animation, level: .moderate, tags: ["canvas", "requestAnimationFrame", "physics", "delta time"],
               html: #"<canvas id="c" width="480" height="280"></canvas>"#,
               css: "canvas { display: block; max-width: 100%; border-radius: 12px; background: #0f172a; }",
               js: #"""
        const canvas = document.querySelector("#c");
        const ctx = canvas.getContext("2d");

        const balls = Array.from({ length: 12 }, () => ({
          x: Math.random() * canvas.width,
          y: Math.random() * canvas.height * 0.5,
          vx: (Math.random() - 0.5) * 300,           // pixels per second
          vy: 0,
          r: 8 + Math.random() * 14,
          color: `hsl(${Math.random() * 360} 80% 60%)`,
        }));

        const GRAVITY = 900;
        let previous = performance.now();

        function frame(now) {
          const dt = Math.min((now - previous) / 1000, 0.05);   // seconds since the last frame, capped
          previous = now;

          ctx.clearRect(0, 0, canvas.width, canvas.height);
          for (const ball of balls) {
            ball.vy += GRAVITY * dt;
            ball.x += ball.vx * dt;
            ball.y += ball.vy * dt;

            if (ball.y + ball.r > canvas.height) { ball.y = canvas.height - ball.r; ball.vy *= -0.85; }
            if (ball.x - ball.r < 0) { ball.x = ball.r; ball.vx *= -1; }
            if (ball.x + ball.r > canvas.width) { ball.x = canvas.width - ball.r; ball.vx *= -1; }

            ctx.beginPath();
            ctx.arc(ball.x, ball.y, ball.r, 0, Math.PI * 2);
            ctx.fillStyle = ball.color;
            ctx.fill();
          }
          requestAnimationFrame(frame);
        }

        requestAnimationFrame(frame);
        """#),

        WDDemo(id: "web-animations", title: "Web Animations API", blurb: "Animate with element.animate() and control it from code: play, pause, reverse and finish.",
               category: .animation, level: .moderate, tags: ["element.animate", "keyframes", "easing", "WAAPI", "promise"],
               html: #"""
        <div id="ball"></div>
        <p>
          <button data-do="play">Play</button>
          <button data-do="pause">Pause</button>
          <button data-do="reverse">Reverse</button>
          <button data-do="slow">Half speed</button>
        </p>
        <p id="state"></p>
        """#,
               css: "#ball { width: 3.5rem; height: 3.5rem; border-radius: 50%; background: linear-gradient(135deg, #f472b6, #6366f1); } button { padding: .3rem .8rem; }",
               js: #"""
        const ball = document.querySelector("#ball");
        const state = document.querySelector("#state");

        const animation = ball.animate(
          [
            { transform: "translateX(0) scale(1)" },
            { transform: "translateX(260px) scale(1.4)", offset: 0.6 },
            { transform: "translateX(320px) scale(1)" },
          ],
          { duration: 1600, iterations: Infinity, direction: "alternate", easing: "ease-in-out" }
        );

        const actions = {
          play: () => animation.play(),
          pause: () => animation.pause(),
          reverse: () => animation.reverse(),
          slow: () => { animation.playbackRate = animation.playbackRate === 1 ? 0.5 : 1; },
        };

        document.addEventListener("click", (event) => {
          const action = actions[event.target.dataset.do];
          if (action) { action(); state.textContent = `${animation.playState}, speed ${animation.playbackRate}×`; }
        });

        state.textContent = animation.playState;
        console.log("animation created:", animation.playState);
        """#),

        WDDemo(id: "confetti", title: "Confetti burst", blurb: "Click for a particle burst; the loop stops itself when the last piece fades.",
               category: .animation, level: .moderate, tags: ["canvas", "particles", "requestAnimationFrame", "random"],
               html: #"<canvas id="c" width="480" height="280"></canvas><p>Click the canvas 🎉</p>"#,
               css: "canvas { display: block; max-width: 100%; border-radius: 12px; background: #f8fafc; cursor: pointer; } p { font: 600 .9rem system-ui; color: #475569; }",
               js: #"""
        const canvas = document.querySelector("#c");
        const ctx = canvas.getContext("2d");
        let pieces = [];
        let running = false;

        function burst(x, y) {
          for (let i = 0; i < 90; i++) {
            const angle = Math.random() * Math.PI * 2;
            const speed = 2 + Math.random() * 7;
            pieces.push({
              x, y,
              vx: Math.cos(angle) * speed,
              vy: Math.sin(angle) * speed - 3,
              size: 4 + Math.random() * 5,
              spin: Math.random() * Math.PI,
              color: `hsl(${Math.random() * 360} 85% 55%)`,
              life: 1,
            });
          }
          if (!running) { running = true; requestAnimationFrame(frame); }   // only loop while there is something to draw
        }

        function frame() {
          ctx.clearRect(0, 0, canvas.width, canvas.height);
          pieces = pieces.filter((p) => p.life > 0);
          for (const p of pieces) {
            p.vy += 0.22;
            p.vx *= 0.99;
            p.x += p.vx;
            p.y += p.vy;
            p.spin += 0.2;
            p.life -= 0.012;
            ctx.save();
            ctx.globalAlpha = Math.max(p.life, 0);
            ctx.translate(p.x, p.y);
            ctx.rotate(p.spin);
            ctx.fillStyle = p.color;
            ctx.fillRect(-p.size / 2, -p.size / 4, p.size, p.size / 2);
            ctx.restore();
          }
          if (pieces.length) requestAnimationFrame(frame);
          else running = false;
        }

        canvas.addEventListener("click", (event) => {
          const rect = canvas.getBoundingClientRect();
          burst((event.clientX - rect.left) * (canvas.width / rect.width), (event.clientY - rect.top) * (canvas.height / rect.height));
        });

        burst(canvas.width / 2, canvas.height / 2);
        """#),

        WDDemo(id: "count-up", title: "Animated counters with easing", blurb: "Count numbers up with an ease-out curve and requestAnimationFrame timing.",
               category: .animation, level: .moderate, tags: ["easing", "requestAnimationFrame", "numbers", "Intl", "promise"],
               html: #"""
        <div class="stats">
          <div><strong data-to="12840">0</strong><span>Visitors</span></div>
          <div><strong data-to="342">0</strong><span>Orders</span></div>
          <div><strong data-to="98.6" data-decimals="1">0</strong><span>Satisfaction %</span></div>
        </div>
        <button id="again" type="button">Replay</button>
        """#,
               css: ".stats { display: flex; gap: 2rem; margin-bottom: 1rem; } .stats div { display: grid; } strong { font: 700 2.2rem system-ui; font-variant-numeric: tabular-nums; } span { color: #6b7280; font-size: .85rem; } button { padding: .35rem .9rem; }",
               js: #"""
        const easeOutCubic = (t) => 1 - (1 - t) ** 3;

        function countUp(el, duration = 1400) {
          const to = Number(el.dataset.to);
          const decimals = Number(el.dataset.decimals ?? 0);
          const format = new Intl.NumberFormat("en-US", { minimumFractionDigits: decimals, maximumFractionDigits: decimals });
          const start = performance.now();

          return new Promise((resolve) => {
            function frame(now) {
              const progress = Math.min((now - start) / duration, 1);
              el.textContent = format.format(to * easeOutCubic(progress));
              if (progress < 1) requestAnimationFrame(frame);
              else resolve();
            }
            requestAnimationFrame(frame);
          });
        }

        const run = () => Promise.all([...document.querySelectorAll("[data-to]")].map((el) => countUp(el)));

        document.querySelector("#again").addEventListener("click", run);
        run().then(() => console.log("all counters finished"));
        """#),

        WDDemo(id: "analog-clock", title: "Analog clock", blurb: "Draw a live clock on a canvas, redrawn once per second exactly on the second.",
               category: .animation, level: .moderate, tags: ["canvas", "clock", "date", "trigonometry", "timer"],
               html: #"<canvas id="clock" width="260" height="260"></canvas>"#,
               css: "canvas { display: block; }",
               js: #"""
        const canvas = document.querySelector("#clock");
        const ctx = canvas.getContext("2d");
        const R = canvas.width / 2;

        function hand(angle, length, width, color) {
          ctx.beginPath();
          ctx.lineWidth = width;
          ctx.lineCap = "round";
          ctx.strokeStyle = color;
          ctx.moveTo(0, 0);
          ctx.lineTo(Math.sin(angle) * length, -Math.cos(angle) * length);   // 0 rad points up
          ctx.stroke();
        }

        function draw() {
          const now = new Date();
          const s = now.getSeconds();
          const m = now.getMinutes() + s / 60;
          const h = (now.getHours() % 12) + m / 60;

          ctx.save();
          ctx.clearRect(0, 0, canvas.width, canvas.height);
          ctx.translate(R, R);

          ctx.beginPath();
          ctx.arc(0, 0, R - 6, 0, Math.PI * 2);
          ctx.fillStyle = "#fff";
          ctx.fill();
          ctx.lineWidth = 4;
          ctx.strokeStyle = "#1f2937";
          ctx.stroke();

          for (let i = 0; i < 60; i++) {
            const angle = (i * Math.PI) / 30;
            const long = i % 5 === 0;
            ctx.beginPath();
            ctx.lineWidth = long ? 3 : 1;
            ctx.strokeStyle = "#6b7280";
            ctx.moveTo(Math.sin(angle) * (R - 12), -Math.cos(angle) * (R - 12));
            ctx.lineTo(Math.sin(angle) * (R - (long ? 26 : 19)), -Math.cos(angle) * (R - (long ? 26 : 19)));
            ctx.stroke();
          }

          hand((h * Math.PI) / 6, R * 0.5, 6, "#111827");
          hand((m * Math.PI) / 30, R * 0.72, 4, "#111827");
          hand((s * Math.PI) / 30, R * 0.8, 2, "#ef4444");
          ctx.restore();
        }

        // Wake up right on the next second so the clock never looks late
        function schedule() {
          draw();
          setTimeout(schedule, 1000 - (Date.now() % 1000));
        }
        schedule();
        """#),

        WDDemo(id: "starfield", title: "3D starfield", blurb: "Fly through stars with a simple perspective projection: x / z.",
               category: .animation, level: .advanced, tags: ["canvas", "3d", "projection", "requestAnimationFrame", "math"],
               html: #"<canvas id="space" width="480" height="280"></canvas>"#,
               css: "canvas { display: block; max-width: 100%; border-radius: 12px; background: #020617; }",
               js: #"""
        const canvas = document.querySelector("#space");
        const ctx = canvas.getContext("2d");
        const W = canvas.width;
        const H = canvas.height;
        const DEPTH = 800;

        const spawn = (z = Math.random() * DEPTH) => ({
          x: (Math.random() - 0.5) * W * 2,
          y: (Math.random() - 0.5) * H * 2,
          z,
        });
        const stars = Array.from({ length: 220 }, () => spawn());

        let previous = performance.now();

        function frame(now) {
          const dt = Math.min((now - previous) / 1000, 0.05);
          previous = now;

          ctx.fillStyle = "rgba(2, 6, 23, 0.35)";          // leave short motion trails
          ctx.fillRect(0, 0, W, H);

          for (const star of stars) {
            const previousZ = star.z;
            star.z -= 260 * dt;                              // fly forward
            if (star.z <= 1) Object.assign(star, spawn(DEPTH));

            // Perspective: things further away (bigger z) sit closer to the centre
            const x = W / 2 + (star.x / star.z) * 120;
            const y = H / 2 + (star.y / star.z) * 120;
            const px = W / 2 + (star.x / previousZ) * 120;
            const py = H / 2 + (star.y / previousZ) * 120;
            const brightness = 1 - star.z / DEPTH;

            ctx.strokeStyle = `rgba(255, 255, 255, ${brightness})`;
            ctx.lineWidth = 0.5 + brightness * 2;
            ctx.beginPath();
            ctx.moveTo(px, py);
            ctx.lineTo(x, y);
            ctx.stroke();
          }
          requestAnimationFrame(frame);
        }

        requestAnimationFrame(frame);
        """#),

        WDDemo(id: "spring-follow", title: "Spring physics", blurb: "A ball chases your pointer on a damped spring: velocity, force and friction in 10 lines.",
               category: .animation, level: .advanced, tags: ["physics", "spring", "pointer", "canvas", "requestAnimationFrame"],
               html: #"<canvas id="c" width="480" height="280"></canvas><p>Move the pointer over the canvas</p>"#,
               css: "canvas { display: block; max-width: 100%; border-radius: 12px; background: #f1f5f9; } p { font: 600 .9rem system-ui; color: #475569; }",
               js: #"""
        const canvas = document.querySelector("#c");
        const ctx = canvas.getContext("2d");

        const target = { x: canvas.width / 2, y: canvas.height / 2 };
        const ball = { x: 60, y: 60, vx: 0, vy: 0 };
        const STIFFNESS = 120;     // how hard the spring pulls
        const DAMPING = 9;         // friction: lower = bouncier

        canvas.addEventListener("pointermove", (event) => {
          const rect = canvas.getBoundingClientRect();
          target.x = (event.clientX - rect.left) * (canvas.width / rect.width);
          target.y = (event.clientY - rect.top) * (canvas.height / rect.height);
        });

        let previous = performance.now();

        function frame(now) {
          const dt = Math.min((now - previous) / 1000, 0.032);
          previous = now;

          // Hooke's law: force grows with distance, friction opposes velocity
          ball.vx += (STIFFNESS * (target.x - ball.x) - DAMPING * ball.vx) * dt;
          ball.vy += (STIFFNESS * (target.y - ball.y) - DAMPING * ball.vy) * dt;
          ball.x += ball.vx * dt;
          ball.y += ball.vy * dt;

          ctx.clearRect(0, 0, canvas.width, canvas.height);
          ctx.strokeStyle = "#94a3b8";
          ctx.setLineDash([4, 4]);
          ctx.beginPath();
          ctx.moveTo(ball.x, ball.y);
          ctx.lineTo(target.x, target.y);
          ctx.stroke();
          ctx.setLineDash([]);

          ctx.fillStyle = "#6366f1";
          ctx.beginPath();
          ctx.arc(ball.x, ball.y, 16, 0, Math.PI * 2);
          ctx.fill();
          ctx.fillStyle = "#f43f5e";
          ctx.beginPath();
          ctx.arc(target.x, target.y, 4, 0, Math.PI * 2);
          ctx.fill();

          requestAnimationFrame(frame);
        }

        requestAnimationFrame(frame);
        """#),
    ]
}
