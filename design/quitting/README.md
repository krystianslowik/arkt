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
  because it looks unsafe: quitting drops it, and Arkt does not mention it.
- The text stays as it was when the question opened. If the downloads finish meanwhile, Quit just quits.
- Cancel keeps Arkt and the downloads running. Quit does not cancel the downloads itself; the end of the app does, so they are
  not lost when a page keeps Arkt open.

## Which way of quitting

| From | Asks |
|---|---|
| Cmd-Q, Arkt > Quit Arkt, Quit in the Dock menu, a quit from another app or a script | the table above |
| Restart in the update banner | "Stop 3 downloads and restart?" ([`design/restart-downloads`](../restart-downloads/README.md)), or 1 with "Restart anyway?" and Restart Anyway (1). Never 3, because the click already says it, and never a second question from the quit that follows |
| Logout, restart or shutdown of the Mac | nothing. Arkt's own questions never hold up the Mac; only a page with unsent text can, see below |

**One open question.** The restart question counts as one too, although it is a sheet on the window today and not part of the quit
check: Cmd-Q while any of these questions is open shows nothing new and brings the open one to the front.
While the quit alert itself is open, macOS refuses another quit from the Dock; the alert stays, and nothing else happens.

**When the Mac logs out while one is open**, the question goes away and Arkt quits. That holds for the restart question as well: it is not
answered with Restart, so Arkt does not start again. This part is untried.

## The last Incognito window

Closing the last Incognito window ends its profile, and the downloads started in Incognito windows with it (#557). If any of them runs or
is paused, a sheet on that window asks once: "Stop 3 downloads and close?", "This is the last Incognito window. Incognito downloads that
haven't finished will stop.", **Keep** and Close (red title). Keep, Return and Escape leave the window open.

- An Incognito window without a page does not count as open here, nor does a page that waits at "Leave this page?": it may still go.
  So closing the last other page asks as well, and Close then closes only that page. Blank windows ask nothing; their downloads go on.
- With profiles (#101) each profile has its own Incognito session, so windows and downloads count per profile. While another profile
  has an Incognito window open, the sheet says "This is the last Incognito window of this profile. Its Incognito downloads that
  haven't finished will stop." Only one of these sheets is open: a newer one takes the older one away, and that window stays open.
- A quit or Restart takes the sheet away and asks only its own question. At a logout it goes without an answer.
- **Known gap in the Engine build:** a quit from the Dock goes to Chromium first. Its own downloads alert can open over this sheet or the
  restart question, and the sheet is still there when the user chooses to wait. That ends with the engine's quit handling (#975).
- While a quit is saving, before its question shows, the window's close button does nothing. The quit's question covers these downloads.
- Not asked when a page or an extension closes the window by itself: then it is closed before Arkt hears of it. The same when one
  Incognito window waits at a page's "Leave this page?" and the other one is closed that way: Leave then stops the downloads.
- **Known gap:** it can ask twice. Close was the answer for the last page, that page now waits at "Leave this page?", and the user
  presses the window's close button: Arkt asks again. Either answer is safe.
- The text stays as asked. If another Incognito window gets a page meanwhile, or a page there answers Stay, this is no longer the last
  one: Close then closes the window and the downloads go on.

## A page with unsent text

A page can ask "Leave this page?" by itself, also after Quit. **It still does** (decided on 2026-12-25): text that someone typed
is never lost without a word. This is the page's question, not Arkt asking twice, and it is the only case with more than one
dialog: each page with unsent text asks, one after the other. Stay
keeps Arkt and its downloads running. Arkt does not say beforehand that a page will ask.

![The page asks](screens/quit-leave-light.png)

**At a logout the page may ask too, and the Mac waits** (decided on 2026-12-25), as with other apps that have unsaved work. Stay stops the
logout. A page's question that is already open stays open. This is untried in the engine.

## The dialog

- The shared alert, with the app icon as today; the prototype leaves the icon out. Centered on the screen, and Arkt comes to
  the front first, so that a quit from the Dock never waits behind another app. With no window open, or all of them in the Dock,
  it looks the same. Question 3 has no text when no window is open; a window in the Dock is still open.
- Settings > General > Warn before quitting: the caption becomes "Asks before Arkt quits.", because it is not only Command-Q
  any more.
- Motion and Reduce Motion as in every alert ([`docs/design/alerts-sheets-toasts.md`](../../docs/design/alerts-sheets-toasts.md)).
- VoiceOver reads the title and the text. Quit has the help "Stops the downloads and quits Arkt" in question 2.
