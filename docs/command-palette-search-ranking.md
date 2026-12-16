# Command palette search ranking

A design for ranking results in a keyboard launcher or command palette: apps, commands, tools, scripts and similar items, ranked on every keystroke and learning from what the user picks.

## Goals

1. The result the user means is first, usually within two or three letters.
2. What the user last chose for a given text is first the next time they type it.
3. The list is predictable: no flicker, no late reshuffling, no surprising jumps.
4. A keystroke costs well under a millisecond.

## What gets indexed

Build each item once and reuse it until something it was built from changes.

- **One item per thing.** Aliases and keywords belong to the item. Never create one candidate per keyword.
- **Prepared keys.** Lowercased, diacritic-folded bytes of the title, plus word boundaries. Compare bytes, not strings.
- **Two kinds of boundary.** Hard (after a space or punctuation) and soft (camelCase, letter to digit). They rank differently.
- **Keywords** are separate keys. They help find an item but never count as its name.
- **User-assigned aliases** are a third thing: explicit configuration that outranks everything.
- **A stable identifier** that every part of the app uses for favorites, usage and learned picks.

## Matching

`score = tier × 1000 + detail`, with detail from 0 to 300.

| Tier | Match |
| --- | --- |
| 7 | Exact title |
| 6 | Title prefix |
| 5 | Later-word prefix, or every typed word starting some word, in any order |
| 4 | Initials, whole or partial (`vsc`, `vscode`) |
| 3 | Substring at a camelCase or digit boundary |
| 2 | Substring in the middle of a word |
| 1 | Fuzzy: letters in order with gaps |

- Detail for the stronger tiers: `300 − 10 × words before the match`.
- Do not score by name length. Use it only as a late tie-break.
- Fuzzy needs at least 3 typed characters, spans at most 3 times the query length, and loses points for gaps and a late start.
- Keywords are capped at tier 4 (whole keyword 220, prefix 200, camelCase boundary 100). Ignore mid-word and fuzzy keyword matches, or short queries flood.

## Scoring on top of the match

| Signal | Effect |
| --- | --- |
| Kind | Apps +100, tools and extension commands +60, system commands and scripts +40, external automations +20 |
| Frecency | `value × 0.5^(age / 10 days) + 1` per launch; boost `min(300, 100 × log2(1 + value))` |
| Favorite | +200, only for tier 3 and above |
| Learned share | `650 × item weight / total weight` for the exact typed text, on any tier |

A favorite is a boost, never a separate group while typing. As a group it overrides what the user just chose.

## Order

Compare in this order:

1. **Band:** exact user alias, then learned leader, then everything else.
2. Weight, between learned leaders.
3. Score.
4. Frecency, then shorter title, then name.

Use bands for rules that must always hold. A large score bonus only holds until some other combination of boosts adds up to more.

## Learning from picks

Keep a table: typed prefix → item → weight. Look up the **exact** typed text only.

When the user picks an item after typing a query:

- **The full query:** halve every weight, then add 1 to the picked item. The latest pick is now always the heaviest.
- **Each shorter prefix:** add a hint of 0.25 to the picked item, capped at 0.5. Do not decay anything. A hint never displaces a real choice.
- Remember at most 12 characters, and cap the table (2,000 prefixes, least recently used dropped).

**Learned leader:** the heaviest item for the exact text, with weight at least 1. It goes above every scored result, however weakly its name matches.

The trade-off: one mis-click takes the top spot until the user picks the right item again. That is easy to understand and quick to undo.

## Keeping the list steady

- If the previous top item still matches at the same or a better tier, keep it on top unless the new leader beats it by 300 or more.
- Apply this only while the same text is being extended or erased.
- Never apply it over an alias or a learned leader.
- Release it whenever picks or favorites change, or it will pin a stale row the next time the palette opens.
- Slow sources (files, reminders, web) only append below. Selection follows the item's identifier, not its row number.

## With nothing typed

Favorites, then frecency, then name. Hide risky or niche items until they have been used or favorited.

## Performance and memory

- Rank synchronously, with no debounce.
- Keep only the top results with a bounded insertion instead of sorting everything.
- **Narrowing:** when the query extends the previous one, rescan only the previous candidates. Keep a small stack for backspace.
- The candidate set must be everything that *could still* match (for example, contains the letters in order), not only what matched. Otherwise a rule such as "fuzzy from 3 characters" silently loses results.
- Expect well under 0.1 ms per keystroke in an optimized build for a few hundred items, and under 1 MB of memory including learned history.

## Saved data

- Version the file. Each change to learning rules bumps the version and has a one-time, idempotent upgrade.
- Copy the old file aside before converting it.
- Cap weights carried over from older rules (3 works), so old habits give way after a pick or two.
- Recorded history outweighs a few new picks more easily than expected. Offer a reset that keeps favorites and hidden items.
- A running app holds the data in memory and will overwrite outside edits. Reset only while it is closed.

## Lessons the first design missed

| Assumption | What happened | Rule now |
| --- | --- | --- |
| Learned picks should only apply to strong matches | Choosing an item that only *contained* the text never moved it up | Apply picks on any real match |
| A bigger boost is enough | A boost cannot cross several match tiers | Give consistent choices their own band |
| Require repeated picks before promoting | Users expect one correction to stick | The latest pick wins |
| Slow decay (0.85) is fine | Near ties between two items, settled by old usage | Halve on each pick |
| Migrated history can keep large counts | Old picks outweighed new ones | Cap what is carried over |
| Longer queries can share weight with shorter ones | They can erode a deliberate short-text choice | Capped hints, no decay |
| "It was picked three times" | The data showed two | Read the saved history before diagnosing |
| The fix is installed, so it is running | The old process was still running | Check when the running process started |

## Testing

- A golden table typed **letter by letter**, with keywords that deliberately collide with real names.
- A favorite versus a newer pick: the pick is first, the favorite stays near the top.
- A pick that matches only mid-word reaches the top.
- Two similarly named items: the latest pick wins, in both directions.
- Choices for `d`, `di` and `dia` stay independent.
- A one-letter accident does not change a longer query.
- Narrowed results equal a fresh search, while typing and erasing.
- Old files convert once; saved data loads unchanged afterwards.
- Every way of opening a result (Return, click, number shortcut, context menu) records the same query and identifier.
- Performance tests must use the results, or the optimizer can skip the work. Debug builds can be a hundred times slower than release.
- Watch test data: punctuation creates word boundaries, so `a..b..c` matches as initials.

## Known limits

- An item with only hints for some text still gets a share boost there, which can be the full 650.
- Ranking is verified by unit tests; row highlighting, scrolling and focus still need a hands-on check.
