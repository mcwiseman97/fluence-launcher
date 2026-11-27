# Widget audit

Status key: ✅ checked on screen · 🔧 redesigned, not yet reviewed with Michael · ⚠️ not audited yet (known or likely issues) · — not applicable.
"Faces" are the dock tile at Small, Medium and Large. "Panel" is the popup a click or hover opens.

## One visual system (proposed, awaiting sign-off before mass conversion)

Two modes only, chosen per widget (default shown below):

- **Glass:** a Liquid Glass tile, content inset by the same padding on every widget.
- **Art:** a full corner-to-corner background that fills and is clipped to the tile's rounded rectangle. One shared art language: a two-stop gradient in the widget's accent family, white text in the rounded system face, SF Symbols in hierarchical rendering, one accent colour per widget.

Shared rules, enforced in one container (`FDStackTile`):

- One corner radius (`size × 0.24`), one inner padding, one clipping shape.
- Text always scales down (`minimumScaleFactor`) rather than being cut off.
- Content is laid out from the tile's real size, never a fixed frame.
- Medium and Large add content; they do not enlarge the Small face.

## Fluence Dock widgets

| Widget | Small | Medium | Large | Panel | Notes |
|---|---|---|---|---|---|
| Weather | ✅ | ✅ | ✅ | ✅ | Time-of-day sky; checked at night only |
| LED Clock | ✅ | ✅ | ✅ | 🔧 | Digits now sized from the tile |
| Month Calendar | ✅ | ✅ | 🔧 | ✅ | Week strip at Medium and Large |
| Clock (digital) | ✅ | ✅ | 🔧 | 🔧 | Date at Medium, seconds at Large |
| Sun Cycle | ✅ | ⚠️ | ⚠️ | 🔧 | Needs a city set in Weather |
| Analog Clock | ⚠️ | ⚠️ | ⚠️ | 🔧 | Small only; no Medium or Large design |
| Flip Clock | ⚠️ | ⚠️ | ⚠️ | 🔧 | Same |
| World Clock | ⚠️ | ⚠️ | ⚠️ | 🔧 | Same |
| Ring Clock | ⚠️ | ⚠️ | ⚠️ | 🔧 | Same |
| Pixel Clock | ⚠️ | ⚠️ | ⚠️ | 🔧 | Duplicates LED Clock; consider merging |
| Overlap Clock | ⚠️ | ⚠️ | ⚠️ | 🔧 | Small only |
| Day Progress | ⚠️ | ⚠️ | ⚠️ | 🔧 | Small only |
| CPU & Memory | 🔧 | 🔧 | 🔧 | ✅ | Bars use the tile width |
| Storage | ⚠️ | ⚠️ | ⚠️ | 🔧 | Small only |
| Pomodoro | 🔧 | 🔧 | 🔧 | ✅ | Live countdown; pins its stack while running |
| Timer | 🔧 | 🔧 | 🔧 | 🔧 | Same |
| To-Dos | 🔧 | 🔧 | 🔧 | ✅ | |
| Clipboard | 🔧 | 🔧 | 🔧 | ✅ | |
| Habit Tracker | ⚠️ | ⚠️ | ⚠️ | 🔧 | |
| Mic Mute | ⚠️ | ⚠️ | ⚠️ | 🔧 | |
| Screenshots | ⚠️ | ⚠️ | ⚠️ | 🔧 | |
| Thermal State | ⚠️ | ⚠️ | ⚠️ | 🔧 | |
| Emoji Search | ⚠️ | ⚠️ | ⚠️ | 🔧 | |
| Wallpaper | ⚠️ | ⚠️ | ⚠️ | 🔧 | |
| Calculator | ⚠️ | ⚠️ | ⚠️ | 🔧 | |
| Show Desktop | ⚠️ | ⚠️ | ⚠️ | 🔧 | |
| Color Picker | ⚠️ | ⚠️ | ⚠️ | 🔧 | |
| Quick Actions | ⚠️ | ⚠️ | ⚠️ | 🔧 | |

## Widgets Fluence already had (stay on their own faces until converted)

Now Playing, Notifications, Recents, Battery, Calendar (agenda), Network Doctor, Ports, Focus Ledger, Lofi, Quick Note, Ask AI, Scenes, Shelf, Canvas, Volume Matrix, Audio Matrix, Peripheral Matrix, and folder widgets. All ⚠️: they use the older tile faces, have Medium or Large only where they define an "inline" face, and have not been checked for cut-off text.

## Review order (one widget at a time with Michael)

1. LED Clock (the cut-off case)
2. Weather
3. Clock, Month Calendar, Sun Cycle
4. The remaining clocks (merge or redesign)
5. CPU & Memory, Storage
6. Pomodoro, Timer, To-Dos, Habits
7. Clipboard, Screenshots, Emoji, Color Picker, Calculator
8. Mic Mute, Show Desktop, Thermal, Wallpaper, Quick Actions
9. The existing widgets (Now Playing first)

For each: Small, Medium and Large rendered on screen and saved to `~/Developer/fluence-screenshots/widget-audit/<widget>-<size>.png`.

## Audit log

### Group 1: clocks, LED clock, weather (2026-11-25), Glass and Art at Small, Medium, Large
Screenshots: `~/Developer/fluence-screenshots/widget-audit/<widget>-<glass|art>.png` (S, M, L side by side) and `20261125-clocks-led-weather-contact.png`.

- LED Clock: minutes were not zero-padded (10:9). Fixed on every clock. ✅ at all sizes.
- Digital Clock: Small time clipped ("10:1"), Medium date clipped. Fixed (no AM/PM at Small, short date at Medium, scale-down text). ✅
- World Clock: Small time wrapped to two lines. Fixed (scale-down). ✅
- Pixel Clock: Small wrapped; Medium and Large now larger. ✅
- Weather: layouts fine; the test copy has no city so it shows dashes. Not re-verified with live data today (checked at night earlier).
- Month Calendar, Sun Cycle: not re-captured in this pass (they need data/permissions), still as in the table above.
- Still open: Analog, Flip, Ring, Overlap, Day Progress look the same at Medium and Large as at Small (centred, no extra content). Medium and Large need real designs.
- LED Clock and Weather draw their own backgrounds, so the Glass/Art choice does not change them.

### Group 2: system widgets (2026-11-25), Glass and Art at Small, Medium, Large
Screenshots: `20261125-system-contact.png` plus `cpu-memory-`, `storage-`, `thermal-` `<glass|art>.png`.

- CPU & Memory: Small wrapped ("CPU / 8 / RAM / 4"). Now two lines, "CPU 7" and "RAM 39", scaling down. Medium and Large keep the bars. ✅
- Storage: Medium and Large were identical to Small. Medium adds "N GB free" with a usage bar; Large adds "X of Y GB used". ✅
- Thermal: Medium and Large were identical to Small. Medium adds a "Thermal state" caption; Large says what the state means. ✅

### Group 3: focus widgets (2026-11-25), Glass and Art at Small, Medium, Large
Screenshots: `20261125-focus-contact.png`. Sample to-dos and habits seeded in the test copy only.

- Pomodoro, Timer: fixed earlier (live mm:ss, progress bar/ring, label). ✅
- To-Dos: Medium was cramped ("• R…"). Medium now shows the count over the next item at full width; Large lists three. ✅
- Habits: Medium and Large were identical to Small. Medium shows "0/3 today" over the next habit; Large lists three with check marks. ✅

### Group 4: utilities (2026-11-25), Glass and Art at Small, Medium, Large
Screenshots: `20261125-utilities-contact.png`.

- Clipboard, Screenshots, Emoji, Color Picker, Calculator, Show Desktop, Wallpaper, Quick Actions, Mic Mute: nothing clips at any size in either style. They are one-tap launcher tiles (icon plus a one-word caption), so Medium and Large show the same face centred rather than extra content. Clipboard shows the latest clip text once something is copied (not shown here, empty test copy). Mic Mute shows Live or Muted. ✅ with that note.

### Group 5: older widgets (2026-11-25), Glass, Small / Medium / Large
Screenshots: `20261125-older-contact.png`, `<widget>-glass.png`.

- Bug: at Medium the older widgets drew their wide face squeezed into a narrow cell and cut text ("Ne…", "6 p…", "Re…"). Fixed in the shared tile container: a wide face is scaled down to fit when that stays readable (Large), otherwise the widget's standard tile is shown centred (Medium). Nothing is cut off now. ✅
- Checked: Now Playing, Battery, Notifications, Recents, Network Doctor, Ports, Focus Ledger, Lofi, Ask AI, Scenes, Shelf, Volume Matrix, Audio Matrix, Peripheral Matrix.
- Not captured: Calendar (would trigger a Calendar permission prompt for the test copy) and QuickNote (shares data with the real app). Both use the same container now, so they get the same fit.
- Medium for these shows the Small-style tile, not extra content. Real Medium faces are part of the polish list.

### Group 6: Medium and Large for the clocks, Month Calendar, Sun Cycle (2026-11-25)
Screenshots: `20261125-clocks2-contact.png`.

- Analog, Ring: Medium adds time and short date beside the face; Large adds seconds and the full date. ✅
- Flip, Overlap: Medium is the face alone (the date would be too small to read); Large adds the full date. ✅
- Day Progress: Medium adds "gone / of today"; Large adds time left and the percentage in words. ✅
- Month Calendar: Medium showed "…" for the first day. Medium now shows four days with scale-down numbers; Large shows the week. ✅
- Sun Cycle: arc fits at all sizes; the test copy has no city set, so no times shown. Not seen with data.
