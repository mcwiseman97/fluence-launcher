# Building extensions for Fluence Launcher

An extension is a folder with a `manifest.json` and a JavaScript file. It adds commands to the launcher.
It never draws its own windows: it returns plain data, and the launcher shows it with native views.

- [Quick start](#quick-start)
- [manifest.json](#manifestjson)
- [Writing `main.js`](#writing-mainjs)
- [Permissions](#permissions)
- [The JavaScript API](#the-javascript-api)
- [Development workflow](#development-workflow)
- [Installing](#installing)
- [Packaging](#packaging)
- [Running a registry](#running-a-registry)
- [Trust, review and signing](#trust-review-and-signing) ([signed registries](#signed-registries), [production key](#production-signing-key))
- [What is real and what is not](#what-is-real-and-what-is-not)

## Quick start

```bash
Scripts/fluence-ext new "My Tool" --dir ~/Library/Application\ Support/Fluence\ Launcher/Extensions
```

That makes `local.my-tool/` with a working `manifest.json`, `main.js` and `README.md`.
Open the launcher and type `my tool`. Edit `main.js`, save, and the launcher picks the change up on its own
(Settings → Extensions → "Reload automatically when files change", on by default).
You can also use **Settings → Extensions → New Extension…**, which does the same.

## manifest.json

```json
{
  "id": "com.example.text-tools",
  "name": "Text Tools",
  "version": "1.2.0",
  "author": "Ada Lovelace <ada@example.com>",
  "summary": "Transform text and copy the result",
  "icon": "textformat",
  "homepage": "https://example.com/text-tools",
  "minAppVersion": "0.1.0",
  "main": "main.js",
  "keywords": ["uppercase", "lowercase"],
  "permissions": ["clipboard.read", "network"],
  "hosts": ["api.example.com"],
  "commands": [
    { "id": "transform", "name": "Text Tools", "summary": "Uppercase, lowercase, reverse", "keywords": ["case"] },
    { "id": "slug", "name": "Make a Slug", "icon": "link", "keywords": ["url"] }
  ]
}
```

| Field | Required | Meaning |
|---|---|---|
| `id` | yes | Reverse-DNS, lowercase letters, digits and `-`, at least two parts: `com.example.thing`. Also the install folder name. |
| `name` | yes | Shown in the launcher and Settings. |
| `version` | for registries | `major.minor.patch`. A registry compares these to offer updates. |
| `author`, `summary`, `homepage` | no | Shown in Settings and the store. |
| `icon` | no | An [SF Symbol](https://developer.apple.com/sf-symbols/) name. |
| `main` | no | The script, inside the folder. Defaults to `main.js`. |
| `minAppVersion` | no | The store won't offer the extension to older apps. |
| `keywords` | no | Extra words that find the extension's default command. |
| `permissions` | no | What the extension asks for. See [Permissions](#permissions). |
| `hosts` | no | With `network`, the only hosts `fetch` may reach (subdomains included). Leave it out to allow any https host. |
| `commands` | no | The launcher entries. Without it the extension has one command named after itself, with id `default`. Each command has `id`, `name`, and optionally `summary`, `icon`, `keywords`. |

`Scripts/fluence-ext validate <folder>` checks all of this, and the app checks it again on install.

Manifests written before permissions existed (no `permissions` field, no `version`) still load. They keep the clipboard access
they always had and nothing else. Add a `permissions` field to opt into `network` or `storage`.

## Writing main.js

Define one global function, `run(query, command)`:

```js
function run(query, command) {
  return {
    title: "Press return to copy",           // optional heading
    items: [
      { id: "upper", title: query.toUpperCase(), subtitle: "Uppercase", icon: "textformat",
        action: { type: "copy", text: query.toUpperCase() } },
      { id: "site", title: "Open the docs", action: { type: "open", url: "https://example.com" } },
    ],
  };
}
```

- `query` is what the user has typed. `run` is called again on every change.
- `command` is the `id` of the command the user opened (`"default"` for single-command extensions).
- Return a plain object, or a **Promise** for one (use `async function run`). Slow answers are fine: the launcher stays responsive.
  A promise that doesn't settle within 15 seconds is abandoned.
- Each item needs a unique `id` and a `title`. `subtitle` and `icon` (an SF Symbol) are optional.
- `action` runs on Return: `{ "type": "copy", "text": "…" }` copies and closes the launcher; `{ "type": "open", "url": "https://…" }`
  opens a web link in the user's browser (only `http` and `https`). An item without an action does nothing.

## Permissions

An extension can do nothing outside its own JavaScript sandbox unless it asks. The user sees every permission before installing, and can
switch each one off later under Settings → Extensions.

| Permission | Allows | Notes |
|---|---|---|
| `clipboard.read` | `clipboard.readText()` | The extension can see anything copied, including passwords. |
| `clipboard.write` | `clipboard.writeText(text)` | Replaces the clipboard. (An item's `copy` action needs no permission: the user presses Return.) |
| `network` | `fetch(url, options)` | https only (plain http works for `localhost` while developing). Limited to `hosts` if you list them. |
| `storage` | `storage.get/set/remove/keys` | Up to 256 KB of JSON per extension, in its own file. Deleted when the extension is removed. |

Calling an API without its permission throws an `Error` that names the permission and tells you what to add to `manifest.json`, or says it
was switched off in Settings.

## The JavaScript API

Everything available to an extension (this is the whole list):

```js
console.log(...), console.warn(...), console.error(...)     // written to the system log

clipboard.readText()                // string or null          (clipboard.read)
clipboard.writeText(text)                                      (clipboard.write)

storage.get(key)                    // any JSON value, or undefined
storage.set(key, value)             // any JSON-serializable value; throws when the 256 KB quota is full
storage.remove(key)
storage.keys()                      // array of strings           (all need "storage")

fetch(url, { method, headers, body })   // Promise<Response>      ("network")
//   response.ok, response.status, await response.text(), await response.json()
//   10 second timeout, responses are cut at 1 MB. Only string bodies. No cookies.
```

There is no file access, no `process`, no `require`, no DOM, no timers, no `XMLHttpRequest`. Each extension runs in its own JavaScript
virtual machine, so two extensions never share variables. The language is whatever the system's JavaScriptCore supports (modern JavaScript
including `async`/`await`).

## Development workflow

1. `Scripts/fluence-ext new "Name" --dir <Extensions folder>` (or Settings → Extensions → New Extension…).
2. Edit `main.js` / `manifest.json` and save. The launcher reloads within a second. Open the command in the launcher to see the result.
   If the manifest or script has an error it is listed under Settings → Extensions → Installed in orange, with the reason.
3. `console.log` goes to the unified log: `log stream --predicate 'eventMessage CONTAINS "[extension"'`.
4. `Scripts/fluence-ext validate <folder>` before you share it.

The Extensions folder is `~/Library/Application Support/Fluence Launcher/Extensions` (Settings → Extensions → Open Extensions Folder).
Extension data for the `storage` permission lives in `~/Library/Application Support/Fluence Launcher/ExtensionData`.

Examples to copy from are in `Examples/extensions/`: `com.fluence.examples.word-stats` (clipboard + storage) and
`com.fluence.examples.github-zen` (network, async). The app also ships `com.fluence.hello` with two commands.

## Installing

- **From a folder or zip:** Settings → Extensions → "Install from Folder or Zip…". You see the permissions and confirm. A zip may have the
  files at its top level or inside one folder. Zips with absolute paths, `..` paths, links, more than 500 files or more than 20 MB are refused,
  and nothing is installed if any check fails.
- **From the store:** Settings → Extension Store. See below.
- **By hand:** copy a folder into the Extensions folder. It loads automatically.
- **Update:** installing a package with the same `id` replaces it. **Remove:** Settings → Extensions → Remove (deletes the files and its
  saved data).

## Packaging

```bash
Scripts/fluence-ext pack com.example.text-tools --out dist
# Packed dist/com.example.text-tools-1.2.0.zip
#   sha256 …
```

The zip has `manifest.json` at its top level, no hidden files, and fixed timestamps, so the same input always gives the same checksum.

## Running a registry

A registry is one JSON file (the index) plus the package zips, served from anywhere:

```json
{
  "schemaVersion": 1,
  "name": "My Registry",
  "extensions": [
    {
      "id": "com.example.text-tools",
      "name": "Text Tools",
      "version": "1.2.0",
      "author": "Ada Lovelace",
      "summary": "Transform text and copy the result",
      "icon": "textformat",
      "permissions": ["clipboard.read"],
      "downloadURL": "packages/com.example.text-tools-1.2.0.zip",
      "sha256": "…hex of the zip…",
      "size": 1234,
      "minAppVersion": "0.1.0"
    }
  ]
}
```

- `downloadURL` may be absolute (`https://cdn.example.com/x.zip`) or relative to the index.
- `permissions` must list everything the package asks for. The store shows this list to the user, and **refuses to install a package whose
  manifest asks for more** than the listing says. It also refuses a package whose `id` or `version` differs from the listing.
- Generate the file with `Scripts/fluence-ext index dist/*.zip --name "My Registry" --out index.json --base https://example.com/packages`.
- **Sign it** (required, see [Signed registries](#signed-registries)): `Scripts/fluence-ext sign index.json --key my-publisher.private`
  writes `index.json.sig`. Serve both files side by side.
- Host it on any static host (GitHub Pages, S3, a plain web server). Point the app at it under Settings → Extension Store → Registry address.
  Addresses must be `https`; `http` is accepted only for `localhost`, and `file:` addresses work for registries on disk.
- Updates: when the index lists a higher `version` than the installed one, the store shows "Update". An update that asks for new
  permissions highlights them in the confirmation.

The app ships a sample registry (`App/Resources/Registry`, rebuilt with `Scripts/build-sample-registry.sh` from `Examples/extensions`). It is
used when the registry address is empty.

## Trust, review and signing

### Signed registries

The app refuses any registry that is not signed by a publisher key it trusts.

- **What is signed.** An Ed25519 signature over the exact bytes of `index.json`, in a detached file `index.json.sig` served at the same
  address plus `.sig`. The index contains every package's SHA-256, so signing the index covers every package: the app downloads a package
  only from a verified index and compares its checksum before opening it. Change one byte of the index (even whitespace) and you must sign again.
- **The signature file** is `{"algorithm":"ed25519","keyID":"…","signature":"<base64>"}`. `keyID` is the first 8 bytes of the SHA-256 of the raw
  public key, in hex.
- **Trusted keys.** The app holds a list of `{id, name, publicKey, revoked}`. It comes from `App/Resources/TrustedKeys.json` (shipped with
  the app; empty until a production key exists) and, in Debug builds only, `TrustedKeys.dev.json` (the development key). You can add your
  own, or revoke keys, in `~/Library/Application Support/Fluence Launcher/trusted-keys.json`, same format: `{"keys":[ … ]}`.
  Settings → Extension Store → Trusted Publishers shows the combined list.
- **Refusals**, each with its own message: no signature file; unreadable signature; signed by a key that isn't trusted; signature doesn't match the
  contents (the index was altered, or the signature claims a key it wasn't made with); signed by a revoked key.
- **Rotation.** Generate a new key, add its public key to the list (an app update, or `trusted-keys.json`), start signing with it, and
  keep the old key trusted while old registries are still served. When the old key retires, set `"revoked": true` on it. Both keys work in between.
- **Revocation.** A key marked `"revoked": true` in either list is refused, including for registries it signed before. Revocation always wins
  over trust. Ship it in an app update (bundled list) or tell users to add it to `trusted-keys.json`.
- **Unsigned registries.** Settings → Extension Store has "Allow unsigned registries (for registry developers)", off by default. When on, an
  unsigned registry loads and is labelled as unsigned.

Sign and check from the command line:

```bash
Scripts/fluence-ext keygen my-publisher            # writes my-publisher.private, prints the key id and public key
Scripts/fluence-ext sign index.json --key my-publisher.private
swift Scripts/fluence-sign.swift verify index.json --trusted trusted-keys.json
```

#### The development key

`Scripts/dev-keys/fluence-DEVELOPMENT-ONLY.private` signs the sample registry and local test registries. Its private half is in the repository,
so it is **not** a secret and must not be trusted for anything real. The app trusts its public key (`TrustedKeys.dev.json`) in Debug builds only, so
the sample registry works while developing and a release build refuses it. `Scripts/build-sample-registry.sh` rebuilds and re-signs it.

#### Production signing key

1. On an offline or well-protected machine run `Scripts/fluence-ext keygen fluence-registry`. Keep `fluence-registry.private` in a password
   manager or hardware-backed store, never in the repository. Back it up; losing it means a rotation.
2. Add the printed public key to `App/Resources/TrustedKeys.json`: `{"keys":[{"id":"…","name":"Fluence Registry","publicKey":"…","revoked":false}]}`.
   Ship it in an app release. Only keys in that file (and the user's own list) are trusted by release builds.
3. Sign each published `index.json` with that key as part of the release process, and re-sign on every change.
4. To rotate: repeat steps 1–3 with a new key while keeping the old one in the list, then mark the old one `"revoked": true` in a later release.
5. If a key is ever exposed: mark it revoked and release an app update immediately, then publish a new index signed with a new key.

### What the app guarantees

- **Authenticity of the registry.** Only registries signed by a trusted, unrevoked key are used (above).
- **Isolation.** Extension code runs inside JavaScriptCore with only the APIs above. It cannot read files, run programs, or reach any
  network address except through `fetch` with the `network` permission (https only, optionally restricted to `hosts`).
- **Integrity.** Every store download is compared with the SHA-256 in the signed index before it is opened, and the package's `id`, `version` and
  permissions are compared with the listing.
- **Consent.** Permissions are shown before install, and each can be switched off afterwards.
- **Safe unpacking.** Zips are screened for path traversal, links and size before extraction.

### What it does not guarantee

- **A signature says who published the registry, not that the code is good.** Review is the operator's job: read each extension's `main.js`, check
  that `permissions` and `hosts` are no wider than its purpose needs, pack it from reviewed source, and re-review every update, especially ones
  that add permissions.
- **Individual packages are not signed separately.** They are covered through the signed index's checksums. A publisher whose key is stolen can sign
  anything until the key is revoked, which is why revocation matters.
- **Zips installed by hand** (Settings → Install from Folder or Zip) are not checked against any signature: the user chose them and confirms the permissions.
- **No rollback protection.** An attacker who can serve an old but validly signed index can serve older versions. Include the publication date in
  `name` or rotate often if that matters to you.
- **There is no CPU limit.** A script with an endless loop stalls its own extension (the launcher stays responsive).
- **The app itself is not sandboxed.** It needs Accessibility, process and file access for its built-in tools. That does not extend to
  extensions, which only get the JavaScript API above, but it means the JavaScript engine runs with the app's own rights.

## What is real and what is not

Real and tested: the manifest format and validation, permissions (enforced in the runtime and switchable per extension), `fetch` /
`storage` / async `run`, multi-command extensions, hot reload, install from folder or zip (with safety checks), uninstall, the
starter generator and CLI, registry index parsing, Ed25519 signature checks (valid, tampered, wrong key, revoked, unsigned), checksum and listing verification, install, update and remove from a registry.

Placeholder or not built: there is no public registry (only the sample one in the app and whatever you host), no production signing key yet (only the development key, trusted in Debug builds), no author accounts or
submission process, no ratings or download counts, no automatic update checks (you press Refresh), and no limit on
how long a script may compute.
