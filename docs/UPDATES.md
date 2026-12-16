# Fluence updates (Sparkle)

Fluence Launcher updates itself with [Sparkle](https://sparkle-project.org) 2. New versions are GitHub releases of
`mcwiseman97/fluence-launcher`; the copy in /Applications on each Mac checks for them once a day.

## Publishing a version

```sh
Scripts/release.sh 0.2.0                   # notes are the commit subjects since the last v* tag
Scripts/release.sh 0.2.0 --notes notes.md  # or your own Markdown notes
Scripts/release.sh 0.2.0 --dry-run         # build, sign and write the appcast to a temporary folder; publish nothing
```

The script:

1. Checks that the tree is clean, the tag is new, `gh` is signed in, and the Keychain's signing key matches
   `SUPublicEDKey` in `project.yml`.
2. Sets `MARKETING_VERSION` to the version you gave and adds one to `CURRENT_PROJECT_VERSION` (the build number Sparkle
   compares) in `project.yml`.
3. Builds Release into `/tmp/fluence-dd-rel`, verifies the signature, and zips the app as `Fluence-Launcher-<version>.zip`.
4. Downloads the live `appcast.xml`, adds the new version to it with `generate_appcast` (which signs both the archive and
   the feed), and keeps the last three versions.
5. Commits "Release <version>", tags `v<version>`, pushes **only the tag**, and creates the GitHub release with the zip and
   `appcast.xml` attached, marked latest.

The release commit stays on your current branch; push or merge it as usual. Staged files stay in `build/release/v<version>/`.

## How the app finds updates

- Feed: `https://github.com/mcwiseman97/fluence-launcher/releases/latest/download/appcast.xml` (the newest non-draft,
  non-prerelease release). A prerelease is never offered.
- Every archive must carry an EdDSA signature from the `fluence-launcher` key, and the feed itself must be signed
  (`SURequireSignedFeed`, `SURequireFeedBundleIdentifier`, `SUVerifyUpdateBeforeExtraction`). Sparkle also checks that the
  new app is code-signed by the same Apple Development certificate.
- The daily check never opens a window. A new version shows as a dot on the menu bar icon and a banner at the top of the
  menu panel. **Check for Updates…** (Settings › About, or the launcher's gear menu) opens Sparkle's window right away.
- Settings › About has the two switches: check every day, and download and install automatically when Fluence quits.
- Only a copy in `/Applications` or `~/Applications` updates itself. Debug builds and test copies elsewhere say so in
  Settings › About and never check.

## The signing key

The private key is a generic password in the login Keychain: service `https://sparkle-project.org`, account
`fluence-launcher`. `Scripts/fluence-backup.sh` saves and restores it with the other Fluence secrets.

To move it to another Mac without a backup:

```sh
BIN=/tmp/fluence-dd-rel/SourcePackages/artifacts/sparkle/Sparkle/bin
$BIN/generate_keys --account fluence-launcher -x fluence-sparkle.key   # export (keep this file private, then delete it)
$BIN/generate_keys --account fluence-launcher -f fluence-sparkle.key   # import on the other Mac
```

If the key is lost, copies that are already installed can't take another update. Generate a new key, put its public half
in `SUPublicEDKey`, and install that build by hand on each Mac.

## Testing an update without publishing

Tested this way on 2026-12-16 (download, EdDSA check, install on quit, signature after install):

1. Copy the Release app twice. In both copies set `CFBundleIdentifier` to `com.mcwiseman.FluenceLauncher.sutest`, so
   Sparkle's settings (`SULastCheckTime`, `SUAutomaticallyUpdate`…) stay out of the real app's defaults. Give copy B a
   higher `CFBundleShortVersionString` and `CFBundleVersion`. Re-sign each copy with
   `codesign --force --sign "Apple Development: …" --options runtime --entitlements <the app's entitlements>`.
2. Zip B with `ditto -c -k --sequesterRsrc --keepParent`, run `generate_appcast --account fluence-launcher
   --download-url-prefix http://127.0.0.1:8765/ --maximum-deltas 0 <folder>`, and serve the folder with
   `python3 -m http.server 8765 --bind 127.0.0.1`.
3. Open copy A with `--updater-feed http://127.0.0.1:8765/appcast.xml` (any folder is allowed with this flag).
   `--updater-check-now` also asks for a check two seconds after launch. For the unattended path, write
   `SUAutomaticallyUpdate YES` and an old `SULastCheckTime` to the test domain, wait for the download, then quit copy A
   (`NSRunningApplication.terminate()`); A's Info.plist then shows B's version.
4. Afterwards, `defaults delete com.mcwiseman.FluenceLauncher.sutest` and remove
   `~/Library/Caches/com.mcwiseman.FluenceLauncher.sutest`.

Sparkle logs to the unified log: `/usr/bin/log show --last 5m --predicate 'subsystem == "org.sparkle-project.Sparkle"'`
(use the full path; `log` is a shell function on this Mac).

A `--dry-run` of the release script builds into the shared `/tmp/fluence-dd-rel` with the version you gave, so rebuild
before installing from that folder by hand.
