extension WDDemoCatalog {
    static let fun: [WDDemo] = [
        WDDemo(id: "palette", title: "Random color palette", blurb: "Generate five harmonious colors from one random hue with hsl().",
               category: .fun, level: .simple, tags: ["color", "random", "hsl", "design"],
               html: #"<button id="new" type="button">New palette</button><div id="swatches"></div>"#,
               css: "#swatches { display: flex; margin-top: .75rem; border-radius: 12px; overflow: hidden; } .swatch { flex: 1; height: 7rem; display: grid; place-items: end start; padding: .5rem; font: 600 .7rem ui-monospace, monospace; color: white; text-shadow: 0 1px 2px #0006; } button { padding: .4rem .9rem; }",
               js: #"""
        const box = document.querySelector("#swatches");

        function palette() {
          const hue = Math.floor(Math.random() * 360);
          return Array.from({ length: 5 }, (_, i) => `hsl(${(hue + i * 30) % 360} 70% ${35 + i * 9}%)`);
        }

        function render() {
          box.replaceChildren(...palette().map((color) => {
            const swatch = document.createElement("div");
            swatch.className = "swatch";
            swatch.style.background = color;
            swatch.textContent = color;
            return swatch;
          }));
        }

        document.querySelector("#new").addEventListener("click", render);
        render();
        """#),

        WDDemo(id: "dice", title: "Dice roller", blurb: "Roll three dice with a quick shuffling animation and a total.",
               category: .fun, level: .simple, tags: ["random", "game", "setInterval", "emoji"],
               html: #"<div id="dice"><span class="die">⚀</span><span class="die">⚀</span><span class="die">⚀</span></div><p id="total"></p><button id="roll" type="button">Roll</button>"#,
               css: ".die { font-size: 4.5rem; line-height: 1; } #total { font-weight: 600; } button { padding: .4rem 1rem; font-size: 1rem; }",
               js: #"""
        const faces = ["⚀", "⚁", "⚂", "⚃", "⚄", "⚅"];
        const dice = document.querySelectorAll(".die");
        const total = document.querySelector("#total");
        const button = document.querySelector("#roll");

        function roll() {
          button.disabled = true;
          let ticks = 0;
          const id = setInterval(() => {
            const values = [...dice].map((die) => {
              const value = Math.floor(Math.random() * 6);
              die.textContent = faces[value];
              return value + 1;
            });
            if (++ticks === 8) {
              clearInterval(id);
              total.textContent = `Total: ${values.reduce((sum, v) => sum + v, 0)}`;
              button.disabled = false;
            }
          }, 70);
        }

        button.addEventListener("click", roll);
        roll();
        """#),

        WDDemo(id: "magic-8-ball", title: "Magic 8-ball", blurb: "Ask a question, get a mysterious answer. Uses a form and a random pick.",
               category: .fun, level: .simple, tags: ["random", "form", "game", "array"],
               html: #"""
        <form id="ask"><input id="q" placeholder="Ask a yes/no question" aria-label="Question" required> <button>Shake</button></form>
        <p id="answer" aria-live="polite"></p>
        """#,
               css: "input { padding: .4rem .6rem; width: 16rem; } #answer { font: italic 600 1.5rem Georgia, serif; min-height: 2rem; }",
               js: #"""
        const answers = [
          "It is certain.", "Without a doubt.", "Signs point to yes.", "Reply hazy, try again.",
          "Ask again later.", "Cannot predict now.", "Don't count on it.", "My sources say no.", "Very doubtful.",
        ];
        const pick = (items) => items[Math.floor(Math.random() * items.length)];

        document.querySelector("#ask").addEventListener("submit", (event) => {
          event.preventDefault();
          document.querySelector("#answer").textContent = `🎱 ${pick(answers)}`;
        });

        document.querySelector("#q").value = "Will this work?";
        document.querySelector("#ask").requestSubmit();
        """#),

        WDDemo(id: "typewriter", title: "Typewriter effect", blurb: "Type text one character at a time with async/await and a sleep helper.",
               category: .fun, level: .simple, tags: ["async", "await", "text", "animation"],
               html: #"<p id="type" aria-label="typing demo"></p>"#,
               css: "#type { font: 600 1.4rem ui-monospace, monospace; min-height: 2rem; } #type::after { content: '▌'; animation: blink 1s steps(1) infinite; } @keyframes blink { 50% { opacity: 0; } }",
               js: #"""
        const el = document.querySelector("#type");
        const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

        async function type(text, speed = 40) {
          el.textContent = "";
          for (const char of text) {
            el.textContent += char;
            await sleep(speed);
          }
        }

        (async () => {
          for (const line of ["Hello, world.", "JavaScript can do this.", "One character at a time."]) {
            await type(line);
            await sleep(500);
          }
        })();
        """#),

        WDDemo(id: "rock-paper-scissors", title: "Rock, paper, scissors", blurb: "Play the computer with a score board. A lookup table replaces nested ifs.",
               category: .fun, level: .simple, tags: ["game", "random", "object", "event delegation"],
               html: #"""
        <div id="buttons">
          <button data-move="rock">✊ Rock</button>
          <button data-move="paper">✋ Paper</button>
          <button data-move="scissors">✌️ Scissors</button>
        </div>
        <p id="result" aria-live="polite"></p>
        <p id="score"></p>
        """#,
               css: "button { padding: .5rem 1rem; font-size: 1rem; } #result { font-weight: 600; font-size: 1.2rem; }",
               js: #"""
        const moves = ["rock", "paper", "scissors"];
        const beats = { rock: "scissors", paper: "rock", scissors: "paper" };   // key beats value
        const score = { you: 0, computer: 0, ties: 0 };

        function play(you) {
          const computer = moves[Math.floor(Math.random() * moves.length)];
          let text;
          if (you === computer) {
            score.ties++;
            text = `Both chose ${you}. Tie!`;
          } else if (beats[you] === computer) {
            score.you++;
            text = `${you} beats ${computer}. You win!`;
          } else {
            score.computer++;
            text = `${computer} beats ${you}. You lose.`;
          }
          document.querySelector("#result").textContent = text;
          document.querySelector("#score").textContent = `You ${score.you} · Computer ${score.computer} · Ties ${score.ties}`;
        }

        document.querySelector("#buttons").addEventListener("click", (event) => {
          const button = event.target.closest("button");
          if (button) play(button.dataset.move);
        });

        play("rock");
        """#),

        WDDemo(id: "whack-a-mole", title: "Whack-a-mole", blurb: "A 15-second reaction game built from two timers and one click handler.",
               category: .fun, level: .moderate, tags: ["game", "setInterval", "timer", "state"],
               html: #"<button id="start" type="button">Start</button> <span id="info">Press Start</span><div id="board"></div>"#,
               css: "#board { display: grid; grid-template-columns: repeat(3, 5rem); gap: .6rem; margin-top: 1rem; } .hole { height: 5rem; border-radius: 50%; border: 0; background: #78350f; box-shadow: inset 0 6px 0 #451a03; font-size: 2.5rem; cursor: pointer; } .hole.mole::after { content: '🐹'; } #start { padding: .35rem .9rem; }",
               js: #"""
        const board = document.querySelector("#board");
        const info = document.querySelector("#info");
        const start = document.querySelector("#start");

        const holes = Array.from({ length: 9 }, () => {
          const hole = document.createElement("button");
          hole.type = "button";
          hole.className = "hole";
          hole.ariaLabel = "hole";
          board.append(hole);
          return hole;
        });

        let score = 0;
        let timeLeft = 0;
        let active = null;
        let moleTimer;
        let clock;

        const show = () => { info.textContent = `Score ${score} · ${timeLeft}s left`; };

        function pop() {
          active?.classList.remove("mole");
          let next;
          do { next = holes[Math.floor(Math.random() * holes.length)]; } while (next === active);
          active = next;
          active.classList.add("mole");
        }

        function end() {
          clearInterval(moleTimer);
          clearInterval(clock);
          active?.classList.remove("mole");
          active = null;
          info.textContent = `Time! You whacked ${score}.`;
          start.disabled = false;
        }

        board.addEventListener("click", (event) => {
          if (event.target === active && timeLeft > 0) {
            score++;
            active.classList.remove("mole");
            active = null;
            show();
          }
        });

        start.addEventListener("click", () => {
          score = 0;
          timeLeft = 15;
          start.disabled = true;
          show();
          moleTimer = setInterval(pop, 750);
          clock = setInterval(() => {
            timeLeft--;
            show();
            if (timeLeft === 0) end();
          }, 1000);
        });
        """#),

        WDDemo(id: "memory-match", title: "Memory match", blurb: "Flip cards to find the pairs. Uses a fair Fisher–Yates shuffle and a short lock while cards flip back.",
               category: .fun, level: .moderate, tags: ["game", "shuffle", "async", "event delegation", "state"],
               html: #"<p id="info"></p><div id="board"></div>"#,
               css: "#board { display: grid; grid-template-columns: repeat(4, 4.2rem); gap: .5rem; } .card { height: 4.2rem; font-size: 2rem; border: 0; border-radius: 10px; background: #4f46e5; cursor: pointer; } .card.up { background: #eef2ff; } .card.done { background: #bbf7d0; }",
               js: #"""
        const symbols = ["🦊", "🐙", "🌵", "🍄", "🚀", "🎸", "🦄", "🍕"];
        const board = document.querySelector("#board");
        const info = document.querySelector("#info");

        function shuffle(items) {
          const copy = [...items];
          for (let i = copy.length - 1; i > 0; i--) {
            const j = Math.floor(Math.random() * (i + 1));
            [copy[i], copy[j]] = [copy[j], copy[i]];
          }
          return copy;
        }

        for (const symbol of shuffle([...symbols, ...symbols])) {
          const card = document.createElement("button");
          card.type = "button";
          card.className = "card";
          card.dataset.symbol = symbol;
          card.ariaLabel = "Hidden card";
          board.append(card);
        }

        let first = null;
        let locked = false;
        let moves = 0;
        let matched = 0;

        function setFace(card, up) {
          card.classList.toggle("up", up);
          card.textContent = up ? card.dataset.symbol : "";
        }

        board.addEventListener("click", async (event) => {
          const card = event.target.closest(".card");
          if (!card || locked || card === first || card.classList.contains("done")) return;

          setFace(card, true);
          if (!first) {
            first = card;
            return;
          }

          moves++;
          if (first.dataset.symbol === card.dataset.symbol) {
            first.classList.add("done");
            card.classList.add("done");
            matched++;
          } else {
            locked = true;                                   // ignore clicks while the pair is showing
            await new Promise((resolve) => setTimeout(resolve, 700));
            setFace(first, false);
            setFace(card, false);
            locked = false;
          }
          first = null;
          info.textContent = matched === symbols.length ? `Solved in ${moves} moves! 🎉` : `Moves: ${moves}`;
        });

        info.textContent = "Moves: 0";
        """#),

        WDDemo(id: "snake", title: "Snake", blurb: "The classic on a canvas. Click the preview, then use the arrow keys or WASD; Space restarts.",
               category: .fun, level: .advanced, tags: ["game", "canvas", "keyboard", "setInterval", "state"],
               html: #"<canvas id="game" width="320" height="320" tabindex="0"></canvas><p id="info"></p>"#,
               css: "canvas { border-radius: 10px; display: block; outline: none; } p { font: 600 .9rem system-ui; }",
               js: #"""
        const canvas = document.querySelector("#game");
        const ctx = canvas.getContext("2d");
        const info = document.querySelector("#info");
        const SIZE = 16;
        const COLS = canvas.width / SIZE;

        let snake, direction, nextDirection, food, score, timer;

        function reset() {
          snake = [{ x: 10, y: 10 }, { x: 9, y: 10 }, { x: 8, y: 10 }];
          direction = nextDirection = { x: 1, y: 0 };
          score = 0;
          placeFood();
        }

        function placeFood() {
          do {
            food = { x: Math.floor(Math.random() * COLS), y: Math.floor(Math.random() * COLS) };
          } while (snake.some((s) => s.x === food.x && s.y === food.y));
        }

        function step() {
          direction = nextDirection;
          const head = { x: snake[0].x + direction.x, y: snake[0].y + direction.y };
          const hitWall = head.x < 0 || head.y < 0 || head.x >= COLS || head.y >= COLS;
          if (hitWall || snake.some((s) => s.x === head.x && s.y === head.y)) return gameOver();

          snake.unshift(head);
          if (head.x === food.x && head.y === food.y) {
            score++;
            placeFood();
          } else {
            snake.pop();
          }
          draw();
        }

        function draw() {
          ctx.fillStyle = "#0f172a";
          ctx.fillRect(0, 0, canvas.width, canvas.height);
          ctx.fillStyle = "#f43f5e";
          ctx.fillRect(food.x * SIZE + 2, food.y * SIZE + 2, SIZE - 4, SIZE - 4);
          snake.forEach((s, i) => {
            ctx.fillStyle = i === 0 ? "#bbf7d0" : "#4ade80";
            ctx.fillRect(s.x * SIZE + 1, s.y * SIZE + 1, SIZE - 2, SIZE - 2);
          });
          info.textContent = `Score ${score} · arrow keys or WASD`;
        }

        function gameOver() {
          clearInterval(timer);
          timer = null;
          info.textContent = `Game over, score ${score}. Press Space to play again.`;
        }

        function start() {
          clearInterval(timer);
          reset();
          draw();
          timer = setInterval(step, 110);
        }

        const keys = {
          ArrowUp: [0, -1], ArrowDown: [0, 1], ArrowLeft: [-1, 0], ArrowRight: [1, 0],
          w: [0, -1], s: [0, 1], a: [-1, 0], d: [1, 0],
        };

        document.addEventListener("keydown", (event) => {
          if (event.key === " " && !timer) {
            event.preventDefault();
            start();
            return;
          }
          const move = keys[event.key];
          if (!move) return;
          event.preventDefault();
          const [x, y] = move;
          if (x !== -direction.x || y !== -direction.y) nextDirection = { x, y };   // no instant U-turns
        });

        start();
        """#),

        WDDemo(id: "cookie-clicker", title: "Clicker game with upgrades", blurb: "Click to earn, buy upgrades that cost more each time, and let auto-clickers work for you.",
               category: .fun, level: .moderate, tags: ["game", "state", "setInterval", "objects"],
               html: #"<h2 id="count"></h2><button id="cookie" type="button" aria-label="Click the cookie">🍪</button><div id="shop"></div>"#,
               css: "#cookie { font-size: 5rem; border: 0; background: none; cursor: pointer; transition: transform .08s; } #cookie:active { transform: scale(.9); } #shop { display: grid; gap: .4rem; max-width: 18rem; margin-top: .75rem; } #shop button { padding: .45rem .8rem; text-align: left; }",
               js: #"""
        const state = { count: 0, perClick: 1, perSecond: 0 };

        const upgrades = [
          { name: "Stronger finger (+1 per click)", cost: 15, apply: () => state.perClick++ },
          { name: "Auto-clicker (+1 per second)", cost: 50, apply: () => (state.perSecond += 1) },
          { name: "Cookie farm (+8 per second)", cost: 250, apply: () => (state.perSecond += 8) },
        ];

        const countEl = document.querySelector("#count");
        const cookie = document.querySelector("#cookie");
        const shop = document.querySelector("#shop");

        const buttons = upgrades.map((upgrade) => {
          const button = document.createElement("button");
          button.type = "button";
          button.addEventListener("click", () => {
            if (state.count < upgrade.cost) return;
            state.count -= upgrade.cost;
            upgrade.apply();
            upgrade.cost = Math.ceil(upgrade.cost * 1.5);     // each purchase costs more
            render();
          });
          shop.append(button);
          return button;
        });

        function render() {
          countEl.textContent = `${Math.floor(state.count)} cookies (${state.perSecond}/s)`;
          upgrades.forEach((upgrade, i) => {
            buttons[i].textContent = `${upgrade.name}: ${upgrade.cost}`;
            buttons[i].disabled = state.count < upgrade.cost;
          });
        }

        cookie.addEventListener("click", () => {
          state.count += state.perClick;
          render();
        });

        setInterval(() => {
          state.count += state.perSecond;
          render();
        }, 1000);

        for (let i = 0; i < 20; i++) cookie.click();   // a head start
        render();
        """#),

        WDDemo(id: "caesar-cipher", title: "Secret message encoder", blurb: "Shift letters with a Caesar cipher, live, and decode it back again.",
               category: .fun, level: .moderate, tags: ["string", "regex", "cipher", "charCode", "input"],
               html: #"""
        <textarea id="input" rows="3" aria-label="Message">Meet me at the campfire at midnight!</textarea>
        <p><label>Shift <input id="shift" type="range" min="1" max="25" value="3"></label> <output id="shiftLabel">3</output>
        <label><input id="decode" type="checkbox"> Decode</label></p>
        <p id="output"></p>
        """#,
               css: "textarea { width: 100%; box-sizing: border-box; padding: .5rem; font: inherit; } #output { font: 600 1.1rem ui-monospace, monospace; word-break: break-word; background: #f3f4f6; padding: .6rem; border-radius: 8px; }",
               js: #"""
        function shift(text, amount) {
          return text.replace(/[a-z]/gi, (char) => {
            const base = char <= "Z" ? 65 : 97;                                    // 'A' or 'a'
            const offset = (((char.charCodeAt(0) - base + amount) % 26) + 26) % 26;   // wrap around, also for negatives
            return String.fromCharCode(base + offset);
          });
        }

        const input = document.querySelector("#input");
        const key = document.querySelector("#shift");
        const decode = document.querySelector("#decode");

        function update() {
          const amount = Number(key.value) * (decode.checked ? -1 : 1);
          document.querySelector("#shiftLabel").textContent = key.value;
          document.querySelector("#output").textContent = shift(input.value, amount);
        }

        for (const control of [input, key, decode]) control.addEventListener("input", update);
        update();
        console.log(shift(shift("Round trip", 7), -7));   // shifting back restores the text
        """#),

        WDDemo(id: "matrix-rain", title: "Matrix digital rain", blurb: "Falling glyphs drawn with requestAnimationFrame and a fading canvas trail.",
               category: .fun, level: .advanced, tags: ["canvas", "animation", "requestAnimationFrame", "unicode"],
               html: #"<canvas id="rain" width="480" height="280"></canvas>"#,
               css: "canvas { display: block; border-radius: 10px; background: #000; max-width: 100%; }",
               js: #"""
        const canvas = document.querySelector("#rain");
        const ctx = canvas.getContext("2d");
        const fontSize = 16;
        const glyphs = "アイウエオカキクケコサシスセソタチツテト0123456789ABCDEF";
        const drops = Array.from({ length: Math.floor(canvas.width / fontSize) }, () => Math.random() * -40);
        let last = 0;

        ctx.fillStyle = "#000";
        ctx.fillRect(0, 0, canvas.width, canvas.height);

        function frame(time) {
          if (time - last > 50) {             // ~20 steps per second keeps the CPU calm
            last = time;
            ctx.fillStyle = "rgba(0, 0, 0, 0.08)";    // a translucent layer leaves fading trails
            ctx.fillRect(0, 0, canvas.width, canvas.height);
            ctx.fillStyle = "#4ade80";
            ctx.font = `${fontSize}px monospace`;
            drops.forEach((row, column) => {
              ctx.fillText(glyphs[Math.floor(Math.random() * glyphs.length)], column * fontSize, row * fontSize);
              drops[column] = row * fontSize > canvas.height && Math.random() > 0.975 ? 0 : row + 1;
            });
          }
          requestAnimationFrame(frame);
        }

        requestAnimationFrame(frame);
        """#),

        WDDemo(id: "tic-tac-toe", title: "Unbeatable tic-tac-toe", blurb: "Play X against a computer that uses the minimax algorithm, so the best you can do is draw.",
               category: .fun, level: .advanced, tags: ["game", "recursion", "minimax", "ai", "algorithm"],
               html: #"<p id="status"></p><div id="board"></div><button id="again" type="button">New game</button>"#,
               css: "#board { display: grid; grid-template-columns: repeat(3, 5rem); gap: .4rem; margin: .75rem 0; } #board button { height: 5rem; font-size: 2.4rem; font-weight: 700; border: 0; border-radius: 10px; background: #e0e7ff; cursor: pointer; } #board button:disabled { cursor: default; color: #111827; } #again { padding: .4rem .9rem; }",
               js: #"""
        const LINES = [[0, 1, 2], [3, 4, 5], [6, 7, 8], [0, 3, 6], [1, 4, 7], [2, 5, 8], [0, 4, 8], [2, 4, 6]];

        // "X", "O", "draw", or null while the game is still going
        function winner(board) {
          for (const [a, b, c] of LINES) {
            if (board[a] && board[a] === board[b] && board[a] === board[c]) return board[a];
          }
          return board.includes(null) ? null : "draw";
        }

        // Try every possible continuation; O maximises the score, X minimises it
        function minimax(board, player) {
          const result = winner(board);
          if (result) return { score: result === "O" ? 1 : result === "X" ? -1 : 0 };

          const options = [];
          board.forEach((cell, index) => {
            if (cell) return;
            board[index] = player;
            options.push({ index, score: minimax(board, player === "O" ? "X" : "O").score });
            board[index] = null;
          });
          const better = player === "O" ? (a, b) => (b.score > a.score ? b : a) : (a, b) => (b.score < a.score ? b : a);
          return options.reduce(better);
        }

        const boardEl = document.querySelector("#board");
        const status = document.querySelector("#status");
        let board;

        const cells = Array.from({ length: 9 }, (_, index) => {
          const cell = document.createElement("button");
          cell.type = "button";
          cell.addEventListener("click", () => play(index));
          boardEl.append(cell);
          return cell;
        });

        function render() {
          const result = winner(board);
          cells.forEach((cell, i) => {
            cell.textContent = board[i] ?? "";
            cell.disabled = Boolean(result) || board[i] !== null;
          });
          status.textContent = result === "draw" ? "A draw. Well played." : result ? `${result} wins!` : "Your move (X)";
        }

        function play(index) {
          if (winner(board) || board[index]) return;
          board[index] = "X";
          if (!winner(board)) board[minimax(board, "O").index] = "O";
          render();
        }

        function newGame() {
          board = Array(9).fill(null);
          render();
        }

        document.querySelector("#again").addEventListener("click", newGame);
        newGame();
        """#),
    ]
}
