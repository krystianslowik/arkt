# Library History design

> **Partly replaced on 2026-12-25** by [`design/look-2027`](../look-2027/README.md): the maintainer picked 8A, the
> Archive as a section of the Library window. The rail's order is now Archive, Downloads, History, Spaces, Boosts.
> Pills are now soft rectangles (3B).

The History section of the Library window (#631). Picked direction: **A, one list by day** (maintainer, 2026-11-05).
The Library window is the one drawn in `design/downloads` (A). Prototype: [`prototype.html`](prototype.html), states by
hash `#<default|filter|search|delete-day|empty|worst|small>[&dark][&shot]`. Screens:
`screens/library-history-<state>-<light|dark>.png` (2x). Synthetic data only.

Everyday chrome: system font, shell tokens, one primary pill (Open on the selected row).

## Layout

- **Window**: the Library window, 800 x 540 pt default, smallest 640 x 420 pt; rail 164 pt (150 pt at the smallest
  size, see below); 52 pt header with the title "Library" and a 240 pt search field ("Search history"; 180 pt at the
  smallest size).
- **Filter row** (32 pt): a "Show" pop-up: All history, This Mac, Imported (with its count).
- **Day headers**: 12 pt semibold `textSecondary` ("Today", "Yesterday", then the weekday or date), followed by the full
  date in `textTertiary`. Padding 12 top, 4 bottom.
- **Rows**: 44 pt, radius 9: 22 pt site tile, title (one line, truncates at the end), host under it (11.5 pt
  `textSecondary`), time trailing (12 pt `textSecondary`, tabular figures). The selected row takes `fillHover` and shows
  **Open** (the main button, small, Return).
- **Footer** (44 pt): "Clear Browsing Data..." (quiet link, opens the Clear browsing data sheet, `design/clear-browsing-data`)
  and the total visit count trailing.

## Library window rail

One rail for every Library section, in this order: **Downloads, History, Spaces, Boosts**. The window title is
always "Library". Rail items are 30 pt, radius 8, 16 pt glyph and the section name; the current section takes the
`rowCurrent` fill. Captures is not in the rail yet: where captures go is still open on #646, and the rail gains it
only once that is decided. `design/library-spaces` and `design/boosts` use this rail.

## Imported history

Merged into the same list by date, with no per-row mark. The Show pop-up filters it (This Mac or Imported), and search
covers it.

## Profiles

Picked by the maintainer on 2026-12-27: the picker is in the top bar. For [`design/profiles`](../profiles), #101.

- **One profile at a time**, never all together. History opens with the profile of the Space in front.
- **The picker** stands left of the search field, 8 from it, where the Archive has its filter button. It is the shared picker, 28
  high: "Profile: Work", at most 208 wide; a longer name ends in "...", and its tooltip and VoiceOver give all of it. The menu
  lists the profiles in the order of Settings, Default first.
- **With one profile there is no picker**, and History looks as before.
- **Keyboard and VoiceOver:** Tab reaches the picker right before the search field. VoiceOver: "Profile: Work". When the
  picker goes while it has the keyboard, the list gets it.
- **Everything acts on the shown profile only**: the list, the search, Show, Delete, Delete Day... and the count in the footer.
- Another profile keeps the search text and the Show filter; the list starts at its top with nothing selected. (1)
- The choice lasts until the Library closes. A Space that comes to the front meanwhile does not change it. (1)
- **Open** shows the page in a Space of the shown profile: the one in front when it has that profile, else the one shown last. The
  Space in front takes it only when the profile has no Space. (1)
- **A deleted profile** leaves the list at once, also in a minimized window, with an open Delete Day question. Default shows then. (1)
- **A deletion that ends after another profile was picked** names its own: "3 pages deleted in Work", "History in Work could not be
  deleted." (1)

(1) is a proposal, not the maintainer's pick.

## Search

Matches titles and addresses across every day, imported included; results keep their day headers. A word matches the
start of a word: "lich" finds "lichen", "chen" does not. In titles letters compare as in every other search, so "lodz"
finds "Łódź"; in addresses accents count, so a look-alike host is not found by its plain name. The matched text is
tinted with a mustard fill at 35 % (`accent` 0.35, radius 3). It is a fill, never a stroke or text color.

## Delete

- Delete (the key) removes the selected rows: every visit to those pages on that day, also one made after the list was
  read, because the user named the page.
- Nothing goes that the search or the Show filter hides (decided 2026-12-26). Under Imported, a visit to the same page
  made on this Mac stays; Delete Day during a search removes the day's results only, and its sheet counts those and adds
  "Pages that the current search or filter hides stay."
- Delete Day takes what the list showed when it was asked for. A visit made after the list was read, in another window
  say, is not counted and stays. One limit: on a day with a visit dated in the future, from a clock that was wrong,
  such a new visit goes too when it was made before Delete Day was confirmed.
- **Delete Day...**: pointing at a day header shows "Delete Day..." at its trailing end (12 pt, `destructive`); the
  header takes `fill`. It is also in the header's context menu. It opens a window sheet: "Delete Today's history?" /
  "<n> pages visited on <date> are removed from History. Your Spaces, sidebar tabs and Archive stay as they are."
  Cancel (neutral) and **Delete Day** (neutral pill, red title, never the main button). Neither answers to Return.

## Motion

| Moment | Motion | Reduce Motion |
|---|---|---|
| Show pop-up opens | the system menu | the system menu |
| Delete Day sheet | the system sheet | the system sheet |
| Rows removed | height and opacity to 0, 0.24 s on `firm`; rows below slide up | opacity only, 0.15 s, then the gap closes without motion |
| Search results replace the list | crossfade, 0.15 s | none |

## Accessibility

- The list is a table; each day header is a group heading.
- Row label: "<title>, <host>, <time>"; imported rows read the same.
- Day header button: "Delete <day>", hint "Deletes every page visited on <date>".
- Show pop-up: label "Show", value "<source>".

## States

| State | What it shows |
|---|---|
| `default` | two days, long titles; the selected row with Open |
| `filter` | the Show pop-up open: All history, This Mac, Imported |
| `search` | "lichen": results across days, one imported |
| `delete-day` | pointer on Today's header and the Delete Day sheet |
| `empty` | no history yet |
| `worst` | titles with no break points, a punycode host, 9,999+ pages in a day, five days, 1,284,113 visits |
| `small` | smallest Library window, 640 x 420 pt, 150 pt rail: titles truncate first; times and Open never move |

## Answered questions

- Direction: A (one list by day).
- Imported history: merged into the same list by date; the Show pop-up filters All history, This Mac, Imported.
- Delete Day: yes, from the day header (hover and context menu), with a confirmation sheet.
- Search tint: mustard fill at 35 %, allowed because it is a fill.

Rejected directions: B (days folded into sites) and C (days and a timeline).
