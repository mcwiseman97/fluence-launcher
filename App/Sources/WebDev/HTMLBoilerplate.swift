import Foundation

struct WDBoiler: Identifiable {
    enum Kind { case page, form, element }
    let name: String
    let kind: Kind
    let code: String
    var id: String { name }
}

enum WDBoilerplates {
    static let all: [WDBoiler] = pages + forms + elements

    static let pages: [WDBoiler] = [
        WDBoiler(name: "HTML5 starter", kind: .page, code: """
        <!doctype html>
        <html lang="en">
          <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>Page title</title>
          </head>
          <body>
            <h1>Hello, world</h1>
            <p>Start writing here.</p>
          </body>
        </html>
        """),
        WDBoiler(name: "Page: header, nav, main, footer", kind: .page, code: """
        <!doctype html>
        <html lang="en">
          <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>My site</title>
            <style>
              body { font-family: system-ui, sans-serif; margin: 0; line-height: 1.5; }
              header, main, footer { padding: 1rem; max-width: 60rem; margin-inline: auto; }
              nav ul { display: flex; gap: 1rem; list-style: none; padding: 0; }
              nav a[aria-current="page"] { font-weight: 700; text-decoration: none; }
            </style>
          </head>
          <body>
            <a class="skip" href="#content">Skip to content</a>
            <header>
              <h1>My site</h1>
              <nav aria-label="Main">
                <ul>
                  <li><a href="/" aria-current="page">Home</a></li>
                  <li><a href="/about">About</a></li>
                  <li><a href="/contact">Contact</a></li>
                </ul>
              </nav>
            </header>
            <main id="content">
              <h2>Welcome</h2>
              <p>Main content goes here.</p>
            </main>
            <footer>
              <p><small>&copy; 2026 My site</small></p>
            </footer>
          </body>
        </html>
        """),
        WDBoiler(name: "Vite index.html (module script)", kind: .page, code: """
        <!doctype html>
        <html lang="en">
          <head>
            <meta charset="UTF-8">
            <link rel="icon" href="/favicon.ico">
            <meta name="viewport" content="width=device-width, initial-scale=1.0">
            <title>Vite app</title>
          </head>
          <body>
            <div id="app"></div>
            <script type="module" src="/src/main.js"></script>
          </body>
        </html>
        """),
        WDBoiler(name: "Article / blog post", kind: .page, code: """
        <!doctype html>
        <html lang="en">
          <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>Post title | Blog</title>
            <meta name="description" content="One sentence that summarises the post.">
          </head>
          <body>
            <main>
              <article>
                <header>
                  <h1>Post title</h1>
                  <p>By <a href="/authors/me">Me</a> · <time datetime="2026-10-21">October 21, 2026</time></p>
                </header>
                <p>Opening paragraph.</p>
                <h2>A section</h2>
                <p>More text.</p>
                <figure>
                  <img src="photo.jpg" alt="Describe what the photo shows" width="800" height="450" loading="lazy">
                  <figcaption>Caption for the photo.</figcaption>
                </figure>
              </article>
            </main>
          </body>
        </html>
        """),
        WDBoiler(name: "Landing page sections", kind: .page, code: """
        <!doctype html>
        <html lang="en">
          <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>Product name</title>
            <style>
              body { font-family: system-ui, sans-serif; margin: 0; }
              section { padding: 3rem 1rem; max-width: 60rem; margin-inline: auto; }
              .features { display: grid; gap: 1rem; grid-template-columns: repeat(auto-fit, minmax(14rem, 1fr)); }
              .cta { display: inline-block; padding: 0.7rem 1.2rem; border-radius: 0.5rem; background: #4f46e5; color: white; text-decoration: none; }
            </style>
          </head>
          <body>
            <main>
              <section aria-labelledby="hero-title">
                <h1 id="hero-title">One clear promise</h1>
                <p>A sentence that explains the value.</p>
                <a class="cta" href="#signup">Get started</a>
              </section>
              <section aria-labelledby="features-title">
                <h2 id="features-title">Features</h2>
                <div class="features">
                  <article><h3>Fast</h3><p>Describe it.</p></article>
                  <article><h3>Simple</h3><p>Describe it.</p></article>
                  <article><h3>Accessible</h3><p>Describe it.</p></article>
                </div>
              </section>
            </main>
          </body>
        </html>
        """),
    ]

    static let forms: [WDBoiler] = [
        WDBoiler(name: "Form: contact", kind: .form, code: """
        <form action="/contact" method="post">
          <p>
            <label for="name">Name</label>
            <input id="name" name="name" type="text" autocomplete="name" required>
          </p>
          <p>
            <label for="email">Email</label>
            <input id="email" name="email" type="email" autocomplete="email" required>
          </p>
          <p>
            <label for="message">Message</label>
            <textarea id="message" name="message" rows="5" required></textarea>
          </p>
          <button type="submit">Send message</button>
        </form>
        """),
        WDBoiler(name: "Form: login", kind: .form, code: """
        <form action="/login" method="post">
          <h2>Log in</h2>
          <p>
            <label for="username">Email</label>
            <input id="username" name="username" type="email" autocomplete="username" required>
          </p>
          <p>
            <label for="password">Password</label>
            <input id="password" name="password" type="password" autocomplete="current-password" required minlength="8">
          </p>
          <p>
            <label><input type="checkbox" name="remember"> Keep me signed in</label>
          </p>
          <button type="submit">Log in</button>
        </form>
        """),
        WDBoiler(name: "Form: sign-up with validation (JS)", kind: .form, code: """
        <form id="signup" novalidate>
          <h2>Create an account</h2>
          <p>
            <label for="email">Email</label>
            <input id="email" name="email" type="email" autocomplete="email" required>
            <span class="error" id="email-error" role="alert"></span>
          </p>
          <p>
            <label for="pw">Password (8+ characters)</label>
            <input id="pw" name="password" type="password" autocomplete="new-password" required minlength="8">
            <span class="error" id="pw-error" role="alert"></span>
          </p>
          <button type="submit">Sign up</button>
          <p id="result" aria-live="polite"></p>
        </form>

        <style>
          .error { color: #b91c1c; font-size: 0.9em; display: block; min-height: 1.2em; }
          input:user-invalid { outline: 2px solid #b91c1c; }
        </style>

        <script>
          const form = document.querySelector("#signup");

          function showError(input) {
            const message = document.querySelector(`#${input.id}-error`);
            // validity comes from the Constraint Validation API; validationMessage is the browser's text.
            message.textContent = input.validity.valid ? "" : input.validationMessage;
          }

          form.addEventListener("input", (event) => showError(event.target));

          form.addEventListener("submit", (event) => {
            event.preventDefault();
            for (const input of form.elements) if (input.id) showError(input);
            if (!form.checkValidity()) {
              form.querySelector(":invalid")?.focus();
              return;
            }
            const data = Object.fromEntries(new FormData(form));
            document.querySelector("#result").textContent = `Welcome, ${data.email}!`;
          });
        </script>
        """),
        WDBoiler(name: "Form: search", kind: .form, code: """
        <form role="search" action="/search" method="get">
          <label for="q">Search</label>
          <input id="q" name="q" type="search" placeholder="Search the site" autocomplete="off">
          <button type="submit">Search</button>
        </form>
        """),
        WDBoiler(name: "Form: radios and checkboxes in fieldsets", kind: .form, code: """
        <form>
          <fieldset>
            <legend>How did you hear about us?</legend>
            <p><label><input type="radio" name="source" value="friend" required> A friend</label></p>
            <p><label><input type="radio" name="source" value="search"> Web search</label></p>
            <p><label><input type="radio" name="source" value="other"> Something else</label></p>
          </fieldset>
          <fieldset>
            <legend>Topics you like</legend>
            <p><label><input type="checkbox" name="topic" value="html"> HTML</label></p>
            <p><label><input type="checkbox" name="topic" value="css"> CSS</label></p>
            <p><label><input type="checkbox" name="topic" value="js"> JavaScript</label></p>
          </fieldset>
          <button type="submit">Submit</button>
        </form>
        """),
    ]

    static let elements: [WDBoiler] = [
        WDBoiler(name: "<template> + JavaScript clone", kind: .element, code: """
        <ul id="people"></ul>

        <template id="person-template">
          <li>
            <strong class="name"></strong>
            <span class="role"></span>
          </li>
        </template>

        <script>
          const people = [
            { name: "Ada", role: "Engineer" },
            { name: "Grace", role: "Admiral" },
          ];
          const list = document.querySelector("#people");
          const template = document.querySelector("#person-template");

          for (const person of people) {
            const item = template.content.cloneNode(true);
            item.querySelector(".name").textContent = person.name;
            item.querySelector(".role").textContent = ` – ${person.role}`;
            list.append(item);
          }
        </script>
        """),
        WDBoiler(name: "<dialog> with open and close", kind: .element, code: """
        <button type="button" id="open">Open dialog</button>

        <dialog id="dialog" aria-labelledby="dialog-title">
          <form method="dialog">
            <h2 id="dialog-title">Are you sure?</h2>
            <p>This is a native modal: focus is trapped and Escape closes it.</p>
            <button value="cancel">Cancel</button>
            <button value="ok">OK</button>
          </form>
        </dialog>

        <script>
          const dialog = document.querySelector("#dialog");
          document.querySelector("#open").addEventListener("click", () => dialog.showModal());
          dialog.addEventListener("close", () => console.log("closed with", dialog.returnValue));
        </script>
        """),
        WDBoiler(name: "<details> accordion", kind: .element, code: """
        <details name="faq" open>
          <summary>What is this?</summary>
          <p>Native disclosure widget. No JavaScript.</p>
        </details>
        <details name="faq">
          <summary>Can only one be open?</summary>
          <p>Yes: details elements that share a name behave like an exclusive accordion.</p>
        </details>
        """),
        WDBoiler(name: "Accessible table", kind: .element, code: """
        <table>
          <caption>Quarterly sales</caption>
          <thead>
            <tr><th scope="col">Quarter</th><th scope="col">Revenue</th></tr>
          </thead>
          <tbody>
            <tr><th scope="row">Q1</th><td>$10,000</td></tr>
            <tr><th scope="row">Q2</th><td>$12,500</td></tr>
          </tbody>
        </table>
        """),
        WDBoiler(name: "Responsive <picture>", kind: .element, code: """
        <picture>
          <source media="(min-width: 800px)" srcset="large.avif 1x, large@2x.avif 2x" type="image/avif">
          <source media="(min-width: 800px)" srcset="large.webp 1x, large@2x.webp 2x" type="image/webp">
          <img src="small.jpg" srcset="small.jpg 480w, medium.jpg 800w" sizes="(min-width: 800px) 50vw, 100vw"
               alt="Describe what the image shows" width="800" height="500" loading="lazy" decoding="async">
        </picture>
        """),
        WDBoiler(name: "<figure> with caption", kind: .element, code: """
        <figure>
          <img src="photo.jpg" alt="Describe what the photo shows" width="640" height="400" loading="lazy">
          <figcaption>The caption belongs to the figure.</figcaption>
        </figure>
        """),
        WDBoiler(name: "Navigation with aria-current", kind: .element, code: """
        <nav aria-label="Main">
          <ul>
            <li><a href="/" aria-current="page">Home</a></li>
            <li><a href="/products">Products</a></li>
            <li><a href="/about">About</a></li>
          </ul>
        </nav>
        """),
        WDBoiler(name: "Card list", kind: .element, code: """
        <ul class="cards">
          <li>
            <article>
              <h3><a href="/item-1">First item</a></h3>
              <p>Short description.</p>
            </article>
          </li>
          <li>
            <article>
              <h3><a href="/item-2">Second item</a></h3>
              <p>Short description.</p>
            </article>
          </li>
        </ul>
        """),
        WDBoiler(name: "Progress and meter", kind: .element, code: """
        <p><label for="upload">Upload</label> <progress id="upload" max="100" value="70">70%</progress></p>
        <p><label for="disk">Disk used</label> <meter id="disk" min="0" max="100" low="60" high="85" optimum="20" value="72">72%</meter></p>
        """),
    ]
}
