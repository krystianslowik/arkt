# Look 2027

One look for the controls, popovers, dialogs, messages, Settings, pages without a page, the command bar, the Little Arkt lookup
and the Library. The maintainer picked **1A, 2A, 3B, 4A, 5A, 6B, 7A, 8A on 2026-12-25**, each from two directions. The picks were
drawn separately; this folder draws them together. Part of #304. It replaces values in older designs (see "What this
replaces"); where an older design and this one disagree, this one is right.

| Group | Pick |
|---|---|
| 1. Icon buttons | A: soft square, no fill at rest |
| 2. Popovers | A: solid panel with a tail that points at its button |
| 3. Text buttons and pickers | B: soft rectangles, no pills |
| 4. Messages over the page | A: one card at the top leading corner, the rest wait |
| 5. Settings that do not work yet | A: not shown as rows; one quiet "Coming later" line |
| 6. Pages without a page | B: the card in the Space's color, large title at the bottom |
| 7. Little Arkt lookup | A: the command bar's look. Both got new measures on the same day |
| 8. Archive | A: a section of the Library window |

Prototype: [`prototype.html`](prototype.html), states by hash `#<state>[&dark][&contrast]`; with no hash it lists them.
Screens: `screens/<state>-<light|dark>.png`, 2x. Some `page-*` screens are 1x to 1.5x: their gradients need full color,
and each file stays under 400 KB. Synthetic data only.

**The main button is graphite.** The maintainer picked this on 2026-12-25: "graphite wins". Graphite on light, ivory on
dark; mustard stays for the logo and highlights. Picked over mustard with an edge and a darker mustard
(`directions/main-button-<light|dark>.png`).

**Corners and padding.** The maintainer asked for real squircles, measured, the same everywhere, and picked the middle one
of three measured sets on 2026-12-25: "B is ok" (`directions/measures-<light|dark>.png`).
The sizes sit in one file in the code.

## Shared values

All in points. Everyday chrome: the system font, one main button for each surface, mustard only for highlights.

**Corner = half the height minus 6. Side padding = half the height minus 2.** So a control centered in a larger one always
has the corner of the outer one minus the gap, and the two curves run parallel.

| Size | Height | Corner | Text | Side padding | Icon | Icon to text | Between | Least width |
|---|---|---|---|---|---|---|---|---|
| Small | 24 | 6 | 12 semibold | 10 | 12 | 4 | 8 | 48 |
| Normal | 28 | 8 | 13 semibold | 12 | 14 | 6 | 8 | 64 |
| Large | 32 | 10 | 14 semibold | 14 | 16 | 6 | 8 | 72 |
| First run | 40 | 14 | 15 semibold | 18 | 18 | 8 | 8 | 96 |
| Icon only | 24, 28, 32 | 6, 8, 10 | | square | 12, 14, 16 | | 2 | |
| Row | 32 | 10 | 13 | 10, or 4 beside a control | 16 | 10 | | |
| Bar | 36 | 12 | 13 | 12, or 4 beside a button of 28 | 14 | 8 | 2 | |
| Panel | any | 16 | | 6 around rows, 16 in a card or form, 20 in a dialog | | | | |

- **First run**: the maintainer picked 40 high, corner 14 and padding 18 on 2026-12-25, only there, because smaller buttons
  look lost under its headline. Large (32) is part of the picked set, but no button uses it now; it is built when one does.
- The side with an icon has 2 less. The arrow side of a picker has 4 less.
- Other heights follow the rule: the address field and sidebar rows of 34 have 11. Rows in panels always have 10 (16 minus
  6), also at 34 (command bar, lookup) and 44. Library rows of 44, Settings groups, recessed lists and Favorites have 12. The toolbar's 32 x 24 has 6.
  Key caps, chips and tags have 6. The page card keeps 10.
- **Text** sits with its capitals in the middle: baseline = (height + cap height) / 2, rounded to a device pixel. One
  baseline for a size, whatever the word.

**The curve** is the system's continuous corner, never a circular one, for fills, edges, focus rings, shadows, masks and the
tail's panel:

- a layer: `cornerCurve = .continuous`;
- a path (edge, ring, `shadowPath`, mask): `Path(roundedRect:cornerRadius:style: .continuous).cgPath`. The rounded
  rectangles of `NSBezierPath` and `CGPath` are circular and not used. `ShadowPathLayer` uses one today and changes;
- a ring or edge outside a shape has the shape's corner plus its distance. The tail is part of the panel's one path, so
  edge and shadow go around both.

The curve needs 1.53 times the corner on each side. All sizes have that except the 36 bar, which is 0.34 short; the system
shortens the curve there. The prototype draws the same path.

| What | Value |
|---|---|
| Fill steps | light graphite `#0E0F10` at 5, 10, 15, 20 %; dark `#FAFBFF` at 7, 13, 18, 23 % (named 0 to 3 below) |
| Text sizes | 15 semibold title, 13 row (medium) and body, 12 caption and small button, 11 key cap. 24 semibold only in group 6, 17 only in the field of the command bar and lookup |
| Panel | light `#FAF9F5`, dark `#262927`, `overlayShadow` with its 0.5 edge |
| 36 bar | the same panel, `toastShadow`. A toast keeps its Space tint (`AlertTokens.toastSurface`) |
| Red | text on a bare surface: `destructiveText` (`#B3261E`, `#FFAAA2`). On a button's fill: `#A3211A`, dark `#FFC9C4` |
| Focus ring | `ShellTokens.focusRing`, 3 wide, starts 2 away from the control with the surface showing in the gap; the same on every control, light and dark. In a 36 bar it starts 1 away, so that it ends at the bar's edge and never crosses it (`messages-reload`). Between icon buttons that stand 2 apart it lies over the neighbor, drawn on top and never clipped. A row in a scrolling list and a segment of a split button have no room outside: there it lies on the inside edge. Text fields keep the system ring |
| Increase Contrast | fills stay; each filled control, chip, key cap, bar and panel gets the 1 pt `increasedContrastEdge` |

**Main button.** The fill follows the text tone of the surface it lies on, not the system setting:

| Surface | Rest | Hover | Pressed | Text |
|---|---|---|---|---|
| Light: dark text | `#202321` | `#303431` | `#000000` | `#FAF9F5` |
| Dark: light text | `#FAF9F5` | `#FFFFFF` | `#DEDDD8` | `#202321` |

Lowest contrast over the three states: text 12.0 light, 11.7 dark; the shape on a panel 12.0 light, 10.8 dark; the shape on
4,096 Space colors 3.94 at rest, 3.14 under the pointer, 4.1 pressed (it needs 3.0).

It must stay the only heavy thing (`dialogs`, `window-indigo`):

- Beside a switch that is on, which has the same color: the button is larger and has a label, the switch is 32 x 20.
- Beside a segmented control (`first-run-theme`): the chosen segment is a raised plate in the surface's own tone with normal
  text, never graphite or ivory.
  In `first-run-theme` the build keeps three things the picture leaves out: the small window shows its window buttons,
  Favorites and the Space's name; the color's name stands below the swatches; the Space's name keeps its size of today.
  The small window has the picture's soft shadow (`0 1px 4px`, 10 % black).
- With a destructive button: that one keeps the light fill with red text, never a red or graphite fill. A dialog that
  destroys something has no main button.
- On a page without a page: the second button is a plate, porcelain in light and in dark the grey of every other second
  button.
- In a window whose page can have a main button, the sidebar has none. "Restart" in the update banner is a small plate.

### Order of buttons

The maintainer picked this on 2026-12-25: "the action button always on one side and cancel always on the same side, so it is
consistent and not random."

**The action is always the last button of its group, on the right. Cancel stands directly left of it. Anything else stands
left of both.** It holds for every group: at the right edge, centered, or at the left edge as on a page without a page.

- **Action**: what the question or the surface is about, also when it is red (Cancel, Delete). Only the action can be the main
  button. **Cancel**: whatever leaves things as they are: Cancel, Not Now, Skip, Dismiss, Close, Stay, Block, Keep. **Extra**: a second
  way on, or a link.
- **Stacked**, when the buttons do not fit side by side: action on top, then extra, cancel at the bottom, as macOS does.
- **Keys**: Return is the action. A destructive action has no Return; there cancel may have it, as today. Escape is cancel. Tab
  follows what one sees: left to right, and top to bottom in a stack. Permission questions keep having no Return.
- **Not in a group**: the round or square close mark (x) of a card, bar, toast or chip keeps its corner, always the trailing
  one, except on the sidebar banner. A popover's footer has one button at each end: the one that leads elsewhere at the
  left, the one that does something at the right.
- **Right to left**: the group is mirrored. The app has no such language today; the infobar and the dialog's checkbox already
  mirror. A system alert keeps the system's order.
- **In code** each button has a role (`action`, `cancel`, `extra`) and one shared group places them. The order in which a caller
  writes them does not matter.

| Place | Left to right | Today |
|---|---|---|
| Sheets and alerts with two answers: Clear Archive, Reset Settings, Reset All, turn off or remove an extension, Review Permissions, delete a Space, quit, quit unsaved, restart (#1192), page `confirm` and `prompt` | Cancel, action | right |
| Data could not be opened | Show Data Folder, Quit, Try Again | right |
| Blocked download | Keep Anyway, Show in Finder, Delete Download | right. Return stays on Delete Download, the safe answer |
| Crash report question | Always Send, Don't Send, **Send** | changes: Don't Send, Always Send, Send |
| Leave this page? | Stay, Leave | changes: Leave, Stay with Stay as the main button. Leave loses what was typed, so it is red and has no Return; Stay keeps Return and Escape |
| Permission question, two answers | Block, Allow | right; new as a row, today always stacked |
| Permission question, three answers, stacked | Allow while visiting, Allow this time, Never allow | right; Tab changes, today it starts at the bottom |
| Message card, status line | link, the engine's Cancel, the engine's OK, then the close mark | changes: OK, Cancel, and the link on either side. Tab sharing: Share this tab instead, Stop sharing |
| Shortcut conflict, app and extensions | Keep Existing, Use | right. Changes: neither is the main button. Return stays on Keep Existing (#590), because Use takes the shortcut from another command |
| No Space yet | New Space, **Import** | changes |
| Page quit, also in Little Arkt and Peek | Close Tab, **Reload** | changes |
| Tab elsewhere | **Move Here** | one button |
| First run | Not now, Skip, Start fresh or Skip tour; then the action | right. Back and Skip setup are links at the window's edges |
| "Skip setup?" in the first run | Cancel, Skip setup | right |
| Import sheet | Cancel, **Import**; at the end Done, **Retry**, or only Done | right |
| Restore pages | Dismiss, **Restore 12** | right |
| Edit Pin | Use Current, Cancel, **Save** | right |
| Space Emoji | Cancel, Set Icon | right |
| Page info footer | Site Settings, Reset Permissions | changes: the other way round |
| Downloads popover footer | Show Library, Clear | right |
| Download row: unsafe, done, failed | Review, Keep, Delete; Show in Finder, Open; Retry | right |
| Banner popover in the sidebar | Dismiss, action | changes: action, Dismiss |
| Update banner, toasts | one button | right |
| Little Arkt top bar | copy, **Open in** | right |
| Archive first-use banner | Got It, Open Settings | right |
| Library footer, Archive | Clear Archive, count, **Restore 3 Items** | right |
| Library footer, Downloads | Change beside the path; Clear List at the right | right |
| Extension details in Settings | Options, Keyboard Shortcuts, Remove | right. Remove is the action, red, no Return |
| Settings rows | one button; "Save files to" has its picker, then Choose | right |
| Engine's install sheets | Cancel, action; three answers as above | changes for three, with the engine build |

**No pills.** A button, picker, chip, tag, key cap or 36 bar is never a capsule. Round shapes stay only where the shape is
the control's meaning or the thing is a mark: switches, color dots, swatches, progress, traffic lights, and the Peek's
three circles (`docs/design/peek.md`), which float outside the card. The first run loses its pills too; "Every place"
lists what stays round.

## 1 and 3. Buttons and pickers (`controls`, `controls-contrast`)

Icon and text buttons share corners, steps, ring and timing. A text button starts one step higher, because it needs a
shape at rest.

| Kind | Size | Rest | Hover | Pressed | Off |
|---|---|---|---|---|---|
| Icon | 32, corner 10; 28, corner 8 | none, glyph `icon` | step 1, glyph `primaryText` | step 2, glyph at 0.92 | 38 % |
| Icon, toolbar | 32 x 24, corner 6 | same | same | same | same |
| Icon, small | 24, corner 6 | same | same | same | same |
| Text | 28 high, corner 8, padding 12, 13 semibold | step 1 | step 2 | step 3, scale 0.97 | 42 % |
| Text, small | 24 high, corner 6, padding 10, 12 semibold | step 1 | step 2 | step 3, scale 0.97 | 42 % |
| Text, first run | 40 high, corner 14, padding 18, 15 semibold | step 1 | step 2 | step 3, scale 0.97 | 42 % |
| Main | as Text | graphite or ivory | its hover | its pressed, 0.97 | step 1 fill, 42 % |
| Destructive | as Text, red for fills | step 1 | step 2 | step 3, 0.97 | 42 % |
| Quiet | as Text, medium | none, `secondaryText` | step 1, `primaryText` | step 2 | 42 % |
| Quiet, destructive | as Quiet | none, `destructiveText` | step 1, red for fills | step 2, red for fills | 42 % |
| Picker | 28 or 24, padding 12 / 8 or 10 / 6, 13 or 12 regular, up-down glyph 12 | step 1 | step 2 | step 3 | 42 % |

- **Order**: see "Order of buttons".
- An icon button that is **on** (a pinned extension) or whose popover is **open** keeps step 1.
- `icon` is black 60 %, white 66 %. Over a Space the sidebar keeps `sidebarForeground`.
- Hover fades in 0.12 s. Pressed is at once. Reduce Motion: no scale, fills only.
- A label never truncates: buttons that do not fit side by side stack at full width, 8 apart.
- **Key cap**, one style everywhere: 20 high, at least 20 wide, corner 6, 11 medium, step 1, no edge.

Lowest contrast on the panel, all steps: normal text 9.77 light, 5.55 dark; red 4.60 light, 4.83 dark.

## 2. Popovers (`window`, `window-popover`, `-popover-long`, `-extensions`, `-edit-pin`, `-downloads`)

- Panel, corner 16, padding 6 (a form such as Edit Pin: 16). The tail is 7 high and 22 wide at its foot and points at the
  middle of the control that opened it. The panel's edge is 10 from the control.
- The tail's middle keeps 26 from the panel's corner, and the panel keeps 8 from the window's edge. So the tail cannot come
  closer than 34 to the window's edge. A control nearer than that gets the tail at 34. Only the lock is: its middle is at
  about 25, so the tail points at the address field 9 beside it, and the whole field shows as open (step 1).
- Title 15 semibold, 16 from the panel's edge. Rows 32, or 44 with a second line, corner 10, hover step 0.
- **One edge.** Hairlines, pickers, row buttons and footer buttons all end 10 from the panel's edge; text starts at 16. The
  footer has small filled buttons, one at each end.
- One popover at a time. Escape, a click outside or a second click on its button closes it; focus returns to the button.
- With no room on its side the panel flips; the tail stays on the control. A long list scrolls between title and footer.
- Long names truncate at the end. A host loses whole labels from its start, so its domain stays; a domain too long on
  its own loses the end of its own label ("accounts-sign....com"). The tooltip and VoiceOver have the full host.
- The tail is for a popover opened from a control. Without a tail: menus, the tab switcher, the command bar, the lookup,
  and hover previews, which nobody opened.
- Opens in 0.18 s: opacity and scale 0.97 to 1 from the tail. Closes with opacity in 0.10 s. Reduce Motion: opacity only.

## 3. Dialogs (`dialogs`, `settings-dialog`, `library-clear`)

Today's content, order and keys. Corner 16 for sheets, anchored panels and alerts, padding 20; soft rectangles; the
destructive button has red text and never has Return.

The questions before Arkt quits: [`design/quitting`](../quitting/README.md) (#928, #975), states `quit-*`.

## 4. Messages over the page (`messages`, `-three-answers`, `-reload`, `-split`)

**The card**: 320 wide (or the page's width minus 24), corner 16, padding 16, 12 from the page's top and leading edges, in
the pane that asked. Never two questions at once.

- **Permission question**: the engine's title ("fieldguide.example wants to") at 12 medium in normal text, up to two
  lines, then what it wants at 15 semibold. Several wants are a list, one line each, in the engine's words; they are never
  joined into one sentence. The words and all answers are the engine's. Equal buttons, no main
  button, no Return, the 0.5 s input protection and Escape stay as they are. Two answers that fit stand side by side,
  Allow at the trailing end as in today's dialogs; otherwise they stack in today's order, Allow first.
- **Message** (today's infobar): the engine's icon, or today's icon for its kind, at 20 before the text; the text at 13
  with its links inside; below it the engine's buttons and its separate link as a quiet button, in the order of
  "Order of buttons". The close button is at the top trailing corner. The engine still decides when it goes.
- **Several waiting**: "1 of 3" and the edge of a second card (7 below). Order: permission questions, then messages,
  each in the order they came. A question answers something just done on the page, so it takes the place of an open
  message; the message waits and comes back after it. An open question is never replaced, and a message never replaces
  another. Whenever a card takes the place of another, its buttons are off for the same 0.5 s, so that no click meant for
  the old card reaches the new one. The same 0.5 s starts when the answers of an open question move (a strip or the find
  bar comes or goes). The engine can still end the one on screen. The count stands on the card's last line, leading, 12 in `secondaryText`, away from the close button;
  VoiceOver reads it ("1 of 3").
- **Status line**: a 36 bar with normal buttons above the card, for what must stay in sight: debugging, automation, and every infobar the
  engine does not let one close (tab sharing). It never waits in the queue. From the left: icon, text, the engine's buttons
  (tab sharing can have two), then the close button when there is one. It is as wide as it needs, at most 560 or the
  page's width minus 24. When less than 160 would be left for the text, the buttons go to a second line. Two status lines stack, 8 apart. A longer text
  truncates, with the whole text in the tooltip and for VoiceOver.
- **With the find bar**: the find bar keeps its place and size (372 x 36, top trailing, corner 12). When both do not fit
  side by side (page narrower than 728), the card and status lines start 8 below it.
- **Toast**: bottom center of its pane, 36 high, corner 12; longer (persistent) toasts keep their layout.
- F6 moves the keyboard into the card and back, as it does for infobars today; for permission questions this is new.
  On a question it starts on the answer that grants nothing (Block, Never allow); Escape is "not now".
- Kept from today: Tab past either end returns to the page, nothing shows
  while the page is in HTML fullscreen, each pane has its own, a hidden tab keeps its list. A page's JavaScript dialog keeps
  its place and dim, and lies above the cards.
- A popover the user opened (Edit Pin, the theme creator, page info) lies above the cards, also above one that comes later.
  VoiceOver says a card as it comes; answers under the popover are off until 0.5 s after it closes.
- In: opacity and scale 0.97 to 1 from the top leading corner, 0.16 s. Next card: a 0.12 s crossfade. Reduce Motion:
  opacity only.

Saving a password, choosing a device and the sheets a page waits for (sign-in, passkeys, paying, opening another app) are in
[`design/page-prompts`](../page-prompts/README.md).

**Engine step.** The engine reserves 40 for each infobar (`ArktInfobarRowHeight`) and draws its own copy of dialog buttons
and corners (extension install sheets). Until an engine with 0 reserved is built (not before 2027-01-06), infobars stay
a strip with the new small buttons. Permission questions become the card at once.

The hint in full screen is a bar of the same kind at the top of the screen: [`design/full-screen`](../full-screen/README.md)
(#613), states `fullscreen-*`.

## 5. Settings (`settings-general`, `-spaces`, `-shortcuts`, `-privacy`, `-dialog`)

Only rows that work. Under a pane's last group, 18 below, 12 pt `secondaryText`, at most 600 wide, not a control:

| Pane | Coming later |
|---|---|
| General | choosing what opens at launch, and automatic updates. |
| Spaces | profiles, and choosing where links open. |
| Appearance | light or dark websites, and sound effects. |
| Privacy | tracking protection, Safe Browsing, default site permissions and clearing browsing data. |
| Advanced | Picture in Picture for videos, and dragging the window from a page. |

The Spaces pane keeps its Spaces group: each row shows the icon, name and detail, without the profile menu that cannot be
used and without the sentence about it. Profiles, once each Space really has its own (#101), are drawn in
[`design/profiles`](../profiles/README.md), states `profiles-*`. General > Links keeps its four working rows, and #353
adds a fifth.

A row that works but is off for now (Send Crash Report) stays, at 42 %. When a feature arrives, its row appears and its
words leave the line; an empty line is not drawn. A group with no working row is not drawn. Top tabs and 680 wide stay.

`settings-shortcuts` shows the group "Hold a key" and the row "Search Menus..." (#561; the picture leaves out the dots); the rules are in
[`design/command-bar`](../command-bar/README.md), Commands.

## 6. Pages without a page (`page-welcome`, `-welcome-contrast`, `-crashed`, `-moved`, `-empty`, `-empty-small`, `-private`, `-private-blank`, `-colors`, `-small`, `-fit`, `-engine`, `-warning`)

The whole card takes the Space's theme, as the sidebar draws it. Title 24 semibold (line 29, tracking -0.24), at most 440
wide; one sentence at 13, 6 below; buttons 28, 16 below. Insets 30 sides and 28 bottom, 24 sides when the card is
narrower than 480. One large symbol at the top right, see below. A long title or host wraps; it never truncates.

| Page | Title | Sentence | Buttons |
|---|---|---|---|
| No Space yet | Welcome to Arkt | Bring your Spaces, pinned tabs and Archive over, or start fresh. | New Space, **Import** (when there is nothing to import: "Make a Space to start browsing." and only New Space, as the main one) |
| Page quit | This page quit unexpectedly | Something went wrong while showing <host>. ("this page" without a host) | Close Tab, **Reload** |
| Tab elsewhere | This tab is open in another window | Move it here to keep reading. | **Move Here** |
| Empty Space | Nothing open in <Space name> | Open a page and it shows up here. | **New Tab** |
| Private window without a page | Nothing open in this window | Open a page and it shows up here. | **New Tab** |

The first page after setup is built on these rules too: [`design/first-page`](../first-page/README.md) (#1050), states `first-page*`.

The maintainer confirmed the last two on 2026-12-25. Today both are a blank card. They follow every rule below: contrast,
wrapping, symbol, Increase Contrast. New Tab opens the command bar, as Cmd-T does. The private window's card has the window's own
backdrop (`PrivateBackdrop`), for both kinds, Incognito and Blank; only the symbol differs (`page-private`, `page-private-blank`). `page-empty-small` shows both on narrow cards, with a long
Space name. The closed pane of a split stays an empty card whose click reopens the page: no text, no symbol.

### The large symbol

The maintainer asked for "icons as huge watermarks" on 2026-12-25 and picked C of three: a large outline that fades into the
card (`directions/symbols.png`; A was a thin outline, B a filled plane). It is decoration; the text says everything.

| Page | SF Symbol | Weight | Strength |
|---|---|---|---|
| No Space yet | none: the Arkt mark, see below | | |
| Page quit | `bandage` | light | full |
| Tab elsewhere | `macwindow.on.rectangle` | regular | full |
| Empty Space, private window of the kind Blank | `square.dashed` | light | full |
| Private window of the kind Incognito | `eyeglasses` | medium | full |
| No connection | `network.slash` | light | full |
| Site not found | `signpost.left` | light | full |
| Certificate | `exclamationmark.shield` | light | half |
| Dangerous site | `exclamationmark.triangle` | light | half |
| Blocked | `nosign` | light | full |
| File missing | `doc.questionmark` | light | full |

- **Outline only**, never a filled variant. The line is about 6 % of the symbol's box on every page. The two wide symbols
  get a heavier weight, because they are scaled down more to fit the box.
- **Box**: a square with the side `b = min(540, 65 % of the card's width, room / 0.78)`. `room` is the distance from the
  top of the page's own area to the top of the title, minus 24. That area is the card, without the Toolbar when it shows.
  The symbol is centered in the box and scaled so that the longer side of the **drawn outline** is as long as the box.
  Not `NSImage.size`: that has empty space around the drawing, and the symbol would be 10 to 22 % too small.
- **Place**: 20 % of the box lies outside the area's right edge and 22 % above its top edge. The
  page's view clips it there, and so does the card's corner. The box always ends at least 24 above the title, however long
  the text is, so no text or button ever lies on it.
- **Low or narrow card**: when `b` is under 200 there is no symbol. That is a card narrower than 308, or lower than about 304
  with one line of title and sentence (`page-fit`). The same rule holds for split panes, Peek and Little Arkt.
- **Color**: `#0E0F10` on a card with dark text, white on a card with light text, at 24 %; 12 % on security warnings, which
  stay serious. A mask fades it along the diagonal: all of that at the top right, 12 % of it at the bottom left
  (CSS `linear-gradient(215deg, #000 25%, rgba(0,0,0,.12) 85%)` over the box).
- **Increase Contrast**: no symbol. **VoiceOver**: not an accessibility element. It takes no clicks. No motion; it appears with
  the card. A bar or message card over the page simply lies on top of it.
- **Right to left**: the box and its fade mirror, so it is strongest at the top left; the text mirrors
  too. The symbol itself does not flip, except `signpost.left`.

The prototype has its own drawings after these symbols; the app uses the system's. The comparison picture still has
a plus on the empty Space; it was dropped, because it looks like a button.

### The Arkt mark on the welcome page

The maintainer wants the logo on "Welcome to Arkt" and picked the real mustard mark on 2026-12-25, over the mark as a
one-color watermark: "I would take 2, but animated, once we finish the animations. For now simply 2."

- **File**: `design/brand/vector/arkt-mark.svg`, in its own colors, the same in light and dark. Full strength, no fade, no crop,
  no shadow. Its drawn part is 327 x 310, at 61, 83 of the 456 canvas; all sizes here mean the drawn part, not the canvas.
- **Size and place**: width `w = min(320, 50 % of the card's width, room / 1.2)`, with the same `room` as above. It stands
  `w / 4` from the top and from the right edge of the page's area, which is the clear space of the brand rules. So it ends at least
  24 above the title. Under 200 wide there is no mark: a card narrower than 400, or lower than about 390 with one line of
  title and sentence.
- **Increase Contrast**: it stays (`page-welcome-contrast`). It is the brand at full strength, not a faded decoration.
- **VoiceOver**: not an accessibility element; the title already says "Welcome to Arkt". It takes no clicks.
- **Right to left**: it moves to the top left; the mark itself never flips.
- **On the card's sand color**: measured along the outline, the mark has a median of 2.1:1 against the card in light
  (16 % of the outline reaches 3) and 5.2:1 in dark. It is a logo and carries no meaning the title does not, so 3:1 is not
  required; its dark folds keep the shape readable. The brand rules name porcelain or graphite as the main field; the
  welcome page's sand is an exception that came with this pick.
- **Later**: the maintainer wants it animated: the ribbon folds itself into this mark. The motion is approved
  ([`design/logo-motion`](../logo-motion/README.md)); when it plays is open ([`design/logo-places`](../logo-places/README.md), point 4). So the mark is a view of its own, at exactly this place and size, and the animation can take its
  place. No animation code now, and nothing moves.

### Colors, theme and behavior

**Contrast rule.** The card draws `ThemeContrast.drawn(theme)`: the same colors and text tone as the sidebar.

- Title and sentence both use `primaryText` of that tone. `secondaryText` is not allowed here: it falls to 3.62.
- The second button is an opaque plate (`#FAF9F5` or `#3E3F3D` by the tone; `#262927` nearly disappeared on Dune, and
  `#3E3F3D` is what Cancel and Skip show in dark) with a small shadow; hover and pressed lay
  steps 1 and 2 over the plate. A see-through fill is not allowed here: its label falls to 3.53.
- The main button takes graphite or ivory by the card's text tone, so it shows on every Space color. No edge, no shadow.

**Texture.** `ThemeContrast` measures the colors without the Space's texture, which darkens them. Where dark text would
fall below the target with it, this page draws the texture weaker, as strong as the text allows. The sidebar keeps its
texture and the shared rule.

Checked with a model of the rule over 4,096 single colors in light and dark: title and sentence at least 4.50 (7.00 with
Increase Contrast), focus ring at least 3.40. The model has no gradient, overlay or texture; the build needs a test over
the shipped themes with them.

Which theme: the Space of the tab. No Space yet: `SpaceThemeCatalog.defaultFamily` (Dune). A Peek: the Space of its
window. A private window: `PrivateBackdrop`. Little Arkt has no Space: its own frame surface and
ordinary buttons, because "Open in" is its main button.

Not kept from the old pages: the line "Your other tabs are not affected." and the entrance of a page that quits on screen.
New: "Move it here to keep reading.", and Return on Move Here.

Appears with the card, no entrance. The page's own first load is not part of this.

### Pages Chromium draws (`page-engine`, `page-warning`)

**Needs engine work, not before 2027-01-06, and not part of #1198.** Arkt has no page and no patch for these today; Chromium
shows its own. Drawn here so that they look like the others when their turn comes. The words are a first proposal.

| Page | Title | Sentence | Buttons |
|---|---|---|---|
| No connection | You're not connected to the internet | Check the network, then load <host> again. | **Reload** |
| Site not found | This site can't be found | Check that <host> is spelled right. | **Reload** |
| Certificate | This connection is not private | Someone could read or change what you send to <host>. | Details, **Go Back** |
| Dangerous site | This site may be dangerous | <host> was reported for tricking people into installing software. (by the kind of report) | Details, **Go Back** |
| Blocked | This page is blocked | An extension blocked <host>. (or who else did) | **Reload** |
| File missing | This file can't be found | It may have been moved, renamed or deleted. | **Reload** |

On the two warnings the safe way is the main button. The way on to the site stays behind Details, as in Chromium. "File
missing" is a local file opened as a page. A downloaded file that is gone has no page; it is a row in Downloads.

## 7. Command bar and Little Arkt lookup (`lookup`)

One panel for both, with one set of measures. The maintainer approved this version on 2026-12-25, after "it should simply be
even". It replaces every size and position of the bar in `design/command-bar` and of the lookup in `docs/design/little-arkt.md`; behavior, keys, order
and copy stay there. Pictures of every state: [`design/command-bar/screens`](../command-bar/screens/), with
`lookup` and `lookup-long`. The measures drawn on the pixels:
[`measured-bar.png`](../command-bar/measured-bar.png), [`measured-lookup.png`](../command-bar/measured-lookup.png).

Four numbers make all the spaces: **6** around the list, **10** inside a row and between its parts, **16** = 6 + 10 from the
panel's edge to any text or icon and above a header, **8** below a header.

| What | Value | Where it comes from |
|---|---|---|
| Width | 560, at least 24 free on each side of the window | |
| List inset left, right and bottom | 6 | the panel padding of group 2 |
| Row padding; icon to text; title to address; verb or shortcut to key cap | 10 | the row in a panel |
| Text and icons from the panel's edge, left and right | 16 | 6 + 10 |
| Titles, and the text in the command bar's field, start at | 42 | 16 + icon 16 + 10 |
| Panel corner, row corner | 16, 10 | 10 + 6 = 16 |
| Field | 48 high, text 17 regular | the magnifier of 16 has 16 above, below and before it |
| Row | 34 high | the sidebar's tab row; 9 above and below the icon, 7 above and below the key cap |
| Row title and address | 13 | |
| Time, verb and a command's shortcut | 12 | |
| Free space before the time, verb or shortcut | at least 16 | |
| Group header | 32 high, text 11 semibold | 16 above the capitals, capitals 8, 8 below. The first header is the same |
| Divider | 1 | then 16 to the capitals of a header, or 6 to a row when the list starts with a row |
| Key cap | 20 high, 22 wide, corner 6 | the symbol `return` in 12, 5 at its sides |
| Tag "Little Arkt" | 22 high, corner 6, 8 at its sides, text 12 semibold | 13 above and below, 16 before it, 10 to the text |

Heights are sums: typical list (9 rows, 5 headers) 521, recent (7 rows, 2 headers) 363, longest (16 rows, 5 headers) 765, longest with
menu commands (18 rows, 6 headers, #561) 859, lookup with 5 rows 231, with 8 rows 333.

- **Colors** are the command bar's tokens, light and dark with the system: `commandBarSurface` (solid under Reduce
  Transparency), `commandBarSecondaryText`, `commandBarTertiaryText`. The caret is `accentText`. The tag is mustard with
  graphite text. The `lookup*` tokens go away (their secondary text reached only 3.0).
- **Text** has its capitals in the middle of the field or row, on the device pixel grid. The placeholder starts where
  typed text starts, with the caret just before it: at 42 in the command bar, 10 after the tag in the lookup.
- **A row without a time or verb** keeps no space for one: a long title or address goes on to 16 from the edge.
- **Remove button** on a history row: the order is verb, key cap, cross. The cross of 10 ends at 16 from the edge; the key cap
  moves left and ends 10 before the cross, at 36. The click area of 20 is centered on the cross, so it reaches 5 into both
  spaces (`hover-*` in the command bar's screens).
- **The lookup** has no groups and at most 8 rows. An open tab says "Switch to Tab" there also when it is not selected.
  Behavior, keys and results do not change; it still has no open or close animation.

### Position

- **Command bar, top**: `(H - 520) / 2`, rounded, where H is the window's height; at least 48 and at most H / 3. It depends only
  on the window, never on the results, so the bar does not jump while you type. 520 is the typical list: that one sits
  in the middle. In a window of 1280 x 800 it has 140 above and 139 below. In a window higher than 1560 the limit H / 3
  holds, so the bar sits above the middle and stays near the eyes.
- **Command bar, sideways**: centered on the page area, which is the card, or both panes of a Split View together. With the sidebar
  hidden that is the window. A sidebar that slides over the page does not move the bar. When the page area is
  narrower than 608 (560 and 24 on each side), the bar is centered on the window. The left edge is rounded to a whole point.
- **Lookup**: the same rule on the screen's visible area, without the menu bar and the Dock, with 330 in place of 520, and
  centered on the screen. 330 is the longest lookup (333), so all 8 rows sit in the middle and a shorter one a little above.
  H / 3 holds from a visible height of 990.
- Resizing the window or showing the sidebar moves the bar at once, without motion.

### A list that does not fit

At least 24 stay free below the bar. When the list is longer, it scrolls, and the bar **ends 6 below a whole row**. The
height is set once for each list of results, with the list at its top. It does not change while the list scrolls, and
scrolling does not snap, so a row may be cut then; moving the selection always shows the selected row whole. When that
scrolls the list down, the row ends 6 from the bar's end. The scroller is 4 wide, with 1 on each side, inside the inset of 6: a small one of our own, because the
system's is wider than the inset and would lie on the rows. It
shows whenever the list is longer than the bar, not only while scrolling: `commandBarTertiaryText` at 70 %, ends round, at least 24
long, 6 from the divider and from the bar's end. It only shows the place; it cannot be dragged and takes no clicks.

| Window | Typical list, 9 rows | Longest list, 16 rows | With commands, 18 rows |
|---|---|---|---|
| 1280 x 800 | all | 13 | 12 |
| 640 x 420, the smallest | 5 | 6 | 6 |
| All rows fit from a height of | 593 | 1058 | 1246 |

### Measure the build

The numbers above were checked on the prototype's pixels, at 2x on the solid surface: insets of the selected row 6.0,
headers 16.0 above and 8.0 below (7.5 for the round S of "Search"), capitals in the middle of field and rows, right ends
at 16.0. SF Symbols and AppKit text have their own empty edges, so **the build must be measured the same way in the app**: a 2x
picture of the solid panel, distances between drawn pixels, not frames. Allowed difference: 0.5. An icon's outline may
start later than 16, but its middle is at 24.

## 8. Archive in the Library (`library`, `-selected`, `-filter`, `-clear`, `-first`, `-empty`, `-small`)

The Library window, 800 x 540. Its smallest size grows from 560 x 320 to 640 x 420, for Downloads and History too. Rail: **Archive, Downloads, History**, then Spaces and Boosts when they
exist; 176 wide with rows of 32, as today. The Archive shows its count. The filter button is before
the search field, only on Archive.

- **List** by day of closing: header 12 semibold with the date in `secondaryText`; rows 44, corner 12: tile 28, title 13
  medium, then "site, from Space" ("4 tabs, from Work" for a folder; ", auto archived" when so; "2 tabs, from Work" for a split,
  which keeps its own icon), the clock time at the end, because the header has the day. The Space is named in words instead
  of a colored dot.
  The recessed field and the 34 rows go.
- **Restore** is the one main button: small, on the selected row. A row under the
  pointer shows a small icon button for it instead. Return restores the selected row. Off when the item cannot be restored.
- **Several rows** (new; today only one can be selected): Shift and Command click, Shift-arrows, Command-A over the loaded
  rows. The row buttons hide and the footer shows "3 of 38 selected" and **Restore 3 Items**. Each item goes back to its own
  place; one toast, "3 items restored".
- **Footer** 44: Clear Archive... (quiet, red) leading, the count trailing.

Nothing of today's Archive window is lost:

| Today | In the Library |
|---|---|
| Live search of the whole Archive, accents ignored, tabs inside folders | the same, and ł, ø, æ and the like are found by plain letters (#1262), in the title bar field; Command-F |
| Folder opens to its matching tabs; match tint | the same; child rows 32, inset 50 |
| Filter menu (Space, Little Arkt, close type), native | the same menu |
| Chips with a remove button, Clear Filters | the same, corner 6, above the list |
| Restore, double-click, Return | the same |
| Clear Archive: footer, Window menu, sheet with the count and the hidden-by-filters line, toast | the same; the menu opens the Library on Archive first |
| First-use banner: Got It, Open Settings | the same, above the list |
| Pages load near the end of the list; the "Loading more" row | the same |
| "38 items", "3 results", "3 of 38 items" | the same |
| Footer: "The Archive could not be read.", "2 items could not be read"; VoiceOver announces the footer | the same |
| Error toast "The Archive could not be cleared."; Clear Archive off when empty | the same; a kept copy from before an update keeps it on (#1087, `design/archive-search/archive-search.md`, section 6) |
| No Archived Tabs, No Results | "No archived tabs", "No results": titles are sentences, and every part of the Library uses these words |
| Escape clears the search, then closes; Command-W | the same, as the Library does today |
| Tooltip with host, Space, close type and exact date; VoiceOver labels | the same |
| Opens unfiltered, focus on the list | the same, also when switching to the section |

Window > Show Archive opens the Library on Archive, and so does a click on the sidebar's Archive button, which has no
action today; its context menu (Clear Today Tabs, Clear unselected Today tabs) stays. Show Library still opens the section
used last. There is no second Archive window; its smallest size was 360 x 240.

The Library changes for this: the dot for unseen downloads goes only when Downloads is shown, not when the window opens; the
Archive section starts with the focus on its list; the search field works in it.

## Every place

One set for the whole app. "First run", "normal", "small" and "icon" are the sizes of groups 1 and 3; "panel", "row" and "bar"
are the shared corners. Sizes, corners, paddings, gaps and state colors come from one file, `Theme/ControlStyle.swift`;
no view sets its own.

| Place | Gets | Issue |
|---|---|---|
| Toolbar, sidebar bar, tab row close and audio, split close, toast and infobar close, banner close, private page rows, Extensions pins and rows, Downloads rows | icon | A |
| Archive, Downloads, Settings and dialog buttons, Extensions "Browse", Edit Pin Save and Cancel, Restore pages, Shortcuts (recorder, Set Shortcut, Keep Existing), Today's Clear, theme creator's color count | normal, or small inside a row or bar | A |
| Little Arkt top bar: "Open in" split, copy | normal split (main), icon | A |
| Pickers in Settings, page info, Downloads location; Settings segments | picker; the segment plate is one gap smaller than its track | A |
| Address field, search fields, Edit Pin, rename, dialog input, find field | field: corner by its height | A |
| Find, zoom, toast, link status, the "more" mark in the sidebar | bar, or small for the "more" mark | A |
| Key caps, chips, count badges, the "Little Arkt" tag, Today's Clear label | small corner | A |
| Sidebar rows, Favorites, folder rows, drop slots, Settings and Library rows, sidebar banner | row by its height; the banner's Restart is a small plate; a Favorite takes the bar corner | A |
| Site icons and tiles | small corner; 28 tiles as a normal button | A |
| Focus ring, Increase Contrast edge, shadows of all of these | follow the same curve | A |
| Page info, Extensions, Downloads, Edit Pin, theme creator with its presets and pad, banner popover | panel with tail; buttons and swatch frames as in A | B |
| Folder preview, hover previews, tab switcher, Shortcuts conflict panel | panel without tail; rows as in A | B |
| Dialog sheets, anchored panels, import sheet and its checkboxes, Space icon ("Space Emoji"), crash report question, download warning, extension removal | panel; normal buttons | B |
| Restore pages | panel, normal buttons, recessed list | B |
| Page JavaScript dialogs, permission questions, infobars | panel or message card | B |
| Peek card and Little Arkt window | keep the page card's and window's own corner, drawn with the same curve | B |
| The sidebar shown over the page | panel without tail | B |
| Split drop overlay, drag preview | the corner of what they stand for | B |
| Settings panes, Welcome, crashed page, moved tab, lookup, empty Space, private window without a page | groups 5 to 7 | C |
| The closed pane of a split | stays an empty card | C |
| Command bar | group 7 | C |
| First run and its import: buttons, option pills, light or dark segments, name field, key drawings | buttons of 40 (`first-run`, `first-run-theme`); options and the segmented control with a row's corner, no pills | C |
| Library and Archive: rail, list, filter chips, first-use banner, footer | group 8 | D |

**Stays round**, because the shape is the meaning: switches, the three Peek buttons, color dots and swatches, unread and
Space dots, progress bars and rings, the check mark discs in the first run, window buttons.

**Stays as it is**: the split handle, the sidebar's edge and the Peek's grabber (lines, not controls); the page card's corner
(the engine clips the page to it).

**Not ours to draw**: native menus; the Character Viewer; the video window (Picture in Picture), which the system and
Chromium draw; Chromium's own panels and pages. The engine's copy of the dialog buttons follows with the engine build. There
is no crash report window: Arkt asks in a dialog and lists reports in Settings.

"Space Emoji" is a system alert today, and so is the first run's one alert. Both become the shared dialog, B and C.

## Where mustard appears

Mustard is the logo and highlights. The main button had it until "graphite wins" (2026-12-25): its shape reached only 1.5 on
a light panel and 1.0 on a mustard Space. Text needs 4.5. A shape needs 3.0 only where it carries meaning by itself. Lowest value over rest, hover and pressed.

| Place | Text on it, light / dark | Shape, light / dark | Result |
|---|---|---|---|
| Tag "Little Arkt" | 8.4 / 8.4 | 1.8 / 7.8 | passes: the text is the meaning |
| Typing cursor, command bar and lookup | none | 1.8 / 7.8 | fails in light: `accentText`, 5.6 |
| Name field in the first run, line while editing | none | 1.8 / 8.4 | fails in light: normal text color, 15.1 |
| Check marks in the first run (options, counts) | mark 8.4 / 8.4 | 1.8 / 8.4 | passes: the graphite mark is the meaning |
| Eyebrow line and lock in the import (`accentText`) | 5.6 / 7.8 | none | passes |
| Archive search match, 35 % | 12.0 / 5.3 | 1.2 / 2.2 | fails: a 1 pt line under the match in `accentText`, 4.6 / 3.6 on the tint |
| Find in page, current match | 8.4 / 8.4 | 1.5 / 4.6 against the others | fails in light: a 1 pt edge `#A96E12`, 3.4. With the engine build |
| Find in page, other matches, 34 % | 12.8 / 8.2 | 1.2 / 2.2 against the page | fails: a 1 pt line under the match, `#A96E12` in light (3.4 on the tint), mustard in dark (4.6). With the engine build |
| Particles and drawings in the first run, the logo | none | decoration | not required |

The import sheet has mustard only in that eyebrow line; its checkboxes and progress bar are graphite and
ivory already. Spaces that look mustard use the person's own color, not this one.

## Accessibility

- Roles, labels, identifiers and keys of the existing controls stay. New: the message card is a group labeled with its title
  or text, value "1 of 3"; the "Coming later" line is static text; the selection count is announced when it changes.
- State is never color alone: on and open have a fill, off is dimmed and reported disabled.
- Reduce Transparency: the lookup is solid; everything else already is.

## What this replaces

| Old value | Where | Now |
|---|---|---|
| Buttons as pills (28 / 14, 24 / 12), hover lighter than rest | `docs/design/alerts-sheets-toasts.md` 3.2, 4.2, 5 and 6; `design/alerts-sheets-toasts`; `docs/design/settings.md` 4; `design/settings`; `design/archive-search` | groups 1 and 3 |
| Pictures of pills in every other design | for example `design/edit-pin`, `design/restore-pages`, `design/private-pages`, `design/sidebar-banner`, `design/library-history`, `design/clear-browsing-data` | groups 1 and 3; their layout and copy stay. A 22 button becomes 24 |
| Popover corners 10, 12 and 18 and no tail | `design/radius-scale`, `design/theme-creator`, `design/edit-pin`, `design/site-control-center`, `design/extensions`, `design/downloads`, `design/previews`, `design/tab-switcher` | 16; tail as in group 2 |
| Capsules of 36 for the find bar, zoom and toasts | `design/find-in-page`, `design/extensions`, `docs/design/alerts-sheets-toasts.md` 4.2 | corner 12 |
| Permission panel at corner 12; the infobar strip | `docs/design/alerts-sheets-toasts.md` 3.3 and 5 | the message card |
| Unbuilt settings shown disabled (decisions 4 and 6) | `docs/design/settings.md`, `design/settings` | the "Coming later" line |
| Key caps of 22 / 6 and 20 / 5 | `docs/design/settings.md`, `design/command-bar` | 20 / 6 |
| Command bar: 600 wide, corner 14, field 54 with text 20 or 22, rows 36 / 8, headers 26 and 20, top at 14 % of the window | `design/command-bar` before 2026-12-25, `CommandBarGeometry` | group 7 |
| The lookup in the old command bar's look: 766 wide, field 60, rows 50, top at 34 % of the screen | `docs/design/little-arkt.md`, `LittleArktGeometry` | group 7 |
| A separate Archive window | `design/archive-search` 2 and 9 | a Library section |
| Downloads popover with rows of 52 and a footer of 40 | `design/downloads` | rows of 44, footer with small buttons |
| Mustard main button, "one mustard pill per surface" | `design/brand` and every design that quotes it | "one main button per surface", graphite or ivory |
| Any other order of buttons, in text or pictures | every older design | "Order of buttons" |
| Circular corners in borders, rings and shadows | everywhere | the continuous curve |
| Rail order Downloads, History, Spaces, Boosts | `design/library-history`, `design/library-spaces`, `design/boosts` | Archive first |
| Crashed page with a tile, centered | `design/extensions` `surf-crashed` | group 6 |

## Decided while drawing

Not asked; the simplest answer that fits the picks. The maintainer can change any of them.

1. The find bar, zoom, toast and status bars are soft rectangles too (corner 12), so that a soft button does not sit in a pill.
2. One extra step for pressed text buttons, instead of the dimming in the separate drawing; a deeper red on fills.
3. Permission questions keep all of the engine's answers and words, so three answers stack. Two side by side have Allow at
   the trailing end.
4. Tab sharing, debugging and automation notices never wait behind a question. A question goes before a message, also
   one already on screen, which comes back after it. A question never replaces a question.
5. The message card moves below the find bar when both do not fit.
6. In group 6, normal text and opaque buttons only, for contrast. Dune when there is no Space.
7. In Little Arkt, a page that quit has no main button; "Restart" in the sidebar's update banner is not one either.
8. The Archive can restore several items at once. No other bulk action.
9. The Library is the only place for the Archive, so its smallest window is larger than both old ones.
10. The first run takes buttons of 40 (picked) instead of the website's pills (50), and graphite instead of mustard. The Peek's circles stay.
11. A click on the sidebar's Archive button opens the Archive; today the button only has a context menu.
12. The focus ring starts 2 away from every control, 1 in the 36 bars (decided by the project lead; it covers what #735 asks).
13. The page info tail points at the address field, 9 beside the lock, which is too near the window's edge.
14. In "Leave this page?" Leave is treated as destructive, and a shortcut conflict has no main button.
15. Which symbol stands for which page, the size rule, and no symbol at all with Increase Contrast. The Arkt mark stays.
16. In group 7: where the remove button ends, no motion when the window changes, no snapping, and how the scroller looks.

## Building it

Four issues, A first. A: buttons and pickers (1, 3). B: popovers and messages (2, 4). C: Settings, pages without a page,
command bar and lookup (5, 6, 7). D: Archive (8). A is #1196, B #1197, C #1198, D #1199.
