# Command bar

> **Sizes, spaces and position are in [`design/look-2027`, group 7](../look-2027/README.md)** since 2026-12-25, for this bar
> and the Little Arkt lookup together. The prototype and all screens here show them. This document keeps the behavior.

Design for the command bar (#988, replacing the hybrid from #112): the overlay that Cmd-T and Cmd-L open to type an
address, search, switch to an open tab, show a folder, open a page from history or a bookmark, run an extension or run a menu command. Everyday chrome, so it uses the system font.

The maintainer's brief: "simple, fast and reliable". One field, one list, no modes, nothing to learn. The grouped
direction was picked from four mocks (Spotlight, Inline, Grouped, Answer first). The previous hybrid is kept in
[`directions/hybrid/`](directions/hybrid/) with the reason; the other three mocks live only in the history of the
#988 pull request.

- Prototype: [`prototype/index.html`](prototype/index.html), the bar and the lookup. States by URL hash:
  `#s=field|empty|search|hover|url|worst|bookmarks|bookmarks-only|none|small|small-search|commands-empty|commands|commands-long|newtab-commands|newtab-only-command|small-commands|small-newtab-commands|lookup|lookup-long&theme=light|dark`. The window is 1280 x 800,
  640 x 420 (the minimum) for `small*`, a screen of 1440 x 900 for `lookup*`. More: `w=`, `h=`, `side=off` (sidebar
  hidden), `split=1` (Split View), `sel=last`, `solid=1` (Reduce Transparency, for measuring).
- Screens: [`screens/`](screens/), `<state>-<light|dark>.png`, 2x (`worst` and `commands-long` 1.5x), each under 400 KB, without color reduction. Titles and URLs are synthetic.
- Render (zsh, from the repo root; headless Chromium from Playwright):

      CH=$(print -l ~/Library/Caches/ms-playwright/chromium_headless_shell-*/**/chrome-headless-shell(N) | tail -1)
      $CH --headless --disable-gpu --hide-scrollbars --force-device-scale-factor=2 --window-size=1280,800 \
        --screenshot=design/command-bar/screens/search-dark.png \
        "file://$PWD/design/command-bar/prototype/index.html#s=search&theme=dark"

## What it is, and what it is not

One text field and one list. The list has up to seven groups, in a fixed order: **Tabs**, **Folders**, **History**,
**Bookmarks**, **Extensions**, **Commands**, **Search**. Opened to search the menus, **Commands** comes first. Each group shows at most 3 rows and only appears when it has rows. Return runs the selected
row. That is the whole surface.

Removed from the hybrid, and not coming back in this design: filter pills and Cmd-1 to Cmd-4, the preview column and
Split View in the bar, the hint strip, the Esc key cap, the mustard selection tick and the sliding selection, per-row
kind labels ("Switch to Tab" on every row), the actions group, Space rows, site search with its Tab key, archived results and the
bar widening. Kept: open tabs, history, search suggestions, typed addresses, and Paste and Go as one row. Added
back by the maintainer's decision (#562, BH-104): folders and extensions as result groups. Also added back, by the
maintainer's decision of 2026-12-25 (#561, BH-114, KB-038): a group of commands, which #988 had removed as the actions
group. See [Commands](#commands-type-travel). Bookmarks (#639): see [Bookmarks](#bookmarks).

## Look

A centred glass panel over a lightly dimmed window. The panel is a blurred, saturated surface with a 1 pt inner edge,
a 0.5 pt outer edge and a soft shadow, 16 pt continuous corners. Light and dark are both required; the screens show both.

Typeface: the system font (SF Pro; `-apple-system` in the prototype). Brand rules (`design/brand/README.md`):

- Mustard is a fill only. Here only the lookup's tag has it. The caret is `accentText`, because mustard reached only 1.8 on
  the light bar. Mustard is never the selection.
- The selection is a neutral fill, `commandBarSelectedRow` (see the token table below). No tick, no ring.
- No user-facing "Arc". Say "browser data" if the data source ever has to be named.
- No contrast ratios or warnings in the UI.

No new tokens and no changed token values. Every value below already exists in `ShellTokens`
(`app/ArktShell/ShellKit/Sources/ShellUI/Theme/ShellTokens.swift`); the prototype uses the same numbers.

| Token | Value (light / dark) | Use here |
|---|---|---|
| `commandBarSurface` | `#FDFCF9` 86 % / `#292C2A` 84 %, over the blur | panel fill |
| `commandBarSurfaceOpaque` | `#FAF9F5` / `#262927` | panel fill under Reduce Transparency, and the surface contrast is measured on |
| `commandBarText` | graphite / porcelain | field text, row titles, the bold query match |
| `commandBarSecondaryText` | graphite 72 % / porcelain 72 % | icons, the verb, key cap label |
| `commandBarTertiaryText` | graphite 68 % / porcelain 62 % | row URL, trailing time, group headers, placeholder |
| `commandBarDivider` | graphite 9 % / white 7 % | hairline under the field |
| `commandBarInnerEdge`, `commandBarBorder` | white 70 % / white 9 %; graphite 18 % / black 60 % | 1 pt inner edge, 0.5 pt outer edge |
| `commandBarSelectedRow` | graphite 7 % / white 10 % | selected and hovered row fill |
| `commandBarKeyCap` | graphite 5.5 % / white 7 % | Return key cap |
| `commandBarScrim` | graphite 10 % / `#0A0B0A` 28 % | dim over the window |
| `increasedContrastEdge` | black 20 % / white 20 %, 1 pt | Increase Contrast: the panel's edge |

Token usage changes (values unchanged): row titles now use `commandBarText` at rest (the hybrid used
`commandBarSecondaryText`), so the bold match and the selected fill carry the hierarchy.

Removed with the code that used them: `commandBarPillWell`, `commandBarPillOn`, `commandBarPillOnText`,
`commandBarTick`, `commandBarThumbnailWell`, `commandBarOpenDot`.

## Layout

Every size, space and the position: [`design/look-2027`, group 7](../look-2027/README.md). In short: 560 wide, corner 16, field 48 with
text 17, rows 34, headers 32, centered on the page area sideways and on the window up and down. [`measured-bar.png`](measured-bar.png) shows it. What is in
each part:

| Element | Content |
|---|---|
| Field | magnifier 16, text 17 regular, placeholder "Search or enter address" (menu search: "Search menus or enter address"), caret 2 wide in `accentText` |
| Group header | 11 semibold, tertiary text |
| Row slot | 16 wide: favicon 16 (4 radius) or a 16 symbol (clock for history, `bookmark` for a bookmark, magnifier for search, globe for Go, clipboard for Paste and Go, `arrow.clockwise` for Reload, folder for a folder, the extension's own icon or a puzzle piece for an extension, `command` for a menu command) |
| Row title | 13 regular, text; the part that matches the query 600 weight |
| Row secondary text | 13 regular, tertiary text: host and path without the scheme (tabs, history, bookmarks), "<n> tabs" (folders), the extension's short description (extensions), the menus a command is in ("View > Split View") |
| Trailing | 12; history rows show the relative time when not selected: "12 min" and "3 h" today, "Yesterday", the weekday ("Monday") within the last week, then a short date ("Oct 20"; with the year in another year); a bookmark shows its folders when not selected ("Reading > Later"), at most 160 wide; a command shows its shortcut, selected or not; the selected row shows its verb (a command has none) and the Return key cap |
| Remove button | history rows only, while the pointer is over the row: 20 x 20 hit area, a 10 pt `xmark` in tertiary text (secondary under Increase Contrast); no fill of its own. Label "Remove from History" |
| Return key cap | the symbol `return` in 12, secondary text, no edge |

### Row order and what each group searches

Selection starts on the first row of the list that is neither a command nor a bookmark (opened to search the menus: see Commands). Rows keep their position while typing: a late result never
inserts above the selection. The one exception, bookmarks, keeps the selected row selected.

1. **Literal row, no header, only when it applies** (the Reload, Go and Paste and Go rows only; the Search for row belongs to the Search group). It sits above the groups and is the selected row.
   - Cmd-L with the page's address untouched: **Reload**, with the page's host in the URL slot and the
     `arrow.clockwise` symbol in the slot; verb "Reload". The first move of the selection (arrow, Tab, page, a hover
     onto another row) or any edit removes it until the bar opens again; the rows below move up one and keep the
     selection on the row moved to. Edited text that equals the address again is typed text: Go, not Reload (#1022).
   - Empty field and the clipboard holds an address: **Paste and Go**, with the address in the URL slot. Only on the
     Cmd-T bar, like Cmd-Shift-V: Cmd-L and the split pane bar do not offer it.
   - The field parses as an address (scheme, or `host.tld`, with optional path): **Go**, showing the text as typed.
2. **Tabs.** Open tabs in this window, all Spaces, excluding the current tab. Matches word starts in the title and in
   host and path. Ranked by match quality, then by recency of viewing. Empty field: the 3 most recently viewed. A tab
   inside a closed folder is found here; switching to it shows it peeking out under the folder (BH-105, built).
3. **Folders.** Folders in the Pinned section of this window, nested ones included, matched on the folder name by word
   starts. Ranked by match quality, then by when a tab in the folder was last viewed. Secondary text: "<n> tabs".
   Return shows the folder: it opens in the sidebar and scrolls into view, and the bar closes. Not shown for an empty
   field.
4. **History.** Browser history, matched like tabs, ranked by frecency. A page that is already an open tab is not
   shown again. Empty field: the 3 most recent visits. Row shows the relative time.
5. **Bookmarks.** The imported bookmarks. See [Bookmarks](#bookmarks). Not shown for an empty field.
6. **Extensions.** Installed, enabled extensions that have a toolbar action, matched on name and short description by
   word starts. Ranked by match quality, then by name. Return opens the extension's popup from the toolbar button, as
   a click would. Not shown for an empty field.
7. **Commands.** Menu commands whose name matches. See [Commands](#commands-type-travel).
8. **Search.** Only with text in the field. First row, always present: **Search for "<text>"** with the exact text
   (sent as typed, with the user's search engine from Settings). Then up to 2 suggestions from the search engine when
   "Include search engine suggestions" is on (#562). Suggestions arrive asynchronously and fill rows below the
   Search for row; nothing above them moves.

Why this order. Tabs and Folders come first because they are the user's own sidebar: live, nearest, and the usual
target of Cmd-L/Cmd-T typing. History is the past, and bookmarks are pages kept from it. Extensions and commands are rare targets, so they sit just above Search, where
a miss costs little scrolling. Search is last on purpose: its suggestions arrive late, and a group at the bottom can
grow without moving anything above it. Because selection starts on the first row that is neither a command nor a bookmark, that is the best match among the
user's own things, and Cmd-Return is the one key for "no, search the web".

Consequences worth stating: there is no "no results" dead end, because the Search row is always there; an address
that is also a tab shows both the Go row and the tab; the cap is 3 rows per group, so for a typed address the panel has at most 19 rows and 6
headers: a Go row, 3 tabs, 3 folders, 3 history rows, 3 bookmarks, 3 extensions, and the Search for row with 2 suggestions. An address matches no command; a name can fill all seven
groups: 21 rows and 7 headers.

Height, for a typed address and no bookmark (16 rows, 5 headers): field 48 + divider 1 + 6 above the Go row + 16 rows x 34 (544) + 5 headers x 32 (160) + 6 below = 765.
All of it fits in a window at least 1058 high. In a window of 800 it scrolls and shows 13 whole rows (`worst-*.png`).
A typical list of 9 rows is 521 and fits from 593. When the list scrolls, moving the selection scrolls the row into view
with the least movement, and headers scroll with their rows. The cap of 3 is what keeps the worst case bounded. The `url`
screens show no suggestions; the search engine often returns none for an address.

With every group but Bookmarks: field 48 + divider 1 + 6 headers x 32 (192) + 18 rows x 34 (612) + 6 = 859. That fits from 1246; at 1280 x 800
it shows 12 whole rows (`commands-long-*.png`). Three bookmarks add 32 + 102 = 134 to either sum: 899 and 993.

### Truncation

- Titles are one line, tail ellipsis, never wrap. The title is protected: the URL truncates first.
- The URL is dropped entirely when less than 48 wide would remain, rather than showing a stub.
- A suggestion that is too long truncates with an ellipsis like a title.
- **Folder** and **Extension** rows: the name is the title and is protected; the secondary text ("<n> tabs", the
  description) truncates first and is dropped under the same 48 pt rule.
- **Command** rows: the name is protected; the menus after it ("View > Split View") truncate first and are dropped under the
  same 48 pt rule. The shortcut is never cut. No command name of today is long enough to be cut.
- **Go** row: the typed text is the title, tail ellipsis, no URL slot.
- **Paste and Go** row: the title "Paste and Go" is protected; the clipboard address sits in the URL slot, tail ellipsis, dropped under the same 48 pt rule.
- The field scrolls horizontally with the caret; it never wraps and never grows.
- Right-to-left and CJK text align and truncate by their own direction; the layout mirrors.

### States (see `screens/`)

| State | File | Notes |
|---|---|---|
| Empty | `empty-{light,dark}.png` | Paste and Go (only when the clipboard holds an address), Tabs (3 recent), History (3 recent). No Folders, Extensions or Search group. |
| Typing a search | `search-{light,dark}.png` | query "git": Tabs, Folders, History, Extensions, Search with the Search for row and 2 suggestions. |
| Pointer on a history row | `hover-{light,dark}.png` | the row is selected and shows verb, key cap and remove button. |
| Typing an address | `url-{light,dark}.png` | the Go row on top, the matching tab and history row below, one Search for row. |
| Worst case | `worst-{light,dark}.png` | a long typed address, very long titles and URLs, CJK, every group but Commands full: 16 rows, 765 tall, so it scrolls in the 800 pt window and ends under row 13. |
| Bookmarks | `bookmarks-{light,dark}.png` | query "git": two bookmarks between History and Extensions, one in a folder. |
| Only a bookmark matches | `bookmarks-only-{light,dark}.png` | the Search for row is selected, not the bookmark above it. |
| No results | `no-results-{light,dark}.png` | only the Search header and the Search for row, selected. The panel shrinks to field, header and one row. |
| Smallest window | `small-window-{light,dark}.png`, `small-window-search-{light,dark}.png` | 640 x 420: 560 wide, top 48, centered on the window. 6 of 16 rows, 5 of 9. |
| Menu search, empty | `commands-empty-{light,dark}.png` | opened with Control or Search Menus...: its own placeholder, the 3 commands last used, then Tabs and History. Nothing is selected. |
| Menu search, typing | `commands-{light,dark}.png` | query "split": Commands first, its first row selected. |
| Menu search, all groups full, long names | `commands-long-{light,dark}.png` | 18 rows, 859 tall, in a Split View; ends under row 12. Separate Page from Split View is first because it was used last. |
| Menu search, no command matches | `no-results-{light,dark}.png` | the Commands group is gone; the rest is as in any other bar. |
| Cmd-T, a command matches | `newtab-commands-{light,dark}.png` | query "split": Commands just above Search; the tab is selected. |
| Cmd-T, only a command matches | `newtab-only-command-{light,dark}.png` | query "print": the Search for row is selected, not the command above it. |
| Smallest window, with commands | `small-commands-{light,dark}.png`, `small-newtab-commands-{light,dark}.png` | 5 of 8 rows, all 3 commands among them in both. |
| Lookup | `lookup-{light,dark}.png`, `lookup-long-{light,dark}.png` | on a screen of 1440 x 900 with menu bar and Dock: 5 rows, and 8 rows with a long address. |

## Bookmarks

The maintainer decided on #639 that imported bookmarks are results in this bar only: no folder, no section in the sidebar.
**Everything else in this section is proposed and waits for the maintainer.**

- **Group.** Bookmarks, after History, at most 3 rows, from the first typed character. Not in an empty field and not in
  Little Arkt's lookup.
- **Row.** The `bookmark` symbol, the bookmark's own title, host and path. Where a history row has its time, the folders:
  "Reading > Later", at most 160 wide; of a longer path the inner end stays. The import puts everything into a folder "Imported",
  which is not written. The selected row has the verb "Open".
- **Matching** is the engine's: every typed word starts a word of the title, the address or a folder's name. That is why the
  row names the folders: "work" finds what is in the folder Work. The import's own folder does not count: every imported bookmark is
  in "Imported", so "imp" would find all of them. The bar leaves out what matches only by that name; the engine should not find it
  either, or such matches fill its answer and take the place of better ones.
- **Order**: matches in the title, then with the address, then by a folder's name; within each, the engine's order.
- **Equal addresses are one row.** An open tab wins over a history page, and that over the bookmark, so an answer never takes a row
  away. Two bookmarks of one address: the better match. The page on screen is not offered. When the page is open in a tab
  whose own title does not match, the bookmark's row stays and says "Switch to Tab", and does that.
- **A bookmark is never selected by itself**, as a command after Cmd-T is not. The engine answers after the keystroke's own rows
  are there, so a bookmark that took the selection would change what Return does between typing and pressing it. When only
  bookmarks match, the Search for row is selected and Up goes to the last bookmark.
- **When the answer comes**: the selected row stays selected, wherever it is now. An answer for text that has changed since is dropped,
  as is one that comes while the mouse is down: its bookmarks come with the next typed character. Until the next answer, the bookmarks on screen that match the new text too stay,
  so the group does not go and come back with every key. An empty answer, which the engine also gives while it still reads
  its bookmarks, changes nothing when no bookmark is shown.
- **Only pages**: http, https and file addresses. A saved "javascript:" bookmark would run in the page on screen after Cmd-L.
- **Not removable here.** Private windows show the same; asking writes nothing.

Screens: `bookmarks-{light,dark}.png` (query "git"), `bookmarks-only-{light,dark}.png` (only a bookmark matches).

## Commands (Type Travel)

Hold Control alone, type the name of a menu command, press Return. The maintainer picked a group in the ordinary bar on
2026-12-25, from three directions (the others: a list of its own, and holding the key until the command runs). The words
"Type Travel" are not shown to people; the app says "Search Menus...".

### Two ways to open the bar

| | To search the menus | Cmd-T and Cmd-L |
|---|---|---|
| Opened with | holding Control alone, or File > Search Menus... | their keys, or holding Command alone (as Cmd-T) |
| Placeholder | "Search menus or enter address", always, also when no command was used yet | "Search or enter address" |
| Place of Commands | the first group | just above Search |
| Empty field | the 3 commands last used, then Tabs and History; **nothing is selected** | no commands |
| Commands show for | any typed text that matches a name | two characters or more that match a name |
| Selected first | the first row, so the best command | the first row that is **not** a command, so Return does what it does without this group |
| Everything else | as Cmd-T: a page opens in a new tab (from an open bar: where that bar opens it). No Paste and Go row | unchanged |

- **Nothing selected**, in the menu search with an empty field: Return and Opt-Return do nothing (a beep), never the first row. Down and
  Tab select the first row, Up the last, Shift-Tab does nothing. Deleting the text brings this state back.
  Moving the pointer onto a row selects it, as in every list here; Return then runs it.
- **After Cmd-T or Cmd-L, Return never runs a command that the user did not select.** When only commands match, the Search for
  row is selected although a command is above it: Return still searches, and Up from there goes to the command.
- A typed address keeps its Go row on top, selected, however the bar was opened.
- No command in the list: the group is not drawn.

### Which commands

- **The commands that Settings > Shortcuts lists one by one** (`ShortcutCommands.command(for:)`), so both places know the same
  ones. Each has the title that the menu bar shows now ("Hide Sidebar" or "Show Sidebar").
- That leaves out hidden items (second keys, Cmd-E's item, the Bookmarks menu), so no name comes twice; the numbered families
  ("Go to Sidebar Item 1", Spaces by name, "Switch to Split View 1"), which would fill all three rows; and what macOS adds itself, such as Services and the
  list of windows. Pages in History are not commands; they have their own group. Space rows stay dropped (decision 7).
- Also left out: Search Menus... and Open Command Bar, which are where you are.
- Minimize All, an Option item in the Window menu, counts: Settings lists it too. So do the text commands, such as Copy and Undo.
- **A command that cannot be used now is not shown.** What can be used is asked for the window, page and field that had the focus
  before the bar opened, not for the bar's own field, so what follows the keyboard (Undo, Copy, Show Preview and the like) is read
  before that field takes the focus. It is asked again just before
  the command runs: one that cannot be used any more (Stop, when the page has loaded) beeps and does nothing. The bar closes and gives the focus back first; then the command runs,
  exactly as from the menu, with its own question if it has one.
- **Matching**: every typed word starts a word of the name, ignoring case and diacritics, and "zolw" finds "żółw" (#1262: ł, ø, đ, ħ, ı, æ, œ and ß count as l, o, d, h, i, ae, oe
  and ss; never in an address). The names of menus do not match.
- **Order**: names that begin with the text, then names last used, then the order in the menu bar.
- **At most 3 rows.** Further matches are not shown and nothing says so: one more word is faster than a longer list, as in every other group.
- **Row**: the `command` symbol, the name with the match in 600, the menus it is in as secondary text, and its shortcut in 12
  where a history row has its time, as the user has set it. The selected row keeps the shortcut and adds the
  Return key cap, 10 after it. No verb: the name says what happens.
- **Last used** holds the identifiers of the last 10 commands run from this bar, on this Mac only. It has no page, address or typed text.
  One that cannot be used now is passed over and the next one takes its place. With none, the group is not drawn.
  Nothing is kept from private windows.

### Holding a key

- Both are **off by default**, each with its own switch. The hold time is 300 ms.
- **Only the key alone counts.** Another key, a second modifier, a click or scrolling within the 300 ms cancels, and nothing starts again
  until all keys are up. So Control-click, Control-Tab and shortcuts pressed at normal speed work as before.
- No hold starts while a menu is open, while a shortcut is being recorded, while the bar is open, or when the front window is not
  a browser window.
- Letting go does nothing; the bar stays.

The shortcut always wins over the hold, and a mistake runs nothing. A shortcut pressed slowly opens the bar first. Until the key that opened it is let go **for the first time**:

| Held | Then | Result |
|---|---|---|
| Control | a letter, digit, Space or punctuation mark, no other modifier | text in the field, also N and P. Someone who types while still holding loses nothing |
| Control | Return, Esc, Delete or an arrow, no other modifier | works as without Control. With nothing selected, Return still runs nothing. A key that macOS takes for itself, such as Control with an arrow for Mission Control, never reaches the bar |
| Control | Tab, a click, or a key with a further modifier | the bar closes, then the shortcut or click does what it always does |
| Command | T or L | the bar stays open, as Cmd-T or Cmd-L opens it. It opens once and never closes by itself: repeats of a held T or L are ignored. |
| Command, after that T or L | any shortcut, or a click | as in an ordinary bar, also while Command is still down: V, C, X, A, Z and Shift-Z act on the bar's field |
| Command, no T or L yet | any other shortcut, or a click | the bar closes, then the shortcut or click does what it always does: a slow Command-V pastes into the page |

After the key was let go once, the table under Keyboard holds: Ctrl-N and Ctrl-P move the selection, and the field's own Control keys work.

### Search Menus...

- **File menu, right after Open Command Bar.** No shortcut by default. It works with both switches off.
- With the bar already open, the bar changes to the menu search: Commands moves to the top, and the selection follows the first column
  of the table above. Typed text stays; Cmd-L's untouched address is cleared. Return still opens a page where that bar would have: in
  the new tab, the current tab or the new split pane. Chosen again, it closes the bar, as Cmd-T does.
- It is enabled whenever Open Command Bar is.

### Settings

Settings > Shortcuts, `settings-shortcuts` in [`design/look-2027`](../look-2027/README.md): a first group **Hold a key** with "Open the command bar
when I hold Command ⌘" and "Search menus when I hold Control ⌃" ("Finds any menu command by its name."). Below it: "Hold the key alone
for a moment. Pressing another key or clicking cancels it." The menu item is a normal row in the File section, **Search Menus...**, with
Set Shortcut. The search field finds all three.

## Keyboard

Focus never leaves the field. Typing always edits the text; the list is driven by key events.

| Key | Action |
|---|---|
| Cmd-T | Open on a new tab. Empty field. Return opens the result in that new tab. |
| Hold Control, or Search Menus... | Open to search the menus. Off by default; the menu item has no shortcut until the user sets one. |
| Hold Command | As Cmd-T. Off by default. |
| Cmd-L | Open on the current tab. The field holds the current address, fully selected, and the list shows the empty state; typing replaces it. Return opens the result in the current tab. |
| Up / Down | Move the selection one row, across groups. Wraps from the last row to the first and back on a fresh press; held-key repeat stops at the ends. Ctrl-P and Ctrl-N do the same. |
| Tab / Shift-Tab | Jump to the first row of the next or previous group; the literal row counts as a group of its own. Stops at the last and first group (no wrap). Tab does nothing else (site search is gone). |
| Return | Run the selected row: Reload, Switch to Tab, Show Folder, Open (history, bookmark), Open Extension, Go, Search, a menu command, or Paste and Go. On Cmd-L the Reload row is selected first, so an untouched Return reloads the page (KB-004). |
| Opt-Return | Run the selected row in a new tab (KB-085, unchanged); on the Reload row, open the page again in a new tab. On a command, the same as Return. |
| Cmd-Return | Search the web for exactly the typed text, whatever is selected, where Return would open it (the new tab, the current tab, the new split pane). Cmd-L's untouched address is not typed text: nothing happens (a beep). The escape hatch when a tab or history row outranks what you meant. |
| Cmd-Shift-V | Paste and Go from any state (unchanged from #322). |
| Cmd-Opt-Delete | Remove the selected history row from history (unchanged from #322). Other rows are not removable. |
| Click the remove button | Remove that history row from history, as Cmd-Opt-Delete does; the button shows while the pointer is over the row. |
| Esc | Clear the text if there is any, otherwise close. With the Cmd-L address untouched, Esc closes. |
| Click a row | Runs it. Click outside the panel closes. |
| Hover | Shows the hover fill. The keyboard selection does not move until the pointer actually moves. |

Text editing keys (arrows in the field, Option-arrows, Cmd-A, undo) belong to the field, as everywhere else.

## Selected row

A neutral fill over the whole row (no tick, no stroke). The trailing area shows the verb in 12 secondary text and the
Return key cap: "Reload" (Reload), "Switch to Tab" (tab), "Show Folder" (folder), "Open" (history, bookmark), "Open Extension" (extension), "Go" (Go and
Paste and Go), "Search" (a suggestion). The Search for row shows the key cap only, because its title already says it.
Unselected history rows show their time instead, unselected bookmark rows their folders. Only the selected row carries a verb, so there is no per-row label
column to read. A menu command has no verb: its name says it, and its shortcut stays beside the key cap. A history row under the pointer also shows its remove button at the trailing edge (Layout, "Remove
button"); it is the row's only control besides Return.

## Motion

Opening the bar is a keyboard action used many times a day, so it does not animate. This follows the project's motion
rule (motion with a purpose; none here has one) and Raycast/Spotlight practice.

| Transition | Motion |
|---|---|
| Open | Fully laid out on the first frame, scrim included. No fade, no scale. The target is the first frame after the key press. |
| Close | Immediate, on the same frame as the action. |
| Typing | The list updates in place on every keystroke, no cross-fade. The top edge stays; height changes instantly. |
| Selection move | Instant fill change, no slide. |
| Hover | Instant fill change. |
| Press on a row | Fill goes to 100 % of its token while the button is down (feedback on pointer-down, action on release). No scale. |

Reduce Motion: identical, there is nothing to reduce. **Reduce Transparency**: the panel fills with
`commandBarSurfaceOpaque`, blur off, shadow stays. **Increase Contrast**: the panel gets a 1 pt `increasedContrastEdge`
(black 20 % / white 20 %, drawn as a layer border so nothing changes size), and tertiary text (URL, time, group
headers, placeholder) uses `commandBarSecondaryText`.

## What keeps it fast and reliable

- The list is filled synchronously from in-memory indexes (open tabs, folders, history, extensions) on every keystroke: top 3 per group,
  no thumbnails, no preview snapshots, no network on the key path.
- Favicons come from the existing cache and fall back to a letter tile; a missing one never delays a row.
- Search suggestions and bookmarks are the only async parts. Suggestions fill rows below the Search for row, never above;
  bookmarks come from the engine's memory, without network. Both are dropped if the text changed (generation check, see #884).
- With text in the field, Return always has something to do: the Search row is there. The one bar where Return does nothing is
  the menu search with an empty field.
- No state to remember between opens: no filter, no preview target. Each open starts the same way: Cmd-T, Cmd-L or the menu
  search, never what the last one was. The one thing kept is the list of commands last used.
- The names of the commands are read once per open bar, when the list first shows commands, not on every key. Whether a command can
  be used, and its key, is read once per open bar too, when its name first matches. Only what follows the keyboard is read as
  the bar opens (#1032).
- Bounded work: at most 21 rows laid out, so layout cost is constant.

## Accessibility

- The panel is a dialog group labelled "Command bar". The field is the first element, an `AXTextField` labelled
  "Search or enter address", and keeps focus.
- The list is the results table, `AXTable` `commandBar.results` with `AXRow` rows, as the shell's other lists (the UI test harness
  reads it as a table). Each row that starts a group holds its header as an `AXGroup` label ("Tabs", "Folders", "History", "Bookmarks", "Extensions", "Commands", "Search"). Each row reads
  "<title>, <secondary text, if any>, <kind>, <k> of <n>" with kind one of "open tab", "folder", "history", "bookmark", "extension", "search suggestion", "search for
  what you typed", "go to address", "paste and go", "reload", "menu command". A hovered history row's remove button is a button inside
  the row labelled "Remove from History". The selected row is announced on every move.
- A bookmark reads its folders after its address: "Moss care, garden.example/moss, Reading > Later, bookmark, 4 of 7".
- A command reads its menus and its shortcut in words: "Add Split View, View, Control Shift Equals, menu command, 1 of 8".
  Opened to search the menus, the bar is announced as "Command bar, menu commands first", and its field is labelled "Search menus or enter address". The two switches read "Open the command bar when I hold Command"
  and "Search menus when I hold Control", without the symbols. The menu item is there for people who cannot hold a key, and for
  VoiceOver, where Control alone also stops the speech.
- After typing settles (150 ms), announce the count once: "<n> results". With only the Search row:
  "No matches. Return searches the web."
- Every action is reachable by keyboard; mouse is optional.
- Selected state is a fill plus the Return key cap (and the verb, except on a command), never color alone.
- Text on the glass meets 4.5:1 against both appearance fills; check against the opaque Reduce Transparency fill too.
- Dynamic type is not a macOS concept here; the sizes above are fixed, as for the rest of the chrome.

## Build notes (#993)

Settled while building, where this document was silent:

- **Matching.** Word starts, ignoring case and diacritics, in the title and in the address as stored (an
  internationalized host in its `xn--` form). The host as the rows show it is matched ignoring case only, so a
  look-alike host is never found by folding its accents away (#732).
- **"<n> tabs".** Every tab inside the folder, nested folders included; a Split View counts as one tab, as its row does.
- **History and suggestions.** There is no history store and no suggestion fetcher yet. Both groups take a provider
  (history in frecency order; suggestions asynchronous, dropped when the text changed or the bar hid, #884); the app
  passes none today, so History and the suggestion rows stay empty until those land (history store and query: #631).
  An empty group shows no header and leaves no gap.
- **Removed with the hybrid.** The search-suggestion privacy notice (BH-113) and its dismissed setting, decided in the
  build for the maintainer to confirm: nothing is sent to a search engine yet. The notice returns with a real
  suggestion fetcher.
- **Right to left** (#1001). In a right-to-left interface the whole bar mirrors: the field row, the rows, the group
  headers, the scroller and Little Arkt's lookup. An address always reads from left to right. A right-to-left title in
  a left-to-right interface moves nothing and is cut at its own end. Built: `screens/built-rtl-*`.
- **History times.** "Now", "12 min", "3 h" today, then "Yesterday", the weekday within the last week, then a short date
  (decided in the review of #1000).
- **Reload row and remove button** (decided in the review of #1000): Cmd-L leads with a Reload row instead of a hidden
  reload on Return, and history rows get their remove button back from the hybrid.

## Decisions

The maintainer answered the open questions on 2026-11-25:

1. The Search for "<text>" row is always present while there is text, so a query never ends in an empty list.
2. A typed address gets a Go row above the groups, selected.
3. Cmd-Return searches the web for exactly the typed text, whatever is selected.
4. Tab and Shift-Tab jump to the first row of the next or previous group.
5. Up and Down wrap on a fresh press and stop at the ends on a held key repeat.
6. The current tab is excluded from Tabs.
7. Space rows are dropped; tabs in other Spaces are still found under Tabs.
8. Extensions and folders return as result groups (#562, BH-104): Folders after Tabs, Extensions after History, 3 rows
   each, neither shown for an empty field.

On 2026-12-25:

9. Menu commands return as a group (#561): first when the bar is opened to search the menus, else just above Search. Both
   holds are off by default, 300 ms, and File gets Search Menus... without a shortcut.

Settled while drawing #561, confirmed by the project lead: the Search for row is selected when only commands match, two
characters after Cmd-T and Cmd-L, no Spaces by name, and what is kept of the commands last used. Open to change: the place in
the File menu, and the rules for a key that is held longer.
