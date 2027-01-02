# Page loading design

The loading indicator on the content card (#649): a 2 pt edge line inside the card's top edge. Prototype:
[`prototype.html`](prototype.html), states by hash `#<loading|split|small|theme2|idle>[&dark][&rm][&shot]`. Screens:
`screens/page-loading-<state>-<light|dark>.png` (2x, frozen on one frame of the loop; `loading-rm` is the Reduce
Motion variant).

The same line shows on the Peek's card and in Little Arkt windows (#1173), see
[Peek and Little Arkt](#peek-and-little-arkt).

Everyday chrome. No mustard: the indicator sits on the card's edge, and mustard is never a stroke. Picked over
B (Space glow) and C (orbit on the hairline).

## Shape

| | Value |
|---|---|
| Line | 2 pt high, radius 1 pt, 34 % of the card (or pane) width |
| Position | inside the card's top edge, clipped by the card's 10 pt corner radius |
| Color | `ShellTokens.loadingEdge` (new): `#202321` at 62 % light, `#FAF9F5` at 72 % dark |
| Increase Contrast | the same token at 85 % |
| Loop | translateX from -100 % to +300 % of the line's own width, 1.4 s, ease in-out (`cubic-bezier(0.45, 0, 0.55, 1)`), repeating, at 60 Hz (#649) |

The color is a fixed token pair; it does not follow the Space theme.

## States

| State | What it shows |
|---|---|
| `loading` | the selected tab of the card is loading; the line sweeps along the top edge |
| `split` | Split View: the left pane loads (its own line, 34 % of that pane), the right pane has focus and no line |
| `small` | smallest window (720 x 520): same sizes |
| `theme2` | a green Space theme: the line keeps the neutral ink color |
| `loading&rm` | Reduce Motion: a still full-width line that breathes in opacity |
| `idle` | page loaded: nothing on the card |

## Behavior

- Shown for the selected tab of each card while `isLoading` is true. Each Split View pane has its own line.
- No flash: show only after 150 ms of loading; once shown, stay at least 400 ms; fade out over 200 ms when the load
  finishes.
- A navigation that starts while the line is fading restarts the loop without a jump (opacity animates from its
  current value).
- Background tabs show nothing on the card, and the sidebar row is unchanged (no spinner).

## Peek and Little Arkt

Decided on 2 January 2027 (#1173): a page that loads in a Peek or in a Little Arkt window shows the line of the main
window, at the top edge of its card. Not picked: B, a circle by the address and around the Peek's Close control, and C,
the line with the site's name on the empty card.

It is the same view with the same size, colors, timing, motion, Reduce Motion variant and VoiceOver words; only the
card is another one. Screens of the built result, drawn by `PageLoadingScreenshotTests`:
`screens/page-loading-<peek|peek-rm|peek-small|little-arkt|little-arkt-rm>-<light|dark>.png`.

| | Peek | Little Arkt |
|---|---|---|
| Place | top edge of the Peek's card, over its Toolbar when that shows | top edge of the page's card, below the window's top bar |
| Corners | clipped by the card's 10 pt corners | the same |
| Controls | the grabber is above the card; the round controls are beside it, or in a narrow window inside it, below the line and drawn over the card | the window's buttons, the address and Open in are in the top bar, above the card |
| Tone | the Peek's light or dark tone, as its card | the window's appearance |

- **Other pages:** each card shows its own page only. The page under a Peek keeps its own line for its own load, under
  the scrim and silent for VoiceOver. Each Little Arkt window has its own line.
- **Closing:** the line fades as the card starts to leave, and none comes up on a card that leaves. A Peek that turns
  back (Reopen, Esc on its way into a tab) has its line again while the page still loads, and it is not announced again.
- **Open as Tab, Add to Split View:** the line fades on the Peek's card and is on the tab's card at once when the page
  is there, without a new 150 ms.
- **Open in from Little Arkt:** the line fades with the small window. The main window counts from the page's arrival, so
  its line comes 150 ms later, as for every page that changes windows.
- **After a move** the line is announced again: the page is on another card.
- **Private windows:** the same. Nothing about a load is stored.

## Motion

| Moment | Motion | Reduce Motion |
|---|---|---|
| Appear | opacity 0 to 1, 0.2 s ease-out | same |
| Loop | translateX sweep, 1.4 s, ease in-out, at 60 Hz | full-width line, opacity 0.35 to 1 and back over 1.6 s, ease in-out, at 60 Hz |
| Finish | opacity to 0, 0.2 s | same |

Core Animation only: one transformed layer under the card's corner mask. Never per-frame layout or a redraw of the
card.

## VoiceOver

- The card announces "Loading" once when the line appears, not on every loop. "Loaded" is not announced.
- The line itself is not an element; the card's value reads "Loading" while it shows.

## Answered questions

1. Direction: A, edge line.
2. Thresholds: accepted as drawn, 150 ms delay before showing and 400 ms minimum once shown.
3. Background tab loading in the sidebar row: nothing is shown. This is the sheet's default; the maintainer did not
   ask for a row indicator.
