# Barber

Barber hides menu bar icons until you want them. Settings → Barber; in the Command Palette type "barber" (show or hide) or "hidden icons".

## How it works on macOS 27

macOS 27 draws the whole menu bar as one window, so icons can't be moved or hidden one by one any more. Barber puts three items in the bar: a chevron, an invisible divider and, once something is set to Always hidden, a second invisible divider. Icons Command-dragged to the left of the divider are dropped from the bar while the divider is stretched wide; shrinking it brings them back.

Tested live on macOS 27.0.1:

- A divider wider than about half the screen is ignored by macOS, so Barber stretches it to 40% of the narrowest display (200 to 700 pt). 150 to 730 pt hid everything to the left on a 1512 pt screen; 750 pt and up did nothing.
- Icons are read with Accessibility (`AXExtrasMenuBar` of each app). Positions are only reliable while an icon is showing, so Barber opens both dividers briefly to scan or to move an icon.
- Moving icons between the three zones is a synthetic Command-drag, the same gesture as by hand.
- "Always hidden" uses the second divider, left of the first. Opening such an icon shows it, clicks it through Accessibility and hides it again once its menu closes.

## Safety

Hiding only exists while Fluence runs. If Fluence quits, is killed or crashes, its status items vanish with it and every icon is back (checked with `kill -9`). Turning Barber off removes the items too.

## Limits

- Icon spacing uses `NSStatusItemSpacing` and `NSStatusItemSelectionPadding`. macOS 27 reads them only when an app starts and Apple's own icons only partly follow them. Apply Now restarts the system icons and menu bar apps without a Dock icon (after confirming).
- Icons macOS has already dropped for lack of room report a position off the screen and are not listed.
- Without Accessibility, hiding still works, but the app lists and Move actions do not.

## Testing

`--barber-script "wait:3;inventory;move:<bundle id>:<shown|byPosition|alwaysHidden>;collapse;reveal;press:<id>;menuopen"` drives Barber at launch and logs the results.
