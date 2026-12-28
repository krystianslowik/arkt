# Previews design

> **Partly replaced on 2026-12-25** by [`design/look-2027`](../look-2027/README.md): the preview's corner goes from 12
> to 16. It gets no tail. Text and icons start and end 16 from the card's edge (12 in the pictures here), the line above the
> footer and the picture 10.

Hover previews for pinned and Favorite sites, and link hover cards (#650): a side card with a native list of the
site's items, read from the open signed-in tab, and a snapshot of the tab when that fails. Prototype:
[`prototype.html`](prototype.html), states `#<mail|calendar|link|empty|long|fallback|settings>[&dark][&rm][&shot]`.
Screens: `screens/previews-<state>-<light|dark>.png` (2x). Site names, people and mail are synthetic.

Everyday chrome: system font, `surfaceBrand` card, `overlayShadow`. No mustard anywhere: a preview has no primary
action (a click opens the tab). The unread count is a graphite capsule with porcelain text (porcelain with graphite
text in dark), as in the extensions design. Picked over B (snapshot card for every site) and C (compact callout);
B's snapshot is kept only as the fallback.

## The card

| | Value |
|---|---|
| Placement | 8 pt to the right of the sidebar, top aligned with the hovered row or tile |
| Width | 340 pt; corner radius 12 |
| Header | site glyph 16 pt, title 13 semibold, unread capsule (11 semibold, radius 8), account or summary in 12 secondary, trailing; padding 10 / 12 / 8 |
| Rows | up to 4 items, padding 7 / 12; the first row is highlighted with `sidebarItemBackground` |
| Mail row | 6 pt unread dot, sender (semibold), subject (primary), first line (secondary 12), time (11.5 secondary, tabular). The time is never cut; a long sender gives way |
| Calendar row | 3 pt bar in `sidebarForeground`, start and end times (66 pt column), title (semibold), place (12 secondary); next 3 events |
| Footer | 1 pt `sidebarDivider` above, "Click a row to open it in the tab", 12 secondary |
| Link card | 300 pt wide: snapshot 150 pt high (radius 8, 1 pt `cardBorder`), title (semibold), description (12 secondary), site glyph and host |
| Snapshot fallback | same card and header (instead of the count "Updated just now" for a tab on screen, else "Picture of the tab"), a 200 pt high picture of the pinned tab, footer "Click to open the tab" |

## First supported sites

One mail site and one calendar site, each with its own reader. Documents and design files come later and have no
switch until they ship. For a supported site whose reader fails (the page changed, or the tab has not loaded the data
yet), the card shows the snapshot fallback instead of an error.

## States

| State | What it shows |
|---|---|
| `mail` | pointer on the mail Favorite: 12 unread, four messages |
| `calendar` | pointer on the calendar Favorite: the next three events |
| `link` | pointer on a link in the page: the link card |
| `empty` | no unread mail: "Inbox zero" and "No unread mail", with no count in the header |
| `long` | 9,999+ unread, a 60-character sender and a 100-character subject, both truncated on one line |
| `fallback` | the mail reader failed: the card shows a snapshot of the pinned tab |
| `settings` | the Previews group in Settings |

## Behavior

- Sidebar previews open after 500 ms of hover on a row or tile. Moving to the next row within 300 ms moves the card
  without a new delay.
- Dismiss when the pointer leaves both the row and the card for 150 ms; Esc closes it.
- Click a row in the card: the pinned tab opens on that item. Click the header: the tab opens.
- Link cards open after 800 ms of hover over a link. Holding Shift shows the card at once, with no delay.
- The Settings pop-up "Show link previews" has two choices: "After a short pause" (default: 800 ms, or at once with
  Shift) and "Only with Shift".
- The link snapshot comes from a background render of the link target with no cookies beyond what the page already
  sends; nothing leaves the Mac.
- Longest: names and subjects truncate with an ellipsis on one line; counts above 9,999 read "9,999+".
- Smallest window: the card flips to the left edge of the content card if it would cross the window's trailing edge.

## Settings

A "Previews" group: Mail, Calendar and Links, each a switch (graphite when on, as in `design/settings`), and the
"Show link previews" pop-up. Copy: "Built from tabs you already have open. Nothing is fetched for a preview."

## Motion

| Moment | Motion | Reduce Motion |
|---|---|---|
| Open | opacity 0 to 1, translateX -4 to 0, scale 0.98 to 1, 0.18 s `firmFast` | opacity only, 0.15 s |
| Move to another row | the card moves with the row, 0.15 s ease-out, no new entrance | jump |
| Close | opacity to 0, 0.1 s | same |

## VoiceOver and keyboard

- The hovered row or tile gets a custom action "Show preview".
- The card is a popover labeled "Mail preview" (or "Calendar preview", "Link preview") with a list of items. Each item
  is a button, for example "Hut warden, Second hut water is back on, 9:41, unread".
- The snapshot fallback reads as "Mail preview, picture of the tab", with ", updated just now" only for a tab on
  screen; the card's header button opens the tab.
- Cmd-Option-P opens the preview for the focused row from the keyboard.
- One popover at a time: a pointer that rests on a row closes no popover the user opened, Cmd-Option-P does. The card
  lies above a question of the page, which waits until the card is gone.

## Answered questions

1. Direction: A, side card, with B's snapshot as the fallback when a site's reader fails.
2. First supported sites: one mail site and one calendar site. Documents and design files later.
3. Link previews: both. After an 800 ms hover by default, and at once while Shift is held; "Only with Shift" is the
   other choice in Settings.

## What is built (#650)

The cards of pinned sites and Favorites. Link cards are not built yet.

| Kind | Site | What the card shows today |
|---|---|---|
| Mail | `mail.google.com` | a picture of the open page |
| Calendar | `calendar.google.com` | a picture of the open page |

- **Why a picture:** a reader is a small script that runs in the open page. The engine cannot run one yet, and none is
  written, because it must be tried on the real site first. The list cards are built and tested with made-up replies;
  a site's `script` in `SitePreviewSite.all` turns them on.
- **What counts as open:** the page a pinned tab or Favorite shows now, over https and on exactly that host. A pin that
  is closed, asleep or went to another site has no card, and neither has a tab under Today. Nothing is loaded for a
  card.
- **No picture and no items:** no card.
- **Private windows** have no cards.
- **Smallest window:** the card is moved back inside the window, over the sidebar if it must be (1).
- **View > Show Preview** (Cmd-Option-P) works on the sidebar row or tile with the keyboard focus. Arrows choose an item,
  Return opens it, Esc gives the keyboard back.
- An empty calendar says "Nothing planned" and "No events coming up" (1).
- The switches are in Settings > General, after the links (1), and both are on from the start (the maintainer's choice,
  2026-12-28). Someone who never touched them gets them on; a saved "off" stays off. A card shows the mail to anyone who
  sees the screen, so who does not want that turns it off. Links have no switch until the link cards ship.

(1) Chosen while building; not in the drawing above.
