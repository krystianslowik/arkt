# Extension details in Settings

What a click on a row in Settings > Extensions shows (#970). The maintainer picked **A, one block**, and the pinned pin
without a circle behind it (2026-12-24). The pane around it is in [`docs/design/settings.md`](../../docs/design/settings.md).

Open [`prototype.html`](prototype.html) in a browser; states by hash, `#<state>[&dark][&shot]`. All extensions are
invented.

## The block

The clicked row grows. The row and its details share one fill, `sidebarItemBackground`, radius 9, and nothing the row
says is said again below it.

| Part | Value |
|---|---|
| Row | as closed, except that the name wraps instead of being cut; icon, pin and switch stay where they were and do not move down with a long name |
| Text edge | description, second line and actions start at the row's name |
| Description | 10 below the row's text, 13 `primaryText`, line height 1.45, at most 540 wide, all lines shown |
| Second line | 12 `secondaryText`, 4 below the description |
| Actions | 12 below the text: Options... (small neutral pill), 14, Keyboard Shortcuts... (quiet link); Remove... (red link) ends 12 before the block's trailing edge |
| Below | 12 to the block's end |

- **Second line**: where the extension came from: "From the Chrome Web Store", "Loaded from a folder" or "Not from the
  Chrome Web Store". For an extension the organization installed the row already says so while it is on, and the line
  says its site access instead; while it is off, the line says "Installed by your organization". Without site access
  there is no line, unless the description is missing too: then the line repeats "Installed by your organization", so
  the block is never empty.
- **Description**: left out when empty. A closed row whose extension has no site access shows the description in its
  caption. While open, that caption is only the version (none without a version), and the description is in the block.
  "Turned off." stays in the caption in both.
- **Actions**: each only when it applies: Options... with an options page and the extension on, Keyboard Shortcuts...
  with commands, Remove... unless the organization installed it. Remove... alone sits on the second line.
- **Pin**: pinned is the filled pin in `primaryText`, not pinned the outline in `secondaryText`, with no circle in
  either state. The hover circle stays. The Extensions panel keeps its own pin button (`design/extensions`).
  The pin of an extension that is off is dimmed and disabled, since Chromium pins only extensions that are on.
- **Turned off**: the name is `secondaryText`.

## Behaviour

- A click on the row opens the block, a click on its row part closes it. One block is open at a time.
- The open row has no hover of its own; the block already has the fill.
- It opens and closes at once, without motion, so Reduce Motion changes nothing.
- Keyboard: the row is a button (Space), then pin, switch and the actions from leading to trailing.
- VoiceOver: the row says whether it is expanded; the details are a group, "<name> details"; Remove... is
  "Remove <name>"; the pin is a toggle, "Pin <name>".

## States

| State | What it shows |
|---|---|
| `typical` | description, source, all three actions |
| `worst` | long name and description, no icon, loaded from a folder; the closed row below has its long name cut |
| `bare` | turned off, no description, no options, no commands |
| `policy` | installed by an organization: the switch is off limits, no Remove... |

`screens/<state>-<light|dark>.png`, 2x.

## Proposed: Allow in Incognito (#558)

**A proposal; nothing here is approved yet.** No extension runs in an Incognito window until it is allowed there, one by
one. The switch is a line of its own in the opened block. It is built together with Incognito windows that keep nothing
(#557), not before.

Drawn in the current look: [`design/look-2027/prototype.html`](../look-2027/prototype.html), states
`#extensions-incognito-<state>[&dark]`. Screens: `screens/extensions-incognito-<state>-<light|dark>.png`.

| State | What it shows |
|---|---|
| `off` | how every extension starts, also after an install or an import |
| `on` | allowed; the text stays the same |
| `hidden` | the extension cannot run in Incognito, so the line is left out and the block is as picked |
| `panel` | the Extensions panel of an Incognito window with nothing allowed |

| Part | Value |
|---|---|
| Place | under the second line, above the actions; 12 above and 12 below |
| Label | "Allow in Incognito", 13 medium `primaryText`, at the text edge of the block |
| Text | 12 `secondaryText`, at most 440 wide: "When on, it can see and record the pages you open in Incognito windows. Arkt can’t prevent that." |
| Switch | the normal one, under the row's switch, centered on label and text |
| Panel | "No extensions in Incognito", 13 medium, and "Allow them in Settings > Extensions.", 12; Manage Extensions... opens that pane |

- Turning it on asks nothing: the warning is always there. When the change fails, the switch goes back.
- The line stays while the extension itself is off, and keeps its choice. (1)
- With some extensions allowed, the panel lists only those. (1)
- It says nothing about Blank windows: extensions run there as in any window.
- Keyboard: the switch comes after the row's switch and before the actions.
- VoiceOver: "Allow <name> in Incognito", help "Changing this restarts the extension".

(1) Chosen while drawing.

## Considered

Kept in [`directions/`](directions/) because they explain the pick: `directions/prototype.html` (hash `#<a|b|c>-<state>`
and `#pin-circle`), `directions/screens/`.

- **B. Labelled facts.** The same block with About, Version, Source and Site access as labelled lines. It says the
  version and the site access a second time.
- **C. A page of its own.** The pane changes to the extension, and Extensions leads back. More room, but a second level
  that no other Settings pane has.
- **Pinned pin on a circle** (`pin-circle`): what the app drew before the pick.
