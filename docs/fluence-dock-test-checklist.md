# Fluence Dock: test checklist

Installed build: /Applications/Fluence Launcher.app (quit and reopen first). Turn the dock on in Fluence Settings > Fluence Dock, then "Open Dock Settings…".
Grant Accessibility (and Screen Recording for thumbnails) when asked; most window features need them. After granting, quit and reopen Fluence.

Verified on screen by me (isolated test copy): dock rendering, magnification, tooltips, left/right edges, click/right-click, settings pages, Control Center, a Now Playing stack.
Everything else below is built but untested on screen (it needs permissions the test copy doesn't have).

## 0. Permissions (once)
Fluence is signed with your Apple Development certificate, and its code requirement is stable across reinstalls, so grants survive updates. Window previews, the switcher, gestures, Minimize Into Dock, badges and Avoid Dock Overlap need **System Settings > Privacy & Security > Accessibility > Fluence Launcher** switched on, and previews' live thumbnails need **Screen Recording > Fluence Launcher**. If a preview says "needs Accessibility", the grant simply was never given to this app (or is switched off): add it there, then quit and reopen Fluence.

## 1. Dock basics
- [ ] Turn dock on: macOS Dock hides, Fluence Dock appears with your cloned apps, running apps, Trash.
- [ ] Turn it off (and quit Fluence): macOS Dock comes back.
- [ ] Hover icons: Normal / Wavy / Bounce magnification, tooltip names.
- [ ] Click app: launches/activates; folder opens in Finder; bounce while launching.
- [ ] Drag pinned icons to reorder. Right-click menu: Show All Windows, Hide, Keep/Remove, Show in Finder, Quit, Force Quit.
- [ ] Middle-click does the chosen action (Quit by default).
- [ ] Drop a file on an app (opens with it), on a folder (moves into it), on Trash (trashes it).
- [ ] Appearance: every row changes the dock live (style, size, indicator, spacing, corners, border, background, glass opacity, colour scheme).
- [ ] Placement: bottom/left/right, margin, Auto-Hide (reveal at screen edge), Hide Native Dock, Launch on Login.

## 2. Control Center (home button)
- [ ] Opens above the button; type to search any app, Return launches the first hit.
- [ ] Pinned grid, profiles switch, volume slider + mute, lock, restart/shut down (asks first), quick actions, running list with window counts.
- [ ] Control Center settings page: section toggles and column widths apply.

## 3. Window previews (Accessibility + Screen Recording)
- [ ] Hover a running app: panel with window cards, titles, controls on hover (close/minimize/fullscreen/hide).
- [ ] Click a card raises that window. Minimized windows are marked/dimmed.
- [ ] Settings > Window Previews / Shared Style: windows shown filters, rows, title/controls position, width, selection opacity, quality, live previews, excluded apps.
- [ ] Interactions: Open Panels With Long Press / Option-Click; Hover Delay; Click Active App (Cycle Windows, Hide, Minimize All).

## 4. Switcher, Glance, shortcuts (Accessibility)
- [ ] Hold Option, press Tab: switcher appears after the timing delay; Tab / Shift-Tab / arrows move; release activates. Quick tap jumps to last window.
- [ ] Type while open to search. Esc cancels. Make sure the keyboard is never stuck after cancelling.
- [ ] Option + ` cycles the front app's windows; Option + W opens the navigator (Q close, M minimize, F full screen).
- [ ] Option + P next profile, Option + C Control Center, Option + H hide/show dock, Option + D hide front app, Letter Navigation.
- [ ] Glance (turn on, set Command not as switcher key): hold Command-Tab, previews appear above; A cycles windows.
- [ ] Initializer Key / side options work (try Command or Control).

## 5. Gestures
- [ ] Pinch in / out and two-finger swipe toward the dock on a running app icon do the chosen action. Direction of the swipe may need flipping; tell me.

## 6. Minimize Into Dock (experimental, off by default)
- [ ] Turn on under Interactions. Yellow button, Command-M and a preview's minimize button fly the window into its icon.
- [ ] Restoring from a preview flies it back. Check the native minimize animation doesn't double up (known risk).
- [ ] Quit After Last Window Closes quits an app after its last window closes.

## 7. Widget stacks (Stacks / Marketplace / Installed)
- [ ] Create a stack, add widgets, set Small/Medium, appears in the dock before Trash.
- [ ] Click opens the widget's popup; scroll pages through widgets; Auto-Return Delay; Card/Dot style.
- [ ] Marketplace lists the built-in + local widgets and adds them to a stack.

- [ ] New built-in widgets (Stacks > Add Widget): Clock, Analog Clock, Flip Clock, World Clock, Day Progress, CPU & Memory, Storage, Pomodoro, Timer, Calculator, Show Desktop, Color Picker. Each tile shows live values; clicking opens its popup; Pomodoro/Timer start, pause, reset and beep at zero.

## 8. File Tray
- [ ] Drop a file on empty dock space: tray opens with the file. Scroll over the dock opens it too.
- [ ] Click action, Quick Look thumbnails, drag a file out, right-click menu, Move to Trash (confirm), Keep Files After Restart.
- [ ] AirDrop zone sends a dropped file. Pinned folders (up to 3) list recent files and accept drops. Open Apps page.

## 9. Profiles
- [ ] Apps & Profiles: Enhanced Running Indicators (dots per window, max 3), Single Window Dot, Count Only Current Space Windows.
- [ ] Notification Badges (Accessibility): a red badge appears on apps that have one in the macOS Dock; Badge Refresh Interval.
- [ ] Custom Profile Icon and Background Image (choose, remove, shows in the dock).
- [ ] Add / rename / duplicate / delete profiles; edit pinned items (add app/folder/file/link/separator/spacer, reorder, remove).
- [ ] AppSense: link an app to a profile, focus it, the dock switches.

## 10. Batch 3 additions (test these too)
- [ ] Appearance: Panel Color Scheme, Accent Color, Reflective Shelf, Right-Click Menus = Cards (right-click an icon: glass card menu), Keep Icons at Ideal Size (add many apps: icons shrink unless on), Live App Icons (Calendar shows the date), Folder View Style + Open Folders With = Fan-out Panel (list/grid/accordion), Liquid Crest glow.
- [ ] Right-click app > Menu Commands lists the app's own menu bar items and runs them (needs Accessibility). "Never Show Previews" entry.
- [ ] Apps & Profiles: Stack Open Apps (one tile that lists running apps), Include Window-less Apps, Current Space Only, Separator, Minimized Windows From Menu Bar Apps (+ include docked apps), Expand Folders. Downloads folder shows a spinner while a download is in progress.
- [ ] Placement: Dock Display (pick another monitor), Menu Bar Icon, Avoid Dock Overlap (a window under the dock is trimmed when it comes forward; Never Resize list), Native Dock Position (when the native Dock is not hidden).
- [ ] Trash: Click Opens Trash Menu, custom Empty/Full icons.
- [ ] Interactions: Instant Hover, Panel Hide Delay, Panel Animation, Hover Haptics, Apps That Never Bounce, Scroll Sensitivity. Shortcuts: Direct Profile Shortcuts (initializer + 1..9).
- [ ] Preview card actions: new window, maximize, left/right/top/bottom halves, four quarters, center (enable under Window Previews > Enabled Actions).
- [ ] Control Center page: Pinned sort order + own pinned list, Quick Actions slot editor (Open Settings, Restart, Quit, File Tray, Launch Item, Run Shortcut), Quick Actions widget.

## 11. Batch 4 additions
- [ ] Widgets: Weather (type a city; only the name goes to open-meteo.com), Clipboard history (skips password-manager copies), Mic Mute, Screenshots, Habit Tracker, Ring Clock, Pixel Clock, Quick Actions.
- [ ] About page: Export Setup… and Import Setup… (dock settings, profiles, stacks as JSON).

## 12. Batch 5 additions
- [ ] App groups: Apps & Profiles > Edit > App Group (choose apps, name it). Click the group tile for a menu of its apps; "Show Open Group Apps First".
- [ ] Ungrouped Windows (+ Show Window Titles): apps with several windows get one tile per window (Accessibility); click raises that window.
- [ ] Isolated Apps: listed apps never have windows read (no previews, counts or window tiles).
- [ ] Widgets: To-Dos, Thermal State (macOS reports a pressure level, not degrees), Emoji Search (click copies), Wallpaper (pick a folder, Next Wallpaper), Overlap Clock.

## 13. Batch 6: fixes and visuals (please test)
- [ ] Dock stability: hover near the dock, click the menu bar clock, move away and back. The bar must stay on the bottom edge and never jump. Magnification only follows the pointer over the bar or the raised icon.
- [ ] Panels (Control Center, previews, tray, folder panel, widget panels, card menus): smooth rounded edges, no black outline.
- [ ] Settings window: resize it; cards fill the width. Appearance shows picture tiles (Dock Style, Color Scheme, Indicator, Folder View, Magnification, Spacing, Corners, Border, Background, Widget Style) with the chosen one outlined in blue. Glass Tint / Glass Rim sliders.
- [ ] Control Center: opens 6pt above the dock's left end, about 435 wide, 4-column pinned grid, Running list with blue first row and a pager past 13 apps.
- [ ] Shelf (bottom dock only): scroll up over the dock (or drag a file onto it) and the dock grows a second row (tabs: File Tray / Open Apps / Widgets, AirDrop, pinned folders). Scroll down or leaving collapses it. Left/right docks still use a popup shelf.
- [ ] Widgets: click opens the panel; scrolling a stack pages through widgets and does not open the shelf.
- [ ] Dividers are vertically centred on the icon row. Trash: full/empty state follows the real Trash; if macOS blocks reading it, Settings > Trash > Trash Access offers Ask Finder Instead / Full Disk Access.
- [ ] AppleScript: `tell application "Fluence Launcher" to list dock profiles`, `switch dock profile "Name"`, `next dock profile`, `hide active window`, `list dock windows`, `show window switcher`, `toggle dock hidden`, `open control center`.

## 14. Batch 7: drag, scroll, widget looks (please test)
- [ ] Reorder by dragging a pinned icon: no shelf, no stutter, the dock never disappears, the icon lands where you release it. Drag a file in from Finder: the shelf opens.
- [ ] Scroll up/down (trackpad or mouse wheel) over icons, dividers or empty bar opens/closes the shelf; scrolling over a widget pages the stack.
- [ ] Magnification wave is smooth (no jitter) while moving the pointer along the dock, in every Magnification mode.
- [ ] Avoid Dock Overlap keeps windows only above the single app row (not the shelf height).
- [ ] Stacks pin to Pomodoro, Timer, Stopwatch (QuickNote) and Now Playing while they run or play.
- [ ] Pomodoro/Timer tile shows live mm:ss at Small, Medium and Large and ticks every second.
- [ ] Settings > Stacks: Default Widget Look (Glass or Art) and a Glass/Art picker per widget in a stack.
- [ ] Every widget at Small, Medium and Large in both looks: nothing cut off (see docs/widget-audit.md).

- [ ] Window Previews, Window Switcher and Glance settings pages each start with a live sample of the panel (sample windows) that follows your settings: preview width, selection colour, titles and so on.

- [ ] Preview panel: Shared Style > Clear Glass (on by default) makes the previews, switcher and Glance panels sheer, like DockDoor; the header reads "App  CPU n%  RAM n MB"; window buttons (glass circles) show on every card by default.
- [ ] Re-test after this build: drag reorder, shelf scroll up/down (trackpad and wheel), Pomodoro tile ticking, Avoid Dock Overlap. I could not re-run my on-screen checks on the last build because the Mac's display setup changed to 1920x1080 mid-session.

- [ ] Widgets open only by clicking (no hover). Click the same widget again, click anywhere outside the dock and panel, or press Escape to close; clicking another widget switches. Hover previews of app windows are unchanged.
- [ ] Times are 12-hour with AM/PM (small tiles and the LED clock omit AM/PM). Appearance > Use 24-Hour Time switches every clock, the weather strip and sunrise/sunset.

## Known not built / not possible
- Handoff tile: macOS has no public API to read nearby-device Handoff activities.
- Per-app volume: needs an audio driver; not possible from a normal app.
- Hide native Dock in Mission Control: the native Dock is controlled by macOS there; Fluence Dock already steps out of Mission Control (it is a transient panel).
- Bring window to this Space: needs private SkyLight space-move calls that macOS blocks (see the corner-stash notes).
- Per-display profiles/edges: the dock shows on one chosen display (Placement > Dock Display); a separate dock per display is not built.
- Temperature in degrees (needs SMC access): the Thermal State widget shows macOS's pressure level instead. Reminders: To-Dos is a local list (no Reminders app access).
- DockDoor's marketplace backend (out of scope by design).
