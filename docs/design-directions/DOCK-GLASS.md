# Dock Glass theme

Derived from the popups that open from the Dock (widgets and folders): `FrostedSurface` in `Dock/DockGlass.swift` — the system's dark popover material, white type, a bright top-lit rim, a soft drop shadow.

| Token | Value |
|---|---|
| Material | Dark frosted `NSVisualEffectView` (`.popover`), forced dark appearance, translucent |
| Ink / secondary / tertiary | white 95% / 62% / 38% |
| Raised fill | white 12%; controls white 10% with a 0.75pt rim (white 34% → 8%) |
| Selection | white 17% → 10% sheet with a lit rim |
| Radii | panel 26, card 22, row 12, chip 6, controls pills |
| Shadow | 22 radius, y 8, 45% black |
| Type | SF Pro; row title 14 medium, subtitle 12; section labels 10.5 semibold uppercase |
| Accent | the system accent |
| Scheme | always dark, whatever the system or Paper's Light/Dark setting |

Settings uses the standard glass layout in the dark scheme, with the themed sidebar. The Dock bar, Fluence Dock popups and Notch already use this material, so they are unchanged under every theme.

## Notch

With Dock Glass selected the open notch is a vertical gradient: solid black through the header (so it blends into the camera housing and menu bar), easing down into the panels' smoked glass (46% black under regular glass, a faint lift and a lit lower rim) at the bottom edge. It applies whichever notch theme is chosen in the notch's own settings, switches live with the theme picker, and leaves the Liquid Glass and Paper notches untouched.
