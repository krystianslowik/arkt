# Library Spaces design

> **Partly replaced on 2026-12-25** by [`design/look-2027`](../look-2027/README.md): the rail's order is now Archive,
> Downloads, History, Spaces, Boosts (pick 8A).

The Spaces section of the Library window: an overview of every Space and a way to move tabs between them, including
to an empty Space (#635, BH-044). Picked direction: **A, a board of Spaces** (maintainer, 2026-11-05). The Library
keeps a Spaces section, next to Downloads and History. Prototype: [`prototype.html`](prototype.html), states by hash
`#<default|drag|worst|done|small>[&dark][&shot]`. Screens: `screens/library-spaces-<state>-<light|dark>.png` (2x). Synthetic
data only.

Everyday chrome: system font, shell tokens, no main button (the board has no primary action).

## Layout

- **Window**: the Library window, titled "Library" (800 x 540 pt default, smallest 640 x 420 pt with a 150 pt rail).
  The rail is the shared Library window rail (Downloads, History, Spaces, Boosts), documented once in
  [`design/library-history`](../library-history/README.md#library-window-rail). Search field "Search tabs" filters
  every column.
- **Board**: one column per Space, in sidebar order, 146 pt wide, gap 8, radius 10, `listField` background, padding
  8 x 6. More columns than fit scroll sideways; the trailing edge fades over the last 8 % of the board.
- **Column header**: 14 pt Space swatch (the Space's theme gradient, radius 4), the name (13 pt semibold, truncates at
  the end), the tab count trailing (12 pt `textSecondary`).
- **Groups**: "Pinned" then "Today" (11 pt semibold `textTertiary`). A group with no tabs is not drawn.
- **Tab rows**: 30 pt, radius 8: 14 pt favicon, title (one line, truncates). Selected rows take `fillHover`.
- **Empty Space**: a 76 pt well (`fill`, radius 9) reading "No tabs" (12 pt `textTertiary`).

## Moving tabs

- Drag a tab (or a multi-selection) onto another column. A pinned tab dropped in Pinned stays pinned; dropped in
  Today it becomes a Today tab, and the other way round.
- A drag that rests near an edge scrolls the board or the rows, 480 pt a second, also while the pointer stands
  still. The column that comes under the pointer is the target.
- **Drop area on an empty Space**: while dragging, the target column takes `fillHover` and its well lifts
  (`rowCurrent` fill, small shadow) and reads "Drop to move here" (12 pt semibold).
- The lifted tab follows the pointer at scale 1.03 with `overlayShadow`; its source row stays at 30 % opacity.
- After the drop: a toast "Moved to <Space>" with **Undo**.
- Keyboard: Move to Space... in the row's context menu does the same.

### Rules decided while building (2026-12-25)

- **Look**: where this page and [`design/look-2027`](../look-2027/README.md) differ, the newer one counts: rows of 32 with
  corner 10, columns with corner 16, and its selection and hover fills.
- **Folders** are one row, closed at first, and open in place; the board does not change them in the sidebar. The count in
  the header includes their tabs. The middle half of a folder row takes the drop, at the end of the folder.
- **Split Views** are one row and always move whole.
- **Where a drop lands** shows before the drop: a line between rows, a filled folder row, or, on a column header, a line in
  each section the rows go to. On a header or an empty Space every row keeps its section; the well then reads "Drop to
  move here", or "Drop to pin here" when all the rows are pinned.
- **Another profile**: such a Space takes no drop and is not offered in the menu, until that move can be asked (#611).
- **Undo** is on the toast and in the Edit menu, with Redo. A move inside one Space has no toast. The toast's Undo takes
  back its own move only and goes when a newer move is made.
- **Show Tab** brings the window forward that shows the tab already; else it opens in the browser window used last.
- **Not on the board**: Favorites, and drags between the Library and a sidebar.

## Motion

| Moment | Motion | Reduce Motion |
|---|---|---|
| Lift | at once: the row's picture under the pointer, at 1.03 with a shadow | shadow only, no scale |
| Target column highlights | fill crossfade, 0.12 s | same |
| Drop | the row settles into its new slot, 0.24 s on `firm`; rows below make room with the same spring | opacity only, 0.15 s |
| Toast | the shared toast motion | the shared toast's Reduce Motion variant |

## Accessibility

- Each column is a group: "<Space>, <n> tabs".
- Rows: "<title>, pinned" or "<title>"; the Move to Space actions are exposed as VoiceOver custom actions. A later
  Space with the same name has its position, there and in the menu: "Move to Work, 2 of 5".
- While dragging, the target is announced: "Drop in <Space>".

## States

| State | What it shows |
|---|---|
| `default` | four Spaces; an empty Space shows its well |
| `drag` | a tab dragged onto the empty Space: column lifted, "Drop to move here" |
| `worst` | six Spaces scroll sideways, a long Space name truncates, 14 tabs in one column |
| `small` | smallest Library window, 640 x 420 pt, 150 pt rail: three columns show, the board scrolls sideways with a faded edge |
| `done` | after the drop: the tab in the formerly empty Space; toast with Undo |

## Answered questions

- Direction: A (Library board, one column per Space, a drop area on empty Spaces).
- Scope: the Library keeps a Spaces section.

Rejected directions: B (Spaces list and tabs) and C (no section, a Move to Space picker).
