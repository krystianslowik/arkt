# The menu of a Space

One menu for a Space, the same in three places: the three dots at its name in the sidebar, its dot in the bottom bar, and the
head of its column on the board in the Library (#304). The maintainer picked both parts on 2026-12-26: the row on top, "4+5, with
the appearance on top", from five layouts, and the commands below it, B, from three. Choices of the designer that the maintainer
can still change are marked (1).

The look is [`design/look-2027`](../look-2027/README.md). Prototype: [`look-2027/prototype.html`](../look-2027/prototype.html), states
`#<state>[&dark]`. Screens: `screens/<state>-<light|dark>.png`. All names are invented.

## Build this first

The menu is a native `NSMenu`; only its first row is our own view (`NSMenuItem.view`). It is the one exception to "no custom item
views" in [`tab-context-menus`](../tab-context-menus/tab-context-menus.md), section 7. AppKit does not promise the keyboard and
VoiceOver behavior written below for such a view. **So the row is built and tried on its own first, in a small test menu, before
the rest.** The try has to show, on every macOS version Arkt supports:

1. Down and Up enter and leave the row; Left and Right move inside it and never close the menu.
2. Return picks and closes the menu; Escape closes it without a change.
3. VoiceOver reaches each control, reads name and state, and can press it.
4. The pointer and the keyboard never show two places at once.

If one of these fails, the fallback is a plain menu: **Icon >** and **Theme >** as normal entries at the place of the row, with the
same choices, a check mark at the current one and **Edit Theme...** last in Theme. Everything below the row stays the same.

## Items

| Item | Key | Off when | Does |
|---|---|---|---|
| the row: icon, themes, Edit Theme | | | see "The row" |
| separator | | | |
| New Tab | Cmd-T | | opens the command bar for a new tab in this Space |
| New Folder | | | an empty folder at the end of Pinned, its name open for editing |
| New Space | | | a Space right after this one, shown at once with its name open for editing |
| separator | | | |
| Rename | | | opens the name for editing, with all of it selected |
| Profile > | | the profile cannot be chosen here yet (BH-038) | only with more than one profile. The profiles, a check mark at the Space's own; a change asks as in [`profiles`](../profiles/README.md) |
| separator | | | |
| Collapse Pinned | | the Space has no pinned tab or folder | folds the Pinned section away; "Expand Pinned" while it is folded. Not on the board |
| Reset Pinned Tabs | | no pinned tab has left its address | every pinned tab that did goes back to it |
| Clear Today Tabs | Shift-Cmd-K | nothing would be cleared | Today's tabs go to the Archive; a tab that plays sound or is on screen stays. Undo brings them back |
| Copy All Links | | the Space has no tab | the links of its pinned and Today tabs, in sidebar order, one on each line. With Option held: **Copy All as Markdown Links** |
| separator | | | |
| Move Left | | the Space is the first | swaps places with its neighbor |
| Move Right | | the Space is the last | the same, to the other side |
| separator | | | |
| Delete Space... | | a sheet is open on the window | always asks, also for an empty Space |

- **A command that makes no sense now is off, not hidden.** There are two exceptions. Profile > is there only with more than one
  profile. Collapse Pinned is left out on the board: it changes only the sidebar, which one does not see there, and the board always
  shows all tabs.
- **"First" and "last" are what the user sees**: the order of the dots.
- **Clear Today Tabs asks the rules of Clear, not the list**: a Space whose only tab is on screen has nothing to clear.
- No item has a symbol, as in all our menus. The names of the folder menu are used where the command is the same.
- In the menu bar, "Reset Space" becomes **Reset Pinned Tabs** too.

### Keys

A key is printed only when the menu belongs to the Space that is open in the window, because the keys act on that one. On another
dot, and always on the board, there are no keys. A key the user has changed or removed is shown as it is now.

### A Space that is not open

The menu acts on the Space that was clicked, also when another one is open.

| Goes to the Space first | Stays where one is |
|---|---|
| New Tab, New Folder, Edit Theme; New Space goes to the new one | icon, themes, Collapse Pinned, Reset Pinned Tabs, Clear Today Tabs, Copy All Links, Move Left, Move Right, Delete Space... |
| Rename from a dot | Rename on the board: the name is edited in the head of its column |

- **On the board** the commands that go to the Space bring a browser window to the front: the one used last, a new one when none is
  open. Private windows never count. Delete asks on the Library window.
- Return in the board's name field saves, Escape keeps the old name, as in the sidebar.
- "On screen" in Clear Today Tabs means in any window.

## The row

From leading to trailing: the icon button, the themes, the Edit Theme button.

| Part | Value |
|---|---|
| Menu | 272 wide; 296 when the Space has a custom theme, in use or kept. No other width |
| Row | 34 high, no highlight of its own |
| Leading edge | the icon button starts where the items' text starts (19 from the menu's edge) |
| Trailing edge | the Edit Theme button ends 19 from the edge, where the arrow of Profile > ends |
| Both buttons | 24 x 24, corner 6, fill `controlFill1`, symbol 14; pointer and pressed as other small buttons |
| Themes | circles of 18, 6 between. Each takes clicks in 24 x 24, so there is no dead space between them |
| Between a button and the first or last circle | 12 |
| Edge of a circle | 0.5, black at 28 %, in dark white at 30 % |
| Selected | a ring in `primaryText`, 1.5 wide, 2 away from the circle |
| Keyboard focus | `focusRing`, 3 wide, 2 away, on circles and buttons; drawn over the neighbors. On the selected circle it takes the place of the thin ring |

The width is the sum: 19 + 24 + 9 + 24 for each circle + 9 + 24 + 19. The space is even in every version, so a longer row makes the
menu wider and never the circles closer. The items below do not decide the width: the longest, "Copy All as Markdown
Links", fits, and a long profile name stays in the submenu.

### Icon

The button shows the Space's icon: the symbol, the emoji at 14, or for a Space without an icon the dot of the bottom bar (1). A click
closes the menu and opens today's icon choices in the same place (1), including None and **Emoji...**.

### Themes

| Place | Name | Circle in light | Circle in dark |
|---|---|---|---|
| 1 | Default | `#F2F0EE` to `#E4E1DD`, with a line | `#88888D`, with a line |
| 2 | Dune | the theme's light colors | `#8F7944` |
| 3 | Mist | the same | `#5A80AA` |
| 4 | Paper | the same | `#8E867A` |
| 5 | Sage | the same | `#64896D` |
| 6 | Blossom | the same | `#A96A92` |
| 7 | Indigo | the same | `#716CBE` |
| 8 | Custom | the first two colors of the Space's custom theme | the same |

- **Default** is always first, so there is always a way back. It takes the Space's own theme away. The line, 1.5 wide from the lower
  leading to the upper trailing side, says "none" and tells it from Paper, which is almost the same color (1). Black at 50 %, in
  dark white at 75 %.
- **2 to 7 are the six families of the first run** (`SpaceThemeCatalog.families`), in its order. A click takes the version for the
  look the Mac has now (1). A circle is selected when the Space has either version of the family. Today's "Paper" is Paper, light;
  today's "Dusk" is Mist, dark: both stay selected where they are in use.
- **In dark the circles are lighter than the themes** (1). The real dark colors are so close to the menu and to each other that they
  could not be told apart. Each circle runs from the color above to the same color at 68 % over the theme's darkest one.
- **Custom** is a theme that is none of the others. It is there once the Space has one, and selected while it is in use.
- **A custom theme is not lost by a click.** When another circle is picked, Default included, the Space keeps its last custom theme:
  its circle stays at the end of the row, not selected, and a click brings the theme back exactly as it was
  (`space-menu-custom-kept`). It goes only when the user makes a new custom theme, which takes its place. Opening the editor and
  closing it without a change makes none. Each Space keeps one, its own.
- **Stored data**: a Space gets one optional value, its last custom theme. It is kept across a restart. Data without the value reads
  as "none kept"; a Space whose custom theme is in use today shows it as before.
- A click picks and closes the menu, as every item does (1). The Space changes with its usual crossfade.

### Edit Theme

Symbol `slider.horizontal.3`. A click closes the menu and opens the theme editor at the Space's name, as today. For a Space that is
not open, Arkt goes to it first (1). The editor starts with the theme in use.

## Keyboard

| Key | In the row | In the items |
|---|---|---|
| Down, Up | Down goes to New Tab, Up to the last item, as in every menu | as in every menu; Up from New Tab enters the row |
| Left, Right | to the next control; stops at both ends (1). In a right-to-left layout the row is mirrored and the keys follow what is seen | Right opens Profile > |
| Return, Space | presses the control | as in every menu |
| Escape | closes the menu, nothing changes | the same |
| Letters | go to the item that starts with them | the same |

- The focus enters at the selected circle, and at the icon button when none is selected (1). It moves over all controls: icon, themes,
  Edit Theme.
- Moving the focus changes nothing. Only Return, Space or a click picks.
- The ring shows only after a key was pressed. When the pointer moves over an item, that item takes over and the ring goes.
- When the menu closes, the focus returns to where it was before.

## VoiceOver and tooltips

| Control | Role | Name | Value |
|---|---|---|---|
| Icon | button | Icon | the icon's name: "Star", the emoji's own name, or "None" |
| The circles together | radio group | Theme | |
| A circle | radio button | Default, Dune, Mist, Paper, Sage, Blossom, Indigo, Custom | selected or not selected |
| Edit Theme | button | Edit Theme... | |

The menu itself is named after the Space: "Work, Space Options" (1), so that on a dot it is clear which Space it is about. Every
control has its name as the tooltip, after the system's usual delay. The colors are never the only sign: each has a name, the
selected one a ring, Default a line.

## Reduce Motion, Increase Contrast

- **Reduce Motion**: nothing in the menu moves. Rings appear and go at once, always. The Space's own crossfade follows its rule.
- **Increase Contrast**: both buttons and every circle get the 1 pt `increasedContrastEdge` (`space-menu-contrast`).
- The menu's material, corner, separators and highlight belong to the system. The highlight is the system accent, never mustard.

## Tests

- The row's width for seven and eight circles; equal space between them; the leading edge equal to the items' text.
- Selected circle: no theme, each family in both versions, a custom theme.
- With a custom theme in use, pick another circle, then Default: the custom circle stays, not selected. Restart: still there. Click it:
  the theme is equal to the first one in every value. Then make a new custom theme: only the new one is left. Open and close the
  editor without a change: the kept one stays. Another Space does not show it.
- Stored data from before this value opens without an error and without a kept theme.
- Clicking in a circle's 24 x 24, and between two circles, always picks the nearer one.
- Every command on a Space that is not open: it changes that Space, and goes there only where the table says so.
- Each "off when", both ways. Clear Today Tabs with only a tab that is on screen; Move Left and Move Right at both ends.
- Keys on the open Space, none on another dot or the board, and a changed key.
- Copy All Links with folders and a split, and its Option version. New Space from the first of three Spaces becomes the second.
- The board's menu has no Collapse Pinned. With no browser window open, New Tab from it opens one.
- Names, values and order for VoiceOver; Left and Right in both layout directions.

## Screens

- `space-menu-overview`: the menu, from the keyboard, with a custom theme, with more than one profile
- `space-menu-header`, `space-menu-dot`, `space-menu-board`: the three places. On the dot and the board the clicked
  Space is not the open one, so there are no keys
- `space-menu-keyboard`: focus on Sage, Mist selected
- `space-menu-custom-kept`: Mist in use, the custom theme kept
- `space-menu-custom`, `space-menu-profile`, `space-menu-contrast`
