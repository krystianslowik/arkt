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
| `fullscreen-pointer` | a page hides the pointer | "games.example is hiding your pointer. Press esc to show it" | one press |

- A page that also takes the keyboard gets the page hint with "Hold esc to leave", because there one press goes to the page.
- **The page hints name the site**, so that a page cannot pass for macOS or for another site. The name is never left out. A long
  host is cut at its start, so its end stays readable.
- A page that goes full screen inside a full screen window: one Esc ends only the page's full screen, and the window stays. Its
  own hint does not come again then (1).
- One hint at a time; a new one replaces the old one. When the engine says that a hint should go, it goes at once.

| Holding Esc | A page's own full screen | A hidden pointer |
|---|---|---|
| ![Holding](screens/fullscreen-hold-light.png) | ![Page](screens/fullscreen-page-light.png) | ![Pointer](screens/fullscreen-pointer-light.png) |

## Esc in window full screen

- **One press** goes to the page, as always.
- **Two presses** within 0.4 s (1) leave. The page still gets both. Auto-repeat of a held key does not count as a press.
- **Hold** for 1.5 s leaves. That is the engine's time, and its own timer does it while the page has the focus. With the focus in the
  sidebar or a field, the shell does the same.
- **An Esc that closes something first** (Peek, find bar, command bar, a page's dialog, a sheet) closes only that. It does not
  count as the first of two, and holding it on does not leave full screen.
- An Esc that leaves full screen does not also stop a loading page.
- Fn-F and Ctrl-Cmd-F enter and leave. A new window from a full screen window opens full screen too, with its own hint.

## Measures

In points.

| Part | Value |
|---|---|
| Bar | the shared bar: 36 high, corner 12, `bar` shadow, at most 560 wide or the screen's width minus 48; padding 12 leading, 14 trailing, gap 8 |
| Place | centered on the screen, not on the page, 16 below the top. Below the camera housing on a Mac that has one |
| Text | 13, one line; the site's name semibold |
| Key | "esc", 22 high, corner 6, 11 medium, fill step 1; the filling part is step 3, from the leading edge |
| Icon | 16, only in the page hints: `globe`, `cursorarrow` |
| Time | 4 s (1), or until full screen ends. While Esc is held it stays; when the key is let go early, it goes after 1 s |

The bar takes no clicks and never the focus. Bottom toasts keep their place. The hint is not a toast, because it must also show over a
page's own full screen, where toasts and messages do not. When the macOS menu bar slides down, the hint goes.
Its colors follow light or dark, not the page. Increase Contrast adds the shared 1 pt edge.

## Motion

In: opacity and 8 pt from above, 0.18 s. Out: opacity, 0.12 s. The key fills evenly over the last second. Reduce Motion: opacity
only, and the key does not fill; the text "Keep holding" says it.

## VoiceOver

The text is announced once, when the hint appears, with "Escape" for the key. "Keep holding" is announced too. The bar is
not an element of its own.
