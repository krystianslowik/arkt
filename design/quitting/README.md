# Quitting: one question

What Arkt asks before it quits (#928, #975, #1069). However the quit starts, Arkt asks once at most, in its own dialog, never in
Chromium's.

The look is [`design/look-2027`](../look-2027/README.md), group 3. Prototype:
[`design/look-2027/prototype.html`](../look-2027/prototype.html), states `#quit-*`, each also with `&dark`. Screens:
[`screens/`](screens). What the engine gives is in the brief of #1229, section 9. The points marked with (1) are the designer's
choice.

| Light | Dark |
|---|---|
| ![Downloads are running, light](screens/quit-downloads-light.png) | ![Downloads are running, dark](screens/quit-downloads-dark.png) |

## Which question

The first that applies, and only that one:

| Order | When | Title | Text | Buttons |
|---|---|---|---|---|
| 1 | the latest changes could not be saved | Your latest changes aren't saved. Quit anyway? | none; with downloads: "3 downloads that haven't finished will stop too." (1) | **Cancel**, Quit Anyway |
| 2 | downloads run or are paused | Stop 3 downloads and quit? | Downloads that haven't finished will stop. | **Cancel**, Quit |
| 3 | "Warn before quitting" is on | Quit Arkt? | A window is still open. | Cancel, **Quit** |

**Bold** is the answer of Return. Escape always cancels. In 1 and 2 the action has a red title and Cancel has the focus, as in
the restart question. With one download: "Stop 1 download and quit?", "1 download that hasn't finished will stop too."

![All questions](screens/quit-questions-light.png)

At the top left 1, at the top right 1 with downloads, below them 3 and the restart question.

- **What counts**: every download in progress or paused, in any window and profile. Not a file that waits for the user's answer
  because it looks unsafe.
- The text stays as it was when the question opened. If the downloads finish meanwhile, Quit just quits.
- Cancel keeps Arkt and the downloads running. Quit does not cancel the downloads itself; the end of the app does, so they are
  not lost when a page keeps Arkt open.

## Which way of quitting

| From | Asks |
|---|---|
| Cmd-Q, Arkt > Quit Arkt, Quit in the Dock menu, a quit from another app or a script | the table above |
| Restart in the update banner | "Stop 3 downloads and restart?" ([`design/restart-downloads`](../restart-downloads/README.md)), or 1 with "Restart anyway?" and Restart Anyway (1). Never 3, because the click already says it, and never a second question from the quit that follows |
| Logout, restart or shutdown of the Mac | nothing, and it is never held up. A question that is open then closes with Quit |

A second quit while a question is open shows nothing new.

## A page with unsent text

A page can ask "Leave this page?" by itself, also after Quit. **It still does** (decided on 2026-12-25): text that someone typed
is never lost without a word. This is the page's question, not Arkt asking twice, and it is the only case with two dialogs. Stay
keeps Arkt and its downloads running. Arkt cannot know before the quit whether a page will ask.

![The page asks](screens/quit-leave-light.png)

At a logout the page's question must not hold up the Mac either; how the engine does that is to be tested.

## The dialog

- The shared alert, with the app icon as today; the prototype leaves the icon out. Centered on the screen, and Arkt comes to
  the front first, so that a quit from the Dock never waits behind another app. With no window open, or all of them in the Dock,
  it looks the same. Question 3 then has no text, because no window is open.
- Settings > General > Warn before quitting: the caption becomes "Asks before Arkt quits.", because it is not only Command-Q
  any more.
- Motion and Reduce Motion as in every alert ([`docs/design/alerts-sheets-toasts.md`](../../docs/design/alerts-sheets-toasts.md)).
- VoiceOver reads the title and the text. Quit has the help "Stops the downloads and quits Arkt" in question 2.
