# Paper theme

Ships alongside the default Liquid Glass look; choose it in Settings → Appearance → Theme, with Light, Dark or Follow-the-system. Tokens live in App/Sources/Theme/FluenceTheme.swift.

## Design

**Concept and mood.** A well-set page. Warm off-white, near-black ink, a single vermilion stamp of colour. Calm and airy; the launcher feels like a card on a desk, not a window.

**Principles.** Type does the hierarchy. Shadows are broad and soft, never dark. Rules are hairlines. Colour appears only where something is chosen.

**Palette** (light / dark)

| Token | Light | Dark |
|---|---|---|
| canvas | `#F5F0E6` | `#1B1814` |
| surface | `#FCF9F3` | `#24201B` |
| raised | `#EDE6D8` | `#2D2822` |
| hairline | ink 10% | cream 10% |
| border | ink 16% | cream 14% |
| ink / secondary / tertiary | `#241F19` / `#6A6054` / `#9A8F80` | `#EFE8DA` / `#B4AA99` / `#82796B` |
| accent | `#B9482A` | `#E27D58` |

**Typography.** Display: New York (serif) — the search field at 24, page titles at 34 regular, empty-state headline in italic. UI: SF Pro. Row title 14.5 medium, subtitle 12.5, hints 11 medium. Section labels in 12 serif italic.

**Materials.** Opaque paper. No blur, no glass.

**Shape and depth.** Panel 24, rows 12, cards 18, chips 6, controls 12. 1px border at 16% ink; shadow radius 24 / y 10 / 20% black (diffuse).

**Spacing.** Panel padding 18, row padding 9×14, row gap 2, icon 28, search height 56.

**Iconography.** Native icons; symbols in ink/secondary, accent for the chosen item and page glyphs; thin weights.

**Motion.** 180 ms ease-in-out on selection. Nothing bounces.

**Surface map**

* *Shell:* paper card with a hairline edge and a long soft shadow.
* *Search field:* no box — 24 pt serif text on a single 1px ink rule, magnifier in tertiary ink.
* *Result rows:* selected = raised paper fill with a hairline outline; return-key chip trailing.
* *Section headers:* italic serif "Suggestions" with a hairline running to the edge.
* *Key hints:* keycap chips on paper.
* *Detail pages:* same card; Back is a 12 pt rounded square; headings in serif.
* *Empty / loading / error:* "Nothing here yet" in 22 pt italic serif over a sans explanation.
* *Settings:* flat warm canvas; plain sidebar glyphs; 34 pt regular serif page titles; icon in a soft paper tile.
* *Dock bar / Notch / Shelf:* (not shipped in experiment builds.) Specified direction: paper-cream capsule with hairline edge and diffuse shadow, vermilion for the active item.

---
