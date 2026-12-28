# Places for the logo motions

**Draft. Points 2, 3 and 4 are open: the maintainer has not answered yet.** What is written here is the designer's recommendation.
Nothing of it should be built before the answer.

The four motions are approved ([`design/logo-motion`](../logo-motion/README.md)): Fold, Close, Line and Press. This says where each of them
plays. Screens: [`screens/`](screens), stills at 1x. Nothing was built or tried in the app.

| Point | Place | Motion | State |
|---|---|---|---|
| 1 | About window | Close when it opens, Press on a click | decided (B), see [`design/about`](../about/README.md) |
| 2 | App start | none | **open**, recommended: A |
| 3 | Import finished | the second half of Line | **open**, recommended: C |
| 4 | Welcome page | Fold, once per launch | **open**, recommended: A |

For all: a motion never holds anything back. Text, buttons and results are there at once. Closing the window stops it; typing does
not. Press plays on a click only, never when the pointer passes.

## 2. App start (open)

- **A, recommended: no mark.** The window appears with the tabs of last time. A mark before that would only be waiting time.
- **B:** Close plays on the empty card until the page shows. The window is not delayed here either.

## 3. A page loads, or an import finishes (open)

- **A:** Line plays in an empty Space while the first page loads. It needs a new ending, since no mark stands there today.
- **B:** Line plays in the import sheet for as long as the import takes.
- **C, recommended: nothing while it runs; when everything came over, the line rolls up into the mark.** One short moment for a good end, and
  nothing gold that could be taken for a progress bar.

| Running | Just finished | Still |
|---|---|---|
| ![Running](screens/import-running-light.png) | ![The line rolls up](screens/import-late-light.png) | ![The mark](screens/import-end-light.png) |

C in detail, for the import sheet of the File menu:

- **Place**: mark 76 wide, 20 from the sheet's top and right edge, so it ends in line with the rows and Done. It uses the room that the
  overall progress bar leaves. The sheet is 500 wide and 431 high while it runs and afterwards, so nothing jumps.
- **Time**: 2.1 s. The line fades in over 0.12 s at 2.30 s of Line and plays to its end at 4.4 s. It starts 0.6 of the mark's width further
  left and slides to its place between 2.5 and 3.7 s, eased at both ends (`u * u * (3 - 2 * u)`).
- The result and Done are there from the first moment. Done closes at once.
- **Something is missing, or it was cancelled**: no mark (`import-partly`).
- **Reduce Motion**: the mark fades in over 0.25 s (`import-reduce-motion`).
- The import in the first run keeps its particles and gets no mark.
- VoiceOver: the mark is not an element. "Import finished" is announced as today.

## 4. The welcome page (open)

- **A, recommended:** Fold plays the first time the page shows after a launch. Later in the same launch the still mark is there at once.
- **B:** Fold plays every time the page shows.

For both, in a low window:

| 1080 x 520 | 690 x 474 | Reduce Motion |
|---|---|---|
| ![Low window](screens/welcome-low-light.png) | ![Low and narrow window](screens/welcome-low-narrow-light.png) | ![Still mark](screens/welcome-low-narrow-reduce-motion-light.png) |

- Fold plays wherever the page shows the mark. If the ribbon's room would touch the title, the mark fades in over 0.25 s instead.
  At the two sizes above it does not touch it.
- Where the page shows no mark because it is too small, nothing plays.
- Resizing during the motion: the mark follows its place, the motion goes on.
