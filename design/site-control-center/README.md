# Site Control Center design

> **Partly replaced on 2026-12-25** by [`design/look-2027`](../look-2027/README.md): the maintainer picked 2A, "a
> solid panel with a tail that points at its button", and 3B, "soft rectangles, no pills". Replaced here: the corner
> of 12 (now 16), the panel without a tail, the 22 pt pop-ups (now 24) and the pills. The reload infobar becomes the
> message card (4A).

The Site Control Center (#651): one popover per site from the address pill, the page info panel grown into one
scrolling list. Prototype: [`prototype.html`](prototype.html), states `#<default|insecure|long|file|reset|changed>`,
each with `[&dark][&rm][&shot]`. Screens: `screens/site-control-center-<state>-<light|dark>.png` (2x). Hosts are
synthetic; `long` is a punycode host with 10 permissions and a large data count.

**This extends the page info panel (#582, `design/extensions` `surf-pageinfo`).** Same anchor (below the address
pill), same 330 pt width, same header and permission pop-ups; it adds Auto Picture in Picture, the data summary,
Reset Site and Site Settings. One panel, not two. Picked over B (tiles and a drill-in) and C (tabs).

Everyday chrome. Changes apply at once, so there is no Save or Done and no main button in the panel. Switches are
graphite when on (porcelain in dark), as in `design/settings`. The only primary is the existing reload infobar's
Reload (`changed`), raised when a change needs a reload.

## Layout

| Part | Value |
|---|---|
| Panel | 330 pt wide, radius 12, `surfaceBrand`, `overlayShadow`; anchored 12 pt from the sidebar's leading edge, below the address pill |
| Height | 300 to 552 pt, then the list scrolls with a 12 pt fade at the bottom edge |
| Header | 30 pt badge (radius 8, `sidebarItemBackground`) with the site glyph; host 13 semibold (a long one loses whole labels from its start; its domain stays, see `SiteText`); connection line 12 secondary with a lock or warning glyph; padding 12 / 14 / 10 |
| Sections | 1 pt `sidebarDivider` above each; section title 11 semibold secondary |
| Rows | 32 pt, padding 0 / 14, 16 pt glyph in `sidebarForeground`, label, trailing control |
| Site section | Auto Picture in Picture (switch, 32 x 20); Cookies and site data (count and size, chevron, opens the data sheet) |
| Permissions | every permission with a 22 pt pop-up (Allow, Ask, Block), radius 6, `sidebarItemHovered` |
| Footer | 1 pt divider above; buttons "Site Settings..." (leading) and "Reset Site..." (trailing), in the order of `look-2027`. The pictures still show the older order and "Reset site" |

## States

| State | What it shows |
|---|---|
| `default` | host, "Connection is secure", Auto Picture in Picture on, data summary, four permissions |
| `insecure` | "Not secure: this site has no encrypted connection" in primary text with a warning glyph (never red) |
| `long` | a long punycode host truncated; 10 permissions; the list scrolls past 552 pt with the bottom fade |
| `file` | a local file: "Local files have no site settings." and nothing else; internal pages open nothing (the pill is inert) |
| `reset` | Reset Site asks once: "Reset settings for fieldguide.example?" |
| `changed` | after a change that needs a reload: the reload infobar on the card, Reload as the one primary pill |

## Behavior

- Opens on a click on the lock or site glyph in the address pill. Esc or a click outside closes it.
- Keyboard shortcut: none yet. The proposed Cmd-Option-I is already Developer Tools (`MainMenu.swift`), so it is not
  used; the panel opens from the address pill and through VoiceOver until a free shortcut is chosen.
- Every change persists per host at once.
- Reset Site asks for confirmation: an alert over the panel, title "Reset settings for fieldguide.example?", body
  "Permissions and Auto Picture in Picture go back to their defaults. Cookies and site data stay.", buttons Cancel and
  Reset Site. Reset Site is a neutral button with a red title and has no Return key (as Clear Archive and Delete Space); Esc
  cancels.
  Proposed, waits for the maintainer (#1252): while the engine does not report Auto Picture in Picture, its row is hidden,
  the body is "Permissions go back to their defaults. Cookies and site data stay.", and focus starts on Cookies and site
  data.
- Site Settings opens Settings > Sites filtered to the host.

## Motion

| Moment | Motion | Reduce Motion |
|---|---|---|
| Open | opacity 0 to 1, scale 0.97 to 1, translateY -4 to 0, 0.22 s `firmFast` (the extensions panel values) | opacity only, 0.15 s |
| Reset confirmation | the alert fades in over 0.15 s with a dimmed panel behind it | same |
| Switch | the system switch animation | same |

## VoiceOver and keyboard

- The panel is a dialog "Site controls for fieldguide.example".
- Rows read "Camera, Block, pop-up button" and "Auto Picture in Picture, on, switch".
- Tab moves through the controls; focus starts on the first control.
- The confirmation is an alert dialog "Reset settings for fieldguide.example?"; focus starts on Cancel.
- Increase Contrast adds the 1 pt `increasedContrastEdge` to pop-ups and the panel edge.

## Answered questions

1. Direction: A, page info grown.
2. Keyboard shortcut: the proposed Cmd-Option-I collides with Developer Tools, so the panel ships without a shortcut
   until a free one is picked.
3. Reset Site asks for confirmation: yes, as drawn in `reset`.

## The data sheet: cookies and site data of one site (#651)

Opened by the row "Cookies and site data". It is the small sister of the Clear browsing data sheet
(`../clear-browsing-data/README.md`): same width (440), padding, note, button row and states, without a time range and
without checkboxes. Prototype: `../look-2027/prototype.html#site-data`, pictures in
`screens/site-data*-<light|dark>.png`. The point marked with (1) is the designer's choice.

| State | What it shows |
|---|---|
| `site-data` | what the site keeps, and what clearing costs |
| `site-data-clearing` | content at 50 %, spinner and "Clearing...", both buttons off |
| `site-data-partly` | new counts, "Could not remove all of it." in `destructive`, Close (has the focus) and Try Again |
| `site-data-long` | a long name wraps and is never cut, because it says whose data goes |

| Part | Value |
|---|---|
| Sheet | a sheet on the browser window (`beginSheet`); the page info panel closes first |
| Title | "Cookies and site data", 15 semibold; below it, 13, `secondaryText`, 6 pt gap: "fieldguide.example and all addresses under it" |
| Counts | one group, rows 32 high: "Cookies" and "Stored data", values trailing in `secondaryText` with tabular digits. The same numbers as in the panel's row; "None" for zero |
| Cost | "Clearing can sign you out of this site.", 12 pt |
| Note | "The settings and permissions of this site stay as they are." |
| Buttons | Cancel (Escape, has the focus) and Clear Data (red title, no Return) |

- **Counting**: until the numbers are there, the panel's row and both rows of the sheet say "Counting..." (1). Clear Data works meanwhile.
- **No second question**: the sheet itself is the confirmation.
- **Done**: the sheet closes; the panel's row says "None" the next time it opens. No open tab of the site is reloaded by itself;
  the bar "To apply your updated settings to this site, reload this page." appears, as after a permission change.
- **Long wait** after 10 s: the same text and Close as in `clear-data-long`. After Close the panel's row says "Clearing..." in
  place of the counts and opens nothing, then the new counts. If something stayed, the row says "Could not remove all of it"
  and opens the sheet again, until the next try or until Arkt quits. Clearing is kept per site and profile, outside the
  sheet, the panel and the tab.
- **Quitting** meanwhile: as in `../clear-browsing-data/README.md`.
- **Nothing kept**: the panel's row says "None", has no chevron and opens nothing.
- **Scope**: the whole site, which is the registrable domain with every address under it. On maps.fieldguide.example the
  sheet names fieldguide.example, because cookies can belong to the whole site and clearing them signs out everywhere on it.
  The row and the sheet count this same scope. Today the engine counts only what matches the page's own address
  (`CountSiteData`), so that count has to change together with the clearing. For an address without a domain, such as
  localhost, the sheet names the host alone.
- **Profile**: the tab's own. In a private window that is the private data.
- **Engine**: it has no call yet to clear one site's data. Until it has one, the row keeps opening the site's settings.
  The engine also has to report the site's domain; the shell never works it out from the address.
- **VoiceOver**: sheet "Cookies and site data for fieldguide.example and all addresses under it"; Clear Data has the hint "Removes what this site
  stored. This cannot be undone."
