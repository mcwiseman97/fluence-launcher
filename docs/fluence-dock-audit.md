# Fluence Dock audit (2026-11-25)

Scope: `App/Sources/FluenceDock` (9.0k lines, 25 files) and what it touches. Backup of the tree before the audit: `~/Developer/fluence-backups/fluence-launcher-pre-audit-20261125.tgz`.
Method: reading the code, a grep inventory of animation, timer, event-monitor and singleton use, the Release build log (warnings), and on-screen captures from the isolated test copy. Findings are marked **verified** (seen or measured) or **by reading** (not yet profiled in Instruments).
Severity: **S1** breaks a requirement or is visible every use, **S2** noticeable or a correctness risk, **S3** hygiene.
Status column is kept up to date as fixes land.

## 1. Glass

| # | Finding | Where | Sev | Plan | Status |
|---|---|---|---|---|---|
| G1 | The dock bar stacked a scrim, an opacity multiplier, a hand-drawn gradient rim and a drop shadow on top of `glassEffect`, which flattens the lensing and reads as "lightly frosted" (**verified**, see `audit/glass-before-dock.png`). | `FDDockView.swift` `FDBarBackground.body` | S1 | Let the system draw rim, highlight and depth: bare `glassEffect`, no overlays. | fixed |
| G2 | "Clear" background style used the `.regular` glass variant, so Liquid and Clear looked the same. | `FDBarBackground.body` | S1 | Use `.clear` for Clear. | fixed |
| G3 | Every floating panel (`FDGlass`) added a second rim gradient, an inner radial glow and a heavy 16 pt shadow over the glass. | `FDGlass.swift` | S1 | Remove the manual strokes and glow, keep one soft shadow. | fixed |
| G4 | Frosted (`ultraThinMaterial`) and Solid styles are valid options but the preview panel, Control Center and widget panels hard-wire glass-over-material combos. | `FDPreviews.swift`, `FDControlCenter.swift`, `FDStacks.swift` | S2 | One glass surface helper for all panels; Clear Glass switch for previews (done). | partial |
| G5 | Neighbouring glass shapes (tooltip, bar, shelf, widget tiles) are separate `glassEffect` layers, not in a `GlassEffectContainer`, so they cannot merge or morph. | `FDDockView.swift`, `FDTray.swift` | S2 | Wrap the dock scene in a container; use `glassEffectID` for the shelf opening. | open |
| G6 | No handling of Reduce Transparency or Increase Contrast beyond what `glassEffect` does itself. | all panels | S3 | Read `accessibilityDisplayShouldReduceTransparency` and fall back to a solid surface. | open |
| G7 | AppKit panels are SwiftUI hosting views over a clear window; there is no `NSGlassEffectView` anywhere. SwiftUI glass in a non-key, non-activating panel can render in a reduced state. | `FDController.swift` `FDPanel`, `FDPreviews.swift` | S2 | Evaluate `NSGlassEffectView` as the backing for fixed-size panels (previews, Control Center). | open |

## 2. Motion

| # | Finding | Where | Sev | Plan | Status |
|---|---|---|---|---|---|
| M1 | Animations are ad hoc: springs of 0.20/0.82, 0.25/0.85, 0.25/0.7, 0.30/0.80, 0.34/0.52, 0.46/0.86, an interpolating spring 220/9, and `easeOut` 0.12, spread over 17 call sites with no shared tokens. (**verified** by grep) | `FDDockView.swift:196-247,347,389`, `FDController.swift:930-943`, `FDGlass.swift:71,150`, `FDPreviews.swift:333,411` | S1 | One `FDMotion` file of named animations; replace every call site. | fixed |
| M2 | Previews fade in over 0.14 s but vanish instantly (`orderOut`, no fade). Switcher fades 0.10. Three different appear/disappear behaviours for the same panel family. | `FDPreviews.swift` `present`, `showList`, `hide` | S1 | Same fade-in and fade-out for every panel, via the motion tokens. | fixed |
| M3 | Moving from one app icon to the next tears the whole preview down and rebuilds a new panel and hosting view each time (`NSHostingView` created per call), so there is a flicker and no instant switching once open. | `FDPreviews.swift` `present`, `show` | S1 | Keep one panel and one hosting view; swap content, and move the panel without fading when already open. | fixed |
| M4 | The preview panel is re-sized with `setFrame` every time a thumbnail arrives (`resize()`), i.e. window-frame changes during capture. | `FDPreviews.swift` `capture`, `resize` | S1 | Size cards from the window aspect up front; only reframe when the card count changes. | fixed |
| M5 | Hover intent is implemented separately for previews (`hoverWork`), widget hover popups, Control Center and tooltips, each with its own delays. | `FDController.swift` `updateHover`, `FDStacks.swift` `FDWidgets`, `FDControlCenter.swift` | S2 | One hover-intent helper with an open delay, a close grace period and instant switching. | partial |
| M6 | Reduce Motion is only honoured through the app's own "Animations" toggle, not the system setting. | `FDPreviews.swift`, tokens | S3 | Tokens return no animation when `accessibilityDisplayShouldReduceMotion` is on. | fixed |
| M7 | The pointer drove the magnified layout directly (event rate), which judders. | `FDController.swift` | S1 | Already fixed this session: display-linked ease. | fixed |

## 3. Proportions

| # | Finding | Where | Sev | Plan | Status |
|---|---|---|---|---|---|
| P1 | Metrics (corner radii, paddings, gaps, card chrome) are literals scattered through views: `cross * 0.32`, `min(22, ...)`, `12`, `10`, `22`, `18`, and so on. | `FDDockView.swift`, `FDPreviews.swift`, `FDControlCenter.swift` | S2 | One `FDMetrics` tokens file; concentric corners computed from the parent radius and padding. | partial |
| P2 | Card corner radius 12 inside a panel radius 22 with 12 pt padding: the inner radius should be 22 - 12 = 10 (concentric). | `FDPreviews.swift` `FDWindowCard` | S3 | Derive from tokens. | open |

## 4. Architecture and code

| # | Finding | Where | Sev | Plan | Status |
|---|---|---|---|---|---|
| A1 | `FDController` is a 1,188-line god object (panel, tiles, pointer, hover, shelf, scroll, drag, gestures, badges, scripting). | `FDController.swift` | S2 | Split into pointer/hover, shelf, drag and tile-building types behind it; no behaviour change. | open |
| A2 | 33 singletons (`static let shared`) spread across 16 files; views call `FDController.shared` directly. | all | S2 | Inject the controller via the environment for views; keep singletons only for system-wide services. | open |
| A3 | `rebuildTiles()` does synchronous `FDSystem.windowCounts`, Accessibility window reads and an NSImage disk load of the profile icon/background on the main thread, on every profile change. | `FDController.swift` `rebuildTiles` | S1 | Move reads off the main actor; cache images by path. | open |
| A4 | 50 `asyncAfter`/`DispatchWorkItem`/`Task.sleep` uses; each is a cancellable timer to keep correct. 26 periodic `TimelineView`/timers drive widgets. | `FDController.swift`, `FDStacks.swift`, widgets | S3 | Audit that each is cancelled on stop; prefer notifications. | open |
| A5 | Warnings in this module: 8 (unused results, an NSAppleScript captured in a `@Sendable` closure, main-actor properties used from `Sendable` closures, a redundant `??`). Project-wide 184. | `FDApps.swift:228`, `FDBuiltInWidgets.swift:364-366`, `FDController.swift:743,1073`, `FDDockView.swift:651`, `FDScripting.swift:41`, `FDStacks.swift:134` | S2 | Zero warnings in `FluenceDock`. | fixed |
| A6 | Event monitors, observers, the CGEvent tap and the display link are all torn down in `stop()` (checked by reading: `FDController.swift:255`, `invalidate()` on the link). No leaks found by reading; not yet confirmed with Instruments Leaks. | `FDController.swift` | S3 | Verify with Leaks. | open |
| A7 | Dead code from the old preview resize and the removed fan-out remains referenced in comments only; `FDDockModel` cache key builds an array of doubles per call. | `FDDockView.swift` | S3 | Use a struct key. | open |

## 5. Performance

| # | Finding | Where | Sev | Plan | Status |
|---|---|---|---|---|---|
| F1 | Preview show runs `FDWindowService.windows(for:)` (a chain of Accessibility calls) and `memoryMB` synchronously on the main thread at the moment of hover, which is the hitch before a preview appears. | `FDPreviews.swift` `show` | S1 | Do the reads off the main actor; show the panel from a cached list immediately. | open |
| F2 | The whole dock SwiftUI tree re-evaluates on every pointer frame (every tile, badges, indicator, tooltip). | `FDDockView.swift` | S2 | Measured: ~3% CPU on a sweep; acceptable, but reduce per-frame work with equatable tile views. | open |
| F3 | Weather sky is a `TimelineView(.animation)` at 4 fps whenever the tile is on screen. | `FDWeatherUI.swift:71` | S3 | Pause when the dock is idle. | open |
| F4 | No Instruments pass has been done. | all | S2 | Time Profiler and Animation Hitches on the Release build once the above lands. | open |

## 6. Behaviour bugs

| # | Finding | Where | Sev | Plan | Status |
|---|---|---|---|---|---|
| B1 | "Clear" glass style was identical to "Liquid" (see G2). | | S1 | fixed with G2 | fixed |
| B2 | Preview CPU line was declared but never shown; header now reads "CPU n%  RAM n MB". | `FDPreviews.swift` | S3 | done | fixed |
| B3 | Window buttons default to "on hover" while DockDoor shows them always. | `FDModels.swift` | S3 | default `.always` | fixed |
| B4 | The Handoff tile, per-app volume, moving a window to this Space and hiding the native Dock in Mission Control are not possible with public API. | | n/a | documented | n/a |
| B5 | Separate dock per display is not built; the single controller owns one panel. | `FDController.swift` | S2 | Needs A1/A2 first. | open |

## 7. Accessibility

| # | Finding | Where | Sev | Plan | Status |
|---|---|---|---|---|---|
| X1 | Dock tiles, preview cards and glass buttons have no VoiceOver labels or roles. | `FDDockView.swift`, `FDPreviews.swift` | S2 | `accessibilityLabel`, `accessibilityAddTraits(.isButton)`, action names. | open |
| X2 | No keyboard navigation inside the preview panel. | `FDPreviews.swift` | S3 | Arrow/Return in switcher mode already; add for hover panel. | open |

## Progress log

### 2026-11-25 (Glass and Motion)
- Glass G1, G2, G3 fixed and installed. A/B experiment on a high-contrast striped background (`~/Developer/fluence-screenshots/audit/glass-ab-*.png`): SwiftUI `glassEffect` and `NSGlassEffectView` render identically in this environment, regular and clear variants, key or non-key panel. So the AppKit view gives no visible gain and G7 is closed as "no change needed"; what remains is the system's own rendering. Reduce Transparency and Increase Contrast are both off on this Mac.
- Motion M1 fixed: `FDMotion.swift` holds every animation and fade; the 17 ad hoc call sites now use it. Reduce Motion (system) disables them.
- M2, M3, M4 fixed: one panel and one hosting view kept for the session; fade-in 0.14 s and fade-out 0.10 s everywhere; moving between icons keeps the panel up with no fade; thumbnails arriving no longer resize the panel.
- F1 fixed: Accessibility window reads run off the main thread (`FDWindowService.windowsOffMain`).
- Measured in the test copy (Release): preview appears 250 to 300 ms after the pointer reaches an icon (about 120 ms hover delay plus the read and first render, measured through a polling tool that adds about 100 ms), and is gone about 570 ms after the pointer leaves (0.30 s grace plus 0.10 s fade). Five runs: open 253 to 296 ms, close 563 to 581 ms. Repeatable.
- Bug found while measuring: the first fade-out left an invisible, fully transparent panel on screen because the animation completion handler never ran for a non-key panel. Fixed by removing the panel on a timer.
- A5 fixed: zero compiler warnings in `FluenceDock` (was 8).

### 2026-11-25 (Accessibility and Proportions)
- X1 fixed: every dock tile now has a VoiceOver label (name, "Running", button trait); separators and spacers are hidden from VoiceOver; the home button reads "Dock profile, <name>"; preview cards read the window title, "Minimized", and offer "Bring to front" plus each enabled window action as VoiceOver actions; glass buttons are labelled; the dock and preview panels have accessibility labels. Not exercised with VoiceOver running (needs a human); verified only that the code builds with no warnings.
- P1, P2 fixed for the preview family: `FDMetrics.swift` holds panel radius 22, padding 12, card radius 10 (concentric: 22 - 12), thumbnail radius 6 (10 - 4), the dock bar radius rule, and tooltip padding. Control Center and shelf metrics are still literals (open).

### 2026-11-25 (late) status of every open item
- A3 partly fixed: profile icon and background are decoded once per file change (`cachedImage`). The synchronous window-count and Accessibility reads in `rebuildTiles` are still on the main thread (open).
- Verified on the installed build in the test copy: shelf scroll open/close 3 of 3. Not re-verified on this final build: drag reorder (after the accessibility modifiers were added) and the preview timing, because the test Mac's display kept switching between 3440x1440 and 1920x1080 mid-session, which broke my fixed coordinates and screen captures. The previous build passed drag reorder (36 synthetic drags) and the preview timing runs.
- Still open, in order of value: M5 one hover-intent controller across previews, widget panels and Control Center; A3 remainder; A1/A2 splitting `FDController` and replacing singletons; G5 `GlassEffectContainer` and `glassEffectID` for the shelf; G6 Reduce Transparency fallback; F2 equatable tile views; F3 pause the weather animation when idle; F4 Instruments (Time Profiler, Animation Hitches, Leaks); X2 keyboard navigation in the hover preview; P1 Control Center and shelf metrics.

### 2026-11-25 (items 1 and 2 from the follow-up order)
- M5 fixed: `FDHoverIntent.swift` is the one hover policy for window previews and widget popups: open after the hover delay, switch instantly once any hover panel is open, close after the grace period, cancel if the pointer returns. Widget popups now fade in and out with the same timing as previews (they used to appear and vanish instantly) and swap with no fade when moving between widgets.
- A3 fixed: the dock rebuild no longer does window counts or Accessibility reads on the main thread. `refreshExtras` gathers them on a background task (at most once a second) and the dock is rebuilt only when the result changed. This also fixes a latent bug: ungrouped-window tiles were wiped from the window table by an early reset.
- Re-verified on this build with `/tmp/fdd-tools/verify.sh`, which takes every coordinate from the dock panel's real frame: shelf scroll 3 of 3; preview open 254 to 306 ms and close 548 to 568 ms; drags 12 attempted, 7 started a real icon drag, 14 reorder steps, shelf never opened.

### 2026-11-25 (preview regression reported by Michael with two screenshots)
Causes, all introduced or exposed by the audit's one-reused-panel change plus older layout choices:
1. The panel size came from the reused hosting view's `fittingSize`, which still described the previous app's layout. Result: too short and cropped for Activity Monitor, too tall for Terminal. Fixed: the size now comes from a fresh probe view for the current content (`measuredSize`), and the card list height is exact (sum of real card heights), not a maximum, so there is never empty space under the cards.
2. Buttons and title were overlaid on the thumbnail. Fixed: a card is now header row (buttons, title) above the picture and an optional row below, per the position settings; the picture never has anything on it. Hidden-until-hover items keep their space so nothing jumps.
3. Wrong thumbnail scale (picture tiny in a corner of a dark box): the capture requested a canvas larger than the window's native pixels, so ScreenCaptureKit drew the picture unscaled in a corner. Fixed: capture size is derived from `contentRect` and `pointPixelScale` (never above native), `scalesToFit` is on, and the image is sized in points.
4. The dock's name tooltip showed under the preview. Fixed: hidden whenever a hover panel (preview or widget) is open.
5. When the panel is already open and you move to another app, it now glides to the new size and place (0.18 s) instead of jumping.
- Test hook `--fdd-preview-demo N` (test copies only) shows the real panel with made-up windows: 0 one window, 1 normal plus very wide plus very tall, 2 four windows with a minimized one, 3 seven windows with long titles. Screenshots: `audit/preview-demo-kind0..3.png`. Not tested with real captured thumbnails because the test copy has no Accessibility or Screen Recording; the capture-scale fix is by reading the ScreenCaptureKit behaviour and needs Michael's confirmation on a real window.

### 2026-11-25 (controller split, A1)
- `FDController.swift` went from 1,265 lines to 579, with the moved methods in four extension files by concern: `+Shelf` (reorder drags, shelf, scroll gesture, 140 lines), `+Tiles` (tile building and the off-main window reads, 163), `+Interaction` (hover panels, clicks, icon gestures, actions, 245), `+Pointer` (event monitors and pointer tracking, 190). Behaviour unchanged: members that were `private` are now internal so the extensions can reach them. Backup before the split: `~/Developer/fluence-backups/fluence-launcher-pre-split-20261125.tgz`.
- Re-verified after the split: shelf scroll 3 of 3; preview open 254 to 321 ms and close 568 to 584 ms; drags 12 attempted, 7 real drags, 14 reorder steps, shelf never opened; preview demo panel renders correctly; zero warnings in `FluenceDock`.
- A2 (singletons) is NOT done and I am not going to claim it. The dock's 33 singletons include genuinely global services (`FDStore`, `FDApps`, `FDWindowService`, `FDKeys`, `FDOverlap`) and per-feature controllers (`FDPreviews`, `FDWidgets`, `FDControlCenter`, `FDTray`); views reach `FDController.shared` directly in many places. Replacing them with injected instances means touching nearly every view and every call site, and I judged the risk to the dock higher than the gain. The accurate status is: controller size and cohesion improved, singleton count unchanged.

### 2026-11-25 (A2, singletons, on Michael's yes)
- Backup first: `~/Developer/fluence-backups/fluence-launcher-pre-singletons-20261125.tgz`. Done in two batches, each built and re-tested.
- Twelve per-feature controllers are no longer global singletons: toast, folder popup, status item, Control Center, card menu, profile menu target, minimize, stack state, settings window, widget popups, shelf/tray and previews. One composition root, `FDFeatures`, creates each on first use and owns it; the dock controller holds it.
- `static let shared` in `FluenceDock` is now 11 (was 23): the dock controller itself, settings store, app list, key tap, window-overlap watcher (process-wide services), widget catalog, system stats, weather, clipboard, habits and to-dos (shared data models), plus the two timer models as named statics.
- What this is not: the features are still reached through `FDController.shared.features`, so the controller remains the one global entry point. Passing instances through initialisers or the SwiftUI environment everywhere, and removing the controller singleton, is not done; the data models were deliberately left shared because the widget catalog is static.
- Re-verified after both batches: shelf scroll 3 of 3; preview open 244 to 313 ms and close 560 to 575 ms; drags 7 real of 12 tries, 14 reorder steps, shelf never opened; preview demo panel correct; settings window opens; widget popup opens; zero warnings in `FluenceDock`.

### 2026-11-25 (rest of the queue, final)
- G5/G6: the bar is one glass shape inside a `GlassEffectContainer` with `glassEffectID("dockBar")`; the shelf is drawn inside that one shape and has no glass of its own, so there is nothing separate for it to merge with. Reduce Transparency (system) switches the bar and all panels to a solid surface; not exercised with the setting on, to leave Michael's system settings alone.
- X2: in a hover preview, arrows move the selection, Return raises it, Escape closes, only while the pointer is over the panel (so typing elsewhere is never taken). Runs on the existing key tap, so it needs Accessibility; not exercised in the test copy.
- P1: shelf height and insets and Control Center column widths and button height are `FDMetrics` tokens.
- F4: signposts (`rebuildTiles`, `previewShow` intervals; `previewHide`, `hover` events) under subsystem `com.mcwiseman.FluenceLauncher`, category `dock`.
- F4 measured with `xctrace` Time Profiler (40 s with three magnification sweeps and preview open/close): hang risks 0; main thread about 4% busy. Profiling showed `FDTile ==` at 253 ms of 1662 ms main-thread time; after caching native strings and comparing the running app by identity it no longer appears in the top frames (main 1472 ms).
- Animation Hitches: NOT a pass or fail. Attaching failed to export; a whole-system recording exported, but every hitches table, including frame lifetimes, was empty, so it captured no frame data on this Mac. Do not read it as "zero hitches".
- Final build verification, on a smaller display than earlier runs (dock at 236,912): shelf scroll 3 of 3; preview open 276 to 317 ms, close 556 to 565 ms; drags 7 real of 12, 14 reorder steps, shelf never opened; preview demo panel clamps inside the screen; zero warnings in `FluenceDock`.
