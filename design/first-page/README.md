# The first page after setup

What the window shows when the first run ends (#1050). The command bar is open, so one can type at once; behind it are the
setup steps that were skipped. It is a page of the app itself: no request, no tab in the sidebar, and it works offline.
It replaces arkt.dev as the first page.

The maintainer decided the open command bar on 2026-12-23 and picked this list on 2026-12-25, over a page with the
Arkt mark and a page with the Space's name in large letters. The points marked with (1) are the designer's choice.

The look is [`design/look-2027`](../look-2027/README.md), group 6, "Pages without a page". Prototype:
[`design/look-2027/prototype.html`](../look-2027/prototype.html), states `#first-page*`, each also with `&dark`.
Screens: [`screens/`](screens), 1x, the smallest window 1.75x. Names of tabs are synthetic.

| Light | Dark |
|---|---|
| ![The first page, light](screens/first-page-light.png) | ![The first page, dark](screens/first-page-dark.png) |

## Which rows

One to three rows, always in this order. They are decided once, when the page appears, with one exception: setup may still be
looking for browser data then, for example after a quick Skip setup. If it finds some while the page has rows, the import
row fades in on top. The list grows upward, so the other rows stay where they are; only the title and its sentence move up (1).
The focus does not move. A page without rows stays as it is.

| Row | It is there when | Button |
|---|---|---|
| **Import browser data**, "Spaces, pinned tabs and history" | setup found browser data, and no import has finished. That includes Start fresh, a failed import and Skip setup | Import... |
| **Default browser**, "Open links from other apps in Arkt" | Arkt is not the default browser. That includes Not now and a No in the macOS prompt | Make Default |
| **Extensions**, "From the Chrome Web Store" | the build runs extensions, and the step was skipped or never reached. Not after Continue, also with its option off. After Back, the last choice counts | Open Store |

**Nothing was skipped (1):** the page is the ordinary "Nothing open in \<Space name>" with New Tab
(`first-page-none`), also under the open command bar. No second design, no praise.

![Nothing was skipped](screens/first-page-none-light.png)

## When it shows

- **Once**, at the end of the first run, also after a confirmed Skip setup. It is not saved. When Arkt quits before a page
  was opened, the next launch shows "Nothing open in \<Space name>".
- It belongs to the window, not to a Space: another Space without an open page shows it too, in that Space's color.
- It goes for good when any page opens in the window: from the bar, a click on a tab, a link, Open Store.
- **Not at all** when "Open the Chrome Web Store when setup ends" is on: the store is the first tab and the bar stays closed,
  as today. Not after Help > Welcome to Arkt, and not in private or further windows.
- When a link from another app or an extension opened a tab before setup ended, the end stays as it is today: a blank New Tab.
- **Later launches with nothing to show** (1, waiting for the maintainer's word) open no homepage any more: "Nothing open in
  \<Space name>", with the command bar open. That is a launch where the window has no current page after the session is
  restored, and no link, recovery offer or first run is showing. A Space with pinned tabs but no open page counts too.

## Rows at work

| State | What it shows |
|---|---|
| `first-page-waiting` | The macOS prompt is open: "macOS is asking you to confirm" as the row's second line, the button is off (42 %) |
| `first-page-done` | The step is done: a check and "Done" in the button's place. The row stays where it is, so nothing jumps (1) |
| `first-page-all-done` | Every row is done: title "Open a page", sentence "Setup is finished." (1) |

- **Import...** opens the same sheet as File > Import Browser Data. Imported, also partly: Done; the sheet has already told
  what is missing. Cancelled or failed: the row is unchanged. The import can be repeated from the menu.
  After Done the window switches to the first imported Space, as setup does. The page stays, in that Space's color, because no
  imported tab opens by itself. An import from the menu or from Settings does not switch the Space.
  The button is off (42 %) while an import runs, when the data is gone, and while the window has another sheet.
- **Make Default** asks macOS, as in setup. When the prompt closes, Arkt looks at the real setting: Done, or the row is
  unchanged. No message after a No.
- **Open Store** opens the Chrome Web Store as a new tab, so the page goes.
- The first two rows also follow what happens elsewhere: an import from the menu or from Settings, and the default browser each time
  Arkt becomes active again, as after a visit to System Settings. If Arkt is no longer the default, the button is back.
- After a sheet or a prompt the command bar stays closed.

| Waiting for macOS | Imported, in the first imported Space |
|---|---|
| ![Waiting](screens/first-page-waiting-light.png) | ![Imported](screens/first-page-done-light.png) |

## With the command bar

- The bar opens as today, 900 ms after Start browsing (50 ms with Reduce Motion), with the focus in its field. Position and dim are the bar's own.
- **One click is enough:** the dim lets clicks through, so a click on a row's button closes the bar and runs the step.
  The bar is a panel of its own with the keyboard focus, so the row buttons must accept the first click
  (`acceptsFirstMouse`).
- A long list may lie over the title and the rows while one types (`first-page-typing`). The page does not move away.
- Escape closes the bar and the page stays (`first-page-closed`). Cmd-T and New Tab in the sidebar open the bar again. The page
  has no New Tab button of its own while it has rows (1).

![A long list over the page](screens/first-page-typing-light.png)

## Measures

In points. Everything not named here is group 6.

| Part | Value |
|---|---|
| Title | "Open a page, or finish setting up", 24 semibold, balanced lines, never cut |
| Sentence | "You can also do this later in Settings.", 13, 6 below the title. True for all three: Advanced, General, Extensions |
| List | 16 below the sentence, 28 from the bottom, as wide as the text column (at most 440), corner 12 |
| List fill | white 30 % under dark text, black 16 % under light text. It moves away from the text, so contrast is never lower than on the card itself |
| Row | 52 high, no lines between rows, padding 12 at both ends, gap 12 |
| Icon | 18: `square.and.arrow.down`, `globe`, `puzzlepiece.extension`, in the text color |
| Row title, second line | 13 medium, 12 regular, both in the full text color (group 6 has no fainter text) |
| Button | the shared text button on its opaque plate (`.plate`): 28 high, corner 8. None is the main button, because typing is the main action |
| Done | check 16 and "Done" 13, 6 apart, ending where the buttons end |

There is no large symbol and no mark on this page; "Nothing open" keeps its own.

**Low or narrow cards.** The smallest window (640 x 420, sidebar 150) has room for all three rows, also under the bar. When a
second line does not fit on one line, all rows leave it out and keep their height (`first-page-narrow`). A waiting row then says
it only to VoiceOver. When the text column is under 290, or the title would come nearer than 24 to the top, the page is
"Nothing open in \<Space name>" instead, and the list is back when there is room (1).

| Smallest window | Wide sidebar |
|---|---|
| ![Smallest window](screens/first-page-small-light.png) | ![Narrow card](screens/first-page-narrow-light.png) |

Increase Contrast adds the shared 1 pt edge to the list and the buttons (`first-page-contrast`). Right to left, everything mirrors
except the globe and the check.

## Motion

The page comes in with the browser (onboarding, M8). Its own motion is two fades of 0.2 s: a button and "Done"
cross-fade, and an import row that arrives late fades in while the title takes its new place at once. Both are the same with
Reduce Motion.

## Keyboard and VoiceOver

- Focus starts in the command bar. With the bar closed, Tab goes through the row buttons from top to bottom, then on through the
  window. Return does nothing by itself; Space or Return presses the focused button.
- When a row is done, the focus goes to the next button that is left; with none left, to the page.
- The page is a group with the title as its label and the sentence as its help. Each row is a group, "Default browser, Open links
  from other apps in Arkt", with its button inside. A done row reads "Default browser, done".
- Announced once: "macOS is asking you to confirm", and "\<Row title>, done".
