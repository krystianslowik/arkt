# Clear browsing data design

The Clear browsing data sheet, from Settings, Privacy and Security, "Clear...", and from the Library's History, "Clear
Browsing Data..." (#637). Picked direction: **A, the
compact sheet, with B's summary line** (maintainer, 2026-11-05). Prototype: [`prototype.html`](prototype.html), states
by hash `#<default|alltime|clearing|nothing>[&dark][&shot]`. Screens:
`screens/clear-browsing-data-<state>-<light|dark>.png` (2x), taken from the built sheet; `long`, `empty` and `failed`
are not in this prototype but under "More states" below. Synthetic data only.

Everyday chrome: system font, shell tokens. No main button: the only action that does something is destructive.

## The sheet

- A window sheet on Settings or the Library, 440 pt wide, padding 20, `surfaceBrand`, with the panel and corners of every
  other window sheet (`DialogFrameView`).
- **Title**: "Clear browsing data", 15 pt semibold.
- **Range row** (14 pt below): "Time range" and a pop-up (Last hour, Today, 7 days, 4 weeks, All time); "Profile:
  <name>" trailing in 12 pt `textSecondary`.
- **Kinds** (14 pt below, gap 10): four checkboxes, each with its cost under the title (12 pt `textSecondary`):
  - History: "<n> pages", counts include imported history.
  - Cookies and site data: "From <n> sites. Keeps you signed in elsewhere"; for All time "Signs you out of most sites"
    in `destructive`.
  - Cached images and files: the size.
  - Downloads list: "The files stay in your folder".
- **Defaults**: History and Cached images on; Cookies off below All time and on for All time; Downloads list off.
- **Summary line** (12 pt below the kinds, 12 pt `textPrimary`): names the total of what is checked, updated with every
  change: "Removes 86 pages and 412 MB of cached files." / "Removes 12,486 pages, cookies from 318 sites and 1.9 GB of
  cached files." With nothing checked: "Nothing selected."
- **Keep note**: a recessed line (`listField`, radius 9, Spaces glyph, 12 pt `textSecondary`): "Your Spaces, sidebar tabs
  and Archive stay as they are."
- **Actions**: Cancel (neutral pill, Esc) and **Clear Data**: a neutral pill with a `destructive` title, never the main button
  and never the Return default (as Clear Archive). Disabled with nothing checked. No second alert: the costs and the
  summary are the warning.

## Clearing

Controls dim to 50 %, a 14 pt spinner and "Clearing..." lead the action row. The sheet closes when done and the
Settings row shows "Cleared just now".

## Motion

| Moment | Motion | Reduce Motion |
|---|---|---|
| Sheet | the system sheet | the system sheet |
| Summary changes | text crossfade, 0.12 s | none |
| Clearing | spinner rotation | the spinner is replaced by "Clearing..." alone |

## Accessibility

- Sheet: "Clear browsing data". Each checkbox reads its title and its cost line.
- The summary line is a live region; changes are announced politely.
- Clear Data: "Clear Data", hint "Removes the checked data. This cannot be undone."

## States

| State | What it shows |
|---|---|
| `default` | Last hour; History and Cached on; the summary line |
| `alltime` | All time with cookies; the sign-out warning; the full summary |
| `clearing` | clearing in progress |
| `nothing` | nothing checked; Clear Data disabled |
| `empty` | nothing to clear in the time range |
| `long` | still clearing after 10 s; Close works |
| `failed` | cookies could not be removed, the rest was |

## Built, not drawn

Working choices of the first build (#637), for the maintainer to confirm. The other states are in "More states" below.

- **Cookies** follow the range (on for All time, off below it) until the user sets the checkbox; then it stays as set.
- **Profile** is not named while the engine has one profile. From the Library's History the sheet clears the profile
  whose history shows (its picker, #101), from Settings the profile of the Space in the browser window used last, and
  names it; each profile clears on its own, also at the same time. The Settings row speaks of that profile alone.
- Two sheets for one profile: the second waits for the first, then removes what it says itself.
- "Cleared just now" gives way to the row's caption after a minute, the next time the pane shows or Arkt becomes active.
- A sheet that comes back to the front after more than a minute counts its range again, from then.
- A sheet opened while a clearing runs shows that clearing, and can be closed at once.
- The spinner is the import sheet's, 16 pt.
- The keep note's corner is the shared one of recessed lists, 12 pt, not 9.

## Answered questions

- Direction: A (compact sheet) plus B's summary line under the list.

Rejected directions: B (segmented range and switch rows; only its summary line is kept) and C (history first).

## More states, in the 2027 look (#637)

Drawn in the shared prototype, `../look-2027/prototype.html#clear-data` (add `&dark`), pictures in
`screens/clear-data*-<light|dark>.png`. Measures, buttons and checkboxes are those of `../look-2027/README.md`: where
an older picture here shows a pill, this one counts. Layout, order and copy of the sheet stay as above.

| State | What it shows |
|---|---|
| `clear-data` | the sheet at rest, for the look |
| `clear-data-counting` | "Counting..." until the engine has counted; the summary names the kinds without numbers. The choices and Clear Data work meanwhile |
| `clear-data-empty` | "No pages", "No sites", "No files", "The list is empty"; the summary says "Nothing to remove in this time range." ("Nothing to remove." for All time); Clear Data is disabled |
| `clear-data-clearing` | the spinner and "Clearing..." lead the button row; the choices are at 50 % and both buttons are off |
| `clear-data-long` | after 10 s: "Still clearing. You can close this, but keep Arkt open."; Cancel becomes Close and works, also with Escape |
| `clear-data-partly` | "Could not remove cookies. The rest was removed." in `destructive` in place of the summary. Only what failed stays checked. Close (has the focus) and Try Again (red title, no Return) |

- **Long wait**: Close never stops the clearing. The text wraps to two lines beside the buttons, and the sheet grows by at
  most 4 pt. VoiceOver reads the new line once.
- **Where the state lives**: outside the sheet and the Settings window, so both can close while the engine works.
- **Quitting** during a clearing asks nothing and does not wait. What is gone stays gone, the rest may stay. The next launch
  shows the ordinary caption: neither "Cleared just now" nor an error. A note on disk (the profile, the kinds and the start time) tells
  that launch to forget the saved tab lists of a cut-off history clearing before it restores a tab (#612).
- **After Close during a long wait**: the Settings row's caption says "Clearing..." and Clear... is disabled, then "Cleared
  just now". If something stayed, the caption says "Could not remove cookies." until the next try or until Arkt quits.
- **Nothing at all was removed**: the line is "Could not remove cookies." alone, and the left button stays Cancel.
- **Reduce Motion**: no spinner, the text starts at the left edge.
