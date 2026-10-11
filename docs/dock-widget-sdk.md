# Dock widget SDK

Dock widgets are small native Swift plugins that appear as tiles beside the macOS Dock and open a larger view above it.
This SDK is a recreation of the Dock widget SDK your existing widgets were written against, with more added to it.

- **Compatible.** The module is still `VehlaDockWidgetSDK`, with the same types and the same `extension.json`, so a widget
  written for Vehla builds unchanged against it and loads into Fluence Launcher.
- **Better.** API version 3 adds settings the app draws for you, tile badges, right-click actions, scheduling that pauses
  while hidden, popup control, logging and enforced capabilities. All of it is optional and additive.

## Layout

```
sdk/swift/                 the SDK package (module VehlaDockWidgetSDK)
extensions/<name>/         a widget: Package.swift, extension.json, Sources/
Scripts/fluence-widget     build / sign / install
```

A widget's `Package.swift` points at `../../sdk/swift`, exactly as in the Vehla layout.

## Quick start

```bash
# Build the example Clock widget, install it, then approve it in the app.
Scripts/fluence-widget build extensions/clock-widget
Scripts/fluence-widget install extensions/clock-widget
```

Open **Settings → Dock Bar → Widget Packages** and choose **Approve and Load**. The widget appears in the bar and its
settings appear under it. Copy `extensions/clock-widget` to start your own.

## extension.json

```json
{
  "apiVersion": 3,
  "id": "com.example.clock",
  "name": "Clock",
  "version": "1.0.0",
  "author": "You",
  "runtime": "dockWidget",
  "entrypoint": "bin/ClockWidget.bundle",
  "principalClass": "ClockWidgetPlugin",
  "capabilities": ["persistentStorage", "clipboardWrite", "notifications"],
  "secrets": ["apiKey"],
  "dockWidgets": [{
    "id": "clock", "title": "Clock", "systemImage": "clock",
    "preferredPopupWidth": 320, "preferredPopupHeight": 220,
    "supportedSurfaces": ["compact", "inline", "popup"]
  }]
}
```

`principalClass` is read by `fluence-widget` when it writes the bundle's Info.plist (Vehla's own build script hard-codes it).

### Capabilities

A capability is a permission, granted by being listed. **A bridge the manifest does not list is not handed to the
widget**; the matching call does nothing and logs why.

| Capability | What it allows |
|---|---|
| `persistentStorage` | `context.dataDirectory` exists and may be written to. |
| `clipboardWrite` | `context.copyText(_:)`. |
| `openURL` | `context.open(_:)` for http and https addresses. |
| `notifications` | `context.notify(title:body:)`. |
| `appActions` | `context.app`: file a note in the launcher's Notes, start a timer, ask AI. |
| `localAI` | `context.localAI`: text completion with the model chosen in Settings → Ask AI. |
| `secrets` (a list) | Keychain-backed values by name through `context.secret(named:)`. |

## The plugin

```swift
import VehlaDockWidgetSDK   // also provides the Fluence* names below

@objc(ClockWidgetPlugin)
public final class ClockWidgetPlugin: NSObject, FluenceDockWidgetPlugin {
    public let apiVersion = FluenceDockWidgetAPIVersion
    public let widgets = [FluenceDockWidgetDescriptor(id: "clock", title: "Clock", systemImage: "clock",
                                                      supportedSurfaces: [.compact, .inline, .popup])]

    @MainActor
    public func makeViewController(widgetID: String, surface: FluenceDockWidgetSurface,
                                   context: FluenceDockWidgetContext) throws -> NSViewController {
        FluenceHostingController(ClockView(surface: surface))
    }
}
```

`FluenceDockWidget*` names are aliases of the `VehlaDockWidget*` types; use whichever you like.

### Surfaces

- **compact**: the tile, about 40 points square.
- **inline**: a wider tile (240 points by default; set `preferredInlineWidth`). The tile shows this surface only while the
  widget's own popup is open, so it can show live values beside the popup, and shrinks back when the popup closes.
- **popup**: the view that opens above the bar. Its size is `preferredPopupWidth/Height`, limited to the screen.

The app calls `makeViewController` once per surface, so keep your state in one model shared between them.

### Lifecycle

Optional methods on the plugin: `widget(_:didEnter:)` (hidden, compact, inline or popup),
`widget(_:themeDidChange:)`, `widgetWillClose(_:)`. They are notifications: return immediately and keep work in
cancellable tasks.

## New in API 3

### Settings

Declare them on the descriptor; the app draws the controls under the widget in Settings → Dock Bar and stores the values.

```swift
settings: [
    .toggle(key: "showSeconds", title: "Show seconds", defaultValue: false),
    .choice(key: "style", title: "Digits", choices: [("rounded", "Rounded"), ("mono", "Monospaced")], defaultID: "rounded"),
    .number(key: "size", title: "Size", range: 10...40, defaultValue: 14),
    .text(key: "city", title: "City"),
]
// read:  context.settings.bool("showSeconds"), .string("style"), .double("size")
// react: func widget(_ id: String, settingDidChange key: String)
```

### Badge

`context.setBadge("3", tint: .systemRed)` shows a small badge on the tile. `context.setBadge(nil)` clears it.

### Menu actions

```swift
menuActions: [FluenceDockWidgetMenuAction(id: "copy", title: "Copy Time", systemImage: "doc.on.doc")]
// func widget(_ id: String, performAction actionID: String)
```

They appear on the tile's right-click menu.

### Scheduling

```swift
let task = context.schedule(every: 1) { refresh() }   // runs while the widget is on screen, pauses while hidden
task.cancel()
```

Pass `runWhileHidden: true` for work that must continue (a download, an audio route). Tasks stop when the widget closes.

### Popup, logging

`context.showPopup()` / `closePopup()` open or close the widget's own popup. `context.log("…", level: .warning)` writes
to the system log as `[dock widget <id>]`.

### The kit

`FluenceTileFace`, `FluenceSection`, `FluenceSparkline`, `FluenceGauge` are small SwiftUI views that match the built-in
widgets, and `FluenceHostingController(_:)` hosts SwiftUI in a view controller with the glass visible behind it.

## Building and signing

`Scripts/fluence-widget build <folder>`:

1. `swift build` for arm64, release.
2. Copies the library into a bundle and points it at the SDK framework the app embeds
   (`@rpath/VehlaDockWidgetSDK.framework/Versions/A/VehlaDockWidgetSDK`).
3. **Signs with your Apple Development certificate.** The app's hardened runtime only loads code signed by its own team
   (or by Apple). An ad-hoc signed bundle, which is what Vehla's build script produces, is refused by macOS with a
   library-validation error. Set `FLUENCE_SIGN_IDENTITY` to choose a different identity.

If you build with your own script, sign with the same certificate you sign Fluence Launcher with.

## Trust

A widget runs **inside the app**, with the app's permissions, and is not sandboxed. So:

- A package only loads after you press **Approve and Load**. The approval is tied to a SHA-256 of the bundle's
  executable, so a rebuilt widget asks again.
- Capabilities limit what the SDK hands over, but they are not a sandbox: a malicious bundle can call system APIs
  directly. Only approve widgets you wrote or have read.
- A loaded bundle cannot be unloaded until the app restarts. Removing a package hides its widgets at once.

## What is real and what is not

Tested: an unmodified Vehla Volume Matrix project built against this SDK and loaded; the Clock example with settings,
badge, scheduling and actions; the SDK's own tests. Not built: the clipboard-history bridge (`context.clipboard` is nil),
`publish`/`currentContext` shared context between widgets, and a hosted catalog for widgets.
