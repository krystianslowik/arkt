# Logo motion

Four motions of the Arkt ribbon. The maintainer played them and approved them as final on 2026-12-25. The numbers 1, 2, 4 and 6
are the ones used while choosing. Every motion ends on the still mark, [`arkt-mark.svg`](../brand/vector/arkt-mark.svg).

Prototype: [`prototype.html`](prototype.html), one file, no network, needs WebGL. Dark, Reduce Motion, quarter speed and a
time slider are on the page. Stills: `screens/<motion>-<light|dark>.png`.

Design only: nothing here is built or tried in the app.

| Motion | What happens | Meant for | Length |
|---|---|---|---|
| **Fold** (1) | the ribbon glides in, folds four times and lays down the stem last | the welcome page (No Space yet); plays once | 1.7 s |
| **Close** (2) | the mark is almost ready, the last fold drops shut | app start and the About window; plays often | 0.5 s |
| **Line** (4) | the folds open into a thin line, then the ribbon rolls up again | an empty tab, when a page starts to load | 4.4 s |
| **Press** (6) | the foot of the letter lifts and lies down again | a click on the mark, in About or on an empty tab | 0.6 s |

Only the welcome page is in an approved design. The other places are ideas from the prototype and need their own design; see
"Open".

- **Fold**: text and buttons are there from the start and do not wait for it.
- **Close**: never holds back a window. If the app is ready late, show the still mark instead of starting late.
- **Press**: starts at once. A second press can come at any time: the shape of that moment stays and fades over 0.2 s while the
  new lift starts, so nothing jumps.

## Fold on the welcome page

Place and size follow [`design/look-2027`](../look-2027/README.md), group 6: the mark is `w` wide, `w / 4` from the top and the right.
While it moves, the ribbon needs more room than the mark:

| Beyond the mark | Of `w` | At `w` = 320 |
|---|---|---|
| Left | 0.36 | 115 |
| Right | 0.16 | 51 |
| Top | 0.23 | 73 |
| Bottom | 0.20 | 65 |

That is 486 x 441. The prototype draws in 524 x 460, which leaves some spare room, in the 1080 x 640 window. There the ribbon
stays inside the card and above the title. In a low window it can reach the title's height for a moment, because the mark
itself only keeps 24 above it. Not drawn yet; the safe choice there is the Reduce Motion version. Right to left, the mark moves
to the left and never flips; the motion does not flip either, and the room it needs there is not checked.

## Reduce Motion

Opacity only, no movement:

| Motion | Instead |
|---|---|
| Fold, Close | the mark fades in over 0.25 s |
| Line | the mark fades to the line over 0.25 s; from 2.42 s it fades back over 0.25 s |
| Press | the mark dims by 22 % and is back after 0.35 s |

Follow the system setting also when it changes during a motion.

## Light and dark

The ribbon has the same colors in both; only the ground changes, so the layer is transparent. Checked on `#FAF9F5` and `#202321`,
and Fold also on the Dune and Indigo Space colors. Other grounds are not checked.

## What the app needs

- **Metal** for the moving ribbon: it really bends and covers itself, so Core Animation is not enough. One view and one mesh
  (289 x 27 points) serve all four. To port from the prototype: the mesh (`buildRibbon`), the pose (`pose`), the shader (`VS`, `FS`)
  and the short function of each motion (`makeFold`, `makeClose`, `makeLine`, `pressMesh`).
- **The still mark is not redrawn.** Use the brand file itself. The mark fades in over the ribbon in the last 0.1 s, and another
  drawing of it would jump there. Ribbon and mark need the same color space (sRGB) and similar edge smoothing.
- **Time, not frames.** Every picture depends only on the time (and, for Press, on the shape at the last press). Take it
  from the display link's target time. Work out the springs once and store them. Stop the display link when the motion ends or the view is hidden.
- **Accessibility**: as for the still mark on the welcome page, not an element there. Where Press works on a click, the
  design of About and of the empty tab decides the label.

## Open

1. **Line and the loading bar.** The approved bar ([`design/page-loading`](../page-loading/README.md)) is a neutral 2 pt line at the card's top edge
   that sweeps, and mustard is not used for it. Halfway, Line is a gold line. How one becomes the other, and whether it should, is
   not designed. A real page also takes as long as it takes: the still part between 2.22 and 2.42 s is the place to wait.
2. **Line on light.** The line is `#E9B520`, about 1.8:1 on `#FAF9F5`. It cannot be the only sign that a page loads.
3. **Interruption.** Only Press is designed for it. The others start again from 0 in the prototype. What happens when a page
   is ready early, a window closes or the user types is not decided.
4. **120 Hz.** Not seen on a 120 Hz screen, and not measured in the app. A frame has 8.3 ms there. Look first at the fast moments
   of Line: 0.7, 1.0, 3.1 and 3.27 s.
5. **Press on hover.** The prototype plays it on a click and when the pointer enters. In the app hover could play it very often, so
   whether it does is to be decided. Decided for the About window: on a click only ([`design/about`](../about/README.md)).
6. **Places for Close, Press and Line.** Close and Press have theirs in the About window, designed in
   [`design/about`](../about/README.md); the app still opens the standard macOS panel. No design shows
   the mark at app start. An empty Space shows a dashed square and New Tab opens the command bar
   ([`design/look-2027`](../look-2027/README.md), group 6), so there is no mark to click or to unfold.
7. **Fold again.** Whether it plays again when the welcome page comes back is not decided.

Known and accepted: in Fold only a narrow piece of the ribbon's end shows at 0.67 to 0.70 s, and it slows down a little near 1.10 s. In
Line the end is thin for two or three frames near 0.66 s. In Close a faint shade shows in the fold at 0.13 to 0.17 s.

## Final values

Copied from the prototype. Times in seconds, angles in radians, lengths in units of the mark's 456 grid; the ribbon is about 1,409 long.
`at` is the start, `len` the length, `curve` a cubic Bezier with the four numbers of `CAMediaTimingFunction`. Springs: `hz` is the
pull, `damp` under 1 swings past once, `amount` is the strength.

### Fold

```js
const FOLD={end:1.7,
 glide:{at:-0.068,len:0.701,curve:[0.3,0.35,0.35,1],by:230}, // the strip glides in along its own direction
 front:{from:20,steps:[ // by = ribbon units covered by this step
  {at:-0.023,len:0.701,by:355,curve:[0.35,0.15,0.45,1]} /* round of the loop, up to the fold on the left */,
  {at:0.316,len:0.588,by:330,curve:[0.5,0,0.35,1]} /* the fold left of the loop, then the bar */,
  {at:0.575,len:0.586,by:290,curve:[0.5,0,0.35,1]} /* the fold behind the stem */,
  {at:0.805,len:0.542,by:310,curve:[0.5,0,0.35,1]} /* the fold at the left tip */,
  {at:1.096,len:0.618,by:349,curve:[0.5,0,0.22,1]} /* over the top, the stem last and heavier */]},
 reach:235, // length of ribbon that is folding at one time
 head:[ // the visible end runs ahead of the folding, from 250 to the full length
  {at:0.023,len:0.791,by:300,curve:[0.4,0,0.5,1]},
  {at:0.415,len:0.527,by:356.4,curve:[0.5,0,0.5,1]},
  {at:0.645,len:0.635,by:219.7,curve:[0.5,0,0.5,1]},
  {at:0.863,len:0.513,by:282.5,curve:[0.45,0,0.3,1]}],
 turn:{ // radians, mid-fold: curl = the free end rolls over softly, so it stays wide; twist = one corner leads
  loop:{twist:0.021,curl:0.851},
  back:{twist:-0.049,curl:1.462},
  tip:{twist:-0.038,curl:2.118},
  top:{twist:0.016,curl:-1.823}},
 follow:{ // the free part trails its fold on a spring, swings past once and settles; foot = sideways, at the end
  loop:{hz:3.2,damp:0.6,amount:1.116},
  back:{hz:3.2,damp:0.6,amount:1.4},
  tip:{hz:3.2,damp:0.6,amount:1.061},
  top:{hz:3,damp:0.55,amount:0.3},
  foot:{hz:2.6,damp:0.45,amount:0.22}},
 spread:260,reachEnd:230.401,rest:.08,
 square:15}; // the end's round corners get tighter mid-fold: seen from the side, wide rounding turns into thin horns
```

### Close

```js
const CLOSE={end:.5,show:.07,
 top:{from:.67,at:.03,len:.37,curve:[.48,0,.20,1]},   // the fold over the top
 tip:{from:.90,at:.02,len:.34,curve:[.40,0,.25,1]},    // the fold at the left tip closes with it, a little ahead
 give:{at:-.04,len:.20,amount:.05},                    // radians: the stem first lifts a touch
 twist:-.45,                                            // radians: one corner leads
 lip:-1.1,                                            // radians: the far end curls a little while it is open, so it is seen wide
 follow:{hz:3.4,damp:.55,amount:.9},foot:{hz:3.0,damp:.42,amount:.20},rest:.10,
 cover:[.3,1],edge:[.12,.4]}; // when the drawn shade of the mark returns (0 to 1 = how far the fold is). At the fold itself earlier, so its inside does not show as a dark spot
```

### Line

```js
const LINE={end:4.4,
 open:{ // unrolling: a fold holds, gives way, opens fast and lies down softly; the next one is already being pulled
  top:  {at:.08,len:.66,curve:[.56,0,.22,1]},  // the stem lifts off, over the top
  tip:  {at:.44,len:.58,curve:[.56,0,.22,1]},  // the fold at the left tip
  back: {at:.63,len:.74,curve:[.44,0,.32,1]},  // the fold behind the stem
  loop: {at:1.06,len:.58,curve:[.52,0,.22,1]}, // the fold left of the loop
  curl: {at:1.14,len:.78,curve:[.45,0,.20,1]}, // the round of the loop straightens
  level:{at:.90,len:.80,curve:[.45,0,.30,1]},  // the ribbon turns level
  line: {at:1.14,len:1.08,curve:[.40,0,.22,1]}, // ribbon becomes line: thinner, longer, up to the edge
  tint: {at:1.24,len:.56,curve:[.40,0,.40,1]}},
 close:{ // rolling up: a gather, then each fold snaps shut with a soft landing, the stem last and heavier
  line: {at:2.42,len:.66,curve:[.50,0,.30,1]},
  tint: {at:2.46,len:.40,curve:[.40,0,.40,1]},
  level:{at:2.60,len:.60,curve:[.45,0,.30,1]},
  curl: {at:2.50,len:.62,curve:[.50,0,.25,1]},
  loop: {at:2.68,len:.42,curve:[.62,0,.26,1]},
  back: {at:2.80,len:.70,curve:[.44,0,.36,1]},
  tip:  {at:3.04,len:.50,curve:[.56,0,.26,1]},
  top:  {at:3.28,len:.60,curve:[.58,0,.16,1]}},
 follow:{ // the free part trails its fold on a spring: hz = pull, damp = under 1 swings past once, amount = radians
  top:{hz:2.6,damp:.52,amount:1.5},tip:{hz:2.5,damp:.55,amount:1.3},back:{hz:2.5,damp:.55,amount:1.2},loop:{hz:2.6,damp:.55,amount:1.2},
  foot:{hz:2.1,damp:.42,amount:.34}, // the stem's foot swings sideways past its place once and settles: the weight at the end
  sag:{hz:2.3,damp:.42,amount:.9}}, // the line hangs, is pulled tight, passes straight once and settles
 twist:{tip:.9,back:0},
 lift:{open:{back:{sway:-1.12,twist:1.90,reach:800},loop:{sway:-.5,twist:-1.2,reach:300}},close:{back:{sway:-1.15,twist:1.96,reach:800},loop:{sway:-.5,twist:-1.2,reach:300}}}, // mid-fold the arm (back) and the loop's end (loop) lift sideways and turn their face to the viewer
 // radians: the free arm turns a little along its length mid-fold, so it is never seen edge-on all at once
 spread:{top:75,tip:330,back:420}, // how far past its fold the trailing bend reaches, in ribbon units (top: beyond the end)
 evenOut:[.02,.9], // while the fold behind the stem opens, the width evens out
 coverOff:.55,    // the drawn folds give way to live shading during this part of the first fold
 rest:.12,        // springs and camera are fully at rest this long before the end
 endTwist:{open:{at:0.56,len:0.46,amount:0.60,curl:1.59,reach:241},close:{at:2.99,len:0.60,amount:0.22,curl:1.70,reach:266}}, // the arm's far end curls over softly as it turns (curl, amount = a little twist), so it never narrows to a point
 light:.55, // how strongly light runs over the fold that is moving
 camera:{halfWidth:292,halfHeight:182,ahead:.12,soft:.10}, // keeps the whole ribbon on the stage
 lineScale:.5,lineY:26,lineThin:.12};
```

### Press

```js
const PRESS={end:.6,
 root:{at:0,up:.12,down:.27,amount:.50},   // radians: the bend where the stem leaves the page
 tip:{at:.045,up:.13,down:.27,amount:.52}, // the foot itself, later: it trails up and flicks as it comes down
 lead:{at:0,len:.40,amount:.28},           // one corner leads up, then the other leads down: the swap happens at the top
 side:{at:.02,len:.40,amount:.08},         // meanwhile the foot swings a little sideways, so it draws a small loop
 rest:{at:.26,len:.24,amount:.028}};       // and passes its place by a hair before it lies still
```
