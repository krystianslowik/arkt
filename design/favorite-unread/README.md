# Unread counts on Favorites

A mail, calendar or chat site that is a Favorite shows how much is unread (#338, BH-051). One drawing, no versions; choices
of the designer that the maintainer can still change are marked (1). The look is
[`design/look-2027`](../look-2027/README.md). Prototype: [`look-2027/prototype.html`](../look-2027/prototype.html), states
`#<state>[&dark]`. Screens: `screens/<state>-<light|dark>.png`. All names are invented.

## The count

| Part | Value |
|---|---|
| Place | the tile's bottom trailing corner, 3 from both edges (1). The top trailing corner belongs to the close button, so the count stays visible under the pointer |
| Size | 16 high, at least 16 wide, 4 on each side of the text, corner 6 |
| Text | 11 semibold, digits of equal width; 1 to 99, then "99+" |
| Color | graphite with porcelain text; over a dark Space porcelain with graphite text. No mustard, no red |
| Order | above the site's icon; "99+" covers its lower corner on a narrow tile (52). The icon does not move |

- **No count, no badge.** 0, a title without a count, or a closed page show nothing. Arkt reads the count from the title of a
  page that is open; it never loads a page to learn it. So the count goes when the Favorite is closed.
- **Same in every state** of the tile: rest, pointer, pressed, current, keyboard.
- **A Split View Favorite** shows no count (1): its tile holds several pages.
- **Changes have no motion.** A count is information, not an event. The tile's width and the grid never change.
- **Increase Contrast**: nothing extra, the badge is solid.

Which sites, and how each writes its title, is in #338. The formats have to be checked on real pages before the build is done:
some sites put the number first, others after the name of the folder.

## Setting

Settings > Appearance, group Sidebar, first row: **Show unread counts on Favorites**, "For mail, calendar and chat sites whose
title carries a count." One switch for all sites, on (1). #338 names two switches, for X and WhatsApp only; one that covers every
site is easier to understand. The row appears together with the counts, not before.

## Accessibility

The tile keeps its name; the count joins what VoiceOver says about it: "Mail, Favorites, loaded, 3 unread". "99+" reads "more than
99 unread". A change is not announced by itself.

## Screens

| State | Shows |
|---|---|
| `favorite-unread` | three columns: 3, 12 on the current Favorite, 99+ under the pointer with the close button, none, 99+, none |
| `favorite-unread-four` | four columns, a dark Space in both appearances |
| `settings-unread` | the switch in Settings > Appearance |
