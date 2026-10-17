# Audit results, 2026-10-17

Work done against `docs/audit-2026-10-17.md`. Everything is uncommitted in the working tree (it already held many uncommitted changes), nothing pushed. Release build installed in /Applications. `project.yml` was re-run through XcodeGen for the two new files.

## Measured before / after

| | Before (audit, app up 10.5 h) | After (fresh launch, same features on) |
|---|---|---|
| Physical footprint | 194 MB (peak 584 MB) | 63–67 MB (peak ~110 MB in the fresh session) |
| Typed heap | ~107 MB | ~26 MB |
| Idle CPU (`top`) | 2.2–3.1% | 0.1–0.9% |
| Idle wakeups (`top` idlew delta) | ~3.6 / s | 1–4 / s (varies run to run; this metric is coarse) |
| 10 s `sample` | ~157 samples in `QuitOnLastWindow.check()` | main thread parked; one background scan about every 5 s |

Caveats: the "after" is a fresh process, the "before" had run 10 hours, so footprint is not strictly like for like; the big single drop (94 → 66 MB at launch) is the launcher panel's SwiftUI tree no longer being built at start. The 584 MB peak could not be reproduced; see P1-1. The wakeup figure improved less than the CPU figure: remaining wakeups are the 1.6 s dock full-screen check, 2 s space keeper, 6 s badge timer, 10 s banner scan, Multitouch/HID threads.

## Done

**P0**
- P0-1 Quit on last window: one-shot scheduling (fast follow-ups only for 6 s after a click/key/app switch, otherwise every 5 s), activation policy cached per pid, window scan on a utility queue, workspace notifications trigger passes.
- P0-2 Notch brightness uses the DisplayServices change callback (verified it fires); Focus uses a file watch on the Do Not Disturb folder (30 s fallback poll if it cannot be opened).
- P0-3 Converted: dock full-screen check 0.4 → 1.6 s; dock pointer timer runs only while an auto-hide dock is showing; space keeper 0.5 → 2 s; Trash via vnode watch; notch clock once per minute; snippet triggers rebuilt on SwiftData `didSave` for `Snippet`; Messages via file watch on chat.db and its WAL (30 s safety); banner scan 2.5 → 10 s; Music/Spotify via distributed notifications (30 s safety); AI usage via FSEvents (120 s safety).

**P1**
- P1-2 Launcher: hosting view built on show, released 20 s after hide. The notch, Jarvis mini, menu panel and HUDs already build and drop their views; the notch keeps one small root.
- P1-3 Pennywise: clips load on first use and unload after 60 s unused; the standing rig (the default) no longer loads the 36 breath frames; idle redraw rate 30 → 15 fps. I did not delete the 18 "mirrored" breath PNGs: they are not byte-identical to their mirrors, so a ping-pong would change the picture.
- P1-4 Clipboard: rows fetch without full text or image bytes (they fault in when drawn or searched). Not done: paging and an indexed search column (needs a model change in `Packages/`). Search over a long history still reads text.
- P1-5 (partial) TitleBarSwipe listen-only with a pre-filter; GreenButton hit-test time-boxed to 150 ms; a tap switched off by macOS is counted and shown on the Performance page.
- P1-1 (partial) Heap profile at launch showed the SwiftUI tree state dominating; fixed via P1-2. Screenshot stills are released as soon as the overlay closes.

**P2**: spectrum 30 → 15 Hz synthetic, 4 Hz when silent; the 60 Hz legacy Dock Bar poll is not used when the Fluence Dock is on; timer tolerances added (SystemStats, text actions, Lofi, Caffeine, DockMonitor, spectrum); MemoryMeter walks the process table every 30 s instead of every 2 s; disk product names cached; Quiet mode (manual plus Low Power / locked / display asleep) pausing notch pollers and slowing widgets, with a toggle and "busiest feature" link on the Performance page. P2-7: already covered at launch (Hyper mapping removed when the feature is off; the Apple Dock restored when the Fluence Dock is off), no new code.

**Improvements**: Quit on last window now keeps a "Recently quit" list with a "Never quit" button (item 9, log part). Typing help has per-app exclusions (item 8). Item 1 partly (stills released).

**New feature**: Join Next Meeting (launcher command, bindable shortcut, list of meetings with links; http/https only).

## Skipped, with reasons

- Shared event-tap router (P1-5 item 1): touches typing, scrolling and Hyper for the whole Mac; not safe without long hands-on testing.
- P2-1 tracking-area edge windows: the notch hover/peek/leave state machine depends on the global mouse monitor; deferred to avoid regressions.
- P1-4 paging/indexed search, Dock/Notch crash watchdog (P2-7 launchd helper): need model/launchd changes.
- Already present: Settings sidebar search (item 5, in-pane search not done); Focus integration (item 7, Pomodoro and calendar events already drive Focus); secrets and temporary clipboard items are already never recorded (item 4, OCR search not done).
- Not started: Jarvis activity log with undo (2), one Shelf engine (3), window layouts (6), "quit after N minutes" (9, second half); new features 2 to 8 (App Intents, per-app volume, local model fast path, workspace restore, command chaining, unified search, notch micro-actions).


## Update: second pass (everything left from the first list)

Shipped in the installed Release build, each driven against the real app unless noted:

- **Shared input router** (`Hotkeys/InputRouter.swift`): the Hyper key, Finder cut/paste and typing help now share one tap on a dedicated thread. Each gives a thread-safe filter, so a key press nothing wants (most typing with only Hyper on) never wakes the main thread; wanted events run on main but the tap waits at most 120 ms, then lets the event through, so a busy main thread can't freeze typing. Fallback: Settings › Performance › "Shared input router" (reopen Fluence). Verified: snippet expansion in TextEdit through the router (`hello /date ` became today's date), Hyper+V (F18 + V posted at the HID level) opened Clipboard History, the router thread appears in `sample`. SmoothScroll, GreenButton, Radial, TitleBarSwipe and the ⌘Tab window switcher keep their own taps (they swallow or rewrite events on the main thread; moving them is a larger change I did not make). 
- **Edge tracking windows**: Notch (hover over the resting strip wakes the controller; mouse monitors only while the pointer is over the strip or the notch is open; "notch follows pointer" mode keeps the old monitors) and auto-hide Fluence Dock (a 3 pt strip along each tucked dock's edge). Fallback keys: `notchEdgeTrigger` / `dockEdgeTrigger` set to false. Verified: synthetic pointer moves opened the notch peek on entering and closed it on leaving (checked through the accessibility tree); with a full-screen TextEdit in front (which tucks the dock) a move to the bottom edge revealed the dock and moving away hid it again. Not verified: dragging a file onto the notch (a synthetic file drag isn't practical), so the Shelf notch drop zone is built and compiles but untested by hand.
- **Clipboard paging and search**: first 150 entries plus pinned ones, "Load older" pages in 150 more; search runs in the database (preview, text, app) after a short pause instead of filtering in memory. Verified the history opens and pages. Searching by a type word ("link") or an app's display name now relies on the type chips and the bundle id.
- **One Shelf** (`ShelfModel` is the engine): the Dock widget and shake already used it; added a notch drop zone and a launcher "Shelf" tool with every file action (compress, extract, convert, shrink, merge PDFs, send to phone, clear).
- **Jarvis**: Recent actions with Undo in Jarvis settings; on-device Apple Foundation Models fast path (toggle shown only when the model is available).
- **Window layouts**, **fluence:// and App Intents** (with confirmation policy), **Command Chain**, **Search Everything**, **Join Next Meeting**, **notch wing tap actions**: as described in the progress messages.
- Per-app volume already exists as the Audio Matrix widget (per-app gain and output with mixing); I did not add a second front end that would fight it over the same saved state.
- Workspace restore: notch profiles already combine a Scene, Focus, Keep Awake and the module layout; profiles can now also apply a saved window layout on activation.

## Update: taps moved to the router, menu bar clicks swapped

- SmoothScroll, the radial menu and the green-button maximize now run through the shared input router (the router also sees scroll wheel, mouse-up and extra-button events). Filters keep trackpad scrolls, Apple mice, modified wheel events, Fluence's own synthetic scrolls and unrelated clicks off the main thread. The green-button Accessibility lookup now runs on the router thread (150 ms cap) instead of the main thread. All three keep their own tap as the fallback when "Shared input router" is off.
- Left as they were on purpose: title-bar swipe (already a listen-only tap, which is cheaper and can never block input than an active router tap) and the ⌘Tab switcher (must sit at the HID level to see ⌘Tab before the system does).
- Verified live: wheel events through SmoothScroll (scroll position advanced gradually over ~0.5 s), a click on TextEdit's green button maximized the window to the screen's usable area instead of entering full screen, extra mouse button 6 (posted at HID level) opened the radial ring and a second press closed it, Hyper/typing as before.
- Menu bar icon: left click now opens the menu panel; right click (or Control-click) toggles Keep Awake. The Caffeine settings text and the menu panel option row now say "Right-click…", the tooltip follows the setting. The saved preference key is unchanged, so an existing "off" stays off (right click then opens the menu too). Verified with real clicks on the status item: right click turned Keep Awake off, a second right click turned it back on; left click opened and closed the panel.

## Update: Radial menu upgrades (core and larger items)

- **Flick to choose** (Settings › Radial Menu, off by default): keep the finger click held, flick toward a slice, release to pick it (needs 45 pt of travel from where the click began, within 3 s; never picks a sub-ring slice). Verified with a synthetic held click plus drag and release (with `--fake-fingers 3`): it opened Clipboard History.
- **Per-app sets**: any number of sets (up to 20), each listing the apps it applies to; the default set is used elsewhere. An app belongs to one set. Edited in Settings › Radial Menu › Sets (new, duplicate, rename, delete, add apps).
- **Live-state slices**: Keep Awake, Dark Mode, Focus, Mute, Lofi, Hide Desktop, Bluetooth (new "Switches" slices, same switches as the notch dashboard) show an on-dot and tint; Timers, Shelf and Undo Layout show a count badge. Verified in the real ring (Keep Awake, Bluetooth, Dark Mode lit; the Shelf badge "3").
- **Sub-rings**: slices in the "Sub-rings" group (Window Layouts, Saved Layouts, Switches, Scenes, Running Apps, Dock Widgets, Here) open a third ring when you point at them in the outer ring; move outward to choose. Running Apps shows real app icons. Clicking a sub-ring slice keeps the menu open. Verified by driving the pointer: hover opened the ring, the hub named the hovered child, and the ring closed cleanly.
- **Context ring ("Here")**: read once when the menu opens, through Accessibility, with nothing stored after it closes. With text selected it offers Fix Typos (when editable), Ask AI About Selection, Search the Web for Selection, Text Actions; in Finder it adds Shelve Selection and Shelf; it always offers window actions (Maximize, halves, restore, next display). Verified in TextEdit with selected text (the selection actions appeared) and with Claude in front (window actions only).
- **Editor**: drag any row onto another to reorder (the arrow buttons remain), live preview ring for the set being edited, export/import of sets as JSON. Import is strict: 64 KB limit, version check, unknown slice ids dropped (so a file can never add a script or shell slice), names and app lists cleaned, rings must still hold 4 to 12 known slices, at most 20 sets. `--radial-selftest` covers per-app resolution, export/import and the hostile-file cases (10/10 pass).
- Not verified: dragging rows in the editor by hand, the Sets menu actions (new, duplicate, delete, export/import panels) by hand, and flick with real trackpad fingers. Known cosmetic issue: the Layout section of the Radial pane leaves empty space above the preview ring; not fixed.
- The default rings are unchanged: the new slices are opt-in through "Add Segment".

## Update: crash on Settings from the menu bar panel

- Cause: my move of the green-button lookup onto the input router's thread. The Accessibility call that finds the element under the pointer runs in-process when the pointer is over one of Fluence's own windows (the menu bar panel, Settings), and answering it makes SwiftUI evaluate views on the router thread, which trips a main-actor assertion. Clicking Settings in the menu bar panel hit exactly that (crash report: faulting thread `fluence.input-router`, `GreenButtonMaximize.greenButtonWindow(at:)` → `NSHostingView.accessibilityHitTest` → `CaffeineOptions` binding).
- Fix: clicks on this app's own windows are recognised from the event (window under the pointer, owner process) and never looked up on the router thread; a second router client handles them on the main thread, as before. Other apps' windows still use the router thread.
- Verified with real mouse clicks: opened the menu bar panel and clicked Settings three times in a row (no crash, Settings opened each time); green button on TextEdit (maximized), and on Fluence's own Settings window (maximized via the main-thread path).

## Update: the Settings crash again (second fix)

- The newest reports (17:09:23 and 17:09:32, after the first fix) had the same faulting path: thread `fluence.input-router`, `GreenButtonMaximize.greenButtonWindow(at:)` (the router-thread client) → `AXUIElementCopyElementAtPosition` → `NSHostingView.accessibilityHitTest` → a SwiftUI binding → main-actor assertion. So the first fix's "is this my own window?" test (the window number the event reports) missed Michael's real click even though it caught my synthetic ones.
- Fix, by construction rather than by detection: off the main thread the lookup now asks only the other process that owns the frontmost window at the click (found from the window server's list), never the system-wide element, so it cannot be answered by this app's own views. If the front window is this app's or can't be determined, the click is left to the main-thread client or passed through. The own-window checks remain as a second guard.
- Verified with real mouse clicks, eight rounds of: open the menu bar panel, click Settings, click inside Settings, close it; then the notch gear by real click: no crash, same process throughout, no new crash report. I could not reproduce Michael's exact crash, so the evidence is the crash frames plus the structural guarantee.

## Update: sub-ring pinning and fan layout

- Sub-rings are now a fan centred on the slice that opened them (up to 34° per child, 240° in all), so moving straight out from the slice lands on its middle child instead of crossing unrelated slices.
- Clicking a sub-ring slice pins its fan open however the pointer moves, until a child is picked, the slice is clicked again, or Esc (Esc lets go of the pin first, a second Esc closes the menu). The pinned slice shows a pin and a stronger highlight and the hub says "click it to close".
- A fan opened only by hovering has a grace period (0.4 s crossing other slices, 0.6 s off the rings) instead of closing the moment the pointer drifts.
- Verified by driving the real ring: hover opened the fan, a click pinned it, moving the pointer over other slices left it open, a click on the child ran it and closed the menu. Works with the mouse-button trigger through the router; flick still never picks a sub-ring slice.
