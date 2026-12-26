# Full screen: the hint and Esc

What tells the user how to leave full screen (#613, BH-175), and how a page that hides the pointer says so (BH-176).

The behavior is in the parity spec, and what the engine gives is in the engine brief of #1228. The points marked with (1) are the
designer's choice. The look is [`design/look-2027`](../look-2027/README.md). Prototype:
[`design/look-2027/prototype.html`](../look-2027/prototype.html), states `#fullscreen-*`, each also with `&dark`. Screens:
[`screens/`](screens), 1x. Site names are synthetic.

| Light | Dark |
|---|---|
| ![Hint in window full screen, light](screens/fullscreen-window-light.png) | ![Hint in window full screen, dark](screens/fullscreen-window-dark.png) |

## Which hint

| State | When | Text | What leaves |
|---|---|---|---|
| `fullscreen-window` | the window enters full screen | "Hold esc or press it twice to leave full screen" | hold, or two presses |
| `fullscreen-hold` | Esc is held for 0.5 s in window full screen | "Keep holding esc to leave full screen"; the key fills until 1.5 s | going on holding |
| `fullscreen-page` | a page takes the screen, for example a video | "films.example is full screen. Press esc to leave" | one press |
| `fullscreen-pointer` | a page in a normal window hides the pointer | "games.example is hiding your pointer. Press esc to show it" | one press |
| as `fullscreen-page` | a page takes the screen and hides the pointer | the page text | one press ends both |
| as `fullscreen-window` | an extension puts the window in full screen | the window text | hold, or two presses |

- A page that also takes the Esc key gets the page hint with "Hold esc to leave", because there one press goes to the page. A page
  that takes only other keys still leaves on one press.
- **The page hints name the site**, so that a page cannot pass for macOS or for another site. The name is never left out. A long
  host is cut at its start, so its end stays readable. A page without a host, such as a local file, says "This page" (1).
- A page that goes full screen inside a full screen window: one tap of Esc ends only the page's full screen, and the window stays.
  Holding Esc ends both, also when the page takes the Esc key. The window's hint does not come again then (1); the engine sends it
  once more at that moment, and the shell drops it. The page's hint always shows.
- **While a hint names a site, every question card of the window waits** and comes when the hint is gone. The page picks the moment
  it asks, and its card could cover the name.
- **Infobars push the hint down.** A strip lies over the page's top, so the hint stands 16 below it and follows its height.
- One hint at a time; a new one replaces the old one. When the engine says that a hint should go, it goes at once.

| Holding Esc | A page's own full screen | A hidden pointer |
|---|---|---|
| ![Holding](screens/fullscreen-hold-light.png) | ![Page](screens/fullscreen-page-light.png) | ![Pointer](screens/fullscreen-pointer-light.png) |

## Esc in window full screen

- **One press** goes to the page, as always.
- **Two presses** within 0.4 s (1) leave. The page still gets both. Auto-repeat of a held key does not count as a press.
- **Hold** for 1.5 s leaves. That is the engine's time, and its own timer does it while the page has the focus. With the focus
  anywhere else the shell does the same, except in a field or in the sidebar: there the first Esc ends the edit or gives the
  keyboard back to the page, and only the next one counts.
- **An Esc that ends something first** ends only that: Peek, find bar, command bar, a page's dialog, a sheet, a page's own full
  screen, a hidden pointer. It does not count as the first of two, so a quick double Esc on a video ends the video and the window
  stays. Holding that Esc on does not leave full screen either, and no "Keep holding" shows. The exception is holding Esc in a
  page's own full screen, as above.
- An Esc that leaves full screen does not also stop a loading page.
- **Two of these need an engine part and a trial** (#1228), because the engine starts its 1.5 s at the key-down, before the shell sees
  the key: keeping full screen when something else took that press, and a signal "Esc is held" and "Esc was let go" for
  `fullscreen-hold`. The engine's own event looks the same on entry and while holding, and says nothing when the key is let go
  early.
- Fn-F and Ctrl-Cmd-F enter and leave. A new window from a full screen window opens full screen too, with its own hint.

## Measures

In points.

| Part | Value |
|---|---|
| Bar | the shared bar: 36 high, corner 12, `bar` shadow, at most 560 wide or the screen's width minus 48; padding 12 leading, 14 trailing, gap 8 |
| Place | in full screen centered on the screen, not on the page, 16 below the top, and below the camera housing on a Mac that has one. In a normal window centered on the page, 16 below its top |
| Text | 13, one line; the site's name semibold |
| Key | "esc", 20 high as every key cap, corner 6, 11 medium, fill step 1; the filling part is step 3, from the leading edge |
| Icon | 16, only in the page hints: `globe`, `cursorarrow` |
| Time | 4 s (1), or until full screen ends. While Esc is held it stays; when the key is let go early, it goes after 1 s |

The bar takes no clicks and never the focus. Bottom toasts keep their place. The hint is not a toast, because it must also show over a
page's own full screen, where toasts and messages do not. When the macOS menu bar slides down, the hint goes.
Its colors follow light or dark, not the page. Increase Contrast adds the shared 1 pt edge.

## Motion

In: opacity and 8 pt from above, 0.18 s. Out: opacity, 0.1 s. The key fills evenly over the last second. Reduce Motion: opacity
only, and the key does not fill; the text "Keep holding" says it.

## VoiceOver

The text is announced once, when the hint appears, with "Escape" for the key. "Keep holding" is announced too. The bar is
not an element of its own.

## Built, not drawn

The shell half is built (#613, #626). Hints and Esc wait for the engine half; Fn-F and new full screen windows do not.

- **The shell reads Esc itself.** Its window sees every key before the page, and passes every one on. So it can count two
  presses and time "Keep holding" without a signal from the engine, and it knows when an Esc closed something first. The
  engine still leaves by itself after 1.5 s while a page has the focus.
- **The way out does not depend on the engine.** When the engine has not started to leave 0.5 s after it was asked, the
  shell leaves. When a hold in a page did not end after the engine's own 1.5 s, the shell asks it a second later, so it is
  out after 3 s at the latest. A page's own full screen and a hidden pointer stay the engine's to end.
- While the window is in full screen, Esc does not stop a loading page, not on a single press either. Command-period does.
- The Esc that left does not stop a page either: it stays full screen's until it is let go, and for half a second more,
  because a page hands an Esc back late.
- Another key between two presses breaks the pair, and so does an Esc that ends something else: a field being edited, an
  input method's text, a sidebar popover, the keyboard in the sidebar.
- In a window too narrow for the pointer hint, it says "games.example is hiding your pointer." and the key. VoiceOver
  says all of it.
- The hint goes when the pointer touches the screen's top edge, which is what brings the menu bar down.
- Little Arkt windows get the same hints. A window with a place of its own (a popup, a tab dragged out) does not open full
  screen.
- **Still open:** holding an Esc that closed a Peek or the find bar can leave full screen while the page has the focus,
  because the engine's timer starts at the key-down. That needs the engine part named above.
