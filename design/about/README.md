# About Arkt

The window behind Arkt > About Arkt (#71). It replaces the standard macOS panel. The maintainer picked this wide layout on
2026-12-25 over a narrow, centered one: it is built like the welcome page, with the mark at the top right and the text at the
bottom left.

The look is [`design/look-2027`](../look-2027/README.md). Prototype:
[`design/look-2027/prototype.html`](../look-2027/prototype.html), states `#about` and `#about-no-licenses`, each also with
`&dark`. The prototype shows the still mark; the motions play in
[`design/logo-motion/prototype.html`](../logo-motion/prototype.html). The version numbers are examples.

| Light | Dark |
|---|---|
| ![About, light](screens/about-light.png) | ![About, dark](screens/about-dark.png) |

## Measures

In points, from the window's own edges.

| Part | Value |
|---|---|
| Window | 480 x 300, a normal titled window with a transparent title bar and no visible title, as Settings and the Library; only the close button, in its usual place |
| Corner | the system's own window corner, never one of ours. The pictures draw it as 16; it can differ between macOS versions |
| Mark | [`arkt-mark.svg`](../brand/vector/arkt-mark.svg) without its tile. The drawn part is 176 wide and 167 high, 44 from the top and 44 from the right |
| Text column | 28 from the left, 28 from the bottom, at most 216 wide, so it ends 16 before the mark |
| Wordmark | [`wordmarks/`](../brand/vector/wordmarks), letters 34 high (95 wide), top at 136 (155 without the Chromium line). Never typeset |
| Version lines | system font 13 regular, line height 19, tabular figures; 18 below the wordmark |
| Buttons | the shared text button: 28 high, corner 8, padding 12, 13 semibold; 8 apart; 18 below the version lines |

The window has a fixed size. If a translation or a version string needs more than 216, the line wraps and the column grows
upward from its bottom edge. Without the Chromium line the bottom edge holds too: the buttons stay, and the first version line and the
wordmark move down by 19. Right to left, the mark moves to the left and the column to the right; the mark and the
wordmark do not flip.

## Texts

| Part | Text | Comes from |
|---|---|---|
| Window title, not visible | About Arkt | |
| Line 1 | Version 0.1.0 (2) | `CFBundleShortVersionString`, `CFBundleVersion` |
| Line 2 | Chromium 142.0.7444.0 | `ArktEngineFrameworkVersion`. A build without that key has no second line; see Measures |
| Quiet button | Licenses | see below |
| Main button | arkt.dev | opens `https://arkt.dev` |

Nothing else: no claims, no slogan, no personal name. Both version lines can be selected and copied, for bug reports.

**Licenses appears only once the third-party notices ship inside the app.** It then opens that shipped copy, so it works
offline. Until then arkt.dev stands alone at the left edge of the column (`#about-no-licenses`); nothing else moves.

## Colors

| Part | Light | Dark | Contrast, light / dark |
|---|---|---|---|
| Window (`surfaceBrand`) | `#FAF9F5` | `#202321` | |
| Wordmark | `#202321` | `#FAF9F5` | 15.1 / 15.1 |
| Version | `#0E0F10` at 90 % | white at 84 % | 14.3 / 11.5 |
| Chromium version | black at 66 % | white at 76 % | 7.1 / 9.7 |
| Licenses, on its fill (`#0E0F10` at 10 %, `#FAFBFF` at 13 %) | `#0E0F10` at 90 % | white at 84 % | 11.9 / 8.1 |
| arkt.dev | `#FAF9F5` on `#202321` | `#202321` on `#FAF9F5` | 15.1 / 15.1 |

The mark keeps its own colors in both. It is the only mustard in the window; text is never mustard. With Increase Contrast
the buttons get the shared 1 pt edge.

## Behavior

The maintainer confirmed the four points marked with (1) on 2026-12-25, with the pictures of the built window.

- One window. About Arkt opens it in the middle of the screen; if it is already open, it comes to the front.
- It is not opened again at the next launch.
- arkt.dev opens in a new tab of the most recent regular window, or of a new window when there is none. About stays open (1).
- Return presses arkt.dev. Escape and Command-W close the window (1). Command-W must not archive a tab while About is in front.
- With keyboard navigation the order is Licenses, arkt.dev. Nothing has the focus ring when the window opens.

## Motion

Both come from [`design/logo-motion`](../logo-motion/README.md), which holds all values. The window never waits for them.

| When | Motion | Reduce Motion |
|---|---|---|
| The window opens | **Close**, 0.5 s, once. Not when an open window comes to the front | the mark fades in, 0.25 s |
| A click on the mark | **Press**, 0.6 s. Another click may come at any time | the mark dims by 22 % and comes back, 0.35 s |
| A click while Close plays (1) | Close ends first, then Press plays once | the same with the two fades |
| The pointer over the mark | nothing | nothing |
| The window closes | the motion stops | the same |

The motions reach past the mark: Close by 0.21 of its width (37) at the top, Press by 0.07 (12) at the right. Both stay
inside the 44 around it, so their view needs that room and must not clip. Without Metal the still mark is shown.

As built, Close at 0.10, 0.16 and 0.22 s, then Press at 0.07 and 0.14 s:

![Five moments, light](screens/about-motion-light.png)
![Five moments, dark](screens/about-motion-dark.png)

The ribbon is made when the window opens, off the main thread. The mark's place stays empty until then, for about 0.25 s
at most (counted in frames, so longer on a busy Mac); after that the mark fades in as with Reduce Motion, and Close does
not play late. A frame that cannot be drawn ends the motion with the still mark.

## Accessibility

- VoiceOver reads the window "About Arkt", then "Arkt" (the wordmark, an image), the version lines and the buttons.
  arkt.dev is a button with the hint "Opens in a new tab".
- The mark is not an accessibility element: the wordmark says the name, and Press is only play.
