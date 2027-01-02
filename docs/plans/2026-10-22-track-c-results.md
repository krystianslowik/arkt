# Track C results: shell smoke (C7)

## Phase 1: functional smoke (2026-10-23, loaded machine)

| | |
|---|---|
| Date | 2026-10-23 |
| Machine | Apple silicon MacBook Pro, 120 Hz ProMotion; macOS 27 |
| `screenMaxFPS` | 120 |
| Load (1/5/15 min) | 75-123 during the runs (e.g. `116.82 112.28 114.35` at the end) |
| Chromium build | running |
| Build | Release, `xcodebuild -configuration Release -jobs 2` under `nice -n 20`, `** BUILD SUCCEEDED **` |

Because the 1-minute load was 8-12x the core count, the 120 Hz gates are recorded as
`NOT-MEASURABLE` (the same rule as the C5 earliest-frame check) and are pending phase 2 below. The
functional part does not depend on load and passed.

### Scripted smoke (`SmokeRunner`, Release binary, `-ArktSmoke YES`)

The runner drives the same code paths as user input: the command bar's `toggle` / `setQueryForTesting` /
`commit`, the pager's `beginTracking` / `track` / `endTracking` stepped once per vsync (20 frames of 9 pt,
the same shape as the GUI pacing test), and `nextSpace` / `previousSpace` for the keyboard. It exits 0
(functional PASS, pacing PASS), 1 (functional PASS, pacing FAIL or NOT-MEASURABLE) or 2 (functional FAIL).

4 runs, all `functional: PASS`, `exampleLoaded: true`, `exampleTitle: "Example Domain"`, every interaction
landed on its expected page, exit code 1 (`pacingVerdict: NOT-MEASURABLE (load ... on 10 cores)`).

| Run | load1 | bar first ms | bar warm p95 ms | swipe-next over8.6 / max ms | swipe-back over8.6 / max ms | key-next | key-previous |
|---|---|---|---|---|---|---|---|
| 1 | 93.6 | 19.93 | 28.28 | 0 / 8.33 | 1 / 25.96 | 0 / 8.33 | 0 / 8.33 |
| 2 | 75.6 | 20.22 | 22.01 | 0 / 8.33 | 1 / 18.25 | 0 / 8.33 | 0 / 8.33 |
| 3 | 103.5 | 19.42 | 24.45 | 0 / 8.33 | 1 / 18.01 (frame 6) | 0 / 8.33 | 0 / 8.33 |
| 4 | 108.0 | 37.15 | 29.45 | 0 / 8.33 | 0 / 8.33 | 0 / 8.33 | 0 / 8.33 |

Frames per interaction: 82-83 (swipe), 71-72 (keyboard). Lead-in (interval 0, excluded from the gate) was
8.33 ms in every interaction except one 7.12 ms. Run 4 line in full:

```
ARKT_SMOKE {"commandBarFirstShowMs":37.14795829728246,"commandBarWarmP95Ms":29.445875028613955,"commandBarWarmShowMs":[1.1608333443291485,22.22912502475083,20.960541674867272,21.09691663645208,9.424583346117288,29.445875028613955,12.874833308160305,10.275208333041519,33.40987500268966,10.120249993633479],"cores":10,"exampleLoaded":true,"exampleTitle":"Example Domain","functional":"PASS","functionalFailures":[],"interactions":[{"expectedIndex":1,"frames":83,"hitches":[],"index":1,"label":"swipe-next","leadInMs":8.333333302289248,"maxMs":8.333333360496908,"over8_6ms":0,"overBudgetPct":0,"p99Ms":8.333333360496908},{"expectedIndex":0,"frames":83,"hitches":[],"index":0,"label":"swipe-back","leadInMs":8.333333360496908,"maxMs":8.333333360496908,"over8_6ms":0,"overBudgetPct":0,"p99Ms":8.333333360496908},{"expectedIndex":1,"frames":72,"hitches":[],"index":1,"label":"key-next","leadInMs":8.333333302289248,"maxMs":8.333333360496908,"over8_6ms":0,"overBudgetPct":0,"p99Ms":8.333333360496908},{"expectedIndex":0,"frames":72,"hitches":[],"index":0,"label":"key-previous","leadInMs":8.333333360496908,"maxMs":8.333333360496908,"over8_6ms":0,"overBudgetPct":0,"p99Ms":8.333333360496908}],"load1":108.00048828125,"pacingVerdict":"NOT-MEASURABLE (load 108.00 on 10 cores)","screenMaxFPS":120}
```

Observations (loaded, so indicative only):
- The swipe back to Space 1 (the Space holding the live example.com WKWebView) had one 18-26 ms frame in 3
  of 4 runs, at frame 6 of the tracking phase in run 3; the swipe away from it never did. Keyboard switches
  were clean in all 4 scripted runs. Check on the idle machine whether this survives (candidate: the web
  view's page being un-hidden / composited as it comes on screen during the drag).
- Run 1 recorded a warm command bar show of -0.38 ms: a first-frame display-link callback already in flight
  when a hide/show pair ran back to back reported a vsync due before the new show. Fixed in
  `CommandBarController.firstFrame` (a frame whose `targetTimestamp` is not after `showStart` is skipped);
  runs 2-4 have no negative values.
- Warm command bar shows are 8-33 ms wall clock under this load, above the 16 ms gate; the C5 CPU-time gate
  (`show()` p95 < 4 ms) passed in the GUI suite. The wall-clock gate is pending phase 2.

### Interactive pass (Release app via `open -n`, System Events keystrokes, accessibility, screenshots)

Launched with `open -n .../Release/ArktShell.app` (pid <pid>), `caffeinate -u -t 900` held the display awake,
keystrokes were sent through System Events after bringing the process frontmost by pid (permitted), the
accessibility tree was read with a JXA walker, screenshots are of the window rect only, and the app was
quit with `kill -TERM <pid>`.

| Step | Input | Accessibility result | Screenshot |
|---|---|---|---|
| Launch | - | 1 window (AXStandardWindow); favorites grid of 6 buttons; Space title `Personal`; 8 outline rows; `Archive`, `New Tab`; group `Spaces` with buttons Personal (selected), Work, Dev; AXWebArea `Example Domain` | `c7-1-launch.png`: pink Personal theme, first pinned tab selected, page rendered |
| Command bar | Cmd-T, type `example.com` | 2 windows: an AXDialog with text field `example.com`; 6 result rows (open example.com selected, 4 "Switch to Tab", Search Google) | `c7-2-commandbar.png` |
| Open | Return | bar gone (1 window); new outline row `Example Domain` under the Today divider; web area `Example Domain` | `c7-3-example-opened.png`: new Today tab selected |
| Next Space | Cmd-Opt-Right | title `Work`, dot Work selected | `c7-4-space2-key.png`: light blue Work theme, second dot filled |
| Space 3 | Ctrl-3 | title `Dev`, dot Dev selected; web area `Sign in to GitHub` | `c7-5-space3-ctrl3.png`: dark blue Dev theme, dark sidebar flavor; card still blank 1.5 s after the switch (first network load); `c7-9-space3-after5s.png` rendered with favicon |
| Space 1 | Ctrl-1 | title `Personal`, dot Personal selected; the Today tab opened above is restored as active | `c7-6-space1-ctrl1.png` |
| Cmd-L | Cmd-L | AXDialog, field prefilled `https://example.com/` (selected) | `c7-7-cmdL.png` |
| Esc | Esc | bar gone, 1 window | `c7-8-esc.png` |

Perf log of the interactive keyboard switches (`/usr/bin/log show ... category == "perf"`; note that zsh
has a builtin `log`, so the full path is needed): 4 `pacing label=space-key` lines, frames 70-77, two with
`over8.6=0` and two with one 20.83 ms frame (load ~110). Recorded, not gated.

Accessibility notes for later: the main window has an empty AX title (no window title is set), and the
outline's divider row is an unnamed AXRow.

Screenshots and AX dumps: `c7-*.png` and `c7-ax-*.txt` in a local scratch directory (not committed).

### Tests and checks

- `swift test -j 2` (full, including ShellKitGUITests): 80 XCTest tests, 0 failures; Swift Testing suites
  all passed. Pacing test lines (asserted=no, load 123):
  `space-swipe frames=83 over8.6=0 maxMs=8.33 leadInMs=8.33`, `space-key frames=71 over8.6=0 maxMs=8.33 leadInMs=8.33`;
  `commandbar.earliestframe p95=16.94 bound=21.26 load1=116.72 asserted=no`.
- WebKit isolation grep: no output; the guard variant prints only `ShellKit/Sources/FakeEngineKit/FakeEngine.swift`.

### C6 re-review minors folded in

- Resumed settles (touch-down freeze, then a vertical gesture) log as `space-resume`, not `space-key`.
- `FrameStats.leadInInterval`: the first interval of a pacing session (display-link start-up) is recorded
  apart and excluded from `frameCount`, `intervals`, `maxInterval` and both gates; it is printed as
  `leadInMs=` in the `pacing` log line, the GUI pacing test line and the smoke JSON, and logged as a
  `leadin` line instead of a `hitch` line. Hitch indices count from the first gated interval.
- `testTouchDownFreezesASettleAndVerticalResumesIt` asserts its `waitUntil`.
- `VelocityTracker` clamps a negative span (out-of-order timestamps) to 0 and returns 0 for a non-positive
  duration; tests for both lead-in and out-of-order timestamps added.

## Phase 2: idle-machine pacing (2026-10-23)

Conditions: Chromium build finished (`pgrep -x siso` empty), 1-minute load 3.5-6.2 on 10 cores, built-in
120 Hz panel (`screenMaxFPS` 120), Low Power Mode off, display held awake with `caffeinate -u -t 900`. Builds
and tests at normal priority with `-jobs 4` / `-j 4`. Meanwhile a Debug `ArktShell -ArktSmoke YES` process
(pid <pid>) was left running, and a second one (pid <pid>, `-ArktSmokeRepeat 20`) later. Correction:
both were started by this run. `xcrun xctrace record --launch -- <path inside the Release bundle>` resolved
the bundle id through LaunchServices and launched a stale Debug build, which has no smoke runner
and never exited. Both were killed (one by the coordinator, one here), the stale Debug product was
deleted, and the profiling recipe uses `--attach` only. The runs from before they started show the same
pattern as the later runs.

### Verdicts

| Gate | Result |
|---|---|
| Space keyboard switches, zero intervals over 8.6 ms | PASS-ish: 1 hitch in 74 interactions (key-next 0/37, key-previous 1/37) |
| Space scripted swipe, zero intervals over 8.6 ms | FAIL: swipe-next 0/37, swipe-back 8/37 interactions with one or two late frames (14-21 ms) |
| GUI pacing test (`testFramePacingDuringSwipeAndKeyboardSwitch`, asserted=yes) | 4 of 5 runs PASS; 1 run failed with `0@20.83` (first gated frame right after the test window opened) |
| Command bar CPU gate (`show()` main-thread CPU p95 < 4 ms) | PASS: 2.6-3.0 ms in the GUI test, about 1 ms in the app |
| Command bar earliest-frame gate, GUI test (asserted=yes) | PASS 5 of 5: p95 17.14 / 20.46 / 21.56 / 18.88 / 18.92 ms against bounds 22.59 / 23.84 / 26.01 / 24.61 / 24.29 |
| Command bar in the Release app (smoke, warm p95) | FAIL: 21-33 ms (the literal 16 ms gate and the earliest-frame bound of about 18.2 ms both miss) |
| Design section 5 (<= 1% of frames over one 120 Hz interval) | PASS in aggregate: 11 of 11471 frames (0.096%) over 8.34 ms across 148 interactions. Per interaction it fails 9 times (one late frame in about 82 frames is 1.2%) |

The 8.6 ms gate for swipes and the command bar's wall clock in the real app are not met at idle. Both are
diagnosed below; fixes are proposed, not implemented.

### Smoke runs (Release, `-ArktSmoke YES`)

The 3 runs as documented all printed `functional: PASS` with `exit=1` (pacing FAIL):

| Run | load1 | bar first ms | bar warm p95 ms | swipe-next | swipe-back | key-next | key-previous |
|---|---|---|---|---|---|---|---|
| 1 | 3.93 | 43.13 | 23.79 | 0 / 8.33 | 1 / 16.67 (`22@16.67`) | 0 / 8.33 | 0 / 8.33 |
| 2 | 4.09 | 35.22 | 22.26 | 0 / 8.33 | 1 / 16.67 (`37@16.67`) | 0 / 8.33 | 0 / 8.33 |
| 3 | 4.20 | 49.62 | 22.56 | 0 / 8.33 | 1 / 16.67 (`33@16.67`) | 0 / 8.33 | 0 / 8.33 |

(cells: over8.6 / max ms; `frame@ms` counts from the first gated frame; tracking is frames 0-19, the settle
follows.) Diagnostic runs that followed:
- `-ArktSmokePause 3`, with 3 s between interactions: 1 of 3 runs still hitched on swipe-back (`33@19.40,34@13.94`), and that run also had the only key-previous hitch (`7@20.83`). Waiting after a Space switch does not remove the hitch.
- `-ArktSmokeRepeat 15`: swipe-back 3/15 (`24@16.74`, `47@20.81`, `20@19.26,21@14.08`), the other three 0/15.
- `-ArktSmokeRepeat 25` under Time Profiler: swipe-back 3/25 (`20@17.54`, `43@16.85`, `33@16.74`), the others 0/25.

Totals over 23 smoke runs: swipe-next 0 hitches in 3082 frames, swipe-back 10 in 3072 (8 of 37
interactions), key-next 0 in 2658, key-previous 1 in 2659.

### Swipe-back hitch: diagnosis

- The new `hitch` log line records how late each display-link callback ran. At a hitch the callback is on
  time (`lateMs` 0.01-0.07). The previous callback ran 0.02-5.4 ms late, and one vsync was skipped. So the
  main thread was busy across a vsync; the display link did not fail on its own.
- A Time Profiler trace (attached to a `-ArktSmokeRepeat 25` run) caught a `Hitch` signpost event, the
  pacer's new `emitEvent("Hitch")`. Just before it the main thread ran 17 ms without a break (1 ms samples,
  34.843-34.860 s). 16 of those 17 samples are inside one `CA::Transaction::commit` started from
  `SpacePagerView.apply(offset:)` (the spring settle's strip move). The commit runs
  `-[NSViewBackingLayer display]` -> `-[_NSSimpleImageView updateLayer]` ->
  `-[NSImage CGImageForProposedRect:]` -> `NSImageSymbolRepProvider bestRepresentationForImage:` ->
  `_NSSimpleLRUCache objectForKey:creationBlock:`. That call evicts old `NSSymbolImageRep` /
  `CUINamedVectorGlyph` entries (dealloc) and rasterizes new glyphs (`CUICGBitmapContextCreate`,
  `CGBitmapContextCreate`).
- Cause: SF Symbol image views are re-rasterized (the trace does not name the view; the likely ones are the
  outline cells' symbol icons, such as the folder and split icons, and the bottom-bar buttons) in the middle of the swipe. AppKit's symbol representation cache is a
  small LRU, so the shell's symbol variants (several symbols x light/dark x tint x the command bar's icons)
  push each other out, and every redisplay pays for a vector-glyph rasterization (several ms each) inside
  the frame's commit. The likely reason it shows on swipe-back (inferred, not traced) is that the swipe-next settle activates the destination Space's
  tab. `activate` pushes row states into every page's outline, so the hidden Personal page's cells are left
  needing display, and they redraw when the page is moving on screen.

Proposed fix (not implemented, for review):
1. Rasterize symbol icons once per (symbol, point size, flavor/tint, backing scale) into plain bitmap
   `NSImage`s (or `CGImage` layer contents) held in a small ShellUI cache, and give the image views those,
   so AppKit's symbol LRU is never consulted on the hot path. Prewarm the cache at launch, next to the
   command bar prewarm.
2. In `SidebarController.activate`, push row states only to cells whose state changed (today every page's
   outline gets `setRowStates`). Also skip `setFlavor` when the flavor is unchanged, since a settle and a
   commit call it unconditionally.
3. Re-run `-ArktSmokeRepeat 25` after the fix: the gate is 0 hitches in 100 interactions.

### Command bar in the app: diagnosis

- The work inside `show()` is small: about 1 ms main-thread CPU and wall time in the Release app (per-show
  `commandBarWarmCPUMs` / `commandBarWarmWallMs` added to the smoke JSON).
- The slow part is the time from show() to the first tick of the bar's display link. `vsyncWait`
  (show() to the first callback's vsync) is bimodal in the app: either -5 to +6 ms or 10-19 ms, so the
  total is about 2.5-4 frames instead of at most 2. In the GUI test (accessory app, InMemoryEngine, no web
  view) it stays within one frame. The 30 ms gap between shows that the GUI test uses did not help: the
  app's warm p95 was mostly 30-33 ms with it (two runs 15.8 and 21.9), against 21-26 ms back to back.
- The extra frames sit between `makeKeyAndOrderFront` and the window server putting the panel on screen,
  where the display link on the panel's view is attached. The shell's main thread is not the bottleneck,
  and with this proxy the measured value also depends on when that link re-attaches.

Proposed fix (not implemented, for review):
1. Keep the panel ordered in at all times (alpha 0, `ignoresMouseEvents`, no shadow while hidden), and show
   it by setting alpha and `makeKey`. That turns show into a single Core Animation commit with no
   window-server ordering. Check that focus and key-window behavior (KB-003, resign-key hides) still hold.
2. Measure the first frame with a display link on the parent window, which is always attached, plus a
   Core Animation commit handler that confirms the bar's commit. Then measurement noise no longer depends
   on the link re-attaching.

### GUI tests

- `swift test -j 4 --filter 'testFramePacingDuringSwipeAndKeyboardSwitch|testAppearsUnder16ms'` (first run):
  `commandbar.earliestframe p95=17.14 bound=22.59 load1=3.45 cores=10 asserted=yes`;
  `spacepager.pacing label=space-swipe frames=83 over8.6=1 maxMs=20.83 leadInMs=13.77 asserted=yes hitchesMs=[0@20.83]`
  (failed); `label=space-key frames=72 over8.6=0 maxMs=8.33 leadInMs=8.33 asserted=yes`.
- The next 3 pacing-test runs and the full-suite run: `space-swipe over8.6=0 maxMs=8.33` (lead-in 7.9-11.9 ms),
  `space-key over8.6=0`, all asserted=yes. The one failure is the first gated frame right after the test
  window appears (lead-in 13.8 ms). That matches the start-up effect the lead-in split was meant to
  isolate, but here it spilled into frame 0. If it recurs, have the test wait a few frames after
  `showWindow` before it measures.
- Full `swift test -j 4`: 80 XCTest tests, 0 failures; all Swift Testing suites passed.

### Diagnostics added in this phase

- The `hitch` log line now carries `lateMs` and `prevLateMs` (how late this callback and the previous one
  ran after their vsync), and the pacer emits a `Hitch` signpost event (Points of Interest) at every hitch.
- SmokeRunner: `-ArktSmokeRepeat N` (N swipe and keyboard rounds), `-ArktSmokePause S` (seconds between
  interactions), per-show `commandBarWarmCPUMs` / `commandBarWarmWallMs` / `commandBarWarmVsyncWaitMs`, and
  a 30 ms gap between command bar shows, matching the GUI test.
- Profiling recipe: launch `.../Release/ArktShell.app/Contents/MacOS/ArktShell -ArktSmoke YES -ArktSmokeRepeat 25`,
  then `xcrun xctrace record --template 'Time Profiler' --instrument os_signpost --attach <pid> --time-limit 70s`,
  and export the `os-signpost` and `time-profile` tables around the `Hitch` events.
  (`xctrace --launch` did not run the smoke; attach instead.)

### Still pending for the user

- Plan step 4, manual trackpad pass: open the Release app, Cmd-T, `example.com`, Enter, then 10 real
  two-finger swipes (5 each way, mixed slow drags and flicks), then
  `/usr/bin/log show --last 5m --info --style compact --predicate 'subsystem == "dev.arkt.shell" AND category == "perf"' | grep -E 'pacing label=space-swipe|hitch|commandbar.show'`.
  Expect 10 `pacing label=space-swipe` lines. Given the diagnosis above, expect occasional `over8.6=1`
  on swipes into a Space whose page was invalidated while hidden, until the symbol fix lands.
- C6 follow-ups I3 / I4: the profile shows symbol rasterization inside the commit, not scroll-view or
  `setFrameOrigin` cost, so these are not needed now. M9 (flavor flip): not exercised. The smoke only
  switches between Personal and Work, which are both light.

## Fixes and after-fix numbers (2026-10-23)

Commits: "Cache SF Symbol bitmaps; push only changed row states" (also adds the smoke watchdog and
the hitch log's `lateMs` / `prevLateMs` / `frameMs`), and "Keep the command bar ordered in and show
by alpha".

### What changed

1. `SymbolImageCache` (ShellUI) renders every SF Symbol once per (name, box, weight, color, backing scale)
   into a single `NSBitmapImageRep`, and letter tiles once per (letter, flavor, size, scale). The cache is
   prewarmed when the shell window is created. Sidebar row and folder/split icons, favorites letters,
   bottom-bar buttons and command bar icons all use it, with no template tinting.
   - `SidebarOutlineController.setRowStates` touches only rows whose state changed
     (`Resolver.changedNodes(from:)`).
   - `SidebarContainerView.setFlavor` is a no-op when the flavor is unchanged.
2. The command bar panel is ordered in once at prewarm and presented by alpha plus `makeKey`. While hidden it
   ignores the mouse, cannot become key, sits outside the Cmd-` cycle (`.ignoresCycle`) and reports no
   accessibility element or children.
   - If app activation hands the hidden panel key status, it passes key status to the shell window
     (deferred one run loop turn).
   - `show()` orders the panel back in only if `hidesOnDeactivate` ordered it out.
   - The first frame is measured on the parent window's display link: the first vsync after a run loop
     observer (ordered after Core Animation's commit observer) marks the show's commit.
     `CATransaction.addCommitHandler` does not exist in this SDK.
3. SmokeRunner:
   - The watchdog `_exit(3)`s after `-ArktSmokeTimeout`, else 60 s + 8 s per round, and prints
     `ARKT_SMOKE {"functional":"TIMEOUT"}`.
   - The command bar gate is the adopted earliest-frame bound (wall p95 + 2 refresh intervals + 0.5 ms,
     18.2-18.5 ms here) instead of an absolute 16 ms.

Tests added: `SymbolImageCacheTests` (7), `ResolverDiffTests`, `testActivationRepaintsOnlyChangedRows`,
`testRowGlyphsAreCachedBitmaps`, `testHiddenPanelStaysOrderedInButIsInert`,
`testShowOrdersThePanelBackInAfterItWasOrderedOut`, `testFirstFrameIsAfterTheShowCommit`,
`testHiddenPanelThatBecomesKeyHandsKeyToTheShellWindow`; `testEscapeCloses` now checks alpha instead of
`isVisible`. Full `swift test`: 86 XCTest tests and all Swift Testing suites pass.

### Measurement hygiene found on the way

- `caffeinate -u` (declare user activity) produced hitches on a 5 s grid: the hitch timestamps of one
  25-round run fell at .566-.603 s past each 5 s boundary. Without it the swipe hitch rate dropped about
  five-fold. Do not run pacing with `caffeinate -u`; the display stayed awake through another app's
  display-sleep assertion.
- After the symbol fix, the remaining hitches were 20.8 ms intervals, which is 8.33 + 12.5 ms. The
  callback was on time and the main thread was idle (Time Profiler: 5 samples in the 40 ms before one).
  The Animation Hitches trace showed one missing app commit with renders still on cadence. Pinning the
  Space paging display links to 120/120/120 Hz did not change the rate (4 hitches in 300 interactions
  with the pin, 2 in 200 without), so it was reverted.
- Each measurement below ran only when `pgrep -x siso` was empty and the 1-minute load was below 6. The
  idle gate itself waited out several Chromium builds. Background CPU at measurement time: a Java process
  at 145-166% (r25 runs), UVFSXPCService and the spike Chromium app at about 97% (smoke runs), and
  a concurrent `xctrace --all-processes` at about 100% (GUI runs).
- The GUI runs compiled sources that contained another track's temporary, log-only diagnostics in
  `CommandBarController` / `SmokeRunner` (uncommitted, not part of either fix). The smoke runs used the
  Release build of the second fix commit.

### Swipe and keyboard pacing (gate: 0 intervals over 8.6 ms)

| Run | load1 | interactions | frames | over 8.6 ms | detail |
|---|---|---|---|---|---|
| before, phase 2 (23 runs) | 3.9-10.5 | 148 | 11471 | 11 | swipe-back 8/37, key-previous 1/37; 16-26 ms, main thread busy rasterizing symbols |
| after `-ArktSmokeRepeat 25` #1 | 5.53 | 100 | 7749 | 0 | PASS |
| after `-ArktSmokeRepeat 25` #2 | 5.72 | 100 | 7748 | 2 | one key-previous: `31@20.52, 32@12.81` |
| after `-ArktSmokeRepeat 25` #3 | 6.27 | 100 | 7750 | 0 | PASS |
| after standard smoke x3 | 5.5-10.3 | 12 | 930 | 0 | |
| GUI pacing test x5 (asserted=yes) | 5.6-5.9 | 10 | 770 | 0 | all PASS, lead-in 8.33 ms |

The 100-interaction gate passed in 2 of 3 runs. The single miss was one key-previous interaction with a
20.5 ms interval, the same signature as the residual described above. Design section 5: 2 of 23247 frames
(0.009%) over one 120 Hz interval across the three 25-round runs.

### Command bar (gate: warm-show p95 <= 18 ms, earliest frame)

| Run | warm p95 ms | earliest-frame bound ms | warm samples (sorted) |
|---|---|---|---|
| before, phase 2 smoke | 21-33 | (16 literal) | bimodal: 1-6 or 20-41 |
| after r25 #1 | 17.06 | 18.25 | 10.7 ... 17.1, 17.6 |
| after r25 #2 | 19.05 | 18.30 | 14.7 ... 19.0, 19.3 |
| after r25 #3 | 16.67 | 18.46 | 15.1 ... 16.7, 18.6 |
| after smoke #1 | 22.50 | 18.29 | 12.3, 15.6-18.2, 22.5, 25.8 |
| after smoke #2 | 18.68 | 18.34 | 16.6-17.7, 18.7, 20.8 |
| after smoke #3 (load 10.25, not measurable) | 22.60 | 18.23 | 11.1, 17.3-18.3, 21.8, 22.6, 31.1 |
| GUI test x5 (asserted=yes) | 17.52 / 11.23 / 10.84 / 17.06 / 10.99 | 19.31 / 17.54 / 17.56 / 17.52 / 17.55 | all PASS |

`show()` work is 1.1-1.3 ms wall. Medians moved from about 20 ms to 16-17.5 ms and the bimodal 20-41 ms
tail is gone. By construction the total is commit + 1 to 2 refresh intervals, so p95 sits at the 16.7-18.3
ms ceiling. The ≤ 18 ms gate passed in 2 of 5 idle smoke runs (17.06, 16.67) and missed in 3 (19.05,
22.50, 18.68). The misses are one or two shows per run that land a frame later (20.8-25.8 ms), which is
the same 1-frame slip as the swipe residual.

### Interactive check of fix 2 (Release app, System Events)

With a single activation: Cmd-T showed the bar (focused AXDialog, 2 windows), typing went into the field,
Esc closed it (focused AXStandardWindow, 1 window), and Cmd-L / Cmd-L and Cmd-T / Cmd-T toggled. After
switching to Finder and back with the bar hidden, the shell window was focused and the bar was not
listed. A click where the hidden bar sits reached the web content (click-through). The hidden panel is
never listed by accessibility. While the hidden panel was ordered in, an early build without the key
hand-back left an invisible key window after reactivation; the deferred hand-back fixes it (unit test).

Later keystroke runs were stopped: the spike Chromium app came to the front at one point, and System
Events keystrokes stopped reaching the shell. Some of them (Cmd-T, `x`, Esc, Cmd-L) may have reached
Chromium. Not verified interactively since then: deactivating while the bar is open, then reactivating
and pressing Cmd-T (covered by `testShowOrdersThePanelBackInAfterItWasOrderedOut`).

### Still open

- The 1-frame residual (about 1 in 100-150 interactions, and the command bar's late shows) with an idle
  main thread. Next step: a WindowServer-side trace (`--all-processes` Animation Hitches) correlating the
  missed app commit with compositor activity, on a machine without the Chromium spike or Java running.
- Manual trackpad pass (plan step 4, 10 real two-finger swipes): still for the user.

## C7 phase 3: post-fix measurement (2026-10-23)

Release build (`xcodebuild -target ArktShell -configuration Release -jobs 4` under `nice -n 10`), smoke
`-ArktSmoke YES -ArktSmokeRepeat 25` (100 interactions per run), 120 Hz built-in panel, no `caffeinate`.
`pgrep -x siso` was empty for every run. Another track's ShellKit GUI tests (`xctest`, track-e worktree) ran
at times, and system daemons (fileproviderd, suggestd) pushed load1 to 13-17 for a few minutes.
Every ArktShell process this phase started exited or was killed by PID (one stray from an
`xctrace --launch` attempt, pid <pid>, was killed).

### Verdicts

| Gate | Result |
|---|---|
| 0 intervals over 8.6 ms in 100 interactions (smoke) | Machine-dependent; not a stable PASS. First runs: 0 hitches in 700 interactions over the 7 counted runs (3 on the second fix commit, 4 with the fix below). One diagnostic run had 2 swipe-back hitches at load1 10.34, which the smoke marks NOT-MEASURABLE. Later runs, with suggestd at about 90% CPU and WindowServer at 15-50%: 1, 5, 1, 0 hitches on the committed build, and 3, 3 on an A/B build without the new KB-003 check (see below). Over those 6 runs, 4 of 6 failed the gate |
| Command bar warm p95 <= 18 ms (smoke) | FAIL on the second fix commit as committed (24.41 / 24.53 / 24.90). With the fix below, the representative runs (2-4 of the first set, then the 3 runs of the committed build) gave 14.96 / 17.64 / 18.16 / 17.38 / 17.13 / 15.91: 5 of 6 under the literal 18 ms, and 6 of 6 under the smoke's earliest-frame bound. Run 1 of the first set (15.65) is excluded as optimistic, see below |
| GUI tests `testFramePacingDuringSwipeAndKeyboardSwitch`, `testAppearsUnder16ms` | PASS 3 of 3, asserted=yes; earliest frame p95 10.95 / 10.44 / 10.71 ms (bounds 17.4-17.6); swipe `over8.6=0 maxMs=8.33` |
| Full `swift test -j 4` (ShellKit) | PASS: 88 XCTest tests (86 plus 2 new), 0 failures; all Swift Testing suites pass |
| KB-003 (resign key hides the bar) after the second fix commit | PASS. Covered by the existing delegate-level unit tests and by a new in-process smoke check that uses a real key change |

### Smoke runs on the second fix commit (before the fix in this phase)

| Run | load1 (smoke / uptime) | bar warm p95 | bound | warm shows (ms) | hitches |
|---|---|---|---|---|---|
| 1 | 8.82 / 8.55 | 24.41 | 18.43 | 11.4, 24.4, 10.9, 24.4, 12.1, 16.4, 25.9, 12.5, 16.3, 17.5 | 0 / 100 |
| 2 | 8.11 / 8.29 | 24.53 | 18.35 | 23.3, 10.9, 24.1, 11.8, 24.9, 12.3, 24.5, 13.6, 18.6, 10.4 | 0 / 100 |
| 3 (not measurable) | 11.89 / 10.93 | 24.90 | 18.28 | 11.4, 17.1, 18.6, 11.9, 24.9, 23.4, 11.0, 18.6, 12.0, 25.3 | 0 / 100 |

Runs 2 and 3 overlapped a concurrent `CommandBarTests` run.

### Command bar late show: root cause

The phase 2 note ("one show landing a frame late with an idle main thread") does not hold for the bar.
Temporary probes (later removed) logged a run loop observer at the first before-waiting after `show()`,
with thread CPU time, and counted `CommandBarCellView` inits.
- The late shows are not idle. Between `show()` entry and the commit, the main thread spends 9-15 ms of
  CPU (wall about equal to CPU), against 2-3.5 ms for the on-time shows. The split is bimodal, about every
  other show, and it holds over 200 back-to-back shows (12 s), so it is not launch settling.
- Each slow show creates 6 new `CommandBarCellView`s, one per result row; fast shows create none.
  `sample` (1 ms, 6 s) puts that time in the show's `CA::Transaction` flush. `NSTableView` layout calls
  `_addRowViewForVisibleRow` -> `tableView(_:viewFor:)` -> `CommandBarCellView.init` (`NSTextField`
  label creation), then text-field layout and CoreText drawing, plus the old cells' `NSTextField dealloc`.
- Cause: `show()` calls `reloadResults()`, which ran `table.reloadData()` even when the results had not
  changed. On about half the shows the table's reuse queue was already empty, so every cell was rebuilt
  inside the show's commit. That pushed the commit past a vsync and added one frame (8.3 ms), sometimes
  two.

Fix (this commit): `reloadResults()` reloads the table only when the new results differ
(`CommandBarResults.Result` is `Equatable`); row 0 is still selected on every show. Tests:
`testShowWithUnchangedResultsKeepsTheCells` (it fails without the fix: the cell is rebuilt and
reconfigured) and `testShowWithChangedResultsReloads`. Typing still reloads on every keystroke, and it pays
the same cell rebuild when the reuse queue is empty. That path is not gated; if typing latency is ever
gated, keep a controller-owned cell pool.

Commit delay (show entry to end of the run loop pass) went from 2-3.5 ms (with 9-15 ms on the slow
shows) to 1.5-3.3 ms. `show()` wall is 1.3-1.6 ms, and about 1.1-1.3 ms of that is `panel.makeKey()`, a
window-server round trip. The remaining tail is `show()` wall spikes of 7-14 ms with CPU still at 1.1 ms,
so the thread is blocked, not busy. It shows up when other GUI processes are using the window server (2 of
10 shows in two runs at load 10.3-10.8). A per-step timing probe put about 1.2 ms in `makeKey`; the spikes
themselves were not caught with that probe. Not fixed: deferring `makeKey` until after the alpha commit
would open a window in which keystrokes land in the shell window (KB-003 / focus semantics).

### Smoke runs after the fix (first set, before the KB-003 smoke check was added)

| Run | load1 smoke / before / after | other xctest | bar warm p95 | bound | commit delay ms | hitches | verdict |
|---|---|---|---|---|---|---|---|
| 1 | 8.65 / 8.45 / 6.46 | 1 | 15.65 | 17.61 | 0.2-0.5 | 0 / 100 (7717 frames) | PASS |
| 2 | 6.43 / 6.46 / 5.52 | 0 | 14.96 | 18.89 | 1.6-3.1 | 0 / 100 (7724) | PASS |
| 3 | 5.52 / 5.52 / 6.15 | 0 | 17.64 | 19.77 | 1.5-3.3 | 0 / 100 (7713) | PASS |
| 4 | 6.21 / 6.15 / 6.29 | 0 | 18.16 | 18.65 | 1.5-2.9 | 0 / 100 (7704) | PASS (literal 18 ms: miss by 0.16) |

Run 1's `show()` wall was 0.2-0.5 ms with no `makeKey` cost, which suggests the app was not active while
another test process was running. Treat that run's bar number as optimistic. Runs 2-4 (`show()`
wall 1.3-3.0 ms) are representative: p95 14.96 / 17.64 / 18.16. Earlier runs of the fix with probes
(diagnostic logging only) at load1 13-15: p95 17.50 / 14.49 / 15.49 / 17.07.
Design section 5: 0 of 30858 frames over one 120 Hz interval across the 4 final runs.

### Runs of the committed source (fix plus KB-003 check), then an A/B

The first-set runs above predate the KB-003 smoke check. The check runs after the bar measurement, and the
ShellUI code is identical. The committed source was measured afterwards:

| Run | load1 smoke / uptime | other xctest | bar warm p95 | bound | hitch interactions | detail |
|---|---|---|---|---|---|---|
| C1 | 6.73 / 6.79 | 0 | 17.38 | 19.43 | 5 / 100 | swipe-back 17.61, 16.80; key-next x3 `19.2 + 14.1` pairs |
| C2 | 5.75 / 5.75 | 0 | 17.13 | 20.89 | 1 / 100 | swipe-back 16.75 |
| C3 | 5.01 / 5.01 | 0 | 15.91 | 19.72 | 0 / 100 | PASS |
| A1 (no KB-003 check) | 5.70 / 5.70 | 1 | - | - | 3 / 100 | 16.63, 16.88, 20.82 |
| B1 (committed) | 14.28 / 5.95 | 0 | - | - | 6 / 100 | NOT-MEASURABLE; swipe-back 17.2-18.3 x5 |
| A2 (no KB-003 check) | 8.33 / 8.33 | 0 | - | - | 3 / 100 | 17.46, 18.65, 18.71 |
| B2 (committed) | 6.18 / 6.18 | 4 | - | - | 1 / 100 | 20.81 |

The A build has the same fix and no KB-003 check. It hitches at the same rate, so the check does not cause
the hitches. These hitches look like the residual described above: the callback is on time
(`lateMs` 0.01-0.07), but the previous callback ran 7.4-7.7 ms late. So the main thread or the run loop was
held for most of one frame just before the vsync. In this window the machine was busier than during the first set
(suggestd about 90% CPU, WindowServer 15-50%, an Arc renderer about 38%). The same binary content gave 0
in 400 in that earlier window. No profile was taken of these, so the source of the 7.5 ms hold is open.

### Diagnostics kept

- Smoke JSON `commandBarWarmCommitDelayMs` (show entry to the end of the run loop pass that committed it,
  from the existing `lastShowCommitDelay`).
- Smoke functional check 1b (KB-003): show the bar, wait until the shell window loses key, `makeKey` the
  shell window in-process, and require that the bar hides and the shell window is key. It is a functional
  failure otherwise. It passed in the run after it was added (`functionalFailures: []`, load1 9.57). No
  synthetic OS events are used.

### Still open

- Swipe and keyboard pacing still produces the occasional single late frame (16.6-20.8 ms) on a busy
  machine, with the previous display-link callback about 7.5 ms late. Next step: a Time Profiler attach
  (`--attach`, Hitch signposts) during a run on a machine as loaded as during the later runs, to name what
  holds the main run loop.
- The bar's residual tail is window-server latency in `makeKey` while other GUI processes are active.
  Re-measure on a machine where no other GUI tests are running before treating it as a product issue.
- Manual trackpad pass (plan step 4): still for the user.

## Pre-merge fixes (2026-10-23)

From the pre-merge review, one commit each:

- Command bar on another Space. The panel stays ordered in for good, so it stayed on the Space it
  was prewarmed on. `show()` now orders it out and back in when `!panel.isVisible || !panel.isOnActiveSpace`
  (before key status changes); on the active Space the fast path is unchanged (no ordering). Not used:
  `.moveToActiveSpace`. It does not conflict with `.fullScreenAuxiliary` (different exclusivity groups in
  `NSWindow.h`), but it only acts when a window is ordered front or activated, which the warm show
  deliberately avoids, so it would not fix this alone. Tests use an `isOnActiveSpace` seam on the panel and
  ordering counters.
- Backing scale changes. `SidebarOutlineController.refreshRealizedCells()` (factored out of
  `setFlavor`) runs from `SpacePageView.viewDidChangeBackingProperties`; `FavoritesGridView` refreshes its
  visible tiles there too. The command bar takes the icon scale from the parent window (the panel reports the
  old display's scale until its frame moves) and reloads on a show when that scale changed, even with
  unchanged results. Prewarm uses the shell window's scale (window created first) and runs again from
  `windowDidChangeBackingProperties`.
- Symbol bitmaps render into a Display P3 `CGContext` (was device RGB); sRGB tokens convert exactly,
  cache keys unchanged. Note for tests: `NSBitmapImageRep.colorAt` tags CGImage-backed pixels as calibrated
  RGB, so the test reads raw samples and tags them with the rep's color space.
- `SmokeWatchdog` is `@MainActor` with a plain static timer and an explicit `@Sendable` handler
  (no `nonisolated(unsafe)`). Checked at run time: Release app with `-ArktSmokeTimeout 3` printed the
  TIMEOUT line and exited 3. `SidebarContainerView.swift` `nonisolated(unsafe)` left alone (fixed on track-e).
- Pacing test warm-up: `testFramePacingDuringSwipeAndKeyboardSwitch` waits for 10 consecutive
  display-link intervals within 8.6 ms (2 s cap, never fails on warm-up) before the scripted swipe. The gate
  on measured frames is unchanged. 5 runs: 5/5 pass, warm-up reached 10 of 10 each time, both interactions
  `over8.6=0 maxMs=8.33 leadInMs=8.33`, load1 5.22-5.46 on 10 cores, `asserted=yes` every run.

Checks: full `nice -n 10 swift test -j 4` in ShellKit: 92 XCTest tests (88 plus 4 new), 0 failures; all
Swift Testing runs pass (73, 32, 17, 7 tests; the P3 test is new). Release and Debug app builds
(`xcodebuild -scheme ArktShell`, `nice -n 10`, `-jobs 4`): `** BUILD SUCCEEDED **`, no Swift warnings.

Needs a manual check (tests cannot switch Spaces or displays):
- Cmd-T with the shell window full screen, and Cmd-T on a second desktop after the bar was prewarmed on the
  first: the bar should appear over the shell window on the current Space.
- Move the shell window between a 1x and a 2x display: sidebar glyphs, favorite letter tiles, bottom-bar
  buttons and command bar icons should be sharp on both.

## Note (2026-10-23, track-e): pacing runs now use the Profile configuration

Since Track E the smoke runner is compiled into Debug and the new `Profile` configuration only (Release
settings plus `ARKT_SMOKE_BUILD`); the Release binary has no smoke runner. Pacing and `-ArktSmoke YES` runs
above that say "Release binary" now use `-configuration Profile`, product
`build/Build/Products/Profile/ArktShell.app` (the scheme's profile action also uses it). The configuration lives in
`project.yml`, so an existing checkout needs `cd app/ArktShell && xcodegen generate` after pulling before it can
build Profile. Release check, must print `0`:

```zsh
cd app/ArktShell && strings build/Build/Products/Release/ArktShell.app/Contents/MacOS/ArktShell | grep -c ArktSmoke
```

## Text contrast of secondaryText and sidebarForeground (#72)

`ShellTokensContrastTests` (ShellUITests) composites each token over every shipped Space theme surface and
measures it with `Contrast` from #66. Surfaces: the bridge default, the empty-theme white fallback and the
`StubSidebar.sample()` Spaces, each gradient sampled at 33 points per stop pair (a component-wise blend can be
darker than both ends), plus the fills a token sits on at its call sites. Compositing is source-over in Display P3
components; the result is converted to sRGB before `Contrast.ratio`. The grain layer is ignored (soft light,
mean-preserving). Arc-imported themes are user data and not covered.

Targets per token, from the call sites:

- `secondaryText` is text (Space title, URL bar label, toolbar buttons): 4.5:1 over the theme, the URL bar fills
  (`sidebarItemBackground`, `sidebarItemHovered`) and the opaque `toolbarSurface`.
- `sidebarForeground` is icon-only (idle page dots, bottom-bar symbols, hover close X; row titles use
  `primaryText`): 3:1 over the theme and every row fill the hovered row can have.

Worst case, before and after:

| Token | Mode | Before | After | Worst surface |
|---|---|---|---|---|
| `secondaryText` | light | 0.50: 3.16:1 | 0.64: 4.55:1 | hovered URL bar over the earlier sample Personal end stop |
| `secondaryText` | dark | 0.50: 2.91:1 | 0.76: 4.53:1 | hovered URL bar over the earlier sample Dev start stop |
| `sidebarForeground` | light | 0.30: 1.92:1 | 0.48: 3.00:1 | close X on a hovered row over the earlier sample Personal end stop |
| `sidebarForeground` | dark | 0.45: 2.45:1 | 0.57: 3.00:1 | close X on `tabCurrent` over the earlier sample Dev start stop |

One step lower (0.63, 0.75, 0.47, 0.56) fails each case, so these are the smallest passing values at 0.01. The
order primary > secondary > sidebar foreground holds in both modes and is asserted. Arc parity: both tokens are
now darker (light) and brighter (dark) than Arc's levels.

Not fixed here: `primaryText` dark (white 0.80) reaches 4.27:1 on `tabCurrent` over the earlier sample Dev start stop, below 4.5 (fixed in
#146, below).

Checks: `nice -n 10 swift test -j 4` in ShellKit: Swift Testing 334 tests (327 plus 7 new), XCTest 181 tests
(GUI included), 0 failures. Debug app build: `** BUILD SUCCEEDED **`.

## Text contrast of primaryText (#146)

`primaryText` colors row titles, row symbols and the active page dot. `ShellTokensContrastTests` now measures it
with the same probe as #72: 4.5:1 over every shipped Space theme surface, bare and under each row fill
(`tabCurrent`, `tabContentVisible`, `sidebarItemHovered`, `tabPrevious`, `tabPreviousHovered`, `tabPressed`).

| Token | Mode | Before | After | Worst surface |
|---|---|---|---|---|
| `primaryText` | light | 0.90: 6.83:1 | unchanged | |
| `primaryText` | dark | 0.80: 4.27:1 | 0.84: 4.52:1 | `tabCurrent` over the earlier sample Dev start stop |

0.83 gives 4.46:1, so 0.84 is the smallest passing level at 0.01. The fix raises the text level instead of lowering
`tabCurrent` dark (0.17 would also pass) because it changes one token, keeps the current row clearly brighter than
`tabContentVisible` (0.15), and leaves the `secondaryText` and `sidebarForeground` cases untouched. The order
primary > secondary (0.76) > sidebar foreground (0.57) still holds. Arc parity: dark row titles are brighter than
Arc's 0.80.

Not covered: the letter tile shown for rows without a favicon draws `primaryText` on `sidebarItemHovered` on top of
the row fill. In dark mode on `tabCurrent` over the earlier sample Dev start stop that nested fill stays below 4.5:1 even at white 1.0
(about 4.1:1), so it needs a change to the tile itself rather than the text level (fixed in #153, below).

Checks: `nice -n 10 swift test -j 4` in ShellKit: Swift Testing 338 tests, XCTest 182 tests (GUI included), 0
failures. Debug app build: `** BUILD SUCCEEDED **`.

## Letter tile contrast (#153)

The letter tile of a row or favorite without a favicon (`SidebarGlyphs.letter`) draws `primaryText` on a rounded
fill that sits on the row fill. `ShellTokensContrastTests.letterTileReadsOnEveryShippedSurface` measures it with the
same probe as #146, in both flavors: theme, then each row fill `primaryText` sits on (plus none, plus the idle
favorite tile's `sidebarItemBackground`), then the tile fill, then the letter. The letter is treated as text (it
stands in for the site's favicon and is read as an initial), so the test asserts 4.5:1, not the non-text 3:1.

| Mode | Tile fill | Before | After | Worst surface |
|---|---|---|---|---|
| light | P3 `#0E0F10` at 0.10 | 5.78:1 | unchanged | |
| dark | P3 `#FAFBFF` at 0.15, now P3 `#0E0F10` at 0.15 | 3.40:1 | 5.43:1 | `tabCurrent` over the earlier sample Dev start stop |

The fix is a new token, `ShellTokens.letterTileFill`: light keeps the shipped value (the same as
`sidebarItemHovered` light), dark now darkens the surface instead of lightening it, so both flavors draw the tile
as the palette's dark ink at a low level. `primaryText` is unchanged. Alternatives measured and dropped: white 1.0
ink on the old tile reaches 4.09:1; a fainter light tile makes it worse (`#FAFBFF` at 0.05: 4.10:1); no fill
passes with no headroom (4.52:1) and loses the tile shape. Black at 0.12 (5.36:1) is equivalent; `#0E0F10` matches
the light tile. On the darkest shipped dark stop (the earlier sample Dev end stop, bare row) the dark tile is barely visible; the letter
still reads there, which is what the tile is for.

Fill and ink depend on the flavor only, so the bitmap cache key (`letter-<letter>-<flavor>@<size>x<scale>`) is
unchanged. `SymbolImageCacheTests.letterTileIsFilledWithItsFlavorsTileToken` checks the drawn fill against the
token per flavor and that the two flavors are separate cache entries.

Checks: `nice -n 10 swift test -j 4` in ShellKit: Swift Testing 406 tests (2 new, each run for both flavors),
XCTest 261 tests (GUI included), 0 failures. The new contrast test failed first at 3.40:1 (dark). Debug app build:
`** BUILD SUCCEEDED **`.

## Toolbar Back and Forward enabled state (#79)

`TabSnapshot` carries `canGoBack` / `canGoForward`, announced with `EngineEvent.historyChanged`. Engine contract
rule 8 (`EngineContract.historyAvailabilityIsReported`) runs against `InMemoryEngine` (Swift Testing) and
`FakeEngine` (ShellKitGUITests): a new tab has neither, a second page enables Back, `goBack` enables Forward,
`goForward` restores Back, and the last `historyChanged` agrees with the snapshot. The rule polls the snapshot and
does not pin the event's position relative to `urlChanged` / `loadingChanged`: WebKit reports `canGoBack` by KVO in
its own order, and history moves served from the page cache may not toggle `isLoading`. `FakeEngine` observes both
properties and copies both flags in each handler, so one back-forward list change emits one event; the flags are
also synced before `loadingChanged(false)`. The FakeEngine rule passed four runs in a row (0.7 to 2.4 s).

The Toolbar's Back and Forward are disabled until the shown tab can move that way; a disabled button sends no
action and VoiceOver reads it as dimmed. `ShellWindowController.toolbarTab` (the current tab for now) is the one
place the Toolbar's target is chosen, for Split View S4 to point at the focused pane.

Remaining: ChromiumEngine (#33) provides the same fields by passing rule 8.

Checks: `nice -n 10 swift test -j 4` in ShellKit: Swift Testing 337 tests (2 new), XCTest 182 tests (GUI included,
9 new), 0 failures. Debug app build: `** BUILD SUCCEEDED **`. Only `FakeEngine.swift` imports WebKit.

## Favorite tiles: hover close (X) (#82)

A Favorite tile shows the X (`SidebarGlyphs.close`, the rows' glyph and fade) in its top trailing corner while it is
hovered and its page is loaded. The X and VoiceOver's "Close" custom action call `FavoritesGridView.onClose`, which
`SidebarController` forwards to the same `onClose` the rows use, so the window runs `close(node:)` as Cmd-W does: the
page closes, the Favorite stays, nothing is archived (`RowCloseAction.closeFavorite`, tooltip "Close this tab" [I]).
A tile without a loaded page shows no X and has no custom action.

"Loaded" is `SidebarController.loadedNodes`: a tab is inserted on activation (activating shows the tab, which creates
its page) and removed in `deactivate(node:)`, which the window calls on `.tabClosed`. It is per window, like the close
path. Closing a background Favorite reloads that tile from `deactivate`, so its X hides at once under a still
pointer. `ShellWindowController` is unchanged.

Hover resync: the guard from `SidebarRowView.resyncHoverWithPointer` moved unchanged into a shared
`NSView.resyncHoverWithPointer(_:)` (`HoverResync.swift`); rows and tiles call it from `updateTrackingAreas`. The
guard's polish (child panels, fade interruption, Reduce Motion) stays with #87 and now applies to both. Frames are set
directly in `layout()`; no per-frame work. Metrics `favoriteCloseButtonSize` (16) and `favoriteCloseButtonInset` (3)
are TODO(measure).

Checks: `nice -n 10 swift test -j 4` in ShellKit: Swift Testing 359 tests, XCTest 193 tests (GUI included, 11 new in
`FavoriteTileCloseTests`, baseline 182), 0 failures. Debug app build: `** BUILD SUCCEEDED **`.

## Command bar keys and hover selection (#95)

RT-08 (KB-084, KB-085) has not been run against Arc, and the spec has no `[S]` or `[O]` evidence for these keys,
so every rule below is `[I]` and marked as such in the code:

| Key | Behavior | Source |
|---|---|---|
| Esc | closes the bar (unchanged) | KB-084 [I] |
| Enter on an empty query | takes the first result, which is the first open tab; closes the bar when there are no tabs (unchanged, now pinned by tests) | [I] |
| Cmd-Enter, Opt-Enter | open the selected result in a new tab from Cmd-T and Cmd-L alike; never reload on an unedited Cmd-L; a "Switch to Tab" result still switches | KB-085 [I], Chromium omnibox convention |
| Up / Down (Ctrl-P / Ctrl-N) | move by one and wrap at both ends | KB-085 [I] |
| PageUp / PageDown | move by `maxVisibleRows` and stop at the ends | [I] |
| Pointer | a pointer move over a row selects it; a pointer resting where the bar appears changes nothing | [I] |

Cmd-Return has no field editor binding, so the panel's `sendEvent` hands Return / keypad Enter with exactly Cmd or
Opt to the controller (not during IME composition); menu key equivalents still run first. Shift-Return (KB-086,
Arc Max) is not taken over. The selection math is the pure `CommandBarSelection` (Swift Testing). Hover uses one
tracking area installed in `CommandBarView.init`; `show()` and `reloadResults()` are unchanged.

Menu routing: `testMenuActionsReachTheShellWhileTheBarIsKey` checks that nothing in the panel's responder chain
takes `newTab:` / `openLocation:`, that the panel cannot become main, and that the shell window's chain reaches
`ShellWindowController`, which closes the bar (KB-003). The test runner cannot activate itself, so the nil-target
`NSApp.sendAction` path runs only when the app is active.

Remaining: run RT-08 and adjust the `[I]` rules (Esc, empty-query Enter, Cmd-Enter vs Opt-Enter, wrap). If Arc's
Cmd-Enter opens a background tab (Chromium's Mac convention), the shell needs a background-open hook in
`ShellWindowController`.

Checks: `nice -n 10 swift test -j 4` in ShellKit: Swift Testing 368 tests (359 + 9), XCTest 208 tests (193 + 15,
GUI included), 0 failures. `commandbar.showcpu.ms median=0.92 p95=1.18`; earliest-frame not asserted (load 33.6 on
10 cores). Debug app build: `** BUILD SUCCEEDED **`.

## Row hover X: resync guard and fade polish (#87)

Hover resync guard: tracking areas are `.activeAlways`, so hover shows in background windows too, and the old guard
(active app and key window only) left a stale X after scrolling a window that was not key. The resync now runs in any
visible window and keeps the existing covered check: when another window is frontmost under the pointer (the presented
command bar panel, another app's window), the rows and tiles under it drop their hover. A window that is not visible
is left alone.

One lookup per host: rows and tiles no longer query the window server from `updateTrackingAreas`. They ask their host
(`SidebarOutlineView`, `FavoritesGridView`, both `HoverResyncHost`), which coalesces every request of a scroll or a
reload into one `NSWindow.windowNumber(at:)` call on the next main-queue turn and syncs all realized rows or visible
tiles from it (`HoverResyncScheduler` in `HoverResync.swift`). The pointer and window-server reads sit behind
`HoverPointerLookup`, which the GUI tests replace, so they exercise `resyncHoverWithPointer()` without depending on
key-window state.

Fade: rows and tiles share `HoverCloseButton`. Every show or hide bumps a generation; a fade's completion hides the
button only while it is the latest, so a fade-out that replaces a running fade-in no longer hides the X early (the
replaced fade's completion runs at once). An interrupted fade starts from the opacity on screen and lasts the remaining
share of `closeButtonFadeDuration` (`HoverCloseFade.duration`). With Reduce Motion the X appears and hides at once.

`SidebarController.loadedNodes` is pruned with the favicon cache on `.structure` and `.spaces` changes, so nodes that
leave the source drop out even without a window reporting the closed page. `deactivate(node:)` on the current or
previous Favorite no longer reloads its tile before the row-state refresh, which configures every visible tile once.

Checks: `nice -n 10 swift test -j 4` in ShellKit: Swift Testing 388 tests (384 + 4, new in `HoverCloseFadeTests`),
XCTest 235 tests (224 + 11, GUI included; 6 new in `RowCloseButtonTests`, 5 new in `FavoriteTileCloseTests`),
0 failures. Debug app build: `** BUILD SUCCEEDED **`.

## Command bar URL parsing edge cases and duplicate rows (#96)

`URLInputParser` rules added, checked against Chromium 156 (`net::IsCanonicalizedHostCompliant`,
`AutocompleteInput::Parse`); Arc unverified:

| Input | Before | Now | Source |
|---|---|---|---|
| `example.com.` (trailing dot) | query | `https://example.com.` (dot kept) | Chromium canonical host keeps it |
| `my_host.example.com`, `_dmarc.example.com` | query | URL | underscores allowed in labels; TLD stays letters only |
| `user@example.com` | query | query | omnibox: `user@host` alone is an email address, search by default |
| `user:pass@example.com`, `user@example.com/inbox`, `user@example.com:8443` | query | URL | omnibox: password, or more than one non-host component |
| `010.0.0.1`, `192.168.01.1` | URL (decimal) | query | Chromium reads leading-zero parts as octal; rejected instead of canonicalised |

With an explicit scheme (`http://010.0.0.1`) the input still opens and the engine canonicalises the host.

Duplicate rows: an input with an explicit http(s) scheme (Cmd-L prefills one) no longer gets a "Search Google" row
repeating it, and the open row drops a subtitle equal to its title. Chromium keeps a demoted search-what-you-typed
row there; Arc unverified [I] (RT-08). Schemeless input such as `example.com` keeps both rows.

Also from the #157 review: hover selects only rows inside the table's visible rect; the
`insertNewlineIgnoringFieldEditor:` fallback opens a new tab only for an actual Opt-Return (other bindings commit
like Return); `MainMenuKeyEquivalentTests` builds the app's main menu (`App/MainMenu.swift`, linked into the GUI
test target with a stub `AppDelegate`) and checks that no item binds Cmd-Return or Opt-Return, which the panel's
`sendEvent` takes first. `show()` and `reloadResults()` are unchanged.

Checks (rebased on #158): `nice -n 10 swift test -j 4` in ShellKit: Swift Testing 392 tests (388 + 4), XCTest 240
tests (235 + 5, GUI included), 0 failures. `commandbar.showcpu.ms median=0.29 p95=0.44`; earliest-frame not
asserted (load 13.1 on 10 cores; `p95=17.53 bound=19.89`). Before the rebases the same suite gave
`commandbar.earliestframe p95=17.25 bound=17.88 load1=9.72 cores=10 asserted=yes`. ArktCore `swift test`: 336
tests, 0 failures. Debug app build: `** BUILD SUCCEEDED **`.

## Measured Arc values applied to the shell tokens (#186)

Source: `docs/plans/2026-10-23-arc-measurements.md` (Arc 1.168.0, one 1800 x 1072 pt window on a 2x display, Dark,
window not key, Toolbar on). 18 of the 39 `TODO(measure)` markers are gone; 21 stay for #77's interaction checklist.
Each changed value carries an "Arc 1.168" comment pointing at that file.

| Token | Before | Now | Note |
|---|---|---|---|
| bottom bar button size (`SidebarMetrics.bottomBarButtonSize`, was a literal) | 28 | 32 | 8 pt from both sidebar edges |
| `titleTrailing` | 10 | 9 | inferred (assumes the 8 pt row inset) |
| `spaceTitleHeight` | 28 | 36 | |
| `dividerHeight` | 13 | 25 | hairline inset 18 pt from the sidebar edges and 11.5 pt from the row top, as before |
| `indentationPerLevel` | 14 | 16 | |
| `favoritesTopGap` | 4 | 8 | Toolbar-on layout only: strip to tiles. Toolbar off it follows the URL bar, not measured |
| `favoritesBottomGap` | 10 | 8 | |
| `bottomBarHeight` | 36 | 50 | |
| `spaceDotSize` | 6 | 4 | color kept, see deviations |
| `spaceDotSpacing` | 8 | 17.5 | 21.5 pt pitch |
| `toolbarSurface` | white / P3 #1C1C20 | unchanged | measured, not applied, see deviations |
| Toolbar `height` | 40 | 33 | 32 pt strip plus a 1 pt hairline (was one device pixel) |
| Toolbar `buttonSize` | 28 x 28 | 32 x 24 | 5 pt apart (`buttonSpacing`), 4 pt from the top |
| Toolbar `iconSize` | 14 | 14 | confirmed (inferred from glyph boxes) |
| Toolbar `horizontalPadding` | 8 | 5 | |
| Toolbar `urlBarHeight` | 28 (pill) | 24, no pill | see behavior |
| `trafficLightOrigin` | (16, 16) | (12, 16) | |
| `sidebarTopBarHeight` | 44 | 36 | Toolbar-on layout only |

Alpha-dependent levels, measured in the non-key dark 2x window and marked so in their comments: the sidebar divider
(new `ShellTokens.sidebarDivider`, dark white 7.5 %, light unchanged), the Toolbar hairline (new
`ShellTokens.toolbarHairline`, dark white 5 %, light the card border's black 10 %) and the Space dot (not applied).

Related values (not tokens), decided here:

- Applied: traffic-light pitch 20 -> 23 (`trafficLightSpacing`, exact AX) and `cardInsetTop` 9 -> 10 (the card now
  has even 10 pt insets).
- Not applied: sidebar width 192 (that window's resized width, not a default; Arkt keeps 190), Favorites tile height
  47 and gap about 8.2 (depend on the sidebar width; FavoritesLayout keeps 46 and 9 until #77 measures them at a known
  width), the 3 pt spacer row at the top of the tab list, the sidebar toggle next to the traffic lights and Arc's
  trailing Toolbar button (Arkt has neither), and the Toolbar URL font size (about 11 to 12 pt, inferred; it shares
  `urlBarFontSize`, still a #77 token).

Behavior:

- The sidebar URL bar hides while the Toolbar is on (`SidebarContainerView.showsURLBar`, set by
  `ShellWindowController.applyToolbarVisibility`); the Favorites move up to 8 pt below the 36 pt strip (tiles at
  y 44), as in Arc.
- The Toolbar URL is plain text centered in the strip: no fill, border, radius or hover fill. Its frame keeps the
  same inset on both sides (the width of the button cluster), so it stays centered in the card and clear of the
  buttons. The press target is 24 pt tall like the buttons (Arc's text frame is 16 pt).
- The titlebar container that hosts the traffic lights is now as tall as the strip (36 pt) instead of
  `2 * origin.y + button height` (48 pt). With the shorter strip the old height would have covered the top 8 pt of the
  sidebar URL bar (Toolbar off); `URLBarTests` now hit-tests the bar's top edge too.

Deviations (accessibility first):

- `toolbarSurface` keeps Arkt's opaque values. Arc draws the strip on the card's own surface, sRGB #878787 in the
  measured theme, where `secondaryText` (dark white 0.76) reaches about 2.8:1 (Arc's own placeholder 2.75:1), below
  4.5:1. `ShellTokensContrastTests.arcsMeasuredToolbarSurfaceWouldFailSecondaryText` records it.
- Idle Space dots keep `sidebarForeground` (3:1 non-text, #72); Arc's dot is about white 8 % over the theme.

Also in this change (follow-up from the #188 review): `EnvironmentOverrides.isUsableSuiteName` rejects
`ARKT_DEFAULTS_SUITE` names that contain a slash or start with a dot, and compares against the bundle id and
`NSGlobalDomain` without regard to case.

Checks (rebased on #187 and #189): `nice -n 10 swift test -j 4` in ShellKit: Swift Testing 423 tests (416 + 7: 2 in
`EnvironmentOverridesTests`, 2 in `TabRowStateTests`, 2 in `ShellLayoutTests`, 1 in `ShellTokensContrastTests`), XCTest
285 tests (280 + 5 in `URLBarTests`, GUI included), 0 failures. Pacing asserted: `space-swipe` and `space-key` 0 frames
over 8.6 ms (load 9.79 on 10 cores); command bar earliest frame not asserted (load 11.7, `p95=16.81 bound=18.05`).
Debug app build: `** BUILD SUCCEEDED **`.

## Manual checks (#26) (2026-10-23)

Maintainer pass on the Release build of `main` at `ba0c281` (ad-hoc signed), 120 Hz display. Issue #26 stays open: three
checks remain.

- Trackpad Space swipes: PASS. 20 real two-finger swipes (both directions) logged 20 `pacing label=space-swipe` lines
  from the app process; every one had `over8.6=0`, `maxMs=8.33`, `p99Ms=8.33`, frames 22 to 77. No hitches. The xctest
  lines in the same window came from concurrent automated test runs and are excluded.
- Cmd-T with the window in fullscreen: PASS. The command bar opens correctly.
- Cmd-T on a second desktop: not run yet.
- Move between a 1x and a 2x display: not run yet.
- Quit within the save window and the recovery toast: not run yet. The Release build ignores `ARKT_DATA_DIR` by design
  (environment overrides are honoured only in Debug and Profile builds), so this check, like the save one in the Track E
  results, must use a Debug build.

## Space dock scrolls when the dots overflow (#193)

With the measured 21.5 pt pitch (#186) only 5 dots fit between the archive and new-tab buttons at the default 190 pt
sidebar (110 pt slot) and 4 at the 150 pt minimum (70 pt slot); more drew over the buttons and could not be clicked.
Arc's dock is a scroll area (measurement doc, `bottomBarHeight` row), so the dock now scrolls.

- `SpaceDockLayout` (pure geometry, Swift Testing): dots stay centered while they fit; otherwise they sit on a strip
  with half a gap before the first dot and after the last, and the strip scrolls. `offsetRevealing` scrolls only as
  far as needed to show a dot's whole hit box.
- `SpaceDotsView` clips the dots to its bounds and moves one strip layer to scroll (frames set directly, actions
  off). Trackpad and scroll wheel scroll it (a vertical wheel scrolls sideways; wheel lines move one dot); there is
  no visible scroller. When the dots fit, scroll events go up the responder chain as before.
- Edges fade (a gradient mask, 8.75 pt, half a gap) only on the sides where dots are hidden.
- The current Space's dot is scrolled into view on every Space change, and during a swipe the dot nearest the
  fingers follows. The swipe path only compares an offset and, when it changes, moves the strip and re-sets the
  accessibility frames: no layout and no redraw.
- Accessibility: every dot stays a child button (VoiceOver can still move to it and press it, which selects the
  Space and scrolls the dot into view). Frames are clipped to the dock; a dot scrolled out reports a 1 pt sliver at
  the edge it left by (an empty frame reads as the screen origin).
- Width changes and Space count changes re-clamp the strip; removing Spaces until they fit centers them again.

Not measured: Arc's exact overflow behavior (fade, scroll indicator, reveal animation). The reveal is immediate, not
animated. Left for #77's interaction checklist.

Checks (rebased on #194): `nice -n 10 swift test -j 4` in ShellKit: Swift Testing 431 tests (423 + 8 in
`SpaceDockLayoutTests`), XCTest 299 tests (293 + 6 in `SpaceDockOverflowTests`: 5, 7 and 12 Spaces at 150 and 190
pt; no overlap with the buttons, current dot visible, accessibility frames inside the dock, clicks select the dot
under the pointer, scroll wheel, swipe without relayout, back to centered), 0 failures apart from one pacing frame:
`space-key` had 1 frame of 17 ms (load 5.5; the 3-Space fixture fits, so the dock does no scroll work there). The
rerun of `testFramePacingDuringSwipeAndKeyboardSwitch` asserted `space-swipe` and `space-key` at 0 frames over 8.6 ms
(load 4.98). Debug app build: `** BUILD SUCCEEDED **`.

## Space removal and Space-level change events (#86)

Decision on #86 (maintainer, 2026-10-23): deleting a Space that has pinned tabs or folders asks for confirmation
first, then moves its pinned items and Today items to the Archive (restorable).

Model and archive:

- `Sidebar.removeSpace(_:)` drops a Space with every node in its Pinned and Today sections; Favorites belong to the
  profile and stay. An unknown id is a no-op, like `remove(_:)`.
- `Archiver.removeSpace(_:from:at:)` archives the Space's top-level Pinned items, then its Today items (reason
  `.manual`, source `.space(id)`, one entry per item), then removes the Space. A restore of such an entry uses the
  default rules in the fallback Space (folders to Pinned, tabs and splits to the top of Today).
- `ModelSidebarSource.removeSpace(_:at:)` does both in one mutation (one autosave, one Space event; the removed
  Space's sections emit no structure change). `ArchiveCoordinator.removeSpace(_:)` queues the entries through the
  same outbox as `archive`.

Events (C6 review M10): `SidebarChange.spaces` is replaced by `.spaceAdded`, `.spaceRemoved`, `.spaceMoved` and
`.spaceChanged` (title, profile or theme), each with the Space's id. `SidebarDiff` reports them first, removed in the
old order, then added, moved and changed in the new order. `.spaceMoved` goes to the Spaces outside a longest run that
kept its relative order, so a drag reports the dragged Space and an add or removal alone reports no move.
`StubSidebar` gains `moveSpace(_:to:)`. The window's engine-tab cleanup now runs on `.structure` and `.spaceRemoved`
only (no longer on renames and theme changes).

Shell: when the current Space is removed, the Space after it becomes current, else the one before it [I]
(PARITY(NEEDS-RUNTIME-CHECK): which Space Arc shows); before, it was always the first Space. The dots' selected index
follows the current Space when Spaces move or an earlier one is removed. Removing the last Space shows the empty state
(unchanged).

Not in this change: the menu entry and the confirmation sheet (no Space context menu exists yet), and BH-158 (routes
to a removed Space are deleted), which waits for link routing in #113.

Checks (rebased on #192, #195, #197, #198, #200, #202 and #204): `nice -n 10 swift test -j 4` in ArktCore: 342 tests
(336 + 6: 2 in `SidebarTests`, 4 in `ArchiverTests`), 0 failures. ShellKit `--skip ShellKitGUITests`: Swift Testing
442 tests (433 + 9: 4 in `SidebarDiffTests`, 2 in `SidebarModelStubTests`, 1 in `ModelSidebarSourceTests`, 2 in
`ArchiveCoordinatorTests`), 0 failures. ShellKit `--filter ShellKitGUITests`: XCTest 322 tests (317 + 5: 4 in
`SpaceListChangeTests`, 1 in `CloseTabTests`), 0 failures; pacing asserted, `space-swipe` and `space-key` 0 frames
over 8.6 ms, command bar earliest frame asserted (load 5.44 on 10 cores). Debug app build: `** BUILD SUCCEEDED **`.

## Command bar: follow the parent window (#97)

- The open bar follows its parent window: `CommandBarController` observes the parent's `didMove`, `didResize` and
  `didChangeScreen` notifications and sets the panel frame from `CommandBarGeometry` (no layout or reload; an equal
  frame is skipped). A closed bar does nothing on these notifications; the next show places it, as before.
- Prewarm lays the panel out over the parent window (alpha 0 and inert, the state a hidden bar is in after a hide)
  instead of at (-10000, -10000), so it is warmed on the parent's display and at its backing scale.
- Not changed: icons of an open bar keep their scale until the next show when the parent moves to a display of
  another scale (the show-time scale check stays). The "move between a 1x and a 2x display" manual check (#26) covers
  it.

Tests (written first, 4 failed before the change; the fifth guards the closed-bar case): `CommandBarTests`
`testPrewarmPutsThePanelOnTheParentScreen`, `testOpenBarFollowsTheParentWhenItMoves`,
`testOpenBarFollowsTheParentWhenItResizes`, `testOpenBarRepositionsWhenTheParentChangesScreen` (one display in tests:
the panel is displaced and the parent's screen change is posted) and `testClosedBarDoesNotFollowTheParent`. They wait
on conditions, not timers.

Checks: `nice -n 10 swift test -j 4` in ShellKit: Swift Testing 424 tests, XCTest 315 tests (310 + 5, GUI included),
0 failures. Latency gate (#25) unchanged: `commandbar.showcpu.ms p95=0.24`, `commandbar.earliestframe p95=10.38
bound=17.42 load1=5.14 cores=10 asserted=yes`. Rebased on #198 and #204: Swift Testing 433 tests, XCTest 322 tests
(317 + 5), 0 failures; `commandbar.showcpu.ms p95=0.31`, `commandbar.earliestframe p95=11.16 bound=17.73 load1=11.74
asserted=no`. Debug app build: `** BUILD SUCCEEDED **`.

## Delete Space: menu entry and confirmation (#206)

- Spaces menu > Delete Space... (after a separator, no key) calls `ShellWindowController.deleteSpace(_:)`. It asks
  through the injectable `confirmSpaceRemoval` (default: an alert sheet on the window, "Delete Space" marked
  destructive and without a key, so Return never deletes; "Cancel" keeps Escape), then hands the Space it asked about to `onRemoveSpace`, which `AppSession` wires to
  `ArchiveCoordinator.removeSpace` (decision on #86: pinned and Today items go to the Archive). An answer for a Space
  that is already gone does nothing; another Space becoming current while the sheet is open does not change which
  Space is removed.
- Every Space asks, empty and Today-only ones included: the Space itself (name, theme) cannot be restored from the
  Archive. The text says where the items go, or "This cannot be undone." for an empty Space.
- Last Space: removal is allowed and shows the empty state (decision on #86). The item is disabled with no current
  Space, no `onRemoveSpace` or while a sheet is open, so a second request queues no second sheet.
- [I] PARITY(NEEDS-RUNTIME-CHECK): the menu title and place and the confirmation wording; the parity spec has no
  Delete Space flow. No Space context menu exists yet.

Checks (`nice -n 10`, `-j 4`, rebased on #216): ArktCore 342 tests (342 + 0), 0 failures. ShellKit
`--skip ShellKitGUITests`: Swift Testing 455 tests (452 + 3 in `SpaceRemovalPromptTests`), 0 failures. ShellKit
`--filter ShellKitGUITests`: XCTest 350 tests (341 + 9: 8 in `DeleteSpaceTests`, 1 in `MainMenuKeyEquivalentTests`),
0 failures; pacing not asserted at load 11.65 (`space-key` 2 frames over 8.6 ms; before the rebase, at load 3.09,
`space-swipe` and `space-key` 0 frames, asserted). Debug app build: `** BUILD SUCCEEDED **`.

## Command bar: cross-display icon scale and closed-panel screen change (#212)

- Open bar across displays of different backing scales: `CommandBarController` now also observes the parent window's
  `didChangeBackingProperties` notification and runs `refreshCellScaleIfNeeded()` from `parentFrameDidChange(_:)`
  whenever `isVisible`. When `backingScale != cellScale`, the table reloads at the new `cellScale` and restores the
  selected row index, so result icons are re-rendered immediately without waiting for the next `show()`.
- Closed panel on `didChangeScreen`: `parentFrameDidChange(_:)` now updates the hidden (alpha 0) panel's frame on
  `didChangeScreenNotification` only (ordinary `didMove` and `didResize` notifications while closed still do nothing).
  Moving the hidden panel when the parent crosses displays takes the `panel.setFrame` window-server call out of the
  first `show()` after a display change (`with-closed-follow`: `show()` CPU median 0.20 ms / p95 0.21 ms, wall median
  0.27 ms / p95 0.31 ms, total p95 9.07 ms <= bound 9.15 ms; `without-closed-follow`: `show()` CPU median 0.23 ms /
  p95 0.25 ms, wall median 0.34 ms / p95 0.39 ms, total p95 7.43 ms <= bound 9.22 ms).
- Tests (`CommandBarTests`, waiting on conditions via `waitUntil`): `testOpenBarReRendersIconsWhenBackingScaleChanges`
  and `testClosedBarDoesNotFollowTheParent` (extended for `didChangeScreen`).

Checks: ArktCore 342 tests, 0 failures. ShellKit `--skip ShellKitGUITests`: Swift Testing 456 tests, 0 failures.
`CommandBarTests`: 52 tests, 0 failures (`commandbar.showcpu.ms p95=0.28`, `commandbar.earliestframe p95=9.24
bound=9.54 load1=11.23 cores=12 asserted=yes`).

## Toolbar: host-only URL option (#80)

- `ToolbarSetting.showsFullURL` (stored under Arc's key `toolbarShowFullURLsEnabledPreference` in user defaults,
  default `true` until RT-30 is measured) notifies every observing window through `toolbarSettingDidChange(_:)`.
- `URLBarView.style` is now mutable and refreshes `displayedText`, `label.stringValue` and `accessibilityValue` live
  between `.full` and `.host` while keeping the Toolbar URL bar's centered plain-text layout (`showsPill` stays fixed
  from `init(style:)`).
- `ShellWindowController.applyToolbarVisibility()` and `configurePaneToolbars()` propagate `showsFullURL` to the card's
  Toolbar and every Split View pane card's Toolbar.
- Tests: `ToolbarSettingTests` (key name, default `true`, persistence, ephemeral, observer notification) and
  `URLBarTests.testShowsFullURLSwitchesToolbarURLBarBetweenFullAndHostLive`.

Checks: ArktCore 342 tests, 0 failures. ShellKit `--skip ShellKitGUITests`: Swift Testing 456 tests, 0 failures.
`URLBarTests`: 22/22 GUI tests pass.

## Space pager edge cases: overshoot catch, resize during swipe, flavor flip (#99)

- M3 (overshoot catch): `PagingMath.unrubberBand(_:dimension:)` and `PagingMath.initialTranslation(offset:index:pageWidth:count:)`
  invert the rubber-band resistance when `offset` is already overshot past the first or last page, so `beginTracking()`
  followed by `track(delta: 0, at:)` keeps the exact overshot position instead of applying `rubberBand` a second time.
- M4 (resize during swipe): `SpacePagerView.layout()` now recomputes `offset` via
  `PagingMath.offset(index: dragBase, translation: translation, pageWidth: width, count: pages.count)` when
  `isTracking` is true and `width != laidOutWidth`, so both page frames and the strip offset follow a sidebar resize
  during an active swipe.
- M9 (flavor flip at the halfway point): `SpacePagerTests.testFramePacingDuringSwipeAndKeyboardSwitch` now also runs a
  20-frame scripted swipe from `Dev` (`.dark`) to `Work` (`.light`) (`space-swipe-flavor`, crossing the halfway
  `.darkAqua` -> `.aqua` flip). Measured: `frames=67 over8.6=0 maxMs=8.33 p99Ms=8.33 hitchesMs=[]` (each
  `SpacePageView` pins its own `appearance`, so the chrome flavor flip does not invalidate row views inside the pages).
- Tests: `PagingMathTests.initialTranslationInvertsRubberBandOnOvershoot`,
  `SpacePagerTests.testCatchingAnOvershootingSettleKeepsTheExactPosition`,
  `SpacePagerTests.testPageWidthFollowsASidebarResizeDuringASwipe`, and `space-swipe-flavor` in
  `SpacePagerTests.testFramePacingDuringSwipeAndKeyboardSwitch`.

Checks: ArktCore 345 tests, 0 failures. ShellKit `--skip ShellKitGUITests`: Swift Testing 458 tests (+1
`PagingMathTests`), 0 failures. `SpacePagerTests`: 20/20 GUI tests pass (+2).

## Sidebar follow-ups from the Track C C3 review (#94)

- `StubSidebar.moveNode(_:to:at:)` implements `Sidebar.move`'s index-before-removal convention, ignores unknown nodes or
  destinations and moves into a node's own subtree, and emits `.structure` only for locations whose child order changed.
- `SidebarOutlineController` tracks user-collapsed folders (`collapsedFolders: Set<NodeID>`) and expands inserted
  containers through `expandContainer(_:)`, so outline removals and within- or cross-section moves preserve folders'
  expanded or collapsed state. Expanded folders show `folder.fill` and collapsed folders show `folder` (both prewarmed
  in `SymbolImageCache.sidebarSymbols`).
- `SidebarRowView.isPressed` immediately updates `backgroundLayer.backgroundColor = displayedFill?.cgColor` (with
  implicit animations disabled) in addition to `needsDisplay = true`, so the 6.5% pressed fill (`ShellTokens.tabPressed`)
  is visible on the layer during `NSOutlineView`'s modal mouse tracking loop without waiting for a later layout pass.
- `FavoritesCollectionView` accepts first responder and routes arrow-key navigation (`moveRight`, `moveLeft`,
  `moveDown`, `moveUp`, and `keyDown` for arrow key codes) to `FavoritesGridView.moveKeyboardFocus`, stepping across the
  3-column Favorites grid and activating the destination tile.
- Tests: `SidebarModelStubTests.removeNodeAndMoveNodeFollowIndexBeforeRemovalAndSubtreeRules`,
  `SymbolImageCacheTests.prewarmRendersEveryShellSymbolForBothFlavors` (`folder.fill`), and
  `SidebarViewTests.testFolderExpansionIconPreservedAcrossMovesPressedLayerFillAndFavoritesKeyboard`.

Checks: ArktCore 348 tests, 0 failures. ShellKit `--skip ShellKitGUITests`: Swift Testing 459 tests (+1
`SidebarModelStubTests`), 0 failures. `SidebarViewTests`: 18/18 GUI tests pass (+1).

## Space switching: mouse buttons 3 / 4, wrap at the ends, swipes from the Favorites grid and bottom bar (#98)

- GS-002, BH-035: `ShellWindow.sendEvent(_:)` routes `.otherMouseDown` with `buttonNumber == 3` or `4` to
  `otherMouseDown(with:)`, and `ShellWindowController.otherMouseDown(with:)` switches to `previousSpace(nil)` on button 3
  and `nextSpace(nil)` on button 4 anywhere in the window (leaving button 2 middle-clicks untouched).
- Stop-at-the-ends (`nextSpace` / `previousSpace`): kept as `[I]` (`PARITY(NEEDS-RUNTIME-CHECK #78)`) and pinned at both
  ends for keyboard (`Cmd-Opt-Right` / `Cmd-Opt-Left`) and mouse buttons 3 / 4 while `#78` is open.
- M1, GS-001: `SidebarContainerView.scrollWheel(with:)` forwards trackpad gestures (`event.phase != [] ||
  event.momentumPhase != []`) to `pager.scrollWheel(with:)`, so horizontal swipes starting over the Favorites grid, the
  bottom bar, or other sidebar chrome outside the outline page the Spaces.
- Tests (`SpacePagerTests`): `testMouseButtons3And4SwitchToPreviousAndNextSpaceAndStopAtEnds` and
  `testHorizontalGestureOverFavoritesGridAndBottomBarReachesThePager`.

Checks: ArktCore 348 tests, 0 failures. ShellKit `--skip ShellKitGUITests`: Swift Testing 459 tests, 0 failures.
`SpacePagerTests`: 22/22 GUI tests pass (+2).

## Toolbar: history menus and modifier clicks on Back, Forward and Reload (#81)

- Engine API (`EngineClient`, `InMemoryEngine`, `FakeEngine`, `EngineContract` rules 9 and 10):
  - `HistoryEntry` (`url`, `title`) and `TabHistory` (`back` and `forward`, both ordered nearest-first).
  - `history(of:) -> TabHistory?`, `goToHistory(_:offset:)` (`-k` = `k` steps back, `+k` = `k` steps forward), and
    `duplicateTab(_:) -> TabID?` (copies the source tab's URL, title and back/forward history, `BH-027`).
- `ToolbarNavigationButton` & `ContentToolbarView`:
  - Right-click (`menu(for:)`), Ctrl-click, long-press (`ToolbarNavigationButton.longPressDuration`), and VoiceOver
    Show Menu (`accessibilityPerformShowMenu()`) on Back and Forward present `backHistoryMenu()` /
    `forwardHistoryMenu()` (`GS-024`, `BH-166`); choosing an item jumps via `onSelectHistory` ->
    `engine.goToHistory(_:offset:)`.
  - Cmd-click or middle-click (`buttonNumber == 2`) on Back or Forward opens the nearest back/forward entry in a new
    background Today tab in the current Space without changing the active tab (`GS-025`, `BH-165`).
  - Cmd-click on Reload duplicates the current tab into Today with its back/forward history and activates the duplicate
    (`GS-026`, `BH-027`).
  - Both the single-card Toolbar and Split View pane card Toolbars wire all history menu and modifier-click handlers.
- Navigation controls when the Toolbar is off: recorded as a parity gap pending the interactive Toolbar-off measurement
  pass (`docs/plans/2026-10-23-arc-measurements.md`, interaction checklist item 4; in the passive Toolbar-on capture,
  only the 28 x 28 sidebar toggle button at `(77, 9.5)` was present next to the traffic lights).
- Tests: `EngineContract.historyEntriesAndOffsetNavigation` and `EngineContract.duplicateTabCopiesURLTitleAndHistory`
  (in `InMemoryEngineContractTests` and `FakeEngineContractTests`), plus
  `ToolbarHistoryTests.testBackAndForwardHistoryMenusListEntriesAndJumpToSelectedOffset`,
  `testCommandClickAndMiddleClickOnBackAndForwardOpenEntryInBackgroundTodayTab`, and
  `testCommandClickReloadDuplicatesCurrentTabWithHistory`.

Checks: ArktCore 348 tests, 0 failures. ShellKit `--skip ShellKitGUITests`: Swift Testing 461 tests (+2
`InMemoryEngineContractTests`), 0 failures. `ToolbarHistoryTests`: 11/11 GUI tests pass (+3);
`FakeEngineContractTests`: 16/16 GUI tests pass (+2).

## Command bar: makeKey latency tail (#25)

- Root cause of the remaining warm-show latency tail:
  1. `prewarm()` ended by clearing `results = []` and reloading an empty table, and did not install the field editor
     (`panel.makeFirstResponder(barView.field)`), so the first show after launch rebuilt the open-tab cells, resized the
     panel via `setFrame` (a window-server round trip), and attached the field editor.
  2. Every warm `show(.newTab)` unconditionally assigned `barView.field.stringValue = ""` (resetting the active field
     editor `NSTextView` and marking the field dirty inside the show's Core Animation transaction), called
     `selectAll(nil)` on an empty string, and called `barView.table.selectRowIndexes([0])` even when row 0 was already
     selected.
  3. In `SmokeRunner.measureShow`, `waitFor` polled at 5 ms intervals and then slept 30 ms (`3.6` 120 Hz intervals),
     waking `5-7.5 ms` into a `8.33 ms` frame (`~1 ms` before vsync) so `panel.makeKey()` (`~1.2 ms`) straddled the
     vsync boundary.
- Fix:
  - `CommandBarController.prewarm()` installs the field editor on `barView.field` and finishes with `reloadResults()`
    and `setPanelFrame(frame(in: parent), display: true)` so the open-tab cells and panel height are already warm before
    the first show.
  - `CommandBarController.show(_:)` skips `barView.field.stringValue = targetText` when the text is unchanged, skips
    `selectAll(nil)` when `targetText.isEmpty`, and `reloadResults()` skips `selectRowIndexes([0])` when row 0 is
    already selected.
  - `SmokeRunner.waitFor` polls at 1 ms and `measureShow` sleeps 25 ms (`3 x 8.33 ms` frames) after hide so warm shows
    do not start on top of a vsync edge.
- 3 Profile smoke runs (`./build/Build/Products/Profile/ArktShell.app/Contents/MacOS/ArktShell -ArktSmoke YES`):
  - Run 1: `commandBarWarmP95Ms = 12.36 ms` (bound `12.81 ms`, warm shows `6.28 - 12.96 ms`, `functional = PASS`)
  - Run 2: `commandBarWarmP95Ms = 12.54 ms` (bound `13.06 ms`, warm shows `5.75 - 16.12 ms`, `functional = PASS`)
  - Run 3: `commandBarWarmP95Ms = 12.48 ms` (bound `12.32 ms`, warm shows `7.86 - 17.47 ms`, `functional = PASS`)
  - All 3 of 3 runs have warm-show p95 under 18 ms (`12.36 / 12.54 / 12.48 ms`).
- `CommandBarTests` (53/53 GUI tests pass, including interactive/delegate checks for Cmd-T/Cmd-L toggles, Esc,
  click-through while hidden, key hand-back after reactivation, and
  `testWarmShowWithEmptyFieldPrewarmsEditorAndSkipsRedundantSelectionNotification`):
  `commandbar.showcpu.ms median=0.15 p95=0.17`, `commandbar.showwall.ms median=0.18 p95=0.47`,
  `commandbar.earliestframe p95=6.55 bound=9.30 load1=6.75 cores=12 asserted=yes`.

## Space swipe: single late frame under load (#24) (2026-10-24)

Evidence without Instruments: a run loop probe in the pacer, a GUI test that measures main-thread CPU per run loop
pass, and `sample` (1 ms) on the test process. Machine: 120 Hz built-in panel, 10 cores, load1 6-17 during the work
(another agent's GUI tests, WindowServer at 60-66% CPU), so most wall-clock pacing runs were NOT-MEASURABLE and the
load-independent number (thread CPU time per pass) leads.

### Probe

`MainThreadBusyProbe` (ShellUI/Perf) records every main run loop pass (wake-up to sleep, after Core Animation's commit
observer) with wall and thread CPU time while a pacer session runs. Each `hitch` log line now also carries the longest
pass around the missed vsync: `busyMs` (wall), `cpuMs`, `offCpuMs` (wall the thread was not running: preempted or
blocked), `passes`, `passesCpuMs`; `FramePacer.hitchDetails` keeps them for tests. CPU near wall time is app work; a
large `offCpuMs` with little CPU is the thread waiting (scheduler, or a blocking call).

### Root cause

`SpacePagerView.apply(offset:)` moved the strip view with `setFrameOrigin` on every frame. For AppKit that is a view
geometry change of the whole strip subtree, every frame:

- `NSViewHierarchyInvalidateVisibleRect` over every descendant, a window layout pass
  (`_layoutSubtreeWithOldSize`, `_findAnySubviewNeedingAutoLayoutEngine`), and redisplay of image views and text fields
  (`_NSSimpleImageView updateLayer`, `NSStringDrawingEngine`) inside the commit. Main-thread CPU per pass: median about
  3 ms, single passes 10-15 ms (Debug and optimized alike).
- Tracking areas of every row in the strip were rebuilt (`updateTrackingAreasWithInvalidCursorRects`), and each row's
  `updateTrackingAreas` asks its host for a hover resync, which on the next main-queue turn calls
  `NSWindow.windowNumber(at:belowWindowWithWindowNumber:)`, a synchronous window-server query. In the `sample` of a
  scripted swipe loop, 1843 of 7348 main-thread samples (25% of the wall time) were inside that query. Its latency
  depends on the window server, not on the app: 600 calls at load1 13 gave median 0.22 ms, p99 10.9 ms, max 26 ms,
  with 0.05 ms of CPU each (141 over 2 ms, 10 over 8 ms).

The second point is the "late frame with an idle main thread" of C7 phase 3: the previous display-link callback ran
about 7.5 ms late while the thread used almost no CPU, and it got worse with WindowServer activity. It is not
scheduler contention outside the app; the app waited on a window-server reply it asked for on every frame. The
first point is the CPU half (passes over one refresh even on an idle machine).

A/B with the same test (`-Xswiftc -O`, 30 rounds): taking the explicit `CATransaction` out of `apply` but keeping
`setFrameOrigin` made it worse (swipe-back 91 of 2230 passes over 8.3 ms CPU, max 14.3 ms), so the explicit
transaction was not the cause; the view frame move was.

### Fix

- The strip moves on its layer: during tracking and the settle, `apply` sets a pixel-aligned translation
  (`setAffineTransform`) relative to the strip view's frame; the frame itself does not change. The frame catches up
  and the translation is cleared in the same implicit transaction when the strip rests: settle completion,
  `jump(to:)`, `stopInteraction()`, a touch-down freeze (`gestureMayBegin`) and `layout()`. No explicit
  `CATransaction` in `apply` or `layout()` (backing layers do not animate implicitly; the test checks
  `animationKeys()` is nil). The spring, rubber band, velocity hand-over and freeze logic are unchanged.
  Mid-motion, AppKit's view geometry is brought to the screen on input instead of per frame (review of #282: with the
  rest frame, a click during a `go(to:)` settle landed on the row the stale frame put under the pointer, possibly in
  the Space being left). The pager syncs the strip frame (and clears the translation; the spring carries on from the
  new frame) on: a hit test inside it for any event except the changed-phase and momentum events of a scroll gesture
  (those stream at display rate and the pager handles them wherever they land), so clicks, drags, the first event of a
  scroll gesture and accessibility hit tests find the view drawn under the point and that view converts the event with
  its on-screen frame; a pointer move over the pager (its own `.mouseMoved` area, which never moves), so rows enter and
  leave by where they show; a backing change (`viewDidChangeBackingProperties`, a window dragged to a display with
  another scale), so AppKit updating the backing layer's geometry has no transform to reset; and a touch-down freeze.
  Not synced mid-motion: accessibility frames read without a hit test, which are off by the current translation until
  the next input or rest. A swipe with a still pointer and a keyboard switch with a still pointer stay transform-only.
  Alternatives rejected: translating the point in an overridden `hitTest(_:)` returns the right view, but that view
  then converts the event with its stale frame (a table picks the wrong row) and tracking areas stay stale; moving a
  layer AppKit does not own (layer-hosting strip, manual sublayer) cannot hold the pages, which are views.
- While the strip moves, the set of shown pages only grows; it shrinks to the current page at rest. Before, a settle
  that overshot its page hid and showed the neighbour on each swing (3 changes of one page in one swipe), and each
  change rebuilt that page's tracking areas and queued another window-server query. At rest the shown page is
  `targetIndex`: with Reduce Motion the spring presents its final value before its completion sets `index`, and
  showing `index` for that one call hid and showed the destination again (the CI GUI job failed with `3 > 2`; forcing
  Reduce Motion reproduces exactly that locally; `testAnInteractionShowsAndHidesEachPageOnceWithReduceMotion` covers it).

### Before and after

`SpaceSwipeHitchTests.testSpaceSwitchPassesStayUnderOneFrameOfMainThreadCPU`, main-thread CPU per run loop pass,
20 rounds of scripted swipes (20 frames of 9 pt, the smoke's medium swipe) between Personal and Work:

| Build | Code | load1 | label | passes | median ms | p95 ms | max ms | passes over 8.3 ms | hitches (pacer) |
|---|---|---|---|---|---|---|---|---|---|
| Debug | before | 8.0 | swipe-next | 1588 | 3.06 | 5.24 | 7.36 | 0 | 13 in 40 swipes |
| Debug | before | 8.0 | swipe-back | 1620 | 2.65 | 7.82 | 13.70 | 76 | |
| Debug | after | 6.2 | swipe-next | 1475 | 0.45 | 1.02 | 3.90 | 0 | 0 in 40 swipes |
| Debug | after | 6.2 | swipe-back | 1460 | 0.44 | 0.89 | 3.59 | 0 | |
| -O | before | 6.6 | swipe-next | 1612 | 3.16 | 5.17 | 8.35 | 1 | 16 in 40 swipes |
| -O | before | 6.6 | swipe-back | 1592 | 3.01 | 9.30 | 14.79 | 104 | |
| -O | after | 6.1 | swipe-next | 1475 | 0.39 | 0.67 | 4.02 | 0 | 0 in 40 swipes |
| -O | after | 6.1 | swipe-back | 1460 | 0.37 | 0.67 | 4.58 | 0 | |

An earlier 30-round `-O` pair at load1 12-14 gave the same picture (before: 4 hitches, max 10.2 ms; after: 0
hitches in 60 swipes, max 3.8 ms, p95 0.56 ms). Keyboard switches after the fix: median 0.3-0.4 ms, max 2.4-4.4 ms,
0 hitches. With all six legs (15 rounds, load1 9-16), before/after: Debug 15 / 2 pacer hitches, `-O` 1 / 0; the
light/dark legs keep their flip pass (below), every other leg's maximum went from 5.9-13.9 ms to 1.8-3.2 ms. Main-thread samples inside the window-server query during a swipe loop: 25% before, 0.3% after.

`testFramePacingDuringSwipeAndKeyboardSwitch` (wall clock, asserts only below load 10), after the fix, 8 runs at load1
5.5-8.3: `space-swipe` `over8.6=0 maxMs=8.33` 8 of 8. `space-key` failed 3 times (`9@17.00`, `9@20.36`, `9@21.21`)
and `space-swipe-flavor` twice (`64@20.58`, `9@30.30`). The probe names both:
- Frame 9 of the Work -> Dev switch is the halfway light -> dark chrome flip (`SidebarContainerView.setFlavor`, then a
  commit that relayouts and redisplays the chrome): 4 ms CPU optimized, 10-29 ms in Debug
  (`hitch label=space-key frame=9 ... cpuMs=29.30 offCpuMs=1.04`). App work, but in the sidebar chrome, not the pager;
  the smoke's Personal and Work are both light and never flip. Follow-up #275. Not a regression of this change: a
  diagnostic loop of 40 Work <-> Dev keyboard switches per run (`-O`) gave a flip-pass median of 9.0 / 9.9 / 10.1 ms
  before the fix (3 runs; 2 earlier runs 4.0 / 4.6) and 4.2-9.9 ms after it (9 runs). The value is bimodal per
  process run, so single runs do not compare; the largest other pass per switch went from 4.3-4.8 ms to 0.6 ms.
- `64@20.58` was `cpuMs=0.29 offCpuMs=20.23`: the thread did nothing for 20 ms. The remaining window-server queries
  (one hover resync when a page is shown or hidden at the start and end of a switch) are the likely waiter; follow-up
  #278 defers them while the pager moves.

### Tests added

- `SpaceSwipeHitchTests` (GUI): `testSwipeMovesTheStripLayerNotItsFrame` (frame unchanged while tracking, translation
  matches the offset, no implicit animation, frame synced and translation cleared at rest),
  `testFrozenSettleSyncsTheStripFrame`, `testAHitTestMidSettleFindsTheViewShownUnderThePoint`,
  `testOnlyGestureStartsAndNonScrollEventsSyncTheGeometryOnAHitTest`, `testAPointerMoveMidSettleSyncsTheStripFrame`,
  `testABackingChangeMidSettleKeepsTheStripWhereItShows`, `testStopInteractionMidSettleRestsOnTheSettledPage` (the
  mid-settle ones present spring frames at chosen times through `SpringDriver.tick(at:)`, no sleeps or display
  waits), `testAnInteractionShowsAndHidesEachPageOnce` and its Reduce Motion variant (both fail
  before the fix: a page changed 3 times in one swipe), and `testSpaceSwitchPassesStayUnderOneFrameOfMainThreadCPU` (every pass of swipes and
  keyboard switches both ways under 8.34 ms of main-thread CPU; it fails before the fix with 13.7-14.8 ms; the two
  legs that cross the light/dark flip are reported, not gated, until #275; skipped as NOT-MEASURABLE on screens below
  120 Hz, as CI's virtual display is).
- `SpacePagerTests.testTouchDownFreezesASettleAndVerticalResumesIt`: only the timing (the settle already finished
  before the test looked) may skip as NOT-MEASURABLE; `frozenTarget == 1` after the touch-down is a hard assertion
  again (review finding from #270).

### Still open

- WindowServer trace (acceptance criterion 1 of #24) and a manual trackpad swipe plus a window drag across displays
  with different scales mid-swipe: maintainer steps, not run here.
- Smoke `-ArktSmokeRepeat 25` in 3 of 3 idle runs (acceptance criterion of #24) needs a Profile build of the app and an
  idle machine; not run here (no app launches in this task). The smoke swipes Personal <-> Work, which no longer
  rebuilds tracking areas per frame.
- The WindowServer-side trace of the acceptance criteria was not taken: the cause is in the app (a per-frame
  window-server query and per-frame view geometry), shown by the probe, `sample` and the A/B above.
- #275 (light/dark chrome flip pass), #278 (hover resync query during a switch).

## Space icon, theme picker and header drag reorder (#279)

Plan: parity spec section 2.2 (BH-034, BH-038, BH-039); decisions D1 and D2 are in the track C plan's Decisions
section. Pull request #287.

- Model and storage: `Space.icon` is `SpaceIcon` (`.symbol(name)` or `.emoji(text)`, D1), stored as a tagged object.
  Sidebar documents are written as format version 2 with a frozen fixture (`sidebar-v2.json`, a symbol and an emoji
  icon, the emoji written as JSON escapes). Version 1 documents still load, every icon nil; a version 1 document that
  carries an `icon` key is decoded through the version 1 Space shape, so the key is ignored whatever it holds.
- Archive rows keep their own format version (`ArchiveStore.snapshotFormatVersion = 1`). `NodeSnapshot` holds no Space
  data and did not change, so stamping rows with the sidebar format (2) would only have hidden them from builds that
  read version 1.
- `SidebarSource.setTheme(_:to:)` takes an optional theme; nil is the header menu's "Default" (D2), and
  `SidebarSpaceInfo.usesDefaultTheme` drives its checkmark.
- The bridge stores theme colors as sRGB components and converts Display P3 colors (through extended sRGB) instead of
  copying their components.
- Dock: a symbol is the dot's own fill (`sidebarForeground` to `primaryText`, the #72 contrast pair) seen through the
  symbol as a mask; an emoji is drawn as text into a bitmap at the backing scale and dims by the idle dot's alpha ratio
  (TODO(measure)). Icon bitmaps are cached per (icon, scale); a swipe frame sets only fills and opacities, no frame,
  image or rasterization (`swipeFramesNeverRedrawAnIcon`).
- Header drag: the title follows the pointer 1:1 (frame origin only), rubber-banded where no Space is left to pass;
  one slot is one header width, so a move commits at half of it, like a swipe between Space pages. On release the
  title springs home (`SpringDriver`, damping 1.0, response 0.3 s, TODO(parity)) with the release velocity; a press
  during the spring catches it; Reduce Motion snaps. The "Drag to Reorder Space" tip is off while the title is open
  and is installed again only when the header rect changes.

Tests: counts are taken from the macOS CI run of this pull request (no local Swift toolchain was used for this
section). New test functions against `main`: ArktCore 9, ShellKit unit 20 (17 `ShellUITests`, 3 `CoreBridgeTests`),
`ShellKitGUITests` 5.

Deviations from the plan:

- Paper and Dusk are placeholder colors, `TODO(design)` like `bridgeDefault`; no design or Arc measurement backs them.
- Profile is a disabled item on the header menu; profiles are not in the model yet.
- The icon picker lives on the header "..." menu (symbols, then "Emoji..."); Arc's own picker was not measured.
- The header draws no Space icon next to the title; the spec does not place one there (BH-038 names the edit icon and
  the "..." menu only). Icons show in the dock.

## Sidebar: hide, hover reveal and edge gestures (#102) (2026-10-25)

Spec section 2.1 (BH-001 to BH-006), KB-017, GS-017, GS-018.

- **Cmd-S (KB-017, BH-001).** View > Hide Sidebar / Show Sidebar (first in the View menu, Cmd-S) calls
  `ShellWindowController.toggleSidebarVisibility(_:)`. Not `toggleSidebar:`: `NSWindow` answers that selector itself
  (disabled) ahead of its controller in the responder chain, so the item never reached the controller in the app
  (`testMenuActionReachesTheControllerThroughTheResponderChain`). Instant, no animation (a keyboard action). Not a
  reserved key: a page that handles Cmd-S keeps it.
- **Edge drag (BH-002, BH-003, GS-017).** `ShellLayout.resolveDrag`: a proposed width below `sidebarHideWidth` (75 pt,
  PARITY(NEEDS-RUNTIME-CHECK RT-10)) hides the sidebar; between it and the minimum the sidebar stays at its minimum, and
  dragging back right in the same drag shows it again. Double-click on the edge resets the width (existing, now tested).
- **Hover reveal (BH-004, GS-018).** The sidebar column now lives in `SidebarOverlayView`, above the card and split.
  Docked it is the plain column. Hidden it keeps its width (no row relayout) and becomes a floating card inset
  `sidebarOverlayInset` (10 pt) from the window's edges, with its own mirror of the Space theme, the card's hairline
  border and a `sidebarOverlayShadow`. An 8 pt strip at the window's left edge reveals it after 100 ms; it slides back
  250 ms after the pointer leaves it (not while a mouse button is held). Delay, inset and edge width are
  PARITY(NEEDS-RUNTIME-CHECK RT-10). Motion: `SpringDriver` on the overlay's display link drives one offset; per frame
  only the overlay layer's transform (pixel-aligned) and opacity change. Reveal `SpringPreset.firm`, conceal
  `.firmFast`; turning around mid-flight continues from the presented offset and velocity. Reduce Motion fades in place.
  The traffic lights hide with the sidebar and fade in with the overlay; the titlebar container is zero wide while the
  sidebar is hidden, so the page's top-left corner stays clickable.
- **BH-005** (a brief Option press shows the sidebar) is not implemented: expected absent in Arc 1.168, RT-11.
- **BH-006.** A new tab (Cmd-T, an engine-created tab, a background history tab, a duplicate) or a new Space while
  hidden shows the existing toast "New Tab Created" / "New Space Created" with a "Show Sidebar" button. What a click on
  Arc's toast does is not recorded (PARITY(NEEDS-RUNTIME-CHECK BH-006)). New Space while hidden opens no rename field.
- **State.** Per window, in memory, like the sidebar width (neither is persisted across launches; there is no
  per-window store yet).

Frame-time gate (`SidebarHideTests.testRevealPacing`, 1200 x 800 window, InMemoryEngine, two reveal and conceal rounds,
120 Hz display, M-series 10 cores): 7 measurable runs. 5 runs (load1 5.5 to 8.6) were clean: 20 sessions, reveal 44 to 45
frames and conceal 27 frames, 0 frames over 8.6 ms, max and p99 8.33 ms. 2 runs at load1 about 8 (other builds on the
machine) had 1 to 2 late frames (16.8 to 20.8 ms) in the second reveal; in the same minutes the existing pager gate
(`space-key`) failed the same way once at load1 9.3 and then passed 3 of 3. Runs above load1 10 were NOT-MEASURABLE.

Tests (after rebasing on main with #312 and #324): ShellKit unit 612 (599 + 13 new), ShellKitGUITests 538 (515 + 23 new:
22 in `SidebarHideTests`, 1 in `MainMenuKeyEquivalentTests`); `WindowChromeTests.testResizeHandleClampsSidebarWidth` now
drags to 100 pt (10 pt hides). ArktCore is not touched.

## Favorites: add, remove, limit and unloading (#107) (2026-10-26)

Spec section 2.3 (BH-046 to BH-053).

- **BH-046 (limit).** `Sidebar.maximumFavorites = 12` per profile (CF-17). The add methods and `move` into a
  Favorites section throw `SidebarError.favoritesFull(profile)`; snapshot `insert(_:in:at:)` is exempt, the same
  rule as the split pane cap, so stored trees over the cap still load. The refusal crosses the adapter as
  `SidebarMoveError.favoritesFull` and toasts "Favorites are full." [I].
- **BH-047 (add and remove).** Three parts. (a) Menu: plain tab rows (Today, Pinned, inside folders) get
  "Move To > Favorites"; split and pane rows keep their own menus, and the full menu set stays with #105. The move
  goes through the new `SidebarSource.moveNode(_:to:at:)`, appended. (b) Drag on: a tab dragged onto the Favorites
  band above the Space title becomes a Favorite; the band keeps a one-tile-row drop target at zero Favorites.
  (c) Drag off: a Favorite dragged below the Space title (onto the Space page) is pinned in the current Space,
  appended to Pinned [I] (the drop position inside Pinned is not modeled). Both zones live in
  `FavoritesDropOverlayView`, shown only during a sidebar drag (the `SplitDropOverlayView` pattern); the zone math
  is pure (`FavoritesDrop`). The command-bar actions ("Favorite Tab" / "Move To Favorites") are deferred: the
  command bar has no actions infrastructure on main yet - it lands with #112 (PR #322), and wiring the two actions
  then is a small follow-up.
- **BH-048.** Already held: a Favorite keeps its pinned URL (activation opens the node's URL) and Favorites are
  never auto-archived (`AutoArchivePolicy`, covered there). The Peek part (cross-site links open in Peek) is
  deferred: Peek is design-only (#304) and needs an engine link-activation hook that does not exist.
- **BH-049 (unloading).** Loading a Favorite past `FavoritesUnloadPolicy.maximumLoadedFavorites` closes the least
  recently used one's page (same close as the tile's X), so the row stays and the page - and with it any playback
  (BH-053) - is gone. Activations track recency per window; the current tab, visible panes and held closes never
  unload. The threshold was four as a guess; the maintainer set it to eight on #376 (Arc's count is unpublished and
  BH-049 is single-source), pinned by `FavoritesUnloadPolicyTests.theLimitIsTheDecidedEight`.
- **BH-050 / RT-15 (grid above 4).** Deferred: NEEDS-RUNTIME-CHECK. The exact layout above 4 Favorites is
  unpublished; RT-15 measures it against the reference browser (add 1..12 Favorites, screenshot at each count and
  two sidebar widths), a maintainer runtime step. The 3-column grid stays for all counts meanwhile.
- **BH-051 (badges, music notes, Live Calendar).** Deferred: needs engine media state (`TabSnapshot` has no
  audio/PiP fields; the same gap sits behind BH-076 in `AutoArchiveTimer`) and per-site unread-badge sources.
- **BH-052 (custom icon).** Deferred: the Favorite tile context menu is #105's scope, and the icon picker plus its
  storage are a product decision.
- **BH-053.** Satisfied by the close path: closing a loaded Favorite destroys its engine page
  (`FavoriteTileCloseTests`), so playback stops with it; there is no media/PiP state yet to test the media side
  (deferred with BH-051).

Tests: ArktCore 98 (89 + 9 new in `FavoritesLimitTests`); ShellKit unit 619 (604 + 15 new cases; 14 new test
functions, one parameterized over both sources); ShellKitGUITests 554 executed, 5 skipped (540 + 14 new:
`FavoritesMoveTests` 11, `FavoritesUnloadTests` 3). The full run's only failures were
`SpacePagerTests.testFramePacingDuringSwipeAndKeyboardSwitch` (1 to 2 late frames) and
`SpaceSwipeHitchTests.testSpaceSwitchPassesStayUnderOneFrameOfMainThreadCPU`, both at load1 about 5 to 8 with
another worktree's build running; isolated reruns passed (2 of 3 and 1 of 1) with every frame at 8.33 ms - the
flake mode the #102 section records.

## Pinned tabs: pin, reset to pinned URL, replace pin (#108) (2026-10-26)

Spec section 2.4 (BH-055 to BH-066).

- **The pinned URL is the node's `url`.** Pinned and Favorite nodes no longer track the page's URL on navigation
  (`writesLiveURL(toSection:)`, one rule behind `.urlChanged` and the create-tab replay); the title still follows
  the page (BH-062). That matches the reference browser's own model (`savedURL`), needs no storage-format change,
  and makes reopening a closed pin load the pinned URL (BH-068's direction; BH-068 itself stays
  NEEDS-RUNTIME-CHECK). Reset (BH-057) navigates the live engine tab back to the node URL; Replace Pin (BH-060)
  writes the page's URL into the node.
- **BH-055 (pin / unpin).** Cmd-D (KB-012, File > Pin / Unpin Tab, newly reserved so a focused page cannot
  swallow it) and the rows' context menu: a tab directly in Today pins (appended to Pinned [I]) with the [S]
  toast "Pinned Tab to <Space>"; a pinned tab unpins (on top of Today [I]) with "Un-Pinned Tab from <Space>". A
  focused pane pins its whole Split View (BH-115); panes are never moved alone, and Favorites and foldered tabs
  have no toggle (a foldered tab is pinned through its folder). The page never closes and the row never archives
  on a toggle. Dragging above the divider is #104 (GS-007); the command bar actions land with #112's action
  search.
- **BH-056.** Holds on main: same-site links navigate in place, and a cross-site link in a pinned tab opens a
  Peek over it - #349's link-activation routing (`PeekRouting` gates on the pinned / Favorites section), merged
  while this branch was open; nothing was left to do here.
- **BH-057.** File > Back to Pinned URL (KB-041, unbound as in the reference browser) and the row context menu
  reset a navigated pinned tab; a favicon click on a navigated pinned row resets it (GS-005), a click anywhere
  else on the row still activates it. The reset-family items are enabled only while the tab sits away from its
  pinned URL.
- **BH-058.** Cmd-click on the favicon resets the pin and opens the page it was on in a new background [I] Today
  tab.
- **BH-059.** Spaces > Reset Space navigates every loaded, navigated pinned tab of the current Space (foldered
  tabs and split panes included) back to its pinned URL; disabled with nothing to reset.
- **BH-060.** Replace Pin with Current Page on the pinned row's context menu. "Edit Pinned URL" (the variant
  with a text field) waits on the design pass (#304).
- **BH-061.** Separate From Pinned Tab: the page detaches into a new Today tab on top (focused [I]) and the pin
  resets; the page loads again in the new tab [I] - moving the live page across tabs is the same handoff BH-066
  needs (#300). The hover affordance waits on the design pass (#304); the action lives on the context menu
  meanwhile.
- **BH-063.** Deferred per the issue (RT-16, a maintainer runtime check).
- **BH-064.** Holds trivially: no rename prompt exists on main (rename is #105); when #105 lands, its prompt must
  not open on a pin.
- **BH-065.** The Space header grows a caret (shown while the Space has pinned tabs) plus "Collapse Pinned" /
  "Expand Pinned" in the Space options menu ([S] names): the pinned rows leave the outline and the divider stays
  [I] (the collapsed look is unmeasured). The state is per window (DM 3.1), kept in the page - not persisted
  across launches [I] (window-state persistence is #331's shape). While collapsed the title draws bold when the
  window shows one of the section's tabs [I] (PARITY: "the last pinned tab is in view"). The title click keeps
  opening the rename field (BH-038; TB24's title-toggle variant is not taken).
- **BH-066.** Two windows already show the same Space's pinned and Today tabs (one source). The one-loaded-copy
  handoff is deferred to #300 (the known bug: selecting a row that is live in another window loads the page a
  second time). Done in #300: the page moves to the selecting window (engine week-3 results, "#300").

Tests (after rebasing on main with #349): ArktCore 387 (not touched). ShellKit non-GUI 798 passed (791 + 7 new:
`PinnedTabLogicTests`; `ReservedKeysTests` moves Cmd-D into the reserved set); ShellKitGUITests 636 executed, 9
skipped, 0 failures (610 + 26 new: `PinnedTabTests` 25, `MainMenuKeyEquivalentTests` 1). Existing expectations
updated for the new menu items and the header caret: `SpaceChromeTests` (options menu), `SplitSidebarTests` (3 menu
assertions), `SidebarViewTests.testContainerLayout` (title leading with the caret). The Debug app builds.
`SpacePagerTests.testFramePacingDuringSwipeAndKeyboardSwitch` flaked as documented in the #102 and #107 sections in
an earlier loaded run (1 to 2 frames over 8.6 ms at load15 5.4 with other worktrees' builds running); the final
full run is green.

## Tab switcher and keyboard tab navigation (#103) (2026-10-26)

Spec sections 1.1 and 2.1 (BH-007 to BH-020, KB-020 to KB-030, KB-036), built against `design/tab-switcher/`.

- **Recent tabs.** `RecentTabs`: per window, newest first, moved to front whenever `currentTab` changes (a split's
  focused pane counts), pruned on sidebar changes; capacity 64, not persisted. Scope is the window's own Spaces and
  Favorites, PARITY(NEEDS-RUNTIME-CHECK RT-12).
- **Switcher (BH-007 to BH-011, KB-022 to KB-025).** `ShellWindow.sendEvent` gives key-down, flags-changed and
  mouse-down events to `TabSwitcherController` before anything else, so a focused page never sees Ctrl-Tab, Tab,
  backtick, W or Esc while the switcher uses them; Ctrl-Tab and Ctrl-Shift-Tab are also in `ReservedKeys.arkt`. The
  panel (`TabSwitcherView`) is built with the window and only filled and unhidden on the key-down, at full opacity,
  so it is on screen with the next frame; a Ctrl release before the first presented frame (display-link tick)
  commits with no fade (the flick). Up to five rows, highlight wraps, Ctrl-Shift-Tab opens on the last row, W closes
  the highlighted tab through the Cmd-W path and keeps the switcher open, Esc, a click outside or another key cancel
  (another key then goes on as usual), a lost key window cancels. Rows: favicon or letter tile, title, split glyph
  for a pane, Space dot (the theme's most saturated stop) and name. VoiceOver: a "Recent tabs" dialog group, rows
  "title, Space, k of n[, split]", announcements on open, move, close and cancel.
- **Motion.** Open: none. Highlight: `springyFast` on the fill's translation, retargeted from the presented value
  and velocity. W: the panel takes its new height at once (a key press), the closed row fades where it was and the
  rows below slide up (`firmFast`, transform only) under a clip. Dismiss: 0.10 s opacity, strong ease-out. Reduce
  Motion: highlight jumps, W crossfades, the fade stays.
- **Cmd-1 ... Cmd-9, next / previous (BH-014 to BH-016, KB-020, KB-021, KB-028 to KB-030).** `SidebarTabOrder`:
  Favorites, Pinned, Today of the current Space; an open folder's items in place, a collapsed folder's none, a split
  is one item. Cmd-9 is the last item unless "Command-9 opens the ninth tab"; Favorites are counted unless "Count
  Favorites in Command-1 to Command-8" is off (`TabNavigationSettings`, defaults until #307 builds Settings). Next /
  previous stop at the ends. Cmd-} / Cmd-{ are hidden aliases (RT-02). New Tabs menu after Spaces.
- **Ctrl-Cmd-Right / Left (BH-013, KB-026, KB-027).** Cycle the recent-tab order without an overlay, wrapping; the
  order is frozen for the run of presses (RT-01).
- **Reveal (BH-018).** A keyboard landing on a row out of view scrolls the outline (`SpringDriver`, `springyFast`;
  Reduce Motion jumps) and shows "N more above / below" for 3 s or until the next user scroll.
- **Ctrl-Space (BH-019, BH-020, KB-036).** Shows a hidden sidebar [I], opens the folders holding the current tab,
  makes the outline the key view with a focus row: Up / Down (divider skipped, scrolled by the reveal spring),
  Return opens and gives focus back to the page (a folder toggles in place), Esc gives focus back. The ring is a
  3 pt stroke in `NSColor.keyboardFocusIndicatorColor`: a table view ignores a row-sized focus ring mask. The next
  click removes it.
- **Not built here.** The recording indicator needs camera and microphone state from the engine (#117). BH-017 has
  nothing to skip until the Pinned section collapses (#108). The Favorites grid has no keyboard focus yet (Left /
  Right).

Tests (after rebasing on main with #336, #341, #342 and #349): ShellKit unit 830 (791 + 39), ShellKitGUITests 651 run,
8 skipped (610 + 41), ArktCore 387 (not touched). The Space pager pacing gate failed by 1 to 2 frames at load1 7 to 9;
alternating single runs at load1 about 5.5 passed 3 of 3 on this branch and 2 of 3 on `main`. UI tests: 34 run, 33
passed, 1 skipped, outside `OnboardingTests`, whose 4 tests fail identically on `main`. The switcher stays closed while
the first run covers the window.

## Sidebar tab actions: rename, duplicate, multi-select and the context menus (#105) (2026-10-26)

Built against `design/tab-context-menus/tab-context-menus.md` (#321).

- **Menus (design 3).** `SidebarContextMenu` builds each menu as values (`SidebarMenuEntry`: title, action, key,
  enabled, Option alternate, submenu) for the eight targets: Today tab, pinned tab, Favorite tile, folder, Split Tab
  row, pane row, a multi-selection and the empty area. `SidebarContextMenu.menu(_:target:action:)` turns them into
  plain `NSMenu`s (`autoenablesItems` off, no custom views, no attributed titles, no brand color). The outline runs
  the items that already had callbacks (split items, pin, reset family, Move To > Favorites) through them; every
  other action goes to the window (`ShellWindowController+TabActions`). Move To lists Favorites, then every Space
  of the profile in order with the row's own Space disabled. Option alternates: Copy Link as Markdown, Copy Links as
  Markdown, Copy All as Markdown Links.
- **Rename (BH-026).** Double-click a tab row (folders open and close on click, so they rename from their menu), or
  Rename. The cell shows a native rounded `NSTextField` over the title, 13 pt, title selected, system focus ring and
  selection color, no animation. Return or a click anywhere in the outline commits, Escape cancels; a row reload
  for that node waits until the field closes. Tabs store the name as `TabItem.customTitle` through the new
  `Sidebar.rename` (`SidebarSource.renameNode`), so page titles no longer replace it and it survives a relaunch;
  an empty name clears it. Folders take the name as their title.
- **Duplicate (BH-027).** `SidebarSource.duplicateNode`: a copy with new ids right after the original (custom title
  kept). A loaded tab's copy is mapped to `EngineClient.duplicateTab`, so its history comes along; a single
  duplicate becomes current [I]. Splits use Duplicate Split View; folders copy their rows.
- **Multi-selection (BH-028).** `SidebarSelection`: Cmd-click toggles, Shift-click selects the contiguous range from
  the anchor; the current row seeds an empty selection. Tabs and split rows are selectable; panes and folders are
  not. Selected rows draw the `contentVisible` fill, the current row keeps `current`. A plain click, a Space switch
  or a right-click on an unselected row ends it; rows that leave the outline leave it. The Ctrl-Space focus ring is
  untouched (a click still removes it).
- **Bulk actions.** Cmd-W (BH-072), Archive on the multi menu, Archive Below (BH-077) and Clear Today Tabs (BH-075)
  go through `closeAll`: whole tabs and splits only (`SidebarSelection.bulkTargets`), each through `close(node:)`,
  the node holding the current tab last, and "Archived N tabs" when two or more Today tabs go. `successor(of:)` now
  skips siblings whose archive waits on a leave-site prompt. Archive Below on a pane archives the panes below it,
  one by one. Cmd-D pins or unpins a selection (Pin Tabs / Unpin Tabs). Open in Split View (2 to 4 plain tabs,
  BH-117), New Folder (BH-094: a new pinned folder takes the selection, then opens for naming [I]), Move To and Copy
  Links act on the selection.
- **Empty area (BH-021, BH-023).** In the outline below and between rows, a press drags the window
  (`performDrag`), a double-click opens the command bar for a new tab, and a right-click shows New Tab, New Folder,
  Paste URL as New Tab and Clear Today Tabs.
- **Non-key dimming (BH-025).** `SidebarContainerView.isDimmed`: URL bar, Favorites, Space pages and bottom bar at
  0.6 opacity, instant. The window's own command bar panel taking key does not dim it (`dimsSidebar`).
- **Not built, shown disabled (design OQ6).** Share, Share Split View, Change Icon, Edit Pinned URL, Mute (no
  engine mute), Rename on a Favorite tile (no title is drawn) and on a Split Tab row (no stored title).

Deviations: no key equivalents on Copy Link (Shift-Cmd-C), Paste URL as New Tab (Opt-Cmd-V) and Clear Today Tabs
(Shift-Cmd-K), because a context menu's key fires only while it is open and the menu bar has no such items yet;
Separate From Pinned Tab (BH-061, #108) stays in the pinned menu, as its only entry point; Copy Link copies the page
URL as is (no tracker stripping); "Archived N tabs" has no Undo button yet; the dimming has no 12 % theme wash.

Tests (rebased on main with #357): ArktCore 393 (387 + 6). ShellKit unit 900 (862 + 38). ShellKitGUITests 730 run
(702 + 28), 7 skipped; 2 failures, both the Space pager frame-time gate
(`SpacePagerTests.testFramePacingDuringSwipeAndKeyboardSwitch`) at load 7 to 8 on 10 cores, which fails the same way
on `main` at that load. The Peek frame-time gate failed once at that load and passed 2 of 3 reruns. Debug app build
succeeds. UI tests (XCUITest) not run here.

Review fixes: committing the rename field unchanged stores no custom title (an accidental double-click no longer
freezes the page title); another tab coming forward or a plain press on empty sidebar space ends the
multi-selection, so a later Cmd-W closes the tab on screen; a right-click commits a rename in progress; sheets and
child windows taking key keep the sidebar lit. ShellKitGUITests 734 run (730 + 4), 5 skipped; the only failures are
the load-dependent frame-time gates noted above. Disabled items now tracked: Share (#362), Edit Pinned URL and
Favorite rename (#363), Mute (#364); Change Icon (#339, #109), the Undo toast (#308), Copy Link keys and tracker
stripping (#118), Clear Today Tabs key (#110), Split Tab rename (#27, BH-115).

## Folders: create, rename, nest, collapse all, Folder Preview (#109) (2026-10-26)

Built on the folder menu, New Folder and rename that #105 shipped; spec section 2.6.

- **Open and close on a spring.** A pointer toggle runs one interruptible spring per folder (`FolderMotion`, on
  `SpringField`, a new keyed spring set in Motion; `SpringPreset.firm`, no visible overshoot, about 0.3 s). The
  rows that come and go slide in under the folder row and fade; every row below follows by the height still missing
  (`FolderMotionLayout`). Frames go to the row views as layer transform and opacity, never as frame changes. A
  closing folder keeps its rows in the outline until its spring settles (`FolderDisplay.closing`), so a second click
  mid-close reverses from where the rows are, with their velocity. Reduce Motion: the change applies at once and the
  rows a folder shows fade in (0.15 s); keyboard toggles (Return on a focused folder, Ctrl-Space reveals) never
  animate. A page that is not on screen changes at once.
- **Peeking rows (BH-092, BH-105, BH-093).** `FolderDisplay` decides what a folder lists: everything while open;
  while closed only the rows peeking out of it, with the path of folders down to them. A tab moved into a closed
  folder peeks out and the folder stays closed (the model side of BH-091); the current tab peeks out of the closed
  folders around it (switched to from the command bar, the tab switcher, Cmd-1 to Cmd-9, Folder Preview, or
  closing its own folder [I]); the peek ends when another tab becomes current. A pane peeks through its split.
- **Collapse All / Expand All Folders (BH-097), New Folder (KB-040).** In the Tabs menu, no keys: KB-040 stays
  unbound until RT-04 (#78), and Cmd-Shift-N stays New Incognito Window (CF-02). Collapse / Expand All act on every
  Space page of the window; only the page on screen moves, nested folders ride their outer folder's spring, and the
  current tab keeps peeking [I]. They are disabled in a Space without folders. New Folder takes a multi-selection,
  else adds an empty pinned folder, open for naming [I].
- **Per window (BH-098).** Every outline keeps its own `FolderDisplay`; two windows on one sidebar open and close
  folders independently. Keeping them across a relaunch waits on session restore (#116).
- **Nested New Folder (BH-094).** Rows that all sit in one folder form a new folder nested there, at the first
  one's place; any other selection still gets a new pinned folder. Splits move whole.
- **Rename commit (BH-096).** The rename field already commits whenever it loses focus; a test now covers a folder
  losing focus outside the sidebar.
- **Folder Preview (BH-093, GS-019).** Hovering a closed folder's row for 0.5 s [I] shows its tabs (nested folders'
  tabs and panes included [I]) beside the sidebar, in the window's root view, with the tab switcher's surface,
  edge, shadow and highlight tokens. Its search field takes the keyboard: typing filters by title or host and
  selects the first match, Up and Down move, Return or a click activates the tab, which then peeks out under the
  still-closed folder. Esc, leaving both the row and the preview (0.25 s grace [I]), the field losing focus, the
  folder opening or a Space switch close it, and focus goes back where it was. Motion: a 0.15 s fade and scale from
  0.97 at its leading edge on the strong ease-out, a 0.10 s fade out; Reduce Motion keeps the fades only. Always on
  [I]: Arc's `folderPreviewEnabled` switch waits for Settings.

Deferred: the drag gesture of BH-091 (sidebar drag and drop, #104; dropping into a closed folder will get the peek
above); Change Icon (#366, blocked on the picker, #304 and #339); Share (#362); GitHub Live Folders, BH-099 (scope
decision #124); the KB-040 key (RT-04, #78); expanded folders across relaunch (#116). Deleting a folder still
closes its pages without leave-site prompts, the same as Delete Space and Clear Today; that gap is unchanged.

Review fixes: a tab moved into a folder nested in a closed folder shows with the path to it, and a moved folder no
longer peeks itself (the current tab inside it does); the Pinned / Today divider moves with the rows around it; a
keyboard toggle mid-spring stops the spring; a folder removed mid-spring leaves no row offset; opening a folder ends
its moved-in peeks; a page leaving the screen settles its springs; the Reduce Motion fade reaches rows realized
after the change; moving the pointer from one closed folder to another keeps Folder Preview up with its field
focused.

Tests (rebased on main with #360 and #365): ShellKit unit 950 (929 + 21). ShellKitGUITests 799 run (771 + 28), 7
skipped; 3 failed assertions in two load-dependent frame-time gates at load 10 to 12 on 10 cores
(`CommandBarTests.testAppearsUnder16ms`, 17.6 ms against a 17.5 ms bar, passes on rerun;
`PeekMotionOnScreenTests.testOpenAndCloseStayInsideTheFrameTimeGate`, skips itself on rerun at that load); the run
before the review fixes had 0 failures. ArktCore untouched: 405, all pass. Debug app build succeeds. UI tests
(XCUITest) not run here; no existing accessibility identifier changed.

## Sidebar drag and drop: reorder, pin, favorite, folder, Split View, Space and window (#104) (2026-10-26)

- **Model.** `Sidebar.moveNodes(_:to:at:)` moves a dragged set as one step: the set keeps its order and lands at one
  index (measured before removal), descendants of a moved node move with it, a refused move changes nothing, and a
  pane that leaves its split shrinks the split (a split never keeps one pane). A split is not a destination there;
  panes join through `addToSplit` and reorder through `movePane`. `SidebarSource.moveNodes` (one mutation, one save)
  and `moveNode` of a pane now go through it.
- **Rules.** `SidebarDropResolver` (pure): a row's top and bottom quarter insert before or after it, the middle half
  acts on the row: a folder takes the nodes (GS-009), a tab or split row takes one dragged tab into a Split View, its
  left half putting the dragged tab first (GS-010, BH-118). The divider's halves end Pinned and start Today (GS-007);
  below the last row is the end of Today; drops into a dragged node are refused. Every node row is draggable now
  (folders and splits too), and a row of a multi-selection carries the whole selection (#105).
- **Window.** `ShellWindowController+SidebarDrop` performs drops through the existing paths: `move(_:to:at:)` (nodes
  arriving in Today take the live URL and restart their idle clock), `addToSplit` and `movePane`. The shown tab moved
  to another Space stays shown. Opt-drag duplicates (GS-014). Dropped text or a link opens a tab at the indicator
  (GS-015). A Favorite dropped on the page lands at the indicator (BH-047). Resting at a page's edge turns to the
  previous or next Space (GS-012), resting on a closed folder opens it on the folder spring (#109). A tab released
  over no window opens in a new window at that point, and a row dropped on another window's sidebar is shown there;
  both move the live page without a reload (#300, GS-013). Folder drops go through `folderDropPlacement` (#109 seam).
- **Motion.** Rows below the drop point make room on a `springyFast` spring through their layer's
  `sublayerTransform` (no view frames move); retargets start from each row's value and velocity, and an exit or
  cancel springs them back (`firm`). A 2 pt accent line rides the gap; folder and tab targets get a highlight. Both
  fade in 120 ms. Reduce Motion: no row moves, the line sits on the row boundary. BH-024 haptic tick on each new
  place. `DropGapSprings` settles by the solver's envelopes instead of `SpringRun`'s settling scan (about 0.9 ms per
  run in Debug), which kept a page-wide retarget inside the frame budget: worst preview frame 0.2 ms of main-thread
  CPU in the sweep gate.

Deviations: BH-039 (reorder Spaces) was already on main (Space header drag). The Favorites overlay now covers only
its band, so the page's outline takes everything below it (two `FavoritesMoveTests` page tests were rewritten and
`SplitDragTests.testPasteboardWriterOnlyForTabs` became `testPasteboardWriterForNodeRowsAndTabTiles`). Opt-drag
copies on the sidebar rows only; the band and the content overlay refuse a copy. GS-012 has no Profile prompt
(windows show one profile). GS-013 tells Escape from a miss by the current event. Haptics are not gated by
`tabReorderingHapticsDisabled` yet (no setting). Band sizes, dwell times and folder end placement are [I].

Tests (rebased on main with #367 and #368): ArktCore 423 (405 + 18). ShellKit unit 998 (958 + 40). ShellKitGUITests
839 run (806 + 33), 8 skipped; 1 failure, the load-dependent Space pager frame-time gate
(`SpacePagerTests.testFramePacingDuringSwipeAndKeyboardSwitch`) at load 5 to 7. Debug app build succeeds; the app
was launched with throwaway directories. UI tests (XCUITest) not run here.

Review fixes (each with a GUI test): hit-testing follows the rows where the open gap shows them (a point in the gap
keeps the target, a point below it moves up one row pitch), so pointing at the line no longer turns the drop into a
Split View on the row laid out under it. A pin dropped on a Today tab's half joins a Today split through
`didEnterToday` (live URL, restarted idle clock), as a move does. A cancelled drag closes the folders it sprang
open; a drop keeps open the folders it lands in. A navigated pin dropped in another window's Today was checked to
store its live URL. Follow-up: move `DropGapSprings` into `Motion` and give `SpringField` (#109) its envelope
settling, so one spring type serves both.

## Space theme textures: grain, sand, denim, tweed (#120) (2026-10-26)

C6 review M6. `ThemeBackgroundView` keeps its API (`themes`, `setPosition`, `replaceThemes`, `mirror`) and now draws
all four textures instead of drawing every texture as grain.

### Compositing and intensity

- The tiled texture multiplies the gradient: `gradient * mix(1, texel, alpha)`, with `alpha` the overlay alpha and
  each texture's own strength in its texels. The shell does this with Core Animation: one layer per texture in use, `multiplyBlendMode`, layer
  opacity = overlay alpha. A theme change between two textures fades one layer out and the other in.
- `alpha = noiseFactor` (`ShellTokens.themeTextureMaxOpacity` is now 1; the `TODO(parity)` is gone). This mapping is
  a parity estimate, PARITY(NEEDS-RUNTIME-CHECK). It matches the one Arc measurement
  there is (about +-3 per channel per pixel over `#7A7A7A`, `2026-10-23-arc-measurements.md`), which grain gives at
  alpha 0.4 to 0.5, a mid knob. A Space with a known `noiseFactor` measured in Arc would pin it.
- Sand alone is softened: its overlay alpha is noiseFactor x 0.72 (`ThemeTexture.alphaScale`), after the maintainer's
  visual review found it slightly too strong at full scale. Grain, denim and tweed are unscaled.
- The old renderer (soft light at 0.16 x noiseFactor) was mean-preserving and almost invisible on light themes. The
  multiply darkens by `alpha * (1 - mean texel)` and is visible on light themes, as in Arc.

### Textures

Generated in code at launch (no bitmap asset), deterministic (SplitMix64 seeds), seamless (wraparound filters): each
texture matches parity-estimate statistics at 2x, as multiply factors.

| Texture | Mean factor | Spread (sd) | Neighbour correlation x / y | Structure |
|---|---|---|---|---|
| grain | 0.931 | 0.055 | 0.38 / 0.39 | fine noise, flat at 1 on the light end |
| sand | 0.656 | 0.207 | 0.55 / 0.54 | coarse noise, wide spread |
| denim | 0.841 | 0.049 | 0.24 / 0.25 | diagonal twill, period about 4.4 px |
| tweed | 0.706 | 0.046 | 0.42 / 0.50 | flecks stretched vertically |

Tiles are 100 pt (200 px masters; 1x is the master box-downsampled), anchored at the top left of the window.

### Renderer

- Metal tier: `ThemeGrainRenderer` (shader compiled at run time from source, like the particle field) draws one
  100 pt tile per texture into a `CAMetalLayer`, once per texture and backing scale; two nested `CAReplicatorLayer`s
  repeat it across the view. The pager, crossfades and resizes change only opacities and replica counts: no display
  link, no draw per frame or per resize, no draw while the window is occluded or miniaturized or the view is hidden
  (deferred to the next occlusion change, unhide or layout). Tiles are synthesized in a `@concurrent` task, never
  on the main thread; the first draw lands when the upload is done.
- Fallback tier (no Metal): a Core Animation pattern of the same synthesized tile.
- `GPUFrameTimes` (ShellUI/Metal) is the particle renderer's GPU time recorder, extracted so both renderers share it.

Numbers (`ThemeGrainRendererTests`, 2x, M2 Pro, load 6 to 20 on 10 cores):

| Measure | Value |
|---|---|
| Tile draws per texture | 1 per backing scale |
| Draws during 240 pager positions / a 120-frame live resize | 0 / 0 |
| Main thread per resize layout, 2 textures in use | p50 0.04 ms, p95 0.07 ms, max 0.08 ms |
| GPU per tile draw | at most 0.02 ms |
| Footprint of two textures in use | +2.0 MB |
| Space swipe pacing (#24 gate), run alone, load1 5.6 to 6.3, 4 runs | swipe, key and flavor swipe: 0 frames over 8.6 ms, max 8.33 ms, asserted=yes |

A first version drew a window-sized drawable per texture; it cost 18 MB per drawable and a redraw per resize step
(6.6 ms main thread for two textures), which is why the tiles are replicated instead.

### Window captures (sidebar patch, sRGB 8-bit, noiseFactor 0.5, detrended noise sd per channel R / G / B)

| Theme | Before mean, sd | After mean, sd |
|---|---|---|
| light, grain | 250.8 / 195.4 / 209.1, 0.8 / 1.5 / 1.3 | 242.1 / 188.7 / 201.9, 7.0 / 5.5 / 5.8 |
| light, sand | same as grain | 219.6 / 171.0 / 183.2, 17.8 / 14.0 / 14.9 |
| light, denim | same as grain | 230.7 / 179.7 / 192.4, 6.1 / 4.9 / 5.1 |
| light, tweed | same as grain | 213.8 / 166.4 / 178.3, 5.7 / 4.5 / 4.7 |
| dark, grain | 29.5 / 43.9 / 80.0, 1.2 / 1.1 / 1.8 | 28.5 / 42.5 / 77.1, 1.2 / 1.5 / 2.5 |
| dark, sand | same as grain | 25.8 / 38.3 / 69.8, 2.2 / 3.3 / 5.7 |
| dark, denim | same as grain | 27.0 / 40.4 / 73.2, 1.1 / 1.5 / 2.2 |
| dark, tweed | same as grain | 25.2 / 37.2 / 67.9, 1.0 / 1.2 / 1.8 |

No texture: unchanged (light 250.8 / 195.5 / 209.1, dark 29.5 / 44.0 / 80.0).

### Contrast

The multiply darkens, so `ShellContrastProbe` now also measures every sample multiplied by the theme's mean texture
factor. `secondaryText` light fell to 4.49:1 (hovered URL bar over the Personal sample's pink stop with grain at
0.5) and goes from 0.65 to 0.66, the #72 / #310 rule (smallest passing level at 0.01):

| Token | Mode | Before | After | Worst surface |
|---|---|---|---|---|
| `secondaryText` | light | 0.65: 4.49:1 | 0.66: 4.60:1 | hovered URL bar over the earlier sample Personal end stop darkened by grain at 0.5 |

### Deferred

`overlayColors` (the second gradient layer) and OKLab gradient interpolation stay out: both change every theme's
pixels and the contrast sampling. Follow-up: #381.
Reduce Transparency and Increase Contrast: the spec says nothing about the theme texture, so no behavior was added.

Tests (written first; the new ones failed to compile before the code existed), rebased on main with #374: ShellKit
unit 1013 Swift Testing tests (998 + 15: `ThemeTextureTests`, parameterized over the four textures), all pass.
ShellKitGUITests 852 run (844 + 8: `ThemeGrainRendererTests`), 5 skipped, all new tests pass. In the full GUI run
two frame-time gates fail at load1 5 to 7 on 10 cores: `SpacePagerTests.testFramePacingDuringSwipeAndKeyboardSwitch`
(late frames 9 and 10 of the keyboard and flavor switches, about 21 ms) and
`PeekMotionOnScreenTests.testOpenAndCloseStayInsideTheFrameTimeGate`. main (ccc4d43) fails the same two gates the same
way in a full run at load1 5.8 (844 run, frames 9 and 10 at 20.8 and 21.7 ms), so it is not this change; both pass
alone on this branch (4 of 4 for the pager gate). ArktCore untouched: 405, all pass. Debug app build succeeds.
The GUI test windows were covered by other windows on the test desktop, so their tiles were deferred (occluded);
the pager and resizes do not draw either way.

## Reopen closed tabs and Peeks, the Peek closed toast (#346, reopen part of #110) (2026-10-26)

One reopen stack per window for closed tabs and closed Peeks (BH-074, BH-150, KB-010, KB-011, KB-079). Cmd-Shift-T
(File > Reopen Closed Tab, reserved before the page) and Cmd-Z take the most recent close back; repeating walks back
further.

- **History.** Decided on #346: just before a page closes, the window parks an engine duplicate of it
  (`EngineClient.duplicateTab`, back and forward entries included) that is never shown, and the page closes as
  before. Chromium loads a cloned tab only when it is first shown, so a parked copy runs no page and plays no audio;
  keeping the closed tab alive would keep its audio playing. Reopen maps the copy to the row again or puts it back in
  the Peek. No Chromium change: no new patch, `.patches` unchanged. The stack keeps 20 closes [I]; the oldest one's
  copy closes when it falls off, and older closes stay in the Archive. A copy that closes on its own (its window
  closed) leaves its item to reopen without history.
- **What goes on the stack.** User closes only: Cmd-W, the row's X, Archive Below, Clear Today and a multi-selection
  Cmd-W (each row its own item). A Today row comes back from the archive record (`ArchiveCoordinator.restoreRecent`,
  the latest 50 archive entries [I], without a store read) at the place it had; a pinned tab or Favorite gets its page
  back. A close cancelled at a leave-site prompt never happened and leaves nothing. Auto-archive, a page closing
  itself and Delete Space do not go on the stack. Clear Archive forgets the archive entries, so a cleared tab does not
  come back.
- **Peek.** Every close (the Close control, the scrim, Esc, Cmd-W, a fling) shows "Peek closed" with "Reopen" and
  its key (`ToastView`, 16 above the card bottom, 4 s), 140 ms into the close, a polite live region that says "Peek
  closed. Press Command-Z to reopen." A Peek closed by a tab or Space switch (#349) or by a new Peek is on the stack
  too, without a toast, and comes back over its source, which is shown first. Closing the source tab closes its Peek,
  and one item brings both back. A reopen while the close still runs turns the card around where it is. The motion
  table's Reopen row: from scale 0.96 and opacity 0 at its frame, `firm`; controls after 60 ms, grabber after 90 ms;
  Reduce Motion fades in over 0.20 s. A later close of a reopened Peek still goes back towards the original link.
- **Cmd-Z.** Edit > Undo targets `ReopenUndoRouter`: it reopens when the key browser window has something to reopen
  and no text is being edited there (a text view, or a page view whose focused field has a text input type, a password field
  included; any other view with an input context); otherwise it sends `undo:` down the responder chain as before. A page keeps
  Cmd-Z first: the engine gives the main menu only the key equivalents the page did not handle, so a web app's own
  undo keeps working.
- **Toast motion** (alerts design, section 7): in, 12 pt up and from 0.96 on `springyFast` with a 0.16 s ease-out
  fade; out, 6 pt down to 0.98 in 0.15 s; Reduce Motion keeps the 0.15 s fades. Layer transform and opacity only;
  an exit started during the entrance leaves from where the pill is.
- **Toast width.** In the Engine build the text field's intrinsic width came out a few points short and toasts
  truncated ("Pinned Tab to Spac...", "Peek clos..."); `ToastView` now sizes the pill by the text's own width too.

Not on the stack yet (rest of #110): the bottom bar menu (BH-033), media-playing tabs exempt from Clear (BH-076, needs
the engine's audio state), Clear unselected Today tabs (BH-078) and the Cmd-Shift-K key (KB-019). The rest of the
toast system (#308: glyph, hairline, shadow, timers that pause) is unchanged.

Tests (rebased on main with #374): ArktCore not touched. ShellKit unit 1019 (998 + 21). ShellKitGUITests 857 run
(839 + 18), 5 skipped; 4 failed assertions in the two load-dependent frame-time gates
(`PeekMotionOnScreenTests.testOpenAndCloseStayInsideTheFrameTimeGate`,
`SpacePagerTests.testFramePacingDuringSwipeAndKeyboardSwitch`) at load 12 to 18 on 10 cores while another
worktree's GUI tests ran; both pass on rerun at load 6, with the Peek and reopen suites (45 tests, 0 failures).
Debug and Engine app builds succeed. Real-app check on the Engine build (out/Spike, throwaway profile and data
folder, synthetic pages on a local server): Cmd-W archived a tab whose history was A then B, the parked copy made no
request; Cmd-Shift-T put the row back with the page on B, `history.length` 2, and Back (Cmd-[) went to A. A Peek
navigated from one page to a second closed with Esc and showed "Peek closed / Reopen ⌘Z"; Cmd-Z brought it back on
the second page with `history.length` 2. A Peek closed with its Close control came back with Cmd-Shift-T; its page
was requested only when it was shown again. UI tests (XCUITest) not run here.

## Peek kept across tab and Space switches (#348, switch part) (2026-10-26)

Maintainer decision on #348: a Peek is kept hidden, not closed, when its source tab or Space is switched away, and
comes back when the source is shown again; memory cost accepted.

- **Hide.** When the content area stops showing the source tab (another tab, another Space, an empty Space), the
  Peek's overlay goes and the source stands back up, but its engine tab stays live: page, scroll, history and state.
  Nothing is parked, no toast, nothing goes on the reopen stack. `PeekController.hiddenPeeks` keeps one entry per
  source tab, so a source has at most one hidden Peek. The tab has no row, so it is not in the sidebar, the tab
  switcher, the Archive or the saved session, and it does not survive quit.
- **Restore.** Showing the source again (a row click, a Space switch back, the tab switcher) mounts the same page in a
  new overlay with the Open motion from the original link (`firmSlow`, opacity critically damped); Reduce Motion fades
  it in at its frame (0.20 s). If several shown panes have hidden Peeks, the current tab's comes back first.
- **Closes.** A Peek the user closes still goes on the reopen stack (#378). A close in progress when the switch
  happens finishes at once. The source closing or archived while its Peek is hidden closes the Peek, parked, on the
  source's stack item, so Cmd-Shift-T brings both back together. A hidden Peek whose page closes itself is dropped.
- **Tab Handoff (#300).** Picked: the Peek closes cleanly, it does not move with the page. Shown or hidden, it closes
  in the window the page leaves, parked on that window's reopen stack (a reopen there selects the source row, which
  hands the page back, and puts the Peek over it). Moving a row-less tab between two windows' Peek controllers was
  not worth the extra state.
- No Chromium change: no new patch, `.patches` unchanged.

Tests: ShellKit unit 1022, all passed (no unit tests added; the behavior lives in a window). ShellKitGUITests 867
run, 9 skipped, 0 failures: `PeekWindowTests` replaces the old switch-closes test with 9 (hide, restore with the
open motion, Reduce Motion fade, Space and empty-Space switch, one Peek per source, source closed while hidden, page
closing itself, handoff while hidden and while shown), and `ReopenClosedTests` rewrites the switch test and adds
archive-while-hidden (net +9). Debug and Engine app builds succeed. Real-app check on the Engine build (out/Spike,
throwaway profile and data folder, synthetic pages on a local server, real clicks): a Shift-click in a Today tab
opened a Peek on a long page, scrolled to 2400; a click on another row hid it (`document.visibilityState` hidden);
a click back on the source row brought it back with the open motion (caught mid-open at 80 ms), with the same
`performance.timeOrigin`, `scrollY` 2400, a JavaScript marker still set, and one request for the page in the server
log. Esc then closed it with the "Peek closed" toast.

Still open on #348: Settings > Links toggles, the source card hidden from VoiceOver and the Tab loop, XCUITest flows,
and the Instruments trace at 120 Hz.

## Dialogs and toasts (#308, design #306) (2026-10-26)

Built from `docs/design/alerts-sheets-toasts.md` as restyled in #377, with the maintainer decisions of 2026-10-25.

- **One toast system.** `Toast` carries a kind (notice, error, undo, persistent) with its glyph and lifetime (4 s,
  6 s for undo, persistent until dismissed). `ToastPresenter` pauses a timer while the pointer is over the toast and
  while the window is not key, and restarts it at full length (`ToastPause`). Every existing caller moved onto it:
  sidebar hide, pin and unpin, Favorites and sidebar errors, the Archive window, the Peek closed toast (#346, its
  Reopen key kept), restore, import and recovery. The restore toast drops "Click to view." next to its View button;
  the import failure says "Couldn't import browser data."
- **Toast look.** `ToastView`: leading 16 pt glyph, the text, and the action as a small neutral pill (the brand pill
  at 24 pt, 12 semibold), no hairline and no key hint on Undo. Recovery notices use the multi-line variant: a 300 pt
  column, up to three lines at 1.38, radius 12, Show Files and a dismiss button on the first line; none of the four
  `RecoveryNotice` texts truncates. Surface: `AlertTokens.toastSurface(theme:)`, `toastSurface` with the Space
  theme's first stop mixed in (22 % light, 30 % dark), a plain fill with `toastShadow` and `toastEdge`; opaque under
  Reduce Transparency; the action pill gains the 1 pt edge under Increase Contrast. Width still follows the text
  (#378).
- **Undo toast (decision 3).** A bulk archive (multi-selection Cmd-W, Archive Below, Clear Today Tabs, folders
  included) and an auto-archive pass become one `ClosedBatch` on the window's reopen stack. "Archived N tabs" /
  "Auto archived N tabs" with Undo shows only for two or more tabs; Undo restores exactly that batch and Cmd-Z pops
  the same batch while nothing else closed, and either one takes the toast down. A single Cmd-W and a one-tab pass
  show no toast. The stack holds its capacity while a batch is open, so a large bulk archive never loses rows.
- **Motion.** In: translateY 12 and scale 0.96 on `springyFast`, opacity 0.16 s; out 0.15 s ease-out; a replaced toast
  leaves as a snapshot while the new one springs in at its own width. Reduce Motion: fades only. Layers only. A
  hidden toast is skipped by the card's and split container's layout and recolors only when it shows.
- **Dialogs.** `DialogContent` (the shell twin of `ArktDialogSheetContent`), one `DialogSheetView` with the brand
  pills (`ArchivePillButton` generalized with `Metrics`, not a second pill), hosted as `DialogSheet` (window sheet),
  `DialogPanel` (non-activating child panel 12 pt inside the anchor, `firmFast` from its top-leading corner, 0.10 s
  exit, instant from the keyboard) and `DialogAlert` (app-modal, `firmFast` from its center). Delete Space (decision
  1) shows the Space's swatch and mark, the existing strings plus the counts line, Cancel and a quiet red Delete Space
  with no key; focus starts on Cancel, Escape cancels, Return deletes nothing (GUI test). Clear Archive moved onto the
  same sheet. The launch failure and newer schema alerts use `DialogAlert`: plain app icon (decision 5), titles
  without a period, the error code on its own line, Try Again as the Return default, Show Data Folder as the footer
  link (decision 4), still run from the run-loop callout.

Tests: ShellKit unit 1075 (baseline 1047 + 28), all passed. ShellKitGUITests 906 run, 12 skipped (9 as before plus the
three `AlertScreenshotTests`, which run only with `ARKT_ALERT_SHOTS_DIR`), 0 failures; new suites `ToastLayoutTests`
and `DialogTests`, the Undo / Cmd-Z / Clear Today tests in `TabActionsTests`, and the rewritten Delete Space sheet
tests. Debug app build succeeds. An undo batch shows only the row that held the current tab, so undoing an
auto-archive pass loads no page.

Deferred: the engine part (section 6: panel radius and padding, shadow, entrance, button press, `destructivePrimary`
and `DestructiveTextColor()`) needs a Chromium build and moves to a follow-up engine issue.

## Split View pane close button (#388) (2026-10-26)

Each split pane gets a close (X), BH-121 "the X above a pane". Earlier decisions stay: the sidebar pane row's X
separates the pane, Cmd-W closes the focused pane only.

- **Button.** `SplitPaneCloseButton`, a 24 pt circle at the pane card's top trailing corner, 8 pt from both edges;
  with the Toolbar on it sits centered in the Toolbar strip at the Toolbar's 5 pt padding. Surface as the Peek
  controls: `toastSurface` fill, `cardBorder` hairline, `secondaryText` glyph that turns `primaryText` on hover; no
  mustard. System focus ring around the circle. PARITY(NEEDS-RUNTIME-CHECK RT-37): Arc's exact chrome is unmeasured.
- **Showing.** Shown while the pointer is over the pane (a card-wide tracking area, `.inVisibleRect`, added once so a
  moving card rebuilds nothing) or while the X has keyboard focus. A 0.15 s fade with a strong ease-out; an
  interrupted fade covers only what is left; Reduce Motion shows and hides it at once. While not shown it is
  transparent and passes clicks to the page, but it is never `isHidden`, so VoiceOver ("Close Pane",
  `split.close`) and Full Keyboard Access always reach it. A closed pane's placeholder has no X.
- **Closing.** The X calls `close(node:)` for that pane, the Cmd-W path: a Today pane is archived and goes on the
  reopen stack (Cmd-Shift-T brings it back as a Today tab, as for Cmd-W), a Pinned or Favorite pane closes its page and
  keeps its placeholder. A mouse-down on a shown X does not focus its pane first, so closing a pane that is not
  focused leaves focus where it is.
- **Reflow.** After a close by the X, the panes left move from where they are on screen to their new frames on one
  spring (`SpringPreset.firm`, run in points along the longest edge move so it rests within half a pixel). Each page is
  matched by identity, since the cards are reused by index. The model (`paneCount`, factors, pages) changes at once;
  only the presented frames move. A second close mid-flight carries the panes' position and speed; a divider drag or a
  plain show ends the reflow at the layout. With one pane left the split ends and that page grows from its pane into
  the single card on the same spring. Reduce Motion: the frames change at once under a 0.15 s crossfade. Keyboard
  closes (Cmd-W, Ctrl-Shift--) stay instant.

Tests: ShellKit unit 1054 (baseline 1047 + 7 `SplitReflowTests`), all passed. ShellKitGUITests 907 run (baseline
886 + 21 `SplitPaneCloseTests`; `AccessibilityIdentifierTests` checks `split.close`), 5 skipped (engine contract),
0 failures in isolation; in the full run three frame-time gates (`PeekMotionOnScreenTests`,
`SidebarHideTests.testRevealPacing`, `SpacePagerTests.testFramePacingDuringSwipeAndKeyboardSwitch`) failed under a
load average near the core count and pass when rerun. The reflow tests freeze the spring's clock or use
`PacingEnvironment.requireCaught`, so they do not depend on the machine's speed. Debug app build succeeds. XCUITest not run: no UI flow covers split panes.

Cmd-Shift-T brings a closed pane back as a Today tab (the archive restore), as for Cmd-W; whether it should go back
into its split is left to the maintainer (#388). Decided on #403: back into its split (next section).

## Spaces menu lists the real Spaces (#387) (2026-10-26)

Maintainer report: with one Space, the Spaces menu listed "Space 1" ... "Space 9". Reproduced on main with the Debug
app (FakeEngine, throwaway data folder): after New Space the menu held nine Space items.

- **Cause.** `MainMenu.spaceItems()` built nine fixed "Space N" items (Ctrl-1 ... Ctrl-9) at launch, whatever the
  Spaces were.
- **Fix.** `SpacesMenu` (ShellUI, next to `TabsMenu`) is the Spaces submenu. It keeps the fixed items and lists the
  main window's Spaces between them, in sidebar order, titled with each Space's name ("Space N" by place for an
  untitled one), Ctrl-1 ... Ctrl-9 on the first nine, the zero-based index as tag, nil target. With no Space nothing
  is listed. `ShellWindowController` posts `SpacesMenu.listDidChangeNotification` from `onSpacesChanged` (add,
  remove, rename, move), and a window becoming main refreshes it too, so the keys follow the Spaces with the menu
  closed: AppKit does not ask the menu's delegate before it matches a key equivalent (checked in a test).
  `menuNeedsUpdate` checks once more before it shows. `MainMenu.swift` only hands over the fixed items.
- **Keys.** Ctrl-1 ... Ctrl-9 as before: KB-035 and BH-041 (CONFIRMED) put Go to Space N on Ctrl; Cmd-1 ... Cmd-9 are
  KB-020 / KB-021 (sidebar items, Tabs menu).

Tests: `SpacesMenuTests` (9, GUI): one Space lists one item, none lists none without a doubled separator, eleven
Spaces list eleven with keys on the first nine, add / rename / move / remove followed, an untitled Space named by
place, a Space added and a rename reach the closed menu (Ctrl-2 matches the new item), the window's list in sidebar
order, the tag goes to its Space. `MainMenuKeyEquivalentTests` fills nine Spaces before checking keys. Real-app check
(Debug, FakeEngine): no Space, no item; New Space, "Space 1" with Ctrl-1; a second, "Space 2" with Ctrl-2; Delete
Space, back to one. XCUITests not run: the machine was in use.

## Cmd-W on the last page keeps the window (#386) (2026-10-26)

Maintainer report: a Space with five rows, one loaded; Cmd-W on it closed the window. Expected: the window stays with
an empty page and the other rows.

- **Cause.** Chromium closes a `Browser` with its last tab. The engine window then reports `.windowClosed`, and the
  shell closed its own window on every `.windowClosed` except after a Tab Handoff (#300). A Today tab's successor
  (BH-071) did not help: its page was created in the closing `Browser` and went with it. The FakeEngine build does
  not show it: FakeEngine keeps a window with no tabs open (checked in the Debug app: Cmd-W on the last loaded Today
  tab archived it and showed the next row). On current main a parked reopen copy (#378) can also keep the `Browser`
  alive; the fix does not rely on it.
- **Fix (shell only).** The #300 flag becomes `keepsWindowWithoutEngine`: set when the window lets go of its last page,
  by a handoff or by a page close (Cmd-W, the row's X, the page or an extension closing it). On `.windowClosed` the
  shell window then stays open without an engine window, unless the user asked to close it (close button, Close
  Window) or the engine closed the window on its own (`chrome.windows.remove`). A current row whose page went with the
  closing window is shown again, in a new engine window. Chromium tears the closed window down against the stand-in
  host window from #360 (`WindowHostAdapter.detach()`), so the shell window is not ordered out; no engine change.
- **Empty state.** The card shows what an empty Space shows (#301): the themed card with no page, no new design and
  no animation (Cmd-W is a keyboard action).
- **Cmd-W with no page shown** closes the window, as Close Window does (CF-03: Arc's "Close current tab or window";
  issue criterion). Before, it did nothing.

- **Known limitation.** After a Today close whose successor loaded in the same, surviving engine window (FakeEngine,
  or Chromium with a parked copy), the flag stays set until the next page this window opens. An extension's
  `chrome.windows.remove` in that gap keeps the shell window and shows the current row again instead of closing it.

Tests: `LastTabCloseTests` (9, GUI) with an engine double that closes a window with its last tab and parks no copy:
pinned row with Cmd-W and with the row X (window open, empty card, all rows kept), the next row opens a new engine
window, a Today row archives and its sibling shows in a new engine window, the engine closing the window (flag not
set) and the close button still close it, Cmd-W with no page and in a fresh empty window closes it, and with
`InMemoryEngine` (the emptied engine window stays, as in FakeEngine) a second Cmd-W closes the window. Real-app check
(Debug, FakeEngine): Cmd-W with no page closed the window. Engine build and XCUITests not run: the shared engine
worktree is in use (#364), and the machine was in use.

## Settings window (#307, design #305) (2026-10-26)

Built from the restyled design (`docs/design/settings.md`, `design/settings/`): one window, seven panes, width 680,
the height fitting the pane up to the screen's visible height minus 120 (the content scrolls past that), the last pane
and the window's top-left corner restored. Arkt > Settings... (Cmd-,) is enabled and opens it or brings it forward.

- **Keys.** Cmd-1 to Cmd-7 switch panes instantly (frame and tab plate in one step); Go to Sidebar Item validates
  false while Settings is key. Cmd-W and Escape close it; File > Archive Tab reads "Close Window" there (the title is
  restored when Settings resigns key). Escape in the Shortcuts search clears a non-empty search first.
- **Look.** The restyle, not the first pass: unified 84 pt chrome, the selected pane item lifted in `tabCurrent`
  (no mustard), recessed groups, sidebar rows, graphite switches, one mustard primary per pane (Make Default; none
  once Arkt is the default), destructive actions as red text links. New tokens: `SettingsTokens.groupField`,
  `switchOn`, `toolbarMaterial`, `separatorIncreasedContrast`, and `AlertTokens.destructiveText` (the Archive's
  destructive red now points at it). The chrome shows its material only while content is scrolled under it; Reduce
  Transparency keeps it opaque.
- **Motion.** A click switch resizes the window (0.25 s, the strong ease-out), fades a snapshot of the old pane out
  over 0.08 s and fades and raises the new one on `firm`; a second click retargets. Switches: knob on `springyFast`,
  on fill cross-fade 0.15 s, press stretch 1.12. Pane item press 0.96. Reduce Motion: no translate, no animated
  frame, 0.15 s cross-fade.
- **Wired rows.** Default browser (Make Default / Default capsule, read again when the app becomes active), Show
  Toolbar and Show the full URL (the shared `ToolbarSetting`, both directions, with the live preview), Settings >
  General > Links (the Peek switches; the window now reads them from the app's defaults suite, it read the standard
  defaults before), Count Favorites and Command-9 (pushed into every window's `tabNavigationSettings`), the read-only
  Shortcuts list with search (exact match for typed shortcuts such as "Command-T"), Import browser data, Show in
  Finder, and the Spaces with their theme swatch and counts. Every other designed row is shown disabled with
  "Not available yet." (decision 4); no ad blocking row (decision 3).
- **Store.** `AppSettings` (ShellUI) over the app's defaults suite, weak observers; Arc's key names
  (`excludeFavoritesInSwitchToNthTab` inverted, `switchToNinthSidebarItemEnabled`); `ToolbarSetting` and
  `PeekLinkSettings` keys unchanged. The window position is kept there (`settingsWindowTopLeft`), not in AppKit's frame
  autosave, which always writes the standard defaults.
- Debug only: `ARKT_APPEARANCE=light|dark` pins the app appearance for window screenshots.

Tests: ShellKit unit 1072 (baseline 1047, +25: tokens and contrast, the store, panes, the shortcut catalog and
search, Space summaries, the appearance override), all passed. ShellKitGUITests 905 run (baseline 880, +25
`SettingsWindowTests`), 9 skipped, 0 failures. Debug app build succeeds. New XCUITest
`ToolbarTests.test_KB066_settingsShowToolbarFlipsTheToolbar` (Cmd-, then Cmd-3, flip Show Toolbar, Escape) not run
here: other Debug builds of the app were running on the machine and the harness refuses to start next to them.

Not done here: the sidebar width and hidden state (#331) have no designed row and are per-window state; the Favorites
unload limit (#376) has no designed row; "Websites use" waits for an engine appearance bridge; the shortcut recorder,
conflicts and priority modes are #119.

## Sidebar width and hidden state persist per window (#331) (2026-10-26)

Window state (BH-001, KB-017; DM 3.1's per-window shape): the sidebar width and the hidden state survive a relaunch
instead of resetting to the defaults.

- **Store.** `SidebarWindowStateStore` (user defaults, injected like `ToolbarSetting`): `sidebarWidth` and
  `sidebarVisible`, written on every change of either - Cmd-S, the View menu, the edge drag, the double-click reset,
  a toast's action (`ShellRootView.onSidebarStateChange`). A stored width is clamped to
  `sidebarMinWidth`...`sidebarMaxWidth` when it is read, so a stale or hand-edited value never reaches a window.
- **Adoption.** The session's first window - the one a relaunch restores - adopts the saved state at open
  (`ShellWindowSet.make`, first window only): the saved width, or a concealed hidden sidebar with no reveal until
  the pointer reaches the edge and no traffic lights over the page. New windows (New Window, a Dock reopen) keep
  the defaults, and so does a profile that never changed its sidebar (the store reads nil).
- **Saving.** Only the first window saves; a later window never overwrites the saved state.
- **Shape note.** There is no window restoration yet (BH-173), so "restored with that window" is the launch window;
  when windows are restored, each window takes its own saved state through the same store.

Tests: `SidebarWindowStateTests` (unit, 5): nil when nothing was saved, round-trip, clamping on read, a width with
no visible flag, the ephemeral store. `SidebarStatePersistenceTests` (GUI, 8): Cmd-S saving the hidden state and
back, the edge drag and its hide, the double-click reset, the toast action, adoption (width, concealed overlay, no
traffic lights, clamping) and first-window-only adoption across a `ShellWindowSet`. Full gates: ShellKit unit 1134
passed, 0 failures; ShellKitGUITests 997 executed, 13 skipped, 0 failures.

## Reopen a closed Split View pane back into its split (#403) (2026-10-26)

Maintainer decision on #403: a pane closed with its X (#388) or Cmd-W and reopened with Cmd-Shift-T or Cmd-Z (#378)
goes back into the same split at its old place, if that split still exists.

- **Close.** `ClosedNode` keeps the pane's normalized share of its split (`splitShare`) next to the split and index it
  already kept.
- **Reopen.** The archive restore puts the pane on top of Today as before; when its split still exists and has room,
  the pane then joins it at its old index (clamped to the split as it is now) and the split's factors become
  `SplitLayout.inserting(share:at:into:)`: the old share at that index, the other panes scaled into the rest so they
  keep their proportions. A split that ended (a two-pane split ends with the close), or one that is full (four panes),
  leaves the pane a Today tab, as before; nothing is shown for that. A Pinned or Favorite pane never left its split
  and reopens its page in place, as before.
- **Motion.** When the split is the one on screen, the panes shown reflow on the #388 spring (`SpringPreset.firm`,
  interruptible, position and speed carried) and the reopened page takes its frame at once. The re-show the source
  change queues one main-queue turn later carries the running spring on instead of ending it at the layout. Reduce
  Motion: the frames change at once under the 0.15 s crossfade. Reopened from another tab, the split comes on screen
  as it is, without a reflow or a fade.

Deviations: the reopen is a keyboard action and animates, by the maintainer's acceptance criteria on #403 (keyboard
closes stay instant). Putting the pane back is two source writes (`addToSplit`, then `setSplitWidthFactors`), not one:
`SidebarSource` has no single write for an insert with a given share, and both run before anything is shown.


Tests (written first, failing before the change): `SplitLayoutTests` + 4 (the share insert: proportions kept, index
clamped, no usable share gives equal shares, factors normalized first); `SplitPaneReopenTests` (8, GUI): X close and
Cmd-W close reopen at the old index and share, the index clamped to the split as it is now, an ended split and a
full split leave a Today tab, the spring caught with a frozen clock and carried through the re-show (it snaps without
the fix), Reduce Motion crossfades, no reflow or fade when reopened from another tab. ShellKit unit 1133 Swift Testing
tests passed (baseline 1129 + 4). ShellKitGUITests 997 run (baseline 989 + 8), 11 skipped; in the full run two of the
frame-time gates named under #388 (`SidebarHideTests.testRevealPacing`,
`SpacePagerTests.testFramePacingDuringSwipeAndKeyboardSwitch`) failed under a load average near 10 and pass when
rerun alone. Debug app build
succeeds. XCUITest not run: no UI flow covers split panes.

## Copy URL actions (#118) (2026-10-26)

Spec 2.16 (BH-190 to BH-193) and 1.2 (KB-013 to KB-016): Copy URL, Copy URL as Markdown, Copy URL as Quote and
Paste URL as New Tab, each on Arc's key, with the tracker-stripped URL and the [S] toast strings.

- **The clean-URL rules** are `TrackerStripping` (one place, documented there): the campaign prefix `utm_*` and a
  named list (the ad click ids `fbclid`, `gclid`, `dclid`, `gbraid`, `wbraid`, `msclkid`, `ttclid`, `twclid`,
  `yclid`; the mailing-list tags `mc_cid`, `mc_eid`, `mkt_tok`, `ml_subscriber`, `ml_subscriber_hash`, `_hsenc`,
  `_hsmi`, `vero_id`; the social and referral tags `igshid`, `spm`, `ref_src`, `ref_url`, `s_cid`, `oly_anon_id`,
  `oly_enc_id`, `rb_clickid`, `wickedid`; the analytics ids `_ga`, `_gl`, `__s`). Everything else - the path, the
  other parameters, the fragment - is copied exactly; a copy that dropped nothing says "Copied Current URL" (BH-192's
  [S] string; the plural "Copied Current URLs" is [I]), a stripped one "Copied a clean link without trackers" or the
  plural "Copied clean links without trackers" (BH-191).
- **Multi-selection (BH-191).** With rows selected, Copy URL copies one URL per line in display order; folder and
  split rows are skipped (their panes are not rows).
- **In a Peek (KB-013 "global, Peek").** With a Peek open, the copy takes the Peek's page, not the tab behind it.
- **Markdown and Quote.** `[title](url)` (KB-014) and `> [title](url)` (KB-015); the toast wording is [I] - no [S]
  string is documented - and the quote layout is [I] too (KB-015 gives the key only).
- **Paste URL as New Tab (KB-016).** The clipboard's http(s) URL opens as a new tab and becomes current; anything
  else (text, another scheme, an empty clipboard) does nothing, so Cmd-Opt-V never opens a page the user did not
  copy. SINGLE-SOURCE in the spec.
- **Reserved keys.** Cmd-Shift-C, Cmd-Shift-Opt-C, Ctrl-Shift-Cmd-C and Cmd-Opt-V join `ReservedKeys.arkt`: the
  Chromium page takes key equivalents first and must not swallow them.
- **BH-190.** Already held by the toast infrastructure (the view follows the Space theme, `showsSplit` moves it to
  the pane); the copy toasts ride it.
- **Deferred to #404, with reasons:** BH-193 (needs an engine selection API to build a `#:~:text=` link), BH-196
  (the copy education toast, its own feature) and the RT-28 runtime check of the wording and duration.

Tests: `TrackerStrippingTests` (ShellUITests) pins the rule list: no-tracker and no-query URLs unchanged, every
`utm_*` and every listed name dropped, case-insensitive, lookalike names kept, a fully tracked query dropped, path
and fragment kept, a valueless tracker dropped, kept parameters keep their percent-encoding byte for byte
(`%2B` stays `%2B`), an encoded tracker name dropped. `LinkFormatTests` pins the Markdown escaping (brackets in the
title, parentheses in the URL). `CopyLinkTests` (GUI, 8) drives the actions: the clean copy and its
toast, the current-URL toast, the multi-selection copy, the Peek's page, Markdown, Quote, Paste URL as New Tab and
the ignored non-URL clipboard. `ReservedKeysTests` covers the four keys; `MainMenuKeyEquivalentTests` the Edit menu
items and keys.
## Little Arkt quick lookup: the bar, Cmd-Opt-N and the system-wide hotkey (#354, BH-130, BH-131, KB-044, KB-045) (2026-10-26)

The lookup path of `docs/design/little-arkt.md` ("Quick lookup", `la-lookup-*`): File > New Little Arkt Window on
Cmd-Opt-N opens the command bar with the "Little Arkt" tag, Return opens the result in a new Little Arkt window, and
the same bar is reachable system-wide from the Option-Command-N hotkey, off until the user turns it on in
Settings > Links.

- **The bar.** `LittleArktLookupController` (ShellUI) is a screen-anchored floating panel, not a parent-window bar: the
  hotkey must work with no browser window and over another app's full-screen Space, and the shell's bar is tied to its
  parent window's Space. It reuses `CommandBarGeometry` (766 pt, 34 % of the screen, 60 pt input, 50 pt rows),
  `CommandBarResults`, `CommandBarSelection` and the result row views; no `CommandBar/*` file changes, so the command
  bar work in #322 keeps its hunks. The "Little Arkt" tag is the design's `accent` / `onAccent` pill before the field;
  the field keeps "Search or Enter URL..." and is labelled "Little Arkt: Search or Enter URL". Esc closes with
  nothing opened; a "Switch to Tab" result fronts the main window's tab; the panel has no open or close animation
  (`animationBehavior = .none`, one alpha step, `.statusBar` level with `.canJoinAllSpaces` /
  `.fullScreenAuxiliary`). It closes when the app loses activation.
- **The result window.** `ShellWindowSet.openLittleArkt(url:)` builds the window through the same placement and wiring
  as the engine's own Little Arkt windows (cascaded 28 pt from the frontmost, remembered size, top-right of the main
  screen), creates its engine window and adopts it, then opens the page. The engine-request path is unchanged: the
  request's frame is computed and handed to the shared `makeLittleArkt(isPopup:frame:)`.
- **The hotkey.** `LittleArktHotKeyMonitor` (ShellUI) registers `RegisterEventHotKey` (kVK_ANSI_N with Command and
  Option) on the app event target, so no accessibility permission is needed and the press arrives while another app is
  frontmost. Off by default (decision 2026-10-25); `AppSettings.opensLittleArktWithHotKey` (`globalLittleBrowserHotkeyEnabled`,
  Arc's key) applies from the app launch and on every change. `eventHotKeyExistsErr` becomes `.taken`, which the app
  reports into `AppSettings` and Settings > Links shows as "⌥⌘N is used by another app." under the switch; the setting
  stays on, the in-app menu item keeps working, and turning the switch off and on registers again.
- **Settings.** One row, "Open Little Arkt when I press ⌥⌘N", in the existing General > Links section. The row and its
  live update live in `SettingsPanes+LittleArktLookup.swift`; the Links section gains one `littleArktLookupRow()` line,
  so a parallel Peek edit to the same section merges around it. `SettingsRowView.setCaption` replaces a caption in
  place (the conflict line).

Deviations: the bar is a separate screen-anchored controller instead of a mode of `CommandBarController` (the shell bar
positions over its parent and follows its Space; the lookup has no parent and must reach another app's Space). The
Settings row sits in General > Links, the pane copy the settings design uses for the Peek switches, not a new top-level
Links pane (Arkt has none; `docs/design/settings.md` section 9). Placing the bar over another app's full-screen Space and
a real Carbon press are runtime checks (the tests inject the registrar and cannot switch Spaces): follow-up issue
#416.

Tests (written first, failing before the change): Swift Testing +12 (`LittleArktLookupTests`: copy, panel geometry on
a wide and a narrow screen, off-by-default and Arc's key, runtime-only conflict state, the monitor's off/active/taken/
failed states, one registration per change, retry after off and on, the press, one state report). ShellKitGUITests +11
(`LittleArktLookupBarTests`: the File menu item on Cmd-Opt-N after New Window, the tag/placeholder/field label and the
34 % frame, the tag before the input, Return opening the URL and closing the bar, Esc through the field's delegate,
a Switch to Tab result, the result's Little Arkt window with its page, two windows cascading, the Links switch off by
default, the conflict line, the switch writing the setting). ShellKit unit 1158 Swift Testing tests passed (baseline
1146 + 12). ShellKitGUITests 1025 run (baseline 1012 + 13: 11 `LittleArktLookupBarTests` and the 2 optional
`LittleArktLookupScreenshotTests`, which skip unless `ARKT_LOOKUP_SHOTS_DIR` is set), 16 skipped, 0 failures, 176 s.
Debug app build succeeds. ArktCore untouched, not run. XCUITests not run: the new identifiers have no existing flow,
and the suite drives the real pointer and keyboard while two other issues run GUI suites on this machine.

## Archive actions: bottom bar menu, Clear unselected, media exemption, Cmd-Shift-K (#110) (2026-10-26)

Audited on `main` before writing code. Already shipped: BH-072 (multi-selection Cmd-W), BH-074 / KB-010 / KB-011
(Reopen Closed Tab and Cmd-Z, #346/#378), BH-075 and BH-077 (Clear Today Tabs and Archive Below, #105/#361), each with
its GUI tests. This change adds only what was missing.

- **Bottom bar menu (BH-033).** The archive button carries a native context menu with "Clear Today Tabs" (Shift-Cmd-K
  shown now that the menu bar owns the key) and "Clear unselected Today tabs", disabled until a selection of Today
  rows exists. The spec gives the strings but not the control, and the archive button is the bottom bar's only item
  without an action, so the placement is [I]. "Organize Today Tabs" is Arc Max; #124 decided no Arc extras for v1.
- **Clear Today Tabs (KB-019, BH-075).** File > Clear Today Tabs on Shift-Cmd-K, next to the close actions. The key is
  reserved before the page (`ReservedKeys`) like Cmd-W, and the item is disabled while the current Space has no Today
  rows. The row menu and the empty-area menu already had the action; the empty-area item now prints the key that #361
  deferred to this issue.
- **Media exemption (BH-076).** Clear leaves a Today row whose page is audible in the engine snapshot (`isAudible`,
  which Chromium also reports for a muted page that plays). A folder or split holding a playing tab stays whole: its
  page is the one that must not close, and tearing the container apart would close it. A row without a loaded page
  cannot play, so it is never exempt. The auto-archive half of BH-076 stays on #92 (blocked on the engine).
- **Clear unselected Today tabs (BH-078).** Every top-level Today row of the current Space with nothing selected goes,
  as the same undo batch and "Archived N tabs" toast as Clear Today Tabs. A row counts as selected when it or a tab
  inside it is (a selected tab in a folder keeps the folder). The item needs at least one selected Today row and one
  unselected row.

Deviations: BH-033's strings lower-case "tabs" in "Clear Today tabs"; the bottom bar keeps #321's shipped title
"Clear Today Tabs" so the same action is not named two ways, and uses the spec's "Clear unselected Today tabs" for the
new item. `TodayClearPolicy` is a pure value rule so the two Clear scopes and the media exemption are testable without
a window.

Not here: BH-075's click on "Clear" above the Today section and its "with an animation" clause wait on a decision
(Arc's clear motion is unmeasured): #413. BH-076's auto-archive half stays on #92 (blocked on the engine). BH-033's
"Organize Today Tabs" is Arc Max, out of scope by #124. The bottom bar control is [I]: the spec gives the strings but
not the control, so the items sit on the archive button's context menu.

Tests (written first: the policy suite and the new GUI cases failed to compile/assert before the code): 7
`TodayClearPolicyTests` (the two scopes, a playing row, order, empty), 1 `ReservedKeysTests` case, 1
`MainMenuInventoryTests` case and the extended `SidebarContextMenuTests`; 6 new `TabActionsTests` GUI cases (bottom bar
menu and enabled rules, unselected rows, a selected tab inside a folder, a playing Today tab, a folder holding one, the
menu bar item). ShellKit unit 1154 Swift Testing tests (baseline 1146 after #408 and #411 + 8), all passed.
ShellKitGUITests 1019 run (baseline 1012 + 7), 14 skipped, 0 failures. Debug app build succeeds. ArktCore untouched. XCUITest not run: no
UI flow covers these menus.

## Space theme creator (#410) (2026-10-26)

Built to `design/theme-creator/README.md` (#405). Space header > Theme > Edit Theme... (after a separator, below the
#279 presets) opens a 300 pt popover beside the Space name, hosted in the window's root view: a colour pad with one or
two dots, texture swatches with an amount slider, and an opacity slider. Every change applies live; closing keeps it
and registers one undo step for the session.

- **Model.** `SidebarModel.SpaceTheme` stores `noiseFactor` and `opacity`; the sidebar document is format version 3
  (frozen `sidebar-v3.json`). Versions 1 and 2 decode themes through the older shape with the values they drew with
  (0.5 with a texture, 0 without; opacity 1). `BridgeMapping` maps both fields; `SpaceThemeInfo` gains `opacity`.
- **Automatic contrast** (`ThemeContrast`, pure). Applied when drawing to every Space theme through
  `SidebarController.drawnSpace(_:)`: pages, sidebar chrome, the window background and toasts. The window's appearance
  and Increase Contrast come from `ThemeContextObserver`. Stored colours never change.
- **Live re-tint.** Drags preview through `ThemeBackgroundView.previewTheme(_:at:)` and the sidebar flavor with no
  write and no animation, and store on release (no crossfade, the preview already matches). Discrete pointer changes
  crossfade on `firm` while the creator is open; a tone flip from them cross-fades the sidebar 0.2 s.
- **Haptics** (`ThemeHapticGate`, pure; `ThemeHaptics` with an injected performer): detents, preset hue crossings
  (hues from `SpaceThemeCatalog.families`: 45, 238, 37, 107, 338, 250), the tone-limit soft stop and texture steps,
  each with its re-arm rule, and one every 50 ms globally (dropped).

Deviations: before the README's step 3, when either text tone already passes with no mix for every colour (the
appearance's own tone first), that tone is used unmixed; the literal rule mixes every dark preset 35 to 49 % toward
porcelain in light mode (noted in the design README). The popover is an overlay in the shell window, not a separate
panel; it closes like a transient popover (a click outside it other than the Space's options button, Escape, or the
window resigning key). A created theme's stored `isDark` follows its colours. Arc's `noiseFactor` is not imported yet (the synthetic
fixture pairs 0.0 with an active overlay; needs a runtime check). No display link: AppKit coalesces drag events and
Core Animation commits once per frame.

Tests (written first): ArktCore 428 passed (baseline 423 + 5: v1 and v2 migrations, v3 golden, v3 without a new key
fails, v2 ignores the v3 keys, defaults, round-trip). ShellKit unit 1196 passed (baseline 1146 + 50: `ThemeContrastTests`
(every preset unchanged in both appearances, pale in dark, deep in light, the blue and copper example, Increase
Contrast), `ThemePadTests`, `ThemeCreatorModelTests`, `ThemeHapticGateTests`, the popover surface pair in
`ShellTokensContrastTests`, the spring crossfade and preview in `ThemeCrossfadeTests`, three bridge round-trips in
`SpaceEditingContractTests`). ShellKitGUITests 1032 run (baseline 1013 + 19: `ThemeCreatorTests` 18 and the env-gated
`ThemeCreatorScreenshotTests`), 15 skipped, 0 failures, with frame-time gates skipped as not measurable at a load
average near 30. Debug app build succeeds. XCUITest not run: no existing flow or identifier changed. The pad field
and texture previews took about 250 ms and 530 ms to synthesize in Debug, so they are built off the main thread when
the window opens (`ThemeCreatorImages`).

## Space titles drawn while the strip moves (#415) (2026-10-26)

Maintainer report: after swiping between Spaces, the target Space showed its favicons and folder glyphs but no row
titles and no Space name.

- **Root cause.** The strip moves on its layer during a swipe or a Space switch (#24); its view frame stays where it
  last rested. A page the motion brings into view therefore lies outside the pager in AppKit's view geometry, so its
  text fields have an empty visible rect. AppKit draws a `draw(_:)` view (every `NSTextField`) only inside its visible
  rect, so the page came in with no text, while its favicons and glyphs (layer contents set directly) showed. The
  text appeared only once the strip's frame caught up at rest, and not at all where nothing redrew it afterwards.
  The page realization from #297 and #324 and the title cell sizing from #301 are not involved: the rows exist, are laid
  out and have their titles; they are just never drawn.
- **Fix.** `SpacePagerView` parks a page that a moving strip shows in the strip's visible slot: the page's view frame
  takes the place of the page the strip rests on, so AppKit sees it inside the pager and draws its text, and a layer
  translation on the page shows it at its own place in the strip. The strip frame and the resting page keep their
  geometry, so the outgoing page keeps its text too. `syncStripFrame()` (rest, hit test, pointer move, touch-down,
  backing change) and `layout()` put parked pages back. Cost: one page frame move per page a motion shows (the shown
  range only grows), never per frame.
- **Limit.** A geometry sync in the middle of a motion (a click, a pointer move over the strip, a finger touch-down)
  puts the pages back where AppKit's geometry is current; a page the motion shows after that is parked again from
  the new frame.
- **Hover while parked.** A parked page shares AppKit's geometry with the outgoing page, so a hover resync under a
  still pointer would light the incoming page's row there (and feed Folder Preview's hover). `SidebarRowView` reads a
  row as not hovered while the strip or its page carries a layer translation; the sync at rest moves the tracking
  areas and the resync then hovers the row under the pointer. Accessibility frames of a parked page are stale only
  mid-motion, like the strip's own (#24).
- **Rejected.** Moving the strip frame to the incoming page instead blanks the outgoing page the same way; drawing the
  page while it is prepared does not survive the hide; `prepareContent(in:)` on the strip has no effect.
- **Content card.** The empty content card in the report did not reproduce with the FakeEngine (the card shows the
  page through every swipe and key switch); tracked separately.

Tests (written first, failing before the change: the incoming page's header title and every row title had an empty
visible rect on every frame of a key switch and from the first frame of a swipe): `SpaceSwitchTextTests` (GUI, 3) -
a swipe to the next Space from its first frame, swipes back and forth (the reported case), and every presented frame
of key switches 0 to 1, 1 to 2 and 2 to 0. ShellKit unit 1146 Swift Testing tests passed. ShellKitGUITests 1015 run,
14 skipped, 0 failures. The #24 gates: `SpaceSwipeHitchTests` (10) pass, including the main-thread CPU gate
(non-flavor legs max 3.14 ms per pass, swipe frame 0 median 2.26 ms against 0.63 ms before: the incoming page's
text is now drawn on that frame); `SpacePagerTests.testFramePacingDuringSwipeAndKeyboardSwitch` skipped as
NOT-MEASURABLE (load average 23 on 10 cores). The Debug app's scripted smoke (`-ArktSmoke YES -ArktSmokeRepeat 3`)
passes functionally, and window captures through every swipe and key switch show the titles on both pages, where
they were missing before. Debug app build succeeds.

## Peek: Settings copy, the VoiceOver and Tab path, the XCUITest flows (#348, remaining rows) (2026-10-26)

Audit before the work: the survival row shipped in #385 (a Peek is kept hidden across tab and Space switches and comes
back with its source; #393 mutes its page while hidden), the Settings window in #390, and the two Peek switches with
it (Settings > General > Links, already wired to `PeekLinkSettings`' `peekOpensCrossSiteLinks` and
`peekOpensShiftClickedLinks`). What remained: the design's final copy, the source card hidden from VoiceOver, focus
back on the source page, the Tab loop, the keyboard-only focus ring and the XCUITest flows.

- **Settings copy.** `SettingsPanes+PeekLinks.swift` holds the two rows' final copy from docs/design/peek.md
  ("Settings > Links, final copy"): "Open a Peek window when clicking on links to other sites" with "Only affects
  Favorites and pinned tabs" as the note, and "Open a Peek window when clicking on links with Shift held". The rows
  stay in General > Links (there is no separate Links pane; settings.md section 9 moves Air Traffic Control into
  Spaces), and `docs/design/settings.md`'s row table now carries the same copy and marks both rows `exists` (#348).
- **VoiceOver.** The source leaves the accessibility tree while the Peek is open: the content card, or only the source
  pane of a split, or the whole split when the Peek covers the content area; the sidebar stays reachable. A live
  `isAccessibilitySuppressed` flag on `ContentCardView` and `SplitContainerView` answers the accessibility overrides
  (element, children, splitters, hidden): `setAccessibilityHidden` alone left the WebKit page in the tree (its remote
  AX subtree ignores the flag) and an explicit `setAccessibilityChildren([])` could not be cleared again afterwards,
  so neither was usable. Opening moves the VoiceOver focus to the Peek's page; closing moves it back and makes the
  source card reachable again at the start of the close, so the focus and the hidden state never contradict. The dialog
  group, its label, the controls' labels and help, the announcements and `AXCancel` were already held by #313.
- **Keyboard.** Tab and Shift-Tab walk the page, Close, Open as Tab, Add to Split View and back to the page; the
  window's own key loop is off for the duration and `recalculateKeyViewLoop()` runs on the close, so a relayout or the
  sidebar cannot take the focus out of the Peek. The controls take keyboard focus and draw the system focus ring,
  which AppKit draws only for keyboard focus; the ring follows the circle. Mustard stays a fill, never a stroke.
- **Survival.** Verified held, not reimplemented: `PeekWindowTests` still covers hide on a tab and a Space switch,
  restore with the open motion and the Reduce Motion fade, one hidden Peek per source, the source's close, Tab Handoff,
  Delete Space and the window close.
- **XCUITests.** `UITests/PeekTests.swift` (6) opens a Peek from a pinned tab's cross-site link and covers Cmd-W (with
  the source card and its page back in the accessibility tree), the Close control with the toast's Reopen, a scrim
  click, Esc, Open as Tab and Add to Split View. The fixture server's new `/x/<name>` page links to `localhost` on the
  same port, so the click is a link to another site. `AXID.Peek` stays in `AXID+Peek.swift` because an open branch
  holds `AXID.swift`; `project.yml` compiles that file into the UI test target instead of moving it.

Tests (on the rebased tree, after #417): ShellKit unit 1172 passed (no unit tests added; the copy lives in the
Settings window and the behavior in the window). ShellKitGUITests 1038 run, 14 skipped, 0 failures; the skipped ones
are the frame-time gates, which skip themselves under load, and an earlier run with them measuring had the four
frame-time classes fail under a load average of 7 to 17 and pass alone (54 tests, 0 failures): machine load, not this
change. `PeekWindowTests` 49 (baseline 41 + 8: source card hidden from accessibility, a wide pane hidden alone, the
whole split hidden under a narrow pane, focus to the Peek's page and back, focus back on a keyboard close, the Tab and
Shift-Tab loop with the wrap both ways, the system focus ring on the circle, the VoiceOver focus on open and on close)
and `SettingsWindowTests` 26 (the same switch test now asserts the final copy). ArktCore 423 passed. Debug app build and
the UI test target's `build-for-testing` succeed. The XCUITests ran locally, 6 of 6 in about 2.5 minutes:
`xcodebuild -project ArktShell.xcodeproj -scheme ArktShellUITests -derivedDataPath build -only-testing:ArktShellUITests/PeekTests test`.

## Favorites grid: adaptive columns (#337) (2026-10-26)

Built to the maintainer decision on #337, which replaces the RT-15 runtime check for BH-050 (copied into the plan's
Decisions). The grid takes 1 to 4 columns by sidebar width and fills its rows evenly.

- **Math** (`FavoritesLayout`, pure). Column capacity is how many 52 pt tiles (the measured default tile) fit with
  9 pt gaps, clamped to 1...4: 2 at the 150 pt minimum sidebar, 3 at the default 190 pt, 4 from 251 pt. The columns
  for N Favorites are the fewest rows the capacity allows, filled evenly: `rows = ceil(N / capacity)`,
  `columns = ceil(N / rows)`. So 4 in a wide sidebar make one row of 4; 4 at the default width make 2 + 2; 5 in a
  wide sidebar make 3 + 2; a short last row keeps the grid's columns. Tiles grow to fill the row, edges on whole
  points. One column only happens for a single Favorite (no supported width is that narrow).
- **Grid.** The flow layout is replaced by `FavoritesCollectionLayout`, a small `NSCollectionViewLayout` that
  places each item at the grid's frame for it (the half-point floor that kept three tiles from wrapping is gone).
  The sidebar asks the grid for its columns at the content width before it reads the height.
- **Column spring** (`FavoritesColumnMotion`). A resize that changes the column count moves every tile on the
  `firm` spring (no visible overshoot, about 0.3 s), one interruptible spring per tile slot (left, width and row as
  shares of the row), so the tiles keep following a sidebar that is still being dragged and a resize back mid-flight
  reverses from where each tile is, with its velocity. The grid height follows the rows the tiles span, and the Space
  page below follows it. Reduce Motion, the first width, an off-screen grid and Favorite additions or removals switch
  at once.
- **Keyboard** (#343). Arrows use the current columns. Down over the gap of a short last row takes that row's last
  tile; Down from the last row still leaves for the outline.
- **Drop band** (#104). Unchanged code: the band is the grid's frame, so it covers every row of the new layout.
  The unload limit (#376) does not read the layout.

Tests (written first; baselines are this run minus the new tests): ShellKit unit 1243 passed (baseline 1234 + 9 in `FavoritesLayoutTests`: capacity, columns
and frames for 1 to 12 Favorites at the narrow, default and wide widths (36 cases each), slots, fractional height,
keyboard neighbors). ShellKitGUITests 1070 run (baseline 1063 + 7: `FavoritesGridColumnsTests` 6, one Ctrl-Space
case in `TabKeyboardNavigationTests`), 17 skipped, 0 failures. `FavoriteTileCloseTests` moved its pointer in the
removed-Favorite hover test: with two Favorites left the grid now takes two wider columns. Debug app build succeeds.
XCUITest not run: no identifier or covered flow changed.

## Space swipe follow-ups (#295) (2026-10-26)

Follow-up to #24 (fixed in #282): the four review notes from #282 and the two #24 acceptance runs. This section is
appended at the end rather than inside the #24 section because the file is shared with other open results sections
(#322, and #415 before this one); #24's numbers above are unchanged.

### Changes

- **Pointer-move sync rate limit.** `SpacePagerView.mouseMoved(with:)` used to call `syncStripFrame()` on the first
  pointer move after every presented frame of a settle: a `setFrameOrigin`, a tracking-area rebuild and the
  window-server pointer query behind the hover resync, the per-frame path #24 removed. The first move of a settle or
  swipe still syncs; after that at most one move per `pointerSyncFrameInterval` (3) presented motion frames syncs,
  about 25 ms at 120 Hz. A hit test is never rate-limited (a click or gesture start must find the view drawn under
  the point), and a backing change and the settle-at-rest sync are unchanged. At rest the settle's sync already put
  the exact frame in place, so a pointer move there does no work.
- **Pixel alignment after a mid-motion sync.** `syncStripFrame()` rounds the strip frame origin to whole backing
  pixels while tracking or settling. Before, a sync mid-motion left a fractional origin and every later translation
  was rounded relative to it, so the strip stayed off the pixel grid for the rest of the motion (#282 review). At
  rest the exact offset is kept.
- **Parked pages after a mid-motion sync.** On the branch rebased onto #415, `syncStripFrame()` unparks the pages
  #415 parks in the strip's visible slot. A page stays visible after the sync, so it is not parked again when the
  motion goes on, and its text stops drawing for the rest of the motion. `unparkPages(rememberForRepark:)` now
  remembers the pages a sync unpacked during a motion and the next `apply` parks them again; the sync itself stays
  exact, so the hit test or hover that asked for it still sees the geometry on screen. A layout's unpark is the
  sidebar-resize path, which sets every page frame to the new width after it, so it does not remember. This is a
  stacking interaction, not one of the four #282 notes.
- **Probe deinit.** `MainThreadBusyProbe` has an `isolated deinit` that stops a still-running probe, so its run loop
  observer is invalidated when the probe is freed while running.
- **CPU gate through `PacingEnvironment`.** `PacingEnvironment.skipIfScreenBelow120Hz(fps:)` is the screen-only gate
  for tests that measure thread CPU time. `SpaceSwipeHitchTests.testSpaceSwitchPassesStayUnderOneFrameOfMainThreadCPU`
  uses it instead of the raw `XCTSkip` and no longer skips on load; the wall-clock pacing tests keep the screen-and-
  load gate.

### Tests

Written first; against the old code they did not compile (they use the new test hooks and the new helper), which was
the first red. With the implementation in place they pass:

- `SpaceSwipeHitchTests.testAPointerMovingEveryFrameMidSettleSyncsAtMostOncePerFewFrames` (GUI): the first pointer
  move of a settle syncs; moves on the next two presented frames do not; the third syncs; at rest a move does not
  sync and the frame is the exact page offset.
- `SpaceSwipeHitchTests.testASyncMidMotionRoundsTheStripFrameToBackingPixels` (GUI): a tracked offset of -100.3 pt
  (fractional at 2x) syncs to a frame origin on a whole backing pixel, and the next translation stays on whole
  pixels.
- `MainThreadBusyProbeTests.freeingARunningProbeRemovesItsObserver` (unit): `CFRunLoopContainsObserver` is false
  after a running probe is released.
- `SpaceSwipeHitchTests.testScreenOnlyPacingGateIgnoresLoad` (GUI): 60 Hz is NOT-MEASURABLE, 120 Hz is measurable,
  and the helper has no load term.
- `SpaceSwitchTextTests.testAPointerSyncMidMotionKeepsTheShownPagesTextDrawn` (GUI, on the #415 branch): the first
  frame of a settle draws the incoming page, one `mouseMoved` syncs, and the next frame still draws the header and
  every row title. It fails on #415's head (`Work header title is drawn`) and passes with the re-park. The existing
  `SpacePagerTests.testPageWidthFollowsASidebarResizeDuringASwipe` caught the first version, which also re-parked
  after a layout's unpark and left the page at the old slot; remembering only a sync's unpark fixes it.
- `testAHitTestMidSettleFindsTheViewShownUnderThePoint` and `testAPointerMoveMidSettleSyncsTheStripFrame` now assert
  a frame within a backing pixel (and pixel alignment) instead of exact equality with the fractional offset.
- The row check #415 wrote required every realized row title to be drawn. On the macOS 26 CI runner the window lays
  out shorter, so Work's last row (`Preview`, row 10) is realized as a sliver at the bottom of the scroll view: only
  the top few points of the row are inside the clip and the vertically centered title is wholly below it, so AppKit
  draws no title. That is right, but the check read it as a title-drawing regression. PR #423's first GUI run failed
  203 assertions in `SpaceSwitchTextTests` (4 of its 5 tests), all `Work row 10 title is drawn`; #422's rerun failed
  the same check 201 times. Reproduced locally by shrinking the window content to 670-700 pt, where `Preview` is the
  sliver. #422 fixed the helper at `8862847` (skip a title outside the scroll view's own clip); #295 rebased onto it
  and dropped its identical local fix. A page the pager shifted out of its geometry still fails the check for every
  row, which is what it is for.

### Verification

- `cd app/ArktShell/ShellKit && swift test --filter ShellKitGUITests` on the branch rebased onto #415 and then
  fixed: 1029 tests executed, 14 skipped, 0 failures (179 s). Skips: 4 NOT-MEASURABLE
  (`ParticleFieldTests.testFrameBudgetAt2x`, `PeekMotionOnScreenTests.testOpenAndCloseStayInsideTheFrameTimeGate`,
  `SidebarHideTests.testRevealPacing`, `SpacePagerTests.testFramePacingDuringSwipeAndKeyboardSwitch`; load
  17.08-18.96 on 12 cores in the passing run), 7 `FakeEngineContractTests` cases the harness has no driver for, and
  3 `AlertScreenshotTests` that need `ARKT_ALERT_SHOTS_DIR`. The CPU gate did not skip: the final full run passed at
  load 17.94 with worst gated pass 2.83 ms (the two light/dark flavor legs, 24.92 and 27.96 ms, are reported, not
  gated, #275), and a focused `SpaceSwipeHitchTests` run at load 23.17 passed with worst gated pass 3.66 ms. A full
  run on the first rebased tree failed twice: the existing `testPageWidthFollowsASidebarResizeDuringASwipe` caught
  the first `rememberForRepark` version re-parking after a layout's unpark (remember only a sync's unpark now), and
  a key-previous pass took 10.34 ms of thread CPU at load 41.5. The fixed full run passed. An earlier pre-rebase run
  at load 154 failed the same key-previous gate at 12.85 ms; it did not reproduce in focused runs. Both failures are
  recorded rather than hidden.
- `cd app/ArktShell/ShellKit && nice -n 10 swift test --skip ShellKitGUITests`: Swift Testing 1165 tests, 0 failures
  (main 1164 + the new probe test); XCTest 0.
- `cd app/ArktCore && nice -n 10 swift test`: 423 tests, 0 failures.
- `cd app/ArktShell && xcodebuild -project ArktShell.xcodeproj -scheme ArktShell -configuration Debug
  -derivedDataPath build -jobs 6 CODE_SIGNING_ALLOWED=NO build`: `** BUILD SUCCEEDED **`. Without
  `CODE_SIGNING_ALLOWED=NO` the build compiles and links, then fails in `CodeSign` with
  `resource fork, Finder information, or similar detritus not allowed`. A manual
  `codesign --force --sign - --entitlements ... --generate-entitlement-der` of the product succeeds. The worktree is
  on an iCloud-synced Desktop and FileProvider re-adds `com.apple.FinderInfo` while codesign walks the bundle; no
  source or project change was needed.
- Profile build for the acceptance runs: `xcodebuild ... -configuration Profile -jobs 4 CODE_SIGNING_ALLOWED=NO`
  prints `** BUILD SUCCEEDED **`; then `ditto` to the local temp directory, `xattr -cr`, ad-hoc
  `codesign --force --deep --sign -`, and run that copy.

### Acceptance: WindowServer trace (#24 criterion 1)

- Machine: MacBook Pro (M4 Pro, 12 cores), built-in display reporting 240 Hz, macOS 27.0.1. No Chromium build was
  running (`pgrep -fl 'chromium|ninja'` empty). Load was not idle: load1 39.48 at trace start, 65.69 when the app
  exited.
- Command: `xcrun xctrace record --template 'Animation Hitches' --all-processes --time-limit 14s --window 12s
  --no-prompt --output c1-all.trace`, recording from 14:51:14.733 to 14:51:29.759 (15.03 s). The app
  (`ArktShell -ArktSmoke YES -ArktSmokeRepeat 3`, pid 97800) ran from 14:51:14.251 to 14:51:24, so the trace covers
  the whole smoke. `xctrace` 16.0 makes `--attach` and `--all-processes` mutually exclusive, so the trace was started
  machine-wide before the app instead of attached; the trace's target is `<all-processes/>`.
- Export: `xcrun xctrace export --input c1-all.trace --xpath
  '/trace-toc/run[@number="1"]/data/table[@schema="hitches"]'`. Result: 0 rows. The other hitch tables
  (`hitches-frame-lifetimes`, `hitches-renders`, `hitches-framewait`, `hitches-gpu`, `hitches-updates`) also export
  0 rows. Both ArktShell (pid 97800) and WindowServer (pid 607) are in the trace's process list.
- Concurrent app-side pacer in the same smoke: 12 interactions, 755 frames, 4 late display-link intervals, all at
  frame 9 of a swipe (10.14 ms on the first swipe-back, 16.66 ms on swipe-next/swipe-back/swipe-back); the smoke
  reported `pacingVerdict = NOT-MEASURABLE (load 60.18 on 12 cores)`. So the trace shows no WindowServer-side hitch
  row, but it was recorded under load 39-66 and the app's own pacer still saw four late intervals at frame 9. It is
  not a quiet-machine confirmation; a trace on an idle machine is still needed if the maintainer wants one.
- The trace predates the rebase onto #415, which draws the incoming pages' text during the motion on the main
  thread. #295's changes only remove work from the pointer-move path, so the WindowServer-side result still applies
  to them, but a trace of the final merged tree is a separate maintainer step.
- A second trace on the final tree: `/tmp/295-final-c1c.trace`, recorded at 16:13 with the same
  `xctrace record --template 'Animation Hitches' --all-processes --time-limit 14s --window 12s --no-prompt`
  command against the signed Profile copy of the final build, while `-ArktSmoke YES -ArktSmokeRepeat 6` ran
  (ArktShell pid 82231; the smoke reported `functional = PASS`). Load was 43.36 at trace start and 21.43 when the
  file was saved. The same export xpath on all six hitch tables (`hitches`, `-frame-lifetimes`, `-renders`,
  `-framewait`, `-gpu`, `-updates`) gives 0 rows. The app pacer in that run saw 3 late display-link intervals in 24
  interactions: swipe-next frame 4 at 13.19 ms, swipe-next frame 65 at 16.66 ms, key-next frame 48 at 16.66 ms; the
  other 21 interactions had none. Its verdict is still `NOT-MEASURABLE (load 43.36 on 12 cores)`, so this is a
  final-tree trace but not a quiet-machine one either.

### Acceptance: idle smoke (#24 criterion 4)

Three `-ArktSmokeRepeat 25` runs of the Profile copy, sequentially, hands off the pointer and keyboard, each after
waiting for load1 below 11. Each run was launched as the app binary with an `osascript` frontmost call one second in:
a bare direct launch leaves the app inactive and the smoke's own KB-003 check fails (`bar key true, hidden false`,
exit 2); `open -W` activates it but does not propagate the app's exit status. With the activation step the functional
checks pass and the binary's exit code is captured.

Two sets were run. The first set hit a bug in the harness's retry condition (shell arithmetic outside `(( ))`), so a
NOT-MEASURABLE and a functional-FAIL attempt were not retried; it is recorded anyway. Loads are the app's own
`load1` sample, and "late" is the number of display-link intervals over 8.6 ms in 100 interactions.

| set | run | load1 | functional | pacing | late intervals |
| --- | --- | --- | --- | --- | --- |
| 1 | 1 | 11.11 | PASS | FAIL | 6 (swipe-back 62 at 17.65 ms; swipe-next 4 at 13.77, 5 at 11.22; three more interactions at frame 9, 16.66 ms each) |
| 1 | 2 | 14.34 | PASS | NOT-MEASURABLE | 6 |
| 1 | 3 | 10.77 | FAIL (KB-003) | FAIL | 0 late; the command bar's warm p95 was 31.05 ms against a 12.33 ms bound |
| 2 | 1 | 6.35 | PASS | FAIL | 37 (key-previous 1-20; swipe-next 39-45 up to 59.11 ms; swipe-back 42-55) |
| 2 | 2 | 4.86 | PASS | FAIL | 1 (key-next 59 at 16.66 ms) |
| 2 | 3 | 6.29 | PASS | FAIL | 28 (one 16.66 ms interval at frame 9 of almost every swipe, plus swipe-back 7 at 12.50 and 62 at 16.91) |

No set passed 3 of 3, so criterion 4 is not met. Set 2 is the closer one: run 2 missed by a single interval, and
run 3's dominant hitch is one 16.66 ms interval at frame 9 of a swipe, the same frame the pre-#415 trace saw late
under load. The machine was not idle even at load 4.9: WindowServer ran at 23-70% CPU, `searchpartyd` at up to 86%,
`bird` at up to 62%, and `coreaudiod` and browser helpers stayed busy. A 3 of 3 run on a quiet machine is still
needed; it is a maintainer step, not something this tree can force from a shared machine.
## Command bar: action search, site search, Paste and Go, suggestion removal (#112)

Plan: parity spec section 2.7 (BH-104 to BH-114); Track C open question 5 (default search engine stays the
Google placeholder). Pull request: see #112.

### Per rule

- BH-104 (partially, rest deferred): results now collect open tabs from every Space of the window's profile,
  the current Space first, and matching Spaces appear as "Switch to Space" results. Deferred: archived tabs
  (no shell-facing archive provider; `Archive` lives in ArktCore), history (no history store yet) and
  extensions (no extension list provider) as result sources, and folders as results (tied to the BH-105
  deferral below). Arc actions are covered by BH-106's action search.
- BH-105 DEFERRED: showing only the switched-to tab under its closed folder needs the sidebar outline's
  peek-row rendering, which BH-092 also waits on; it is sidebar outline work, not command bar work. The
  command bar side (matching tabs inside closed folders, across Spaces) is done: `openTabs` walks folders.
- BH-106 / KB-081: Tab on the empty bar just opened with Cmd-T enters action search (chip "Actions",
  placeholder "Search actions..."); the window's verbs are New Space, Next Space, Previous Space, Toggle
  Toolbar. Tab elsewhere is left alone; Backspace on the empty scoped field leaves the scope [I] (Arc
  unverified).
- BH-107 / KB-082: a typed alias plus Tab scopes the query to the engine (chip with the engine name); Enter
  opens the engine's search URL. Tab is the only trigger, per the spec (`migratedToTabOnlySiteSearchTrigger`).
  Seeded engines (`seededPopularSiteSearches`): YouTube `yt`, Wikipedia `wiki`, GitHub `gh`,
  Stack Overflow `so`, behind `SiteSearchEngines.seeded`; the window can substitute a real keyword store later.
- BH-108 / GS-035: a URL on the clipboard at bar open makes "Paste and Go" the top suggestion of the empty
  Cmd-T bar (Cmd-L never offers it); Enter opens it. The bottom bar's "+" button turns into "Paste and Go"
  (symbol, tooltip, accessibility label) while hovered with Cmd held and a URL on the clipboard, and clicking
  in that state opens the URL; a `flagsChanged` monitor lives only for the hover. The pasteboard read is
  `CommandBarController.pasteboardURL(_:)`: URLs only; a schemeless host is not Paste and Go.
- BH-109 / KB-083: the hovered removable row shows an X, and Cmd-Opt-Delete removes the selected row;
  removal is session-scoped (the row stays hidden for the controller's lifetime) and `onRemoveSuggestion` is
  the hook a history store will persist through. The typed-URL row, Paste and Go, actions and Spaces are not
  removable. After a removal the next suggestion takes the row's place.
- BH-110: covered by `CommandBarTests.testSidebarClickWorksWhileTheBarIsOpen`: with the bar open and key, a
  click on a sidebar row hit-tests to the row (the centered panel is not in its way), activates it and
  resigns the bar.
- BH-111: `SidebarController.onCurrentSpaceChanged` fires when a Space commits; the window refreshes the open
  bar's suggestions on it (current Space first, so the order flips on a switch).
- BH-112: already done before #112; `CommandBarTests.testGeometryAndDarkSurface` pins the centered frame
  (midX == parent midX, top at 34% of the window height).
- BH-113: the notice "We talk to your search engine to help us suggest results." rides with the rows that
  send the query to the engine (it adds `CommandBarGeometry.noticeHeight`, top edge pinned); the X dismisses
  it for good under Arc's key `commandBarSearchSuggestionsPrivacyHasBeenExplicitlyDismissed`, and
  `searchSuggestEnabled` off drops the search rows and the notice. Both live in `CommandBarSettings`,
  defaults-backed in the app, ephemeral in tests.
- BH-114 / KB-038 DEFERRED: NEEDS-RUNTIME-CHECK (RT-03). Whether holding Cmd / Ctrl alone opens anything in
  Arc, and with which defaults and timing, is unverified; it needs a maintainer runtime check and a product
  decision before implementation.
- Search engine choice and the suggestions setting wired to the Settings window: DEFERRED, as the issue
  prefers: the Settings window (#307) waits on the #305 design review. `CommandBarSettings` persists both
  under Arc's keys, so the wiring is a read of the same defaults once #307 exists.

### Tests

TDD: failing tests first (compile errors counted), then implementation.

- `app/ArktCore`: `swift test` — 368 passed (103 + 102 + 65 + 98), unchanged by this branch.
- `app/ArktShell/ShellKit`: `swift test --skip ShellKitGUITests` — 610 passed (ShellUITests 266, 47 suites;
  +28 vs main: SiteSearchEnginesTests 4, CommandBarActionsTests 3, CommandBarSettingsTests 4,
  CommandBarResultsScopeTests 15, CommandBarGeometryTests +1, CommandBarOpenTabsTests +1).
- `swift test --filter ShellKitGUITests` — 515 cases, 514 passed; the one failure is
  `SpacePagerTests.testFramePacingDuringSwipeAndKeyboardSwitch` under heavy machine load (load1 6.3-9.4 on 10
  cores, just under the gate's NOT-MEASURABLE cutoff; the hitch moves between labels across runs).
  A/B: origin/main versions of the touched files pass 3/3 standalone, this branch passes 3/3 standalone and
  4/4 including an earlier run; the swipe/settle path is unchanged by this branch (the BH-111 hook early
  returns while the bar is closed). New GUI tests: CommandBarTests +14, SidebarViewTests +5.
- App build (App target touched): `xcodegen generate` + Debug `xcodebuild build` — BUILD SUCCEEDED.
- XCUITest (`ArktShellUITests/CommandBarKeyTests` + `FirstRunAndOpenTests`): 13 tests, 0 failures,
  `** TEST SUCCEEDED **` (result bundle `build/ui-112b.xcresult`). A first run under load had two harness
  timeouts (window and results-table snapshot at load1 14-19); both passed in the rerun and are the
  harness's known load sensitivity.

### Deviations and leftovers

- The search engine for the search row stays the Google placeholder (open question 5); its display name is
  `CommandBarSettings.searchEngineName`.
- Suggestion removal is session-scoped; persisting removals waits on a history store (`onRemoveSuggestion`
  is the seam).
- The seeded site-search list is a placeholder set of four popular engines; a Chromium keyword store replaces
  it behind `siteSearchProvider`.
- `CommandBarGeometry.noticeHeight` (32) is TODO(measure), like the other unmeasured chrome constants
  (open question 2).

## Command bar, hybrid design, part 1: restyle and layout (#371, supersedes draft #322)

Part 1 of two pull requests for #371 (`Refs #371`). It carries #322's eight commits (authorship kept) onto current
`main`, then restyles the bar to `design/command-bar/`. Part 2 (filters, Tab rule, Esc, empty-state groups, motion,
Cmd-Shift-V) stacks on this branch.

### What changed

- `CommandBarGeometry` is the README's table: 680 wide, 16 corners, 58 field, 40 rows, 9 selected radius, 6 list
  padding, 34 hint strip, top edge at 22 % of the window (176 of 800) so results grow downward, at most five rows
  without scrolling (seven in the empty state, group headers 26 each, used by part 2). Little Arkt keeps the old
  look: its metrics, tokens and row views moved to `LittleArktGeometry`, `ShellTokens.lookup*` and
  `LittleArktLookupRows`.
- Tokens: `ShellTokens.commandBar*` are light and dark pairs (glass, opaque surface, text, secondary, tertiary,
  divider, edges, selected row, key cap, scrim, pill well, pill on, pill on text, tick). `ShellTokensContrastTests`
  gained six tests: text on the opaque surface and on every fill a row puts under it (selected row, key cap, pill
  well) at 4.5:1 in both appearances, the selected pill and its count, graphite on mustard above 7:1, and mustard
  only as a fill.
- View: glass surface (`NSVisualEffectView`, opaque under Reduce Transparency), magnifier, 22 pt field, filter pills
  with per-filter counts (hidden for an empty query), Esc key cap (closes the bar), hint strip, scope chip and notice
  kept. The panel no longer forces dark: the bar, its cells and the scrim take the window behind it, light or dark.
- Scrim: a click-through child window of the parent, black 28 % in dark and graphite 10 % in light, ordered in
  once at alpha 0 like the panel, so a show orders no window.
- Rows by the README's anatomy: 20 pt slot with a 16 pt symbol, title with the query match in semibold, secondary
  URL, right-aligned trailing caption and key caps (Return on the selected row, action shortcuts). The selected row's
  fill and its 3 pt mustard tick are one view behind the rows (`CommandBarSelectionIndicator`), instant here.
- Accessibility: dialog group "Command bar"; rows read "<title>, <host>, <kind>, <k> of <n>"; pills are a tab group
  announcing "<name>, <count> results, selected"; new `AXID`s `commandBar.filters`, `commandBar.filter.<name>`,
  `commandBar.hints`, `commandBar.escape`. The UI test harness matches a row by title prefix.
- Site-search rows read "Search <site> for <query>"; placeholder "Search or enter address".

### Deviations from the design

- The design's `--ink-3` (.36 / .44) and the selected pill's count at 55 % fail the README's own 4.5:1 rule on the
  surfaces; the tokens are raised (tertiary .62 dark, .68 light; count 75 %), found by the new contrast tests.
- Favicons are not in the bar yet (the symbol slot carries a generic symbol); history rows have no source (no
  history store), so the History pill counts 0. Recent tabs with relative times and the preview column are #372 and
  part 2.

### Tests

TDD: the failing tests came first (compile errors counted: the new geometry, row content, filter count and token
tests referenced values that did not exist), then the implementation.

- `app/ArktCore`: `swift test` - 556 passed (145 + 117 + 70 + 8 + 216), untouched by this branch.
- `app/ArktShell/ShellKit`: `swift test --skip ShellKitGUITests` - 1643 passed in nine runs (origin/main at the same
  point: 1587; +56: 27 are #322's carried tests, 29 are new here: `CommandBarRowContentTests` 13, `CommandBarFilterTests` 5,
  `CommandBarGeometryTests` +4, `ShellTokensContrastTests` +6, `CommandBarResultsScopeTests` +1).
- `swift test --filter ShellKitGUITests` - 1398 cases, 30 skipped, 4 failures in 3 tests, none in the command bar:
  `SpaceSwipeHitchTests.testSpaceSwitchPassesStayUnderOneFrameOfMainThreadCPU` (22.9 s; a frame-pacing gate under
  load), `SplitDragTests.testDropFavoriteOnPlainTabMovesItIntoSplitAndClickVsDrag` (an event-queue test; passes
  14 of 14 standalone), `OnboardingTests.testFooterFadesOutAsTheFoldBegins` (0.9999998 against 1.0). A baseline run
  of origin/main (1352 cases, 28 skipped) fails the first two as well plus `SpacePagerTests`'
  `testFramePacingDuringSwipeAndKeyboardSwitch`; the onboarding one is a float comparison and is not near this code.
- New GUI tests: `CommandBarHybridTests` 27. Existing command bar GUI tests: `CommandBarTests` 67,
  `CommandBarArchivedTests` 2, `AXProxyRowsTests`, `AccessibilityIdentifierTests`, `LittleArkt*` and
  `JavaScriptDialog*` all pass after the changes below.
- `CommandBarHybridTests` 20 times in a row on the final commit under load (load1 9.2 to 22.4): 20 of 20 passed, 27
  tests each. The existing latency gate `CommandBarTests.testAppearsUnder16ms` passes.
- App build (App target touched): `xcodegen generate` + Debug `xcodebuild build` - BUILD SUCCEEDED; UI tests
  `xcodebuild build-for-testing` (scheme `ArktShellUITests`) - TEST BUILD SUCCEEDED. UI tests were not run (the
  harness drives the real app; this run was told not to launch it). `Shell.selectCommandBarRow` now matches a row by
  its title, since a row's label is the whole sentence.

### Existing tests changed

- `CommandBarTests.testGeometryAndDarkSurface` is now `testGeometryAndFollowsTheWindowAppearance` (680 wide, top at
  22 %, appearance follows the window).
- `testShowWithUnchangedResultsKeepsTheCells`: the marker moved to the cell's tooltip, because the selected row's
  title is redrawn when it loses selection.
- `CommandBarArchivedTests`: the caption reads "Restore from Archive" without the arrow.
- `AXProxyRowsTests` and `AccessibilityIdentifierTests`: row labels are "<title>, <host>, <kind>, <k> of <n>".

### Deferred to part 2

Filter state and Cmd-1 to Cmd-4, Tab and Shift-Tab (the smart rule), Esc clearing first, the empty state's groups and
Recent tabs with times, the selection slide, the fades and Cmd-Shift-V. The preview column and Cmd-Return stay in
#372. History rows need a history store; the pill is there and counts 0.

## Command bar, hybrid design, part 2: behaviour (#371, closes it; supersedes draft #322)

Part 2 of two (part 1, the restyle and layout, is #527). It stacks on part 1's branch.

### What changed

- Filters: `CommandBarFilter` state on the controller (All on every open), Cmd-1 to Cmd-4 pick a pill, Tab and
  Shift-Tab cycle. The query stays; the pills count the unfiltered rows; a filter that matches nothing shows one
  non-actionable row, "No <filter> match <query>". Archived results belong to All and Tabs. VoiceOver hears "Tabs, 3
  results" on a change. A typed query now also lists up to three matching actions, so the Actions pill counts them.
- The smart Tab rule (`CommandBarTabAction`, the maintainer's decision on #371, which resolves the README's open
  question 1): Tab scopes the search when something on screen shows a Tab key cap, and cycles the filters otherwise.
  A Tab key cap shows on a site-search row (a typed alias or the start of a site name, "Search GitHub for git") and in
  the hint strip of a bar just opened for a new tab with an empty field (action search, #322, KB-081). The hint strip
  mirrors it: its Tab item is whatever Tab will do. A whole alias typed puts its row first, so Tab scopes at once
  (#322's behaviour) and Return, with nothing yet to search for, scopes too. Inside a scope Tab is consumed.
- Esc clears the query first and closes the bar when it is already empty (a Cmd-L prefill clears too).
- Cmd-Shift-V is Paste and Go from any state of a new-tab bar; with nothing on the clipboard it beeps and the bar stays.
- Empty state: Clipboard (Paste and Go, only for a URL), Recent tabs (up to four, "12 min", "1 h", "Yesterday") and two
  Actions, each under a 26 pt header on the group's first row. Recent tabs are per Space, the current Space first like
  the suggestions (BH-111), the tabs shown in this window by most recent view, then the rest in sidebar order. The
  plain `make(query:openTabs:)` convenience (Little Arkt's lookup) keeps listing up to six open tabs.
- Hint strip: Move, Open (empty state), "Cmd 1-4 Filter", the Tab item, and on the right the empty state's line or
  "Paste and Go" with its shortcut. A row shows a URL without its scheme.
- Motion (`CommandBarMotion`, `CommandBarSelectionMotion`): the selection fill and tick slide to the new row on
  `SpringPreset.firmFast`, retargeted from where they are when a key repeats (a `SpringField` run, applied as a layer
  transform; the indicator's frame is always the target row). New results do not slide; Reduce Motion moves it
  instantly. The bar and the scrim fade in (0.1 s, no scale) and out (0.1 s); the panel goes to alpha 0 when the fade
  ends, inert at once. Reduce Motion keeps both fades. Opacity and transform only.

### Tests

TDD: the new unit tests (tab rule, filter state, empty state, relative time, selection motion, fade data) and
`CommandBarBehaviourTests` were written before the code (compile errors counted).

- `app/ArktShell/ShellKit`: `swift test --skip ShellKitGUITests` - 1691 passed (part 1 on main: 1643; +48: tab rule, filter
  state, empty state, relative time, selection motion, fade data, row content additions).
- GUI, this part's suites only (the full ShellKitGUITests run was dropped to keep the machine free; it was run on the
  branch before the last review fixes: 1451 cases, failures only in `SpaceSwipeHitchTests`, `SpacePagerTests`,
  `SplitDragTests`, `OnboardingTests` and, once under load, the latency gate - all also failing or flaky on main):
  `CommandBarBehaviourTests` 52 (1 skipped: the screenshot render), `CommandBarHybridTests` 28, `CommandBarTests` 67,
  all passing. Before the last two small commits the two new suites also passed 20 of 20 runs in a row under load
  (load1 8.5 to 44.9); they were not re-run 20 times after.
- Latency gate: part 1 had made the first frame about one frame later in over half the samples (p95 17.6 ms against
  a bound of 17.6, 10 to 13 ms before). A show now skips every update that changes nothing (placeholder, scope chip,
  pills, hint strip); `testAppearsUnder16ms` p95 is 10.6 to 13.3 ms again over 8 runs (load 20 to 30, so the gate
  itself reported NOT-MEASURABLE).
- App build and `build-for-testing` for the UI tests: BUILD SUCCEEDED and TEST BUILD SUCCEEDED before the review fixes.
  The two new UI tests (`test_371_commandDigitsPickTheFilterPills`, `test_371_escClearsTheQueryThenCloses`) are only
  compiled, not run: the harness drives the real app.

### Review notes folded in

Pill counts cover every match (not the capped rows); the pasteboard is read once per show; the query field keeps 160 pt
and the pills hide below that; the pills are wired (click and VoiceOver press); the new-tab Cmd monitor in
`SidebarController` is removed on teardown; a pill change in the middle of a fade-out starts from where the layer is;
entering a scope resets the filter; the empty "No <filter> match" row is not selected; the caret is mustard.

### Deviations and leftovers

- The light scrim is graphite 10 %, as in the prototype's light screen (`body.light .scrim`), not the 28 % black of the
  dark screen: 28 % black over a light page reads as a heavy grey.
- Hover still selects the row (from #322), so the tick follows the pointer; the README's "hover without the tick" is not
  built.
- The History pill counts 0 until there is a history store.
- Recent tabs are per window and in memory: a tab not shown since the app started has no time.
- The window shadow during the fades is the window server's (`hasShadow`) and does not follow the layer opacity; check it
  on screen.

## Space theme overlay colors and OKLab gradients (#381) (2026-10-28)

- **OKLab.** `ThemeGradient.expand` turns each theme's stops into 32 OKLab steps per pair (33 stops for two colors)
  once per theme; `ThemeBackgroundView` hands those to its `CAGradientLayer`s, so the layer's own blend runs between
  points that are already perceptually spaced. The end stops and every original stop are kept exactly; the steps between
  move by less than 0.05 per component for every shipped theme (pinned in `ThemeOverlayTests`).
- **Overlay layer.** `SpaceThemeInfo.overlayColors` (already stored, imported and bridged) is drawn as a second gradient of
  the same shape, source-over above the base gradients and below the texture multiplies. One layer for the lower Space and
  one for the upper: the pager changes only their opacities (1 - t and t) and the colors are set only when the lower
  index changes; a Space without overlay colors hides its layer, so existing themes pay nothing. A settled theme change
  fades the old overlay out and the new one in on the gradient's own curve (or spring); Reduce Motion and the creator's
  live preview snap.
- **Strength (design call).** The "intensity knob" of the issue is the opacity slider of #410. `ThemeContrast.drawn`
  multiplies each overlay color's alpha by the theme's opacity and keeps the result in the drawn theme (whose opacity is
  1), so the renderer needs no extra input: 0 draws no overlay, 100 % draws the stored alpha. PARITY(NEEDS-RUNTIME-CHECK).
- **Contrast.** The overlay is part of what the sidebar text sits on: `ThemeContrast.resolve(stops:opacity:overlay:in:)`
  composites the overlay color at each stop's position over the stop before measuring, so the mix and tone rule hold with
  an overlay. Without overlay colors the result is identical to before. The shipped-surface probe
  (`ShellContrastProbe`) now samples in OKLab like the window and composites overlays; no token had to change, all
  contrast tests pass as they were.
- **Creator.** No new control (the design has none): the model keeps a theme's overlay colors while the colors, texture
  or opacity are edited, and the live preview draws them through the same path.
- Not measured: frame time (no per-frame work was added: layer opacities only) and before/after screenshots (the app was
  not launched on the machine that finished this).

## Command bar preview column (#372) (2026-10-28)

### What changed

- The bar widens from 680 pt to 968 pt when the selected row is an open tab or a history row and the query is not empty. Suggestions, site search, actions, Paste and Go, archived results, an address row, a Space and a no-match row stay at 680, as does an empty query. The wide bar keeps the narrow bar's leading edge and grows to the right, so the list's leading edge does not move. The column is 300 pt wide with 12 pt padding and a hairline on its leading edge. It is no taller than the five rows, and the bar does not grow vertically for it. A shorter band shrinks the thumbnail and hides it below 48 pt.
- Width is an interruptible `SpringPreset.firmFast` spring (`CommandBarWidthMotion`) on a mask and on the trailing cluster's transform. The panel is laid out once when it becomes wide, and once when a narrowing spring settles. A frame of the spring does not layout. Up or Down mid-flight retargets from the current width and velocity. Moving between two preview rows keeps the column and cross-fades its content. Reduce Motion sets the width at once and still fades the content. The signpost `CommandBarPreviewWidth` covers the spring and stays open across a retarget. Reduce Motion does not begin it.
- The thumbnail is 116 pt high with 10 pt corners when the band fits. An open tab asks `PageThumbnails.thumbnail(of:)` for a live image. A history row asks `thumbnail(for:)` for the cached image, including when that page is also open. Until the image arrives the well shows the favicon, or the row symbol. A token from an earlier selection is dropped. The well is on screen before the request, and the image is decoded on the main actor after the await.
- The title is 14 pt semibold, one line. An open tab's meta line is "<host> · open in <Space>, <time>" with a 6 pt green dot. History is "<host> · visited <time>" with no dot. Preview times come from `CommandBarRelativeTime.preview` ("11 min ago"; "Now" and "Yesterday" stay as they are). The history row's trailing time stays without "ago".
- Split View (Cmd-Return) is the secondary button and opens the page in a new split pane. Switch to Tab (Return) is the only mustard button; the label is graphite on the mustard fill. A history row that is not open uses "Open", and Split View still opens a new split pane. A history row that is also an open tab uses "Switch to Tab", keeps the visited line and still uses the cached thumbnail. Opt-Return on a visible preview opens a new tab. Opt-Return on a switch row with no preview, including the empty query, still switches.
- VoiceOver gets the group "Preview, <title>" when the column appears, and two labelled buttons. The buttons are not in the Tab order.
- The app wires `PageThumbnails` from `AppSession` through `ShellWindowController`. History rows appear only when `historyProvider` returns visits. The app passes none until a store exists.

### Deviations

- No 240 pt column and no rule that hides the preview on a narrow window (README open question 5). When the window cannot hold 968 pt past the leading edge, the width clips to the window and the column stays 300 pt, so the list shrinks.
- The wide bar is anchored to the narrow bar's leading edge. On a 1280 pt window the right margin is 12 pt, and the width is exactly 968 pt.
- An empty query stays at 680 pt even when a recent open tab is selected.
- There is no history store in the product. The History pill stays at 0 in the app. History rows exist when `historyProvider` returns visits.
- Opt-Return on a visible preview opens a new tab. Opt-Return on an empty-query Switch to Tab row still switches, so the existing empty-query test stays valid.
- A window resize with no preview snaps. Only a visible preview, or a width spring that is already running, animates the width. The height follows the rows immediately, including while the column is still clipping away.
- The preview's text and controls sit in a flipped content group. The column and the bar are both flipped; an unflipped group drew the thumbnail and the buttons upside down.
- The history screenshot uses five synthetic visits so the five-row band can show the 116 pt thumbnail. One history row hides it, because the column is shorter than the thumbnail plus the text and the buttons.
- Frame time of the widening spring: not run. `testTheBarWidensOnASpringWithoutMovingTheLeadingEdgeOrLayingOutPerFrame` asserts that a frame while the spring runs does not increment the layout counter, and it passed. A live frame-time number needs a display link and a wall-clock wait. The tests step the spring by hand and do not sleep. The `commandbar.latency.ms` sample in `CommandBarTests` is the show-latency gate, not this spring.
- The spring's unit tests live in ShellUITests, the same place as the selection-motion tests. The window, the spring on a live bar, Reduce Motion, the no-layout assertion, accessibility, Cmd-Return and the screenshots live in ShellKitGUITests.

### Tests

`cd app/ArktShell/ShellKit && swift test -j 2 --skip ShellKitGUITests` (nice -n 20), exit 0, on the final sources:

- Test run with 1114 tests in 137 suites passed after 1.050 seconds.
- Test run with 38 tests in 6 suites passed after 0.036 seconds.
- Test run with 60 tests in 7 suites passed after 2.151 seconds.
- Test run with 7 tests in 2 suites passed after 0.027 seconds.
- Test run with 181 tests in 18 suites passed after 0.281 seconds.
- Test run with 49 tests in 6 suites passed after 3.163 seconds.
- Test run with 257 tests in 24 suites passed after 1.011 seconds.
- Test run with 111 tests in 15 suites passed after 0.552 seconds.
- Test run with 23 tests in 8 suites passed after 0.175 seconds.

1840 tests, 0 failures. The 19 new tests are `CommandBarPreviewTests` (12) and `CommandBarWidthMotionTests` (7), inside the 1114.

GUI, the command-bar classes, under the GUI lock (`swift test --filter 'CommandBarPreviewWindowTests|CommandBarHybridTests|CommandBarBehaviourTests|CommandBarArchivedTests/|CommandBarTests/'`), exit 0:

- CommandBarArchivedTests: Executed 2 tests, with 0 failures in 0.490 seconds.
- CommandBarBehaviourTests: Executed 52 tests, with 1 test skipped and 0 failures in 13.569 seconds.
- CommandBarHybridTests: Executed 28 tests, with 1 test skipped and 0 failures in 7.934 seconds.
- CommandBarPreviewWindowTests: Executed 8 tests, with 0 failures in 3.146 seconds.
- CommandBarTests: Executed 67 tests, with 0 failures in 38.080 seconds.
- ShellKitGUITests.xctest: Executed 157 tests, with 2 tests skipped and 0 failures in 63.218 seconds.

The two skips are the pre-existing screenshot renders. `commandbar.latency.ms` on that run: median 17.13, p95 17.51, bound 17.66, asserted=yes. That is the show-latency gate.

`cd app/ArktCore && swift test`: not run. ArktCore was not edited.

UI test `ArktShellUITests/CommandBarKeyTests/test_372_cmdReturnOpensTheSelectedTabInASplit`: not run to a result. xcodebuild reached Set Up, then XCTest stayed in `recordIssue` while symbolication blocked in `open`. The harness refuses to launch when `dev.arkt.Arkt` is already running, and another worktree's ArktShell (pid 82119) holds that bundle id. It was left running. The in-process twin `CommandBarPreviewWindowTests.testCmdReturnSplitsAndOptReturnOpensATab` passed. The XCUITest method is in `CommandBarKeyTests`.

Widening frame time: not run. The structural no-layout assertion passed, as above.

## Auto-archive exempts a playing Today tab (#92) (2026-10-28)

BH-076's auto-archive half. Clear already leaves a playing row (`pagePlaysMedia`). Auto-archive now uses the same rule.

- `ShellWindowSet.autoArchiveExempt` also unions each window's loaded tabs whose engine snapshot `isAudible` is true, including a tab that is not the one showing. Chromium keeps `isAudible` true for a muted page that still plays, so that page is exempt too. Mute alone is not. A page that was never loaded has no snapshot and is not exempt.
- A playing pane is exempt, and so is its parent split, matching `nodesHoldingClose`. `AutoArchivePolicy.lastActive` already keeps a split when any pane is exempt; the policy was not changed.
- Little Arkt window auto-archive (`littleArcWindowsToArchive`, exempt window ids) is a separate path and was not changed.

`AppSession.startAutoArchive` already reads `windows.autoArchiveExempt`, so that file was not edited. Its comment still says media-playing tabs join once the engine reports audio. The engine reports it, and the exempt set now includes those tabs.

Tests (written first: the new GUI case failed on the audible background tab, the muted page that still plays, and the split, and passed the mute-only and never-loaded cases, before the code): `ShellWindowSetTests` 12 run, 0 failures (the class had 11; the new case is `testAnAudibleBackgroundTabIsExemptFromAutoArchive`). ShellKit unit (`swift test -j 2 --skip ShellKitGUITests`): 1821 Swift Testing tests passed, 0 failures (1095 + 38 + 60 + 7 + 181 + 49 + 257 + 111 + 23). ArktCore not run: no ArktCore change. App build and XCUITest not run: `app/ArktShell/App` and `project.yml` were not touched.

## Little Arkt: archive on close and idle, and Cmd-Shift-T (#355) (2026-11-05)

BH-138, KB-080, BH-137. A Little Arkt page now goes to the Archive under the Little Arkt source.

- `LittleArktWindowController.requestClose` captures the page (URL, title) and the window frame when the user asks to close (close button, Cmd-W) or the idle timer does; the window archives it when the engine reports the window closed with `.userClose`. The capture is dropped when a leave-site prompt is cancelled (`.closeCancelled`), when Open in moves the page, and when the window closes for any other reason (a quit or an extension while a prompt is up). A page that closes its own popup archives nothing. A prompt the user confirms still archives.
- `ArchiveCoordinator.archiveLittleArkt(url:title:reason:)` queues one tab entry with source `.littleArc` and no section, through the same outbox as every archive; the sidebar does not change. `takeBackLittleArkt(_:)` takes an entry out of the archive without a sidebar insert, by id (not limited to the 50 latest archives). It refuses an entry the user restored from the Archive, so that window is not reopened (no second copy next to the Today row). The store side of `restore` moved into a shared `withdraw`.
- `AutoArchiveTimer` runs a Little Arkt pass on every tick: `AutoArchivePolicy.littleArcWindowsToArchive` over `ShellWindowSet.littleArktIdleCandidates()`, with `ArchiveSettings.littleArcThreshold` (6 hours by default), loaded with the other archive settings when the timer starts and updated live from the Settings row (#448) through `AutoArchiveTimer.apply(_:)`, from the next tick. A window the user is in (key window of the active app), a page playing sound and a page that would ask before leaving are not candidates; each pass that sees one counts as activity, so its idle time starts again when that ends rather than closing it at once. Activity is otherwise opening, becoming key and resigning key; a page navigating on its own does not count.
- Idle time is wall-clock time (`Date`), like the Today tabs' auto-archive: a Mac asleep for longer than the threshold closes and archives its idle Little Arkt windows on the first pass after it wakes.
- Reopen Closed Tab (Cmd-Shift-T): `ShellWindowSet` keeps the last 50 closed Little Arkt windows. File > Reopen Closed Tab now targets `ReopenClosedRouter` (`AppCommands.reopenRouter`): it sends the action to whatever takes it down the responder chain (the key browser window, a key Little Arkt window), and with no window to take it (the only window was a Little Arkt and it closed) reopens the last closed Little Arkt itself. An explicit target, so the Engine build's `AppController` never gets it. A Little Arkt reopens on its page at its last frame, moved fully onto the screen it overlaps most (else the main screen) and shrunk to fit when it is not fully on a screen's visible frame (`LittleArktLayout.frame(reopening:on:)` over `WindowFramePlacement.restoredFrame`). There is no Chromium engine command for reopen.

Product decisions (maintainer, 2026-11-05): Cmd-Shift-T in a main window reopens that window's own closes first, then the last Little Arkt (no recency merge across windows); idle closes show no toast; a reopened popup comes back as a normal Little Arkt.

Tests (written first): CoreBridge `ArchiveCoordinatorTests` + `AutoArchiveTimerTests` 69 passed after merging main with #448 (10 new, one for a threshold change applied live, including a take-back after more than 50 other archives and one after a restore from the Archive). `LittleArktArchiveTests` (new) 18 run, 0 failures, 10 consecutive runs; `LittleArktLayoutTests` 12 passed (3 new; a frame partly off screen moves fully in); `MainMenuInventoryTests` 16 and `MainMenuKeyEquivalentTests` 8 (the router target); `LittleArktWindowTests` 14, `LittleArktFlightTests` 39 (2 skipped), `LittleArktDialogTests` 17, `ReopenClosedTests` 14, `SplitPaneReopenTests` 8, all 0 failures. ShellKit unit (`swift test -j 2 --skip ShellKitGUITests`): 1975 Swift Testing tests passed, 0 failures (1159 + 38 + 60 + 9 + 183 + 49 + 327 + 125 + 25). App `xcodebuild` Debug: BUILD SUCCEEDED. ArktCore and engine not run: no change there. Deliberate break: replacing the `.closeCancelled` clear with `break` fails `testACancelledLeaveSitePromptForgetsTheClose` ("a close the user cancelled is not archived later"); restored. `InMemoryEngine.engineEndWindow(_:reason:)` is a new test driver: the engine ends a window with a prompt up (a quit).

## Little Arkt: Dock menu, Window menu and Opt-Cmd-click (#356) (2026-11-05)

### What changed

- `LittleArktMenus` (ShellUI, owned by `ShellWindowSet`): the Dock menu's rows (page titles, Hide All / Show All
  Little Arkt Windows, Close Little Arkt Windows) and the Window menu's "Little Arkt" section above Bring All to Front.
  A row brings its window forward, also from hidden. Little Arkt windows are excluded from AppKit's own window list,
  so they are not listed twice. Rows show the page title, then the host, at most 60 characters.
- Dock menu: `AppDelegate.applicationDockMenu` builds it with `MainMenu.dockMenu`, adding New Window and New Little
  Arkt Window (Opt-Cmd-N). The Window menu's delegate is `AppCommands`, which rebuilds the section when it opens.
- Opt-Cmd-click on a link (exactly Option and Command): `ShellEngineHost.decideLinkActivation` cancels it before
  Peek routing, and a new Little Arkt window opens on the URL one turn later.
- Opt-Cmd-click on a Today tab's row: the page moves into a new Little Arkt window (`moveTab`, no reload) from
  whichever window has it, else a new page opens on its URL. The row then leaves the sidebar without an Archive entry
  (`SidebarSource.removeNode`, new); the page is archived when its Little Arkt window closes. Every window that was
  left on that row's handoff placeholder moves on to the next tab (unless another window shows it) or clears its card,
  and any window drops a placeholder whose row is gone, whatever removed it.
- Opt-Cmd-click on a pinned tab's row or a Favorite's tile opens its page in a new Little Arkt window and keeps the pin
  or Favorite where it is, as a Peek does (decided on #356; docs/design/little-arkt.md updated).
- Settings > Links: "Open Little Arkt when clicking on links with ⌥⌘ held"
  (`optionCommandClickLittleArcEntryPointEnabled`), on by default. It covers both clicks.
- Space chooser: "Open in New Window" between the Spaces and Copy Link. The window fades out, then the page moves into
  a new browser window on the Space Open in names. No flight, because the target window is not on screen yet. If the
  new window cannot take the page, it closes again.
- The Window menu heading is `NSMenuItem.sectionHeader(title:)`.

### Deviations and follow-ups

- Engine build Dock menu: Chromium's `AppController` stays `NSApp.delegate` and answers `applicationDockMenu:`, so
  the Dock menu above is the FakeEngine build's only. #658 asks for the embedder seam. From the code, the Window
  menu's section should work in the Engine build: Arkt installs its own `windowsMenu` with `AppCommands` as delegate,
  and Chromium binds its menu bridges by tag, which that menu has none of. This is not checked at runtime.
- The Dock menu has no XCUITest handle (it belongs to the Dock process); its rows are covered in ShellKitGUITests.

### Review changes

The two-window placeholder fix, removal without the Archive, pinned tabs and Favorites, closing the empty window
after a failed Open in New Window, and the section header. Tests:

- `LittleArktMenusTests` grew to 22. The new cases cover:
  - two windows with the page live in the other one;
  - a placeholder whose row goes;
  - a pinned tab, a Favorite, and a plain click on a Favorite;
  - Open in New Window with the full motion, and with a failure.
- `SidebarSourceContractTests.removeNodeRemovesTheRowAndEmitsStructure` runs on both sources.

Each new behavior was broken on purpose once, and its test failed:

- Without the follow-ups in `ShellWindowSet.moveToLittleArkt`, the two-window case failed (the clicking window stayed on the placeholder).
- Without `dropPlaceholderOfRemovedRow` in the sidebar observation, `testAPlaceholderGoesWithItsRow` failed.
- Archiving instead of removing failed the Today tab case ("removed, not archived").
- A no-op `ModelSidebarSource.removeNode` failed the contract test for `.model`.
- Not opening pinned tabs and Favorites failed both cases (no Little Arkt window).
- Dropping the `performClose` after a failed Open in New Window failed its case (2 windows, not 1).
- A plain heading item failed the Window menu case.
- Committing Open in New Window without the fade failed the full-motion case.

### After #355 merged

- `openLittleArkt(url:frame:)` keeps #355's `frame` and falls back to `nextLittleArktFrame()`.
- Close Little Arkt Windows goes through `requestClose`, so a hidden window records its page for the Archive and
  Cmd-Shift-T the same way Cmd-W does. A new `withMotion: false` skips the close motion for a window that is not on
  screen, and #355's rules for dropping the record are unchanged.
- File > Reopen Closed Tab keeps #355's `ReopenClosedRouter` target. The Window menu keeps `AppCommands` as its
  delegate.
- Test: `LittleArktArchiveTests.testCloseLittleArktWindowsArchivesHiddenWindowsAndTheyCanBeReopened` (one hidden
  window and one shown, both archived and both reopenable).
- Deliberate break: the old `closeFromMenu` body (`phase = .closing`, then asking the engine without
  `requestClose`) fails it: one archive entry instead of two, and the hidden window cannot be reopened.
- Runs:
  - `--filter 'ShellUITests|CoreBridgeTests'`: 1199 and 341 tests passed.
  - GUI `--filter 'LittleArkt|MainMenu|Archive|Reopen|SidebarClick|Handoff|Favorites|ToastView|ShellWindowSet|Settings'`: 380 run, 5 skipped, 0 failures.
  - Debug app `xcodebuild -scheme ArktShell -configuration Debug -jobs 2`: BUILD SUCCEEDED.

### Tests

Written first. Each failed to compile before the code existed.

- `LittleArktClickRoutingTests` (ShellUITests, 7): the modifier rule, the setting default, the copy and the menu row
  titles. `swift test --filter ShellUITests`: 1162 tests in 140 suites passed.
- `LittleArktMenusTests` (ShellKitGUITests, 15): Opt-Cmd-click on a link, with the setting off and with other
  modifiers; Opt-Cmd-click on a loaded and an unloaded Today tab and with the setting off; Open in New Window and the
  chooser's items; the Dock rows, Hide All / Show All, a row from hidden, Close All with a hidden window; the Window
  menu section, replaced not doubled, and removed with the last window. 15 run, 0 failures, five runs in a row.
- `MainMenuKeyEquivalentTests`: two new cases (the Dock menu's last items, the Window menu's delegate). Its class, with
  the other Little Arkt, Settings, Peek, Handoff, TabActions and sidebar classes (`--filter
  'MainMenuKeyEquivalentTests|LittleArkt|Settings|SidebarClick|TabActions|Peek|Handoff|SidebarOutline|SplitSidebar'`):
  315 run, 6 skipped, 0 failures.
- `LittleArktTests` (XCUITest, 4): Opt-Cmd-click opens Little Arkt, Open in, Cmd-W and the chooser's Open in New Window.
  The app and test bundle build (`xcodebuild ... build-for-testing`: TEST BUILD SUCCEEDED). Not run: the suite needs
  the real pointer and keyboard, and the Mac was in use.

### Shortcut editor model slice (#119)

The typed model accepts catalog definitions with stable action IDs, normalizes bindings and stores only overrides,
including explicit clears. It supports per-action and all reset, recording, cancellation and clear, and resolves all
conflicting actions when the recorded shortcut is accepted. Unknown IDs are ignored. This slice does not wire the
catalog to menus or Settings, implement system conflict warnings, or audit remaining shortcut rows; those remain open.

- Red: CI run 42428840901, ShellKit job 128573038493, failed to compile the three initial
  `ShortcutEditorModelTests` because the model types were missing; no tests executed. The app build passed.
- Scoped green: an isolated Swift package containing the actual model source and the actual test file, macOS 15
  deployment target and macOS 15.5 SDK, `swift test`: 6 tests passed (the 3 original scenarios and 3 boundary tests).
  Swift 6.1.2 was used locally. This is not a full ShellKit run.
- Full ShellKit tests and app build were not run locally; the baseline and full Xcode are unavailable. CI remains
  pending for this slice.
- Review regressions: reassigning an action's default and resetting it now uses the existing conflict choices
  without changing saved bindings until acceptance. Saved entries decode independently, so a malformed known or
  unknown entry cannot discard a valid override. Two added actual-source isolated tests failed before the fix
  (6 tests passed, 2 failed with 8 assertion issues); after the fix `swift test --jobs 2` passed all 8 tests.
  Swift 6.1.2 and the same macOS 15 isolated package were used. Full package and UI checks still require CI.

### Shortcut Settings and app wiring test gate (#119)

The next test-only stage covers stable IDs for New Tab and the sidebar action, Settings recorder keys, explicit
conflict choices, conflict-aware reset, Reset All persistence, and an injected system-warning source. A real-app
scenario edits New Tab through Settings and exercises changed, cleared, reset and reloaded bindings through the
app's menu and regular window target. The separately bound in-process menu test is component coverage.

The competing-key test now installs its menu temporarily and routes Cmd-W and Cmd-1–7 through the application,
asserting capture while recording and normal Settings behavior afterward. The conflict check identifies the
explanation field and requires both the conflicting action and binding. Negative old/cleared-binding checks wait
for a later ordinary key to reach a synthetic loopback page before checking that the command bar stayed closed;
they do not dismiss a panel or issue the next positive command in between.

Swift 6.2.4 frontend parsing and diff checks passed for this test gate. No test suite or app ran locally. The intended
initial failure is compilation on the missing catalog and Settings integration APIs; that failure remains
unobserved. The earlier eight isolated model passes do not establish UI behavior. CI must establish the correct red
before implementation, then validate the completed wiring. The full action catalog, actual system-warning source,
keyboard delivery and focus still need verification. Initial conflict focus and Return's default remain explicitly
held for the maintainer's answer in PR #828 comment 6715272110. Per-action page priority remains #441.

## Shortcut catalog and menu binding stage (#119)

CI run 42436049928, ShellKit job 128595052878, failed compilation before any tests ran: the new gate required
`ShortcutCatalog.definitions(from:)`, `ShortcutCatalog.bind(model:to:)`, and Settings services for the editor and
system warnings. Aggregate job 128599173201 failed on required ShellKit. The other diagnostics included contextual
cascades; the line 66 solver diagnostic was in an expression containing missing definitions.

The catalog now supports only New Tab and Toggle Sidebar Visibility, identified by selectors, with live menu
binding and replacement of an earlier model. Other actions, including dynamic Space and tagged dispatcher items,
remain unaudited and read-only. The Settings services, controls, app composition, system warning source, full
catalog audit, and page priority follow-up #441 remain open. The maintainer's conflict focus and Return decision
remains pending.

The new replacement regression first failed to compile against the actual sources because the two catalog APIs
were missing. An isolated package using the actual catalog and model sources, the existing model tests, the
read-only catalog test suite and the new synthetic menu tests passed 15 tests in 3 suites (the search test has
10 cases), Swift 6.4.1 in Swift 6 mode, macOS 15 target and macOS 15.5 SDK. The isolated catalog test suite was
copied without the unrelated Space summary suite. This is not the full ShellKit or app build, and does not exercise
real application dispatch. Full CI, GUI and UI tests remain pending.

### Shortcut defaults after binding review regression (#119)

Reconstructing catalog definitions from a bound menu read an override or explicit clear as the default. The new
parameterized regression binds a separate pristine menu without first reading its definitions, then overrides or
clears New Tab, rebuilds the model, and resets it. Against the previous production source, both cases failed: one
Swift Testing test with two cases recorded five assertion issues. The current validated title remains part of the
assertion, so preserving defaults must not freeze the menu title.

Each supported menu item now retains its original optional binding before definitions read it or live binding
changes it. Definitions continue to read the current title. The focused actual-source package passed 16 tests in
three suites using Swift 6.2.4, macOS 15 target and SDK 15.5: eight model tests, five read-only catalog tests including
ten parameterized search cases, and three menu-binding tests including this two-case regression. The unrelated
Space summary suite is excluded. Source parsing and diff checks passed. Full ShellKit, actual app dispatch and GUI
checks remain unverified locally; new-head CI is required. The pending Settings and conflict-default work is unchanged.


### Settings shortcut services injection (#119)

At `06c9499`, CI run 42438466896 failed compilation in both ShellKit job 128602456213 and GUI job
128602456256: `SettingsWindowTests.swift` lines 50–51 required `SettingsServices.shortcutEditor` and
`isSystemShortcut`. No tests ran; there were no catalog or default compiler errors. The 16 focused passes above
belong to `06c9499`, not this stage.

Settings services now expose an optional editor and an injected system-shortcut predicate, defaulting to nil and
false. No Settings controls or app composition are wired; the read-only pane remains in use. The actual system
warning source, catalog audit, app dispatch and page priority (#441) remain future work. Initial conflict focus and
Return's default remain with the maintainer. New-head CI must compile and run the existing GUI tests; parsing is not
a test pass. Full ShellKit, GUI and app tests were not run locally.


### Shortcut service predicate test isolation repair (#119)

At `752e518`, CI run 42439465407, ShellKit job 128605426429, failed before tests ran. The only distinct compiler
error was assignment of the test helper's non-Sendable `isSystemShortcut` parameter to the main-actor service
closure. The helper now declares the same `@MainActor` function type as `SettingsServices`; production behavior
and the held conflict-focus decision are unchanged.

A Swift 6.2.4 complete-concurrency type-check probe passed using the actual shortcut model source and the service's
predicate declaration. The changed test file passed source parsing, and diff checks passed. The probe is not a
ShellKit test-suite result: no tests or full app/GUI build ran locally. New-head CI must validate the full gate.

### #119 bounded action-catalog audit (continued)

Audited `MainMenu`, `SpacesMenu`, `TabsMenu`, `SplitMenu`, and copy-link selector ownership. Added the four existing
Copy URL / Markdown / Quote and Paste URL as New Tab selector identities to the existing New Tab and Sidebar
catalog. Their original responder-chain targets and menu defaults are unchanged; binding only changes key equivalents.
Tagged dispatch, numbered Space/sidebar/split rows, differently keyed hidden tab aliases, and unaudited selectors
remain read-only as detailed in `docs/shortcut-wiring-test-notes.md` (folded into this file and deleted in the
#828 review round). No recorder or app composition was added.

Test first: the focused actual catalog/model source package with synthetic menu items ran
`swift test --package-path <isolated-package> --filter CopyLinkCatalogTests`: 1 test failed with 3 issues because
all four definitions and defaults were missing. After mapping, `swift test --package-path <isolated-package>` ran
13 tests in 3 suites successfully (Swift 6.1.2, macOS 15 deployment target). The synthetic component setup follows
the production menu declarations; it does not compile `MainMenu`, execute the commands, or establish real GUI,
app dispatch, system-conflict detection or the full app build. The conflict focus and Return decision remains held;
page priority remains #441.

### #119 conflict default test follow-up

The maintainer chose Keep Existing as the app-shortcut conflict default on Return
([decision](https://github.com/krystianslowik/arkt/pull/828#issuecomment-6721408776)). The Settings GUI test now
asserts initial Keep focus, Return preserving both bindings, and Reset All remaining clear after reopening. These new
assertions have not run. The previously observed GUI run 42441404301 executed 2052 tests, skipped 54, and had six
assertion failures across five Settings methods; it does not establish a Return-specific failure. The recorder and
app composition remain outstanding. Native keyboard delivery, VoiceOver and a real macOS system-warning source are
unverified; the injected warning seam is not a system detector. App shortcuts retain priority over pages until
RT-29/#78, with per-action priority deferred to #441.

`xcrun swiftc -frontend -parse app/ArktShell/ShellKit/Tests/ShellKitGUITests/SettingsWindowTests.swift` and
`git diff --check` passed; parsing is not compilation or execution. Full local builds and app/GUI tests were not run.

### Settings shortcut recorder component (#119)

The existing injected editor now drives recorder buttons for the six audited actions, per-row reset and Reset All.
Recording captures Settings window keys before its pane and close shortcuts; Tab leaves, Escape cancels, and Delete
clears. Conflicts offer Keep Existing with initial focus and Return as the default, or an explicit Use Shortcut.
The warning uses the injected predicate only. Controls are retained across model notifications; the component does
not compose the editor into the app or detect macOS system shortcuts.

At `993a386`, GUI CI run 42481041992, job 128732861365, reported 2072 tests, 54 skipped, and six failures in five
SettingsWindowTests. All five failed to find the sidebar recorder; the competing-key test also failed its initial
`isKeyWindow` assertion. The Return assertion was not reached. The key-window setup failure remains separate and
undiagnosed; it has not been weakened. No GUI or app was launched locally. New-head CI must establish compilation,
focus, event delivery and the component result. Actual app composition and dispatch, live ShortcutWiringTests,
remaining catalog audit, real system-warning source, RT-29/#78 and per-action priority #441 remain open.

Swift 6.4.1 with SDK 15.5 type-checked the actual model and catalog sources; the changed Settings sources parsed.
These are not GUI execution or a full ShellKit compile. The type check emitted the libSwiftScan fallback warning.

### Settings recorder review regression gate (#119)

Source review of `d920c609` found stale shortcut-search bindings, recording that captures input after focus moves
to Search, and a missing injected system warning after accepting an app conflict. Four new component tests use
the real Settings window and editor. They inspect live filtered rows through edit, clear and reset, text-editor
input and persisted bindings after a focus change, warning content after Keep and Use, and explicit focused Use
activation with Space. Existing recorder, reset, conflict and key-window assertions are retained.

The requested Return change is not adopted: the maintainer explicitly chose Keep Existing for Return, and Settings
design section 7 records that behavior. Apple's
[keyboard guidance](https://developer.apple.com/library/archive/documentation/Accessibility/Conceptual/AccessibilityMacOSX/OSXAXKeyboardShortcuts.html)
assigns Return to the default button and Space to the focused control. The new scenario checks both choices through
window events; it does not establish native keyboard delivery until executed.

This stage changes tests and documentation only. Swift 6.2.4 source parsing, test import inspection and
`git diff --check` passed. No new tests, GUI or app build ran locally; the expected assertion failures for the three
defects are unobserved. CI must establish them before production fixes. The previous missing-control red does not
prove these new regressions. App composition, the full catalog, real system-warning detection, VoiceOver and app
dispatch remain outstanding.

### Shortcut conflict panel radius lint repair (#119)

At `86bcd965683c68891c146b94571bf99105bf1db5`, pure ShellKit job 128748523909 in run 42486183358
executed 2528 tests in 284 suites and failed with one issue: `CornerRadiusLintTests.noCornerRadiusIsALiteral`
reported `panel.layer?.cornerRadius = 8` in `SettingsPanes+Shortcuts.swift`. This is an executed source-lint failure,
not a recorder GUI regression result. The app build passed; GUI was still running at the inspection.

Merged main `3bd3271`, including the radius scale, type roles, Favorite split behavior and shared pacing rules.
The floating conflict panel now uses the role-based `ShellRadius.popover` (12 pt), replacing its 8 pt literal. All
recorder regressions are unchanged; search, focus and warning defects remain open pending their runtime gate.
A source scan using the existing lint's regex and exemptions found that one offending assignment before the
correction and zero afterward. This scan is separate from executing the Swift Testing suite. Swift 6.2.4 parsing of
changed Swift files, actionlint and whitespace checks passed. No full local package, GUI or app build ran; current-head
CI and visual review of the panel remain required. App composition, the remaining catalog and real system-warning
detection are still unfinished; the PR remains draft.


### Shortcut recorder runtime regressions and repair (#119)

At `b9a65d731b393a9422310ea1f4848d0a32b83e71`, GUI job 128757602654 in
[run 42489143541](https://github.com/krystianslowik/arkt/actions/runs/42489143541) reported 2082 tests,
60 skipped, and 20 assertion failures across four Settings methods. The live-search regression had four failed
assertions; focus leaving the recorder had three; accepting an app conflict without the system warning had two.
Those nine assertions establish the intended runtime red for the three source findings. The Return-default and
focused-Use Space scenario passed; its behavior is preserved.

Search now rebuilds its descriptors from the editor's effective bindings, independently of menu-observer order,
and refreshes filtered rows after edits, clears and resets. Rebuilding waits until a recording mutation releases
the recorder. Ordinary key capture checks that the recorder still has focus, otherwise cancels and lets the focused
control handle the event. Accepting Use also checks the accepted binding against the injected system-warning
predicate. The three regression tests and their behavioral assertions are unchanged.

The competing Settings-key method had eleven failures beginning with `isKeyWindow == false`; those undelivered
application events do not establish a recorder routing defect. Its setup now explicitly activates the application,
matching the existing command-bar fixture, before requesting the key window. The key-window assertion remains;
a failed precondition stops the method before producing misleading downstream routing failures. Application event
dispatch and all successful-routing assertions are retained. New CI must establish whether activation repairs setup.

Swift 6.2.4 frontend parsing of the three changed Swift files and `git diff --check` passed. No component suite,
GUI, app launch or full package build ran locally. This repair has no new-head executable result yet. App/menu
composition, real-app dispatch, the remaining catalog audit, macOS system-warning detection, VoiceOver and visual
review remain outstanding; the PR stays draft.


### Recorder regressions green; application activation fixture remains (#119)

At `079ae3ae52c6d8896bbbc7fb3b06d57e15a655af`, [GUI job 128770392288](https://github.com/krystianslowik/arkt/actions/runs/42493380660/job/128770392288)
reported 2087 tests, 60 skipped and one failed assertion. The live-binding search, focus-leaving recorder and
app-conflict system warning regressions all passed, as did Return-default/focused-Use Space activation and the
existing recorder component scenario. The sole failure was `isKeyWindow` before application-level key dispatch;
no competing Cmd-W/number event was sent in that failed method. Other required checks and the App build passed.

The SDK declaration of NSApplication.activate states that activation need not be immediate or succeed. The test
now awaits activation over finite main-actor turns, requests its key window, then awaits key status over finite
turns. It retains the key-window failure, early exit on invalid setup, and every application-dispatch, captured
binding, pane and visibility assertion. No sleep, wall-clock deadline, skip, direct-window event substitution or
production change is included. If the runner refuses activation, the failure now records active/visible/key-capable
and existing-key-window state. This does not guarantee activation or establish a passing application-routing test.

Swift 6.2.4 frontend parsing and whitespace/import checks passed. The asynchronous fixture has not run locally;
CI must verify its behavior. No local full package/App build, GUI or app launch ran. App/menu composition, the
remaining catalog audit, real system-warning detection, native accessibility and visual checks remain unfinished.


### Application key-routing gate moved to the running app (#119)

At `e638dfd150332f3660b65dd4e96257f076e9718b`, [GUI job 128791715128](https://github.com/krystianslowik/arkt/actions/runs/42500394665/job/128791715128)
reported 2096 tests, 61 skipped and one failure. Activation remained refused (`active=false`, visible and key-capable
window, no key window), so no competing application key was dispatched. The three recorder regressions and
Return/Space conflict behavior passed. Repeating or extending the same activation wait is not justified.

The component gate now calls the real Settings window key-equivalent boundary and retains binding, pane and close
assertions. A separate real-app UI method sends Cmd-W and Cmd-1–7 through OS keyboard delivery, checks retained
Settings and Shortcuts, verifies each effective binding via a filtered action row, and then checks ordinary pane
and close behavior after recording. The original changed/cleared/reset/reloaded app-command test remains intact.
This is a change of test boundary, not a passing application-routing result. The shared app editor composition
remains absent. The optional focused UI workflow selector follows the contract already approved for #180.

Swift 6.2.4 frontend parsing, the exact workflow import-layering and UI-source checks, actionlint, parity-report
script tests and whitespace checks passed. An initial local invocation of the UI-source check used the repository
root instead of its workflow working directory; the corrected invocation passed in `app/ArktShell/UITests`.
No revised GUI/native test, App build or local app launch ran. CI must establish the component result and the native
missing-composition red before the app wiring is implemented.
### Custom Favorite and folder icons (#339): local test-first gate

- Added three SidebarModel test cases for independent Favorite and folder overrides, storage round trips and clearing,
  preserving an override through a tab update and snapshot restore, and fallback for the existing version 3 fixture.
  The proposed `setNodeIcon` and `customIcon` names are test seams, not a storage format decision.
- Swift 6.2.4 parsed the new test file and compiled the actual SidebarModel sources as an isolated module. A focused
  typecheck against that module failed because `Sidebar.setNodeIcon` and `Node.customIcon` do not exist, as expected.
  The test file itself was not typechecked or run: the local toolchain could not locate the `Testing` module. No test
  count or runtime failure is claimed. Full package, GUI and app checks were not run.
- Remaining: implement and verify the model and versioned storage migration, picker and menu wiring, rendering and
  reset fallback, including favicon updates and both folder states. Add integration and UI coverage and run the required
  package and GUI checks on a suitable macOS toolchain. Coordinate later Favorite grid and context menu edits with
  #278, #338 and #801; #618 changes layout math, and #580 touches session/window files.

### Custom Favorite and folder icons (#339): Core model and storage

- Added independent optional node overrides using the existing symbol/emoji icon type. Tab updates, snapshot restore
  and fresh-ID copies retain them; clearing restores nil. Sidebar format 4 writes the field and migrates formats 1–3
  through their older node shape. Archive snapshot format 2 records the changed snapshot shape; version 1 remains
  readable. Added a frozen synthetic version 4 fixture and coverage for migration, copying and archive persistence.
- Test-first evidence remains the scoped compile probe above, not a Swift Testing suite failure. Swift 6.2.4 compiled
  all seven production SidebarModel sources for macOS 15 with the selected SDK. A separate standard-assert driver
  linked that module and passed 3 flows with 11 assertions: independent overrides and clearing, tab update and snapshot
  copying, and version 3/4 fixture migration. This is not a package test run. Swift 6.2.4 parse, diff whitespace and
  SidebarModel import checks passed. Core and ShellKit suites were not run; CI must run them.
- This is a Core-only draft. Picker and menu wiring, Favorite favicon fallback, folder expanded/collapsed rendering,
  integration and UI checks remain. No UI, performance or animation behavior was checked in this slice.
- Core review found no P1/P2 blocker. Added an ArchiveStore regression that inserts a frozen format-1 folder/tab
  payload emitted by the actual encoder at e8380ee, before custom icons existed, and checks a readable snapshot
  with nil overrides without rewriting its version. Swift 6.2.4 compiled the seven prior model sources to generate
  that synthetic payload, and parsed the added test. The ArchiveStore regression itself remains unrun locally;
  database and full-suite validation require CI.

### Custom Favorite and folder icons (#339): launch and Shell test-first gates

- The previous Core head `821480a78a0ddd9005e30e122b58de1b3b75fe42` passed CI run 42431293793: Core job
  128580619267 passed 582 tests in 46 suites, including node icons and legacy archive coverage; pure ShellKit job
  128580619085 passed 2505 tests in 279 suites. App build, lint and required gate passed; GUI and UI were skipped.
  These counts predate the gates below.
- Added Shell boundary, notification, no-op, copied subtree, Favorite fallback and reset, folder state, picker and menu
  selection tests. They have not been compiled or run; the anticipated missing `nodeIcon` / `setNodeIcon` boundary
  failure is unobserved. No new Shell test count is claimed.
- Added a launch-level regression using the existing frozen synthetic sidebar format 3 fixture in a real temporary
  SQLite database. It opens through `ArktLaunch.openAndLoad`, verifies the loaded values and nil node icons, saves
  through `SidebarStore`, checks the row and document format 4 and payload, and reopens the saved sidebar. Sidebar
  format 3 is independent of SQL schema migration versions. Launch does not save on its own; the normal save is explicit.
- Picker and menu implementation, Favorite favicon fallback with latest favicon after reset, expanded and collapsed
  folder rendering, GUI/UI tests and manual appearance, accessibility, keyboard and emoji Cancel checks remain.
  Integrate the overlapping Favorite and menu work described in `docs/339-custom-icons-integration.md` first.
- Swift 6.4.1: an isolated test package depending on the actual ArktCore `Persistence` and `SidebarModel` products
  and GRDB 7.11.1 ran `swift test -j 2 --filter SidebarV3LaunchTests`: 1 test in 1 suite passed. The focused run
  does not include the other Core tests. Swift parsing of the new test and Shell gate files, import inspection and
  `git diff --check` passed. No GUI, app launch or ShellKit baseline build was run locally.


### Custom Favorite and folder icons (#339): Shell value and CoreBridge boundary

- On head `6b74913fc2025bd1f1a1630a7eb8a0997ca883e0`, [CI GUI job 128591714123](https://github.com/krystianslowik/arkt/actions/runs/42434942680/job/128591714123) failed compilation at the intended missing `nodeIcon` and `setNodeIcon` boundary in `NodeIconContractTests.swift`. No tests executed in that job. Core, app and lint passed at the observed status; pure ShellKit was still in progress.
- Added the plain-value source boundary, Core icon conversion, node notifications and no-op handling. Snapshot restamping and stub subtree and split duplication retain icon overrides. Added stub coverage for source dispatch, notifications, no-ops and subtree copies.
- Swift 6.4.1 parsed the changed Swift sources and the boundary tests; import inspection and `git diff --check` passed. These checks do not compile or execute the contract tests. The local full ShellKit baseline is compiler-broken and full Xcode is unavailable; new CI validation is pending.
- Picker and menu wiring, Favorite rendering and favicon reset fallback, expanded and collapsed folder rendering, GUI/UI and manual appearance, keyboard, accessibility and emoji Cancel checks remain. Follow the integration order in `docs/339-custom-icons-integration.md`.

### Custom Favorite and folder icons: UI integration (#339)

The Favorite and folder menus use the Space symbol catalog and emoji prompt, with checked selection and a Reset Icon
item enabled only for the selected node's override. Node changes refresh the affected tile or row; the Favorite's
favicon remains independently updated and is used again on reset. Folder overrides apply in both expansion states.
The existing tile layout, media and close behavior remain in place. This is main-actor, event-driven work with cached
glyphs and no per-frame work.

The test-first ShellKit CI run 42436332236 at `cb1e891b516ddb1ea4c87ee8cfc76d3f4b750c43` ran 2509 tests in
280 suites and reported 7 issues, all in SidebarContextMenuTests: one reset-enabled issue, three folder-menu issues,
and three Favorite-menu issues. NodeIconContractTests and the stub node icon copies test passed. The aggregate failed;
Core, app and lint passed. The GUI job was still running when observed and has no claimed result here.

Swift 6.1.2 parsed the five changed UI sources and the three existing UI test files. `git diff --check` and the
ShellUI forbidden-import scan passed. The changed paths have not been compiled or executed locally: the local
ShellKit baseline is broken and full Xcode is unavailable. New-head CI, GUI and manual light/dark, keyboard,
accessibility, emoji Cancel and screenshots remain required. No performance or runtime claim is made.

### Node emoji cancellation and stale-target gate (#339)

Review of `e86d85c` found that emoji completion writes without checking whether a Favorite moved out of Favorites
while its sheet was open in another window. The fix is not applied in this test-first stage. A narrow optional prompt
completion hook lets the actual window action run without opening the Character Viewer; nil still uses the existing
sheet and the original completion logic. No production eligibility behavior changes yet.

Two GUI regression methods now require Cancel to preserve both Favorite and folder icons, save counts and node
notifications; a valid emoji confirmation is the positive control and must write and notify once. The stale-target
case moves a Favorite to Today while completion is held, then requires the old icon and no extra mutation after
confirmation. Its expected runtime red is the current completion changing that ineligible node. Red remains
unobserved. Swift 6.2.4 frontend parsing and diff checks passed; no local build or tests ran. CI must establish the
correct regression failure before the completion guard is fixed. Earlier UI and menu results apply to their stated
heads, not this gate; manual rendering, accessibility and screenshots remain unverified.


### Node emoji stale-target completion correction (#339)

At `184a288`, GUI run 42438892411, job 128603784145, executed 2051 tests with 54 skipped and three assertion
failures, all in `testNodeEmojiCompletionIgnoresFavoriteMovedToTodayWhilePromptIsOpen`. The held completion changed
the moved tab's icon, saved once and notified instead of leaving it untouched. The cancellation and valid-confirmation
control passed for both a Favorite and a Today folder. This establishes the intended runtime red.

Completion now reads the current node and section before writing: folders remain eligible, and tabs must still
be Favorites. Missing nodes, splits and tabs moved elsewhere are ignored. The regression tests are unchanged.
Swift 6.2.4 source parsing, the ShellUI import-boundary inspection and diff checks passed. No local full build or GUI
test ran; new-head CI must establish green. Manual light/dark rendering, accessibility and screenshots remain unverified.


### Custom icon capture selection correction (#339)

The eight PNGs from `dad920f`, run 42442702244, are nonblank and show the intended light/dark icons and fallbacks,
but their closed states retain the folder child. The custom open/closed pairs are identical. Source tracing shows
why: launch activates the first pinned tab, which is the fixture's sole folder child; closing a folder deliberately
keeps its current tab visible through BH-105. This is not evidence of a product rendering defect or a timing race.

The fixture now activates the symbol Favorite before capture, outside the folder. Each save asserts the requested
open/closed state and the child's corresponding row presence, so a peek cannot silently masquerade as a closed-state
capture. Production code is unchanged. Swift 6.2.4 source parsing and diff checks passed; no local GUI ran. Updated
CI must regenerate the PNGs, and their visual audit remains pending. Native sheet and VoiceOver checks are unverified.


### #339: merge current main after Favorite split menu changes

Merged main at `3a0263c`, including #802's Favorite split behavior and #804's shared pacing rule. The single content conflict was in SidebarContextMenu: the merged builder keeps main's split-versus-tab dispatch and split-specific copy/remove/close menu, and retains the custom Change Icon and Reset Icon controls on tab Favorites and folders. The Favorite-tab helper still receives the source and runs on the main actor. The FavoritesGridView merge retains custom-icon-first rendering together with main's split labels, loaded/current state, close and drag updates. Existing icon tests and FavoriteSplitTileTests remain present.

Swift 6.2.4 frontend parsing passed for all ten Swift files changed by the merge; whitespace and source-layer inspection passed. No full local build, GUI or runtime tests ran because the local baseline/toolchain limitation remains. Earlier icon test and screenshot evidence belongs to `e8e807f`; the merge head requires fresh CI, including Favorite split and icon coverage. No new icon behavior, fixture capture, accessibility or performance claim is made.

### #278 — Defer hover resync during Space paging

- The outline and Favorites hosts coalesce pointer resyncs during tracking, frozen gestures and animated settling; pending hosts resync at final rest using the current pointer and geometry. A jump flushes pending work, while closing or detaching discards stale requests.
- Test-first CI run 42428504805, GUI job 128571999129 at `00b8116`: 2,050 tests executed, 54 skipped, 10 assertion failures, all in `PagerHoverResyncTests`. Four of five methods failed; Reduce Motion/idle passed. Tracking queried both hosts `[1, 1]` instead of `[0, 0]` (line 74); settling reached `[2, 2]` instead of `[0, 0]` (line 79). The required Swift gate, pure tests, app build and lint passed at that test-only head.
- Implementation verification: Swift frontend syntax parsing of the four changed production files and the GUI test file, `git diff --check`, and import-layer grep passed. These are not compilation or executable tests. Full local ShellKit builds and GUI tests were not run because the local baseline cannot build and full Xcode is unavailable. Current-head CI and separate review are pending; rerun the GUI suite after #816 lands. No #275 timing or physical 120 Hz performance claim is made.

### Hover resync frozen-to-idle follow-up (#278)

The new `testFrozenSettleCancelledAtOriginalSpaceFlushesPendingHosts` failed at `92391cd` in CI run 42433234430,
GUI job 128586564315: both final assertions observed `[0, 0]` rather than `[1, 1]`. The other seven hover-resync
methods passed. The complete GUI job executed 2,053 tests with 54 skipped and two assertion failures, both in that
one regression. The required Swift gate, pure tests, app build and lint passed; Core and XCUITest jobs were skipped.

The `go(to:)` early return now flushes pending hosts after clearing the frozen target when the pager is already idle
at the requested resting offset. It uses the existing coalesced scheduler, with no timer or per-frame query. The
regression and its exactly-once assertion are unchanged. Swift 6.2.4 frontend parsing and diff checks passed; the
production fix has not run locally because the baseline cannot build. A new-head CI result is required. The GUI
rerun after #816 and the independent physical timing gates remain separate validation work.

### #339: merge main after the Favorites split tile (#864)

Merged main `63ec215`. Three conflicts. In `FavoritesGridView.configure`, main's split-stack branch stays and the
plain-tile branch checks the node icon before the new `favicon(of:size:)` helper; split panes take no icons. In
`SidebarContextMenu`, main's `favoriteSplit(_:layout:)` with Separate All Tabs and Convert stays without Change Icon,
per the spec, and tab Favorites and folders keep Change Icon and Reset Icon. This history keeps both sides.
`docs/339-custom-icons-integration.md` is removed: its integration order is done and its test status was out of date.

Local: `swift build --build-tests` in ShellKit succeeded. ArktCore `swift test`: 588 tests (150 + 125 + 70 + 8 + 235)
passed. ShellKit filtered `SidebarContextMenuTests|NodeIconContractTests|SidebarModelStubTests|FavoriteSplit|
SidebarSourceContractTests|ModelSidebarSourceTests`: 47 and 42 tests in 3 suites each passed. The GUI suite and
screenshots are left to CI on this head.

## Composite Space theme overlays (#534)

The drawn base and opacity-scaled overlay are expanded in OKLab and source-over composited at the union of their
stop locations in the first base color's space. Mixed-space stops are converted through D65 XYZ and clamped to the
destination gamut before expansion and blending. Each Space uses one opaque gradient below the separate texture layers.
The view caches both colors and explicit locations for the current drawn themes, reuses them across swipes and drops
entries when those themes change, including appearance or contrast changes. An empty base falls back to white before
compositing; a single stop is duplicated for Core Animation. Finite stops approximate the continuous result between
samples when overlay alpha varies. The previous #381 overlay-layer description records the original implementation.

At `6ad459c75bc321647a8ce4c849b97b1662952288`, CI run 41362710601 passed 1,872 pure ShellKit tests in 225
suites, the app build, lint and the required Swift gate. The informative GUI run had 1,501 tests, 38 skipped and one
failure in download cancellation. The partial-file cleanup race was subsequently fixed in merged PR #551; its
`InvalidTransition` message was identified as coming from Apple's gesture framework. This evidence predates the
integration with current main; CI for the integrated head is pending. The empty-base fallback uses white in the first
overlay color's space, or sRGB without an overlay. Renderer tests cover P3 overlays at alpha 0.25 and 1.

Local full builds and tests were not run because the available SDK/toolchain cannot compile baseline ShellKit.
At `ed9dcb77dab149675a54269c7746a0289c5990f7`, manual CI run 41919150446 passed the required gate,
1,969 ShellKit tests in 230 suites, 574 ArktCore tests in 45 suites, app build and lint; GUI ran 1,528 tests,
39 skipped, zero failures. The workflow was cancelled only because the optional UI job was cancelled. Its
[Repository-backed screenshots on #534](https://github.com/krystianslowik/arkt/issues/534#issuecomment-6705310586)
show light and dark before/after images (baseline production `a4009de5bbd2bc70def89fe05b62dec0faf9bfa3`).
The evidence run also recorded 20 loaded crossfade runs of seven tests each and the intended stale-completion failure
after guard removal followed by a restored pass. These results apply to that revision; CI must verify the new head.
The one-off evidence job and scripts were removed after the screenshots were preserved. Mixed-space regression cases
compare against Core Graphics in both directions at fractional and full alpha; the full suite awaits CI.

The quiet physical 120 Hz swipe frame-time gate with overlay themes was not measured and is deferred to #704 for
maintainer hardware after landing. No frame-time improvement is claimed. Merged PR #551 supplies
the deterministic completion and asynchronous download cancellation fixes. The existing 50% contrast fallback may
remain below target, contrast samples do not cover every point or texture, and the pre-existing empty-base
opacity-scaling limitation remains unchanged.

### #119 main integration update

Merged main `1188868` into the shortcut editor draft. The sole conflict was this append-only results history; both histories are retained. The catalog, recorder component, Keep Existing default, focus/search/warning regressions and real-app keyboard gate remain unchanged. The optional `ui_test_filter` dispatch input is preserved alongside main's workflow changes.

Changed Swift parsing, workflow import/UI-source checks, actionlint and engine-header parity are checked after integration. No local full build, GUI run or App launch was performed. New-head CI is pending; the previous head's 16 SidebarAutosaver test issues remain unexplained historical evidence rather than an established flake. App/menu composition, real dispatch and macOS warning integration remain outstanding.

The previously dispatched native run `42504571824` at `d84985d` is now observed: both ShortcutWiring methods failed waiting for the actual Settings recorder controls (`toggleSidebarVisibility` at line 16 and `newTab` at line 87). Keyboard capture/rebinding assertions were not reached, so this establishes the missing App composition boundary, not a key-delivery failure. Its GUI job reported 2,082 tests, 60 skipped, zero failures. The same run's independent Core job passed 576 tests in 45 suites, while the earlier normal run had 16 autosaver issues; no retry or established-flake claim is needed from that passing control. New merged-head checks remain pending.

### #119 local review fixes (unpublished)

The menu binding now routes effective editable shortcuts before the focused page in both window hosts, with the existing reserved-key fallback. Recording and reset check current noneditable menu owners, including hidden and dynamic items, and leave their keys intact; the notice names the candidate and owner and disables Use. Added component and native regressions, including a focused page that prevents Control-Y and an unassigned page-handling control. Native execution is still required to establish OS delivery.

A bounded executable built from the actual ShortcutEditorModel and ShortcutCatalog sources first reproduced Command-N stealing New Window, then passed visible and hidden owner protection and live reservation, clear, reset, rebind and unbind checks. All changed Swift files parsed; the model/catalog module compiled with Swift 6.4.1 and the macOS 15.5 SDK. A standalone typecheck of the Swift Testing test file could not find the Testing module; no test-suite count is claimed. The toolchain warned that libSwiftScan was unavailable and used the frontend scanner. Full packages, App build, GUI, native UI tests and menu-reinstall GUI gate were not run. The 16 earlier autosaver issues remain unexplained; real system-shortcut detection and the remaining catalog audit remain open.

### #119 root follow-up for saved collisions and ordered page evidence

Saved custom bindings that collide with a current protected menu owner are now unavailable rather than reapplied. Their requested values remain on disk and in the model for repair; unrelated overrides continue working. Settings labels the unavailable shortcut and exposes the conflicting binding/owner in its accessibility value and tooltip. Conflict state is cached at binding installation and model changes, so key reservation does not scan the menu for every event.

The committed `ProtectedShortcutProbe.swift`, built with the actual model and catalog, failed before the fix (`FAIL: a saved protected collision is unavailable`), then passed 20 checks for visible and hidden owners, unchanged stored data, unaffected valid overrides and reset repair. Command: `SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX15.5.sdk /opt/homebrew/opt/swift/bin/swiftc -swift-version 6 -target arm64-apple-macos15.0 app/ArktShell/ShellKit/Sources/ShellUI/Settings/ShortcutEditorModel.swift app/ArktShell/ShellKit/Sources/ShellUI/Settings/ShortcutCatalog.swift app/ArktShell/ShellKit/Probes/ProtectedShortcutProbe.swift -o /tmp/arkt-119-protected-probe && /tmp/arkt-119-protected-probe`. The compiler reported the libSwiftScan fallback warning. No browser or app window is created by this bounded executable.

The real-app Control-Y negative observation now waits for a later ordinary key on the same page. That page reports its synchronous Control-Y count in the barrier URL, so a delayed fetch cannot hide prior page delivery. Existing event-count assertions and the unassigned Control-Y control remain. Canonical Swift Testing/GUI tests and App/native behavior remain unexecuted locally; parsing and static checks are separate evidence. No per-fix native routing red or full issue completion is claimed.

### #119 observed native wiring and test setup repairs

At `054929a`, normal run `42522786288` passed the required tests and App build, but GUI job `128859775250` reported 2,180 tests, 64 skipped and three assertions in the reinstall fixture. That fixture chose Command-Y, already owned by read-only Show All History; protected ownership correctly left the attempted override unapplied. The fixture now uses Control-Y and also asserts the modifier on both installed and disconnected items; no protected-command assertion is removed.

Focused native run `42522786896`, job `128859786753`, compiled and ran both ShortcutWiring methods. The actual override/clear/reset/reopen test passed in 99.742 seconds, including focused-page assigned Control-Y with its ordered page witness and the unassigned page-handling control. The recorder method stopped before recording at its initial pane-selection check. The exact-head AX attachment `8880B47C-3B50-4E98-A8AC-EE4EB6BBCCE2.txt` shows Shortcuts RadioButton value 1 (all other panes 0) and the Sidebar recorder below the visible viewport. The test now reads the radio's observed value, preserving every pane/window assertion, and filters to make that recorder hittable before capture. It clears and observes the search baseline before asserting each effective binding. No production behavior changed; recorder Cmd-W/1–7 capture still needs the next native run.

Artifact `13633723446` ZIP digest was verified against GitHub. The two changed tests parsed and whitespace checks passed; local GUI/App execution remains unavailable. A fresh focused run is required for these setup repairs. No timeout, skip, guard exception, target replacement or product assertion was weakened.


### #119 recorder native green and merged fixture cleanup (2026-11-08)

Focused workflow 42527266769 at `f6815aa` passed the actual recorder method in **144.129 s**: one native test, zero failures. It exercises protected Command-W/1-7 capture, exact owner notices, disabled Use, Keep Existing, retained/effective binding search, and normal pane/close routing afterward. The same-head component GUI run passed the menu-reinstall test in 0.011 s and the whole GUI job passed. The second native override/clear/reset/relaunch method passed at parent `deb3c4b` in 105.316 s; that method and production sources were unchanged by `f6815aa`'s owner-name correction. These are separate runs, not a claimed whole-class current-head native pass.

The normal PR-merge run 42527260290 reported 2,186 GUI tests / 64 skipped / one failure: the new main AddressBarNavigationTests fixture retained five CommandBarPanels after only ordering its controllers out. Main is now integrated explicitly, and that fixture uses the existing closeAllForTesting teardown helper before clearing its retained sets. The guard and feature assertions remain unchanged. Fresh merged-head GUI/App/native checks are required; no local full build, app launch or GUI/native test was run. Real system-warning detection and the remaining action-catalog audit remain open.


### #119 main integration after same-head native green

Parent `88e3c96` passed all seven executed normal checks in run `42529751759` (normal XCUITest skipped): pure
ShellKit 2,574 tests / 293 suites, GUI 2,186 reported / 64 skipped / zero failures, Core, App build, lint and required
aggregate. Focused run `42529789904` passed all eight checks at that same head, including both ShortcutWiring native
methods: recorder 150.046 seconds and override/clear/reset/relaunch 101.508 seconds (two tests, zero failures).

Merged main `ff5bb59`, preserving the real Appearance haptics row, inverted reset key, observer and AppSession bind
alongside the shared shortcut editor and installed menu binding. The only conflict was the equivalent test-fixture
array-release spelling; main's `sets = []` and explanatory comment remain with the existing close helper. Shortcut
model/catalog and AppComposition wiring are unchanged. Fresh merged-head CI remains required; the native results
above apply to the parent. Real system-shortcut detection, remaining catalog audit and manual VoiceOver remain open.
All 12 incoming/resolved Swift files parsed; workflow import/UI-source checks, parity-script tests, actionlint,
ABI header comparison and staged whitespace checks passed. No local merged-head full App/ShellKit/GUI or native run
was performed. The earlier native run is preserved as parent-head evidence, not relabeled as a merged-head pass.

### Custom-icon main integration after recovery and theme composition (#339)

Merged main `859c4ce` (including #690 recovery, #833 retained-window fixes and #555 theme composition) into the
custom-icon branch. The two conflicts were the GUI screenshot workflow and this append-only results history.
Both screenshot environment variables and independent upload steps are retained; both results histories remain.
Icon implementation and custom-icon test sources are unchanged from `8e20b9d`; main's unrelated sidebar/window
changes merged automatically. Parser/source/lint and resolution whitespace checks passed. No new-head App/GUI
build, icon interaction, screenshot capture or inspection ran locally. The earlier screenshots and suite counts
remain historical until new-head CI and artifact inspection complete. Native accessibility/Character Viewer and
manual performance remain unverified.

### #278 main integration update

Merged main `1188868` into the hover-query deferral branch. The sole conflict was this append-only history; both histories are retained. The pager keeps main's changed-hidden-page preparation and visible-page parking fixes alongside the deferred-hover queue, frozen-to-idle flush, and detach cancellation. The queued callback still rechecks paging and reads the current pointer and geometry when allowed to run. No new polling or per-frame pointer query is introduced.

After the merge, changed Swift source parsing, workflow import-layer and UI-source checks, actionlint and engine-header parity were checked. No local full build, GUI run or app launch was performed. Merged-head CI, including the overlapping pager GUI coverage, remains pending; earlier passes apply to the previous head only.

### Shortcut catalog audit and the remaining defaults (#119)

Every row of spec section 1, as bound on `feat/119-shortcut-editor-tests` after merging main `1f28a6a`. "Menu"
names the item in `app/ArktShell/App/MainMenu.swift` (App menus) or the ShellUI menu that builds it; "Editable" marks
the six commands Settings > Shortcuts records, clears and resets (`ShortcutCatalog.actionID`). Every other menu key,
the keys Arkt owns outside the menu (Cmd-O and Opt-Cmd-O in Peek and Little Arkt, the tab switcher's Ctrl-` and
Ctrl-W, the command bar's Opt-Cmd-Delete) and Ctrl-1 ... 9 are read-only and protected
(`ShortcutCatalog.ownersOutsideTheMenu`): recording one opens the conflict notice with Use Shortcut disabled. Keys
the recorder refuses outright (Return, Tab, Escape, text-editing keys, keys without Cmd or Ctrl) are in the review
section below. Widening the editable set is #946 (decided: after the preview). Out-of-scope rows follow the maintainer's decision in #124 (no Arc
extras in v1; spec section 5).

| Row | Default | Status | Where, or why not |
|---|---|---|---|
| KB-001 | Cmd-T | bound, editable | File > New Tab (`MainMenu.swift:104`) |
| KB-002 | Cmd-L | bound | File > Open Command Bar (`MainMenu.swift:113`) |
| KB-003, KB-004 | Cmd-T / Cmd-L while open; Cmd-L, Enter | bound | `CommandBarController.swift` (command bar keys) |
| KB-005 | Cmd-N | bound | File > New Window (`MainMenu.swift:105`) |
| KB-006 | Ctrl-Cmd-N | bound | File > New Blank Window (`MainMenu.swift:108`) |
| KB-007 | Shift-Cmd-N | bound | File > New Incognito Window (`MainMenu.swift:106`) |
| KB-008 | Cmd-W | bound | File > Archive Tab (`MainMenu.swift:115`) |
| KB-009 | Shift-Cmd-W | bound | File > Close Window (`MainMenu.swift:121`) |
| KB-010 | Shift-Cmd-T | bound | File > Reopen Closed Tab (`MainMenu.swift:117`) |
| KB-011 | Cmd-Z | bound | Edit > Undo through `ReopenUndoRouter` (`MainMenu.swift:145`) |
| KB-012 | Cmd-D | bound | File > Pin Tab (`MainMenu.swift:123`) |
| KB-013 to KB-016 | Shift-Cmd-C, Opt-Shift-Cmd-C, Ctrl-Shift-Cmd-C, Opt-Cmd-V | bound, editable | Edit > Copy URL ... Paste URL as New Tab (`MainMenu.swift:155-160`) |
| KB-017 | Cmd-S | bound, editable | View > Hide / Show Sidebar (`MainMenu.swift:179`) |
| KB-018 | Shift-Cmd-D | bound | View > Show / Hide Toolbar (`MainMenu.swift:180`) |
| KB-019 | Shift-Cmd-K | bound | File > Clear Today Tabs (`MainMenu.swift:120`) |
| KB-020, KB-021 | Cmd-1 ... Cmd-9 | bound | Tabs > Go to Sidebar Item N (`TabsMenu.swift:34-43`) |
| KB-022, KB-023 | Ctrl-Tab, Ctrl-Shift-Tab | bound | Tab switcher, raw key events (`TabSwitcherKeys.swift`; no menu item, it follows Ctrl's release) |
| KB-024, KB-025 | Ctrl-`, W in the switcher | bound | `TabSwitcherKeys.swift` |
| KB-026, KB-027 | Ctrl-Cmd-Right / Left | bound | Tabs > Cycle Tab Forward / Backward (`TabsMenu.swift:23-25`) |
| KB-028, KB-029 | Opt-Cmd-Down / Up | bound | Tabs > Next / Previous Tab (`TabsMenu.swift:17-18`) |
| KB-030 | Cmd-} / Cmd-{ | bound | hidden aliases in the Tabs menu; RT-02 in #78 |
| KB-031, KB-032 | Cmd-[ / Cmd-]; Cmd-Left / Cmd-Right | bound | History > Back / Forward (`MainMenu.swift:206-209`); Cmd-Left / Right are hidden aliases (#948), not reserved, so a focused page uses them first and the menu gets only the ones it left (`ArktBrowserWindow::HandleKeyboardEvent`); `HistoryMenu` declines them while the event's window edits text, so the command bar, address bar and rename fields keep the caret moves |
| KB-033, KB-034 | Opt-Cmd-Right / Left | bound | Spaces > Next / Previous Space (`MainMenu.swift:226-227`) |
| KB-035 | Ctrl-1 ... Ctrl-9 | bound | Spaces menu entries (`SpacesMenu.swift`); also a macOS system shortcut, see spec section 1 and below |
| KB-036 | Ctrl-Space | bound | Tabs > Reveal Current Tab (`TabsMenu.swift:28`); also a macOS system shortcut |
| KB-037 | unbound | bound unbound (new) | Tabs > Reveal Tab in Sidebar (`TabsMenu.swift:29`, #945): Ctrl-Space's reveal (shows a hidden sidebar, opens the folders holding the current tab, scrolls to it) without moving keyboard focus, per the maintainer's answer on #945; Arc's behavior is RT-39 in #78 |
| KB-038 | unknown | owned | Type Travel, #561 |
| KB-039 | Esc | bound / owned | closes a Peek (`PeekController.handleEscape`); full screen exit is #613 |
| KB-040 | unknown (CF-02) | bound unbound | Tabs > New Folder, no key until RT-04 (`TabsMenu.swift:47`) |
| KB-041 | unbound | bound unbound | File > Back to Pinned URL (`MainMenu.swift:125`) |
| KB-042 | unbound | bound unbound (new) | Tabs > Duplicate (`TabsMenu.swift:31`): the current tab, a pane's split, or the selection |
| KB-043 | unbound | per action | Show Archive and Clear Archive (`MainMenu.swift:246-248`), Rename (row menus and Rename Space), Collapse / Expand All Folders (`TabsMenu.swift:48-49`), Collapse / Expand Pinned Section (new, `MainMenu.swift:224`), New Space and Reset Space (`MainMenu.swift:217`, `222`): bound without a key. Cast: #653. Capture Full Page and Pretty Screenshot: #646. Space Manager: #635. Clear Cookies and Refresh, Clear Cache and Refresh, Network Inspector: #630. Share: File > Share shares the current page (#1171), without a key |
| KB-044, KB-045 | Opt-Cmd-N | bound | File > New Little Arkt Window (`MainMenu.swift:111`) and the system-wide hotkey (`AppSession.swift`) |
| KB-046 | Ctrl-Cmd-J | out of scope | Live Calendars / Join Meeting (OS-06, #124) |
| KB-047 | Cmd-E | bound (new) | the shell window takes Cmd-E before a focused page only while an extension is pinned (`ShellWindow.keyEquivalentHandler`); hidden, keyless View item "Cycle through pinned extensions" (`MainMenu.swift:198`) names the owner for the recorders; later taps and the release through an app event monitor (`ExtensionsPanelController.cyclePinnedExtensions`, #599; real-app check #963) |
| KB-048 | Ctrl-D | owned | #633 |
| KB-049 | Opt-Cmd-I and F12 | bound (F12 new) | View > Developer > Developer Tools (`MainMenu.swift:173`); F12 a hidden alias (`MainMenu.swift:174`), reserved before a focused page (`ReservedKeys.swift`) |
| KB-050 | Opt-Cmd-C / J / U | bound | View > Developer (`MainMenu.swift:172-176`) |
| KB-051 | Ctrl-Cmd-F | bound | View > Enter Full Screen (`MainMenu.swift:193`) |
| KB-052, KB-053 | Fn-F; hold Esc / Esc twice | owned | #613 |
| KB-054 | Cmd-. | bound | View > Stop (`MainMenu.swift:184`) |
| KB-055 | Esc while loading | bound | #614 (closed), `ShellWindowController+EscapeStop.swift` |
| KB-056 | Cmd-R / Shift-Cmd-R | bound | View > Reload / Force Reload (`MainMenu.swift:185-186`) |
| KB-057 | Cmd-0 / Cmd-+ / Cmd-- | bound (Cmd-= new) | View > Actual Size, Zoom In, Zoom Out (`MainMenu.swift:188-191`); Cmd-= a hidden alias of Zoom In (`MainMenu.swift:190`) |
| KB-058 | Cmd-F / Opt-Cmd-F / Shift-Cmd-G / Cmd-J | bound except Find and Replace | Edit > Find (`MainMenu.swift:138-142`). Find and Replace deferred: web pages have no replace (Chromium's find bar only finds; its own Opt-Cmd-F item is Search the Web, IDC_FOCUS_SEARCH), and Arkt's own text fields have no find bar. The key would do nothing, so it stays unbound until an editable surface offers replace |
| KB-059 | Cmd-G | bound | Edit > Find > Find Next (`MainMenu.swift:139`); RT-05 in #78 |
| KB-060 | Shift-Cmd-S / Cmd-P | bound | File > Save Page As, Print (`MainMenu.swift:127-128`) |
| KB-061 | Shift-Cmd-2 | owned | #646 |
| KB-062 to KB-064 | Ctrl-Shift-E, Ctrl-Shift-N, Ctrl-Opt-N | out of scope | Easels and Notes (OS-03, OS-04, #124, #644 closed as not planned) |
| KB-065 | Shift-Cmd-L / Shift-Cmd-J / Cmd-Y | bound | Window > Show Library, Downloads (`MainMenu.swift:243-244`); History > Show All History (`MainMenu.swift:206`) |
| KB-066 | Cmd-, | bound | Arkt > Settings (`MainMenu.swift:87`) |
| KB-067 | Opt-Cmd-G | out of scope | Arc Max (OS-02, #124) |
| KB-068 | Shift-Cmd-E | owned | #634 |
| KB-069 | Cmd-M / Opt-Cmd-M / Cmd-H / Opt-Cmd-H / Cmd-Q | bound (Minimize All new) | Window > Minimize, Minimize All as its Option alternate to `NSApp` (`MainMenu.swift:237-238`); Arkt > Hide, Hide Others, Quit (`MainMenu.swift:81-92`) |
| KB-070 to KB-073 | Ctrl-Shift-=, -, 1 ... 4, ] and [ | bound | View > Split View items (`SplitMenu.swift`) |
| KB-074 | Cmd-L in a split | bound | `ShellWindowController+Split.swift` |
| KB-075 | unbound | bound unbound | View > Expand Current Split, Separate Page from Split View (`SplitMenu.swift:34-35`) |
| KB-076, KB-077 | Cmd-O; Opt-Cmd-O | bound | Peek and Little Arkt (`PeekController.swift`, `LittleArktWindowController.swift`); KB-077's key is RT in #78 (CF-13) |
| KB-078 to KB-080 | Cmd-W or Esc in Peek; Shift-Cmd-T or Cmd-Z; Cmd-W in Little Arkt | bound | `ShellWindowController.closeTab`, `ReopenStack`, `LittleArktWindowController` |
| KB-081 to KB-085 | command bar keys | bound | `CommandBarController.swift` (Tab, site search alias, Opt-Cmd-Delete, Esc, Cmd-Return / Opt-Return) |
| KB-086 | Shift-Enter | out of scope | Instant Links, Arc Max (OS-02, #124) |
| KB-087, KB-088 | PiP keys | owned | #117 |
| KB-089 | Esc in the print dialog | not a shell key | the print dialog's own Cancel key; Arkt adds no binding |

System shortcuts (P10 row): `SystemShortcuts` holds the macOS defaults that take a key first (input sources
Ctrl-Space and Ctrl-Opt-Space, Mission Control's Ctrl-1 ... 9 and Ctrl-arrows, Spotlight's Cmd-Space and
Cmd-Opt-Space, Cmd-Tab and Shift-Cmd-Tab, the Shift-Cmd-3 / 4 / 5 screenshots, Ctrl-Cmd-Q) and is the default
`SettingsServices.isSystemShortcut`. A free key on the list shows the warning line as before; a key an Arkt item owns
(Ctrl-Space, Ctrl-1 ... 9) now carries "System shortcuts may take priority over this shortcut." at the end of the
conflict notice, which the warning line used to skip. A static list rather than a live read: Carbon's
`CopySymbolicHotKeys` reports key codes from the user's preferences, which would need translating through the active
layout into the characters the recorder stores, and would make the tests depend on the machine's settings. Recorded
in spec section 1.

Moved: BH-195 ("Edit the shortcut" toast) to #441, since a page cannot consume an Arkt key until #441 adds the
website-first modes; extension commands as conflict owners (the #922 review note) to #597.

Tests, written first and each watched failing:

- `SystemShortcutsTests` (Swift Testing, 5): the list and the Settings default. Red: `settingsServicesCheckTheListByDefault`
  failed while the default was `{ _ in false }`.
- `SettingsWindowTests.testConflictNoticeNamesSystemShortcutsForArktOwnedKeys`: Ctrl-Space and Ctrl-1 notices end with
  the system sentence and fit their frame; Ctrl-Opt-Space shows the warning line; Cmd-T's notice has no system
  sentence. Red: both notices lacked the sentence and Ctrl-Opt-Space showed no warning.
- `MainMenuKeyEquivalentTests`: Cmd-= reaches only the hidden Zoom In; F12 reaches only the hidden Developer Tools and
  is reserved; Minimize All is Minimize's Option alternate to `NSApp`; Duplicate and Collapse Pinned Section are
  unbound nil-target items no `NSWindow` answers. Red: Cmd-= and F12 reached no item (AppKit does not fold Cmd-= into
  Cmd-+), the Window menu had Zoom after Minimize, the two items were missing.
- `ShellWindowKeyTests.testF12ReachesTheMenuBeforeAFocusedViewThatSwallowsKeyEquivalents`. Red: the focused view took
  F12.
- `TabActionsTests.testTheDuplicateMenuItemDuplicatesTheCurrentTabAPanesSplitOrTheSelection` and
  `PinnedTabTests.testThePinnedSectionMenuItemTogglesTheCurrentSpacesPinnedSection`. Red: compile errors for the
  missing `duplicateSelectedTabs(_:)` and `togglePinnedSection(_:)`.
- Changed expectations: `MainMenuInventoryTests.testPageCommandsDispatchTheirEngineCommandWithANilTarget` (the two
  hidden aliases) and `SpacesMenuTests.testNoSpaceListsNoItemAndKeepsTheOtherItems` (the new Spaces item).

### #828 review round: recorder key rules, protected owners and Reset All confirmation (#119)

Maintainer decisions on #828 (2026-11-16): ship with the six rebindable commands (#946 widens it after the preview);
Reveal Tab in Sidebar reveals without moving focus, no default key (#945); Duplicate and Collapse / Expand Pinned
Section stay as built; F12 stays reserved; the recorder rules and the Reset All confirmation below.

- Recorder key rules (`ShortcutEditorModel.rejection(keyCode:key:flags:)`). An edited binding reaches the menu before
  the focused view (`ShortcutCatalog.reserves`), so a key that types or edits text would be taken from every field
  and page. Refused, with a notice that says why ("K can't be a shortcut: shortcuts need Command or Control ..."),
  while the recorder keeps listening: any key without Cmd or Ctrl except bare F1 ... F20 (bare letters, Shift or
  Option letters, which would break accented input); Return, keypad Enter, Tab and Escape with any modifier; Cmd or
  Opt (with or without Shift) plus an arrow, Delete or Forward Delete; Ctrl (with or without Shift) plus the Cocoa
  editing letters A B D E F H K L N O P T V Y. Delete and Escape clear and cancel only when pressed alone.
- Protected owners no longer depend on the live menu: `ownersOutsideTheMenu` adds Cmd-O (Peek's Open as Tab, Little
  Arkt's Open In), Opt-Cmd-O (Little Arkt's chooser), Ctrl-` and Ctrl-W (tab switcher), Opt-Cmd-Delete (command
  bar), and Ctrl-1 ... 9 (Space 1 ... 9), used when no menu item owns the key. The Spaces menu lists Space items only
  for the main shell window, so while Settings was main Ctrl-1 recorded without a conflict and later shadowed Space 1.
  A listed Space item still names its Space. No observer of `SpacesMenu.listDidChangeNotification` is needed: the
  Ctrl-digits are owned whatever the list holds, so a saved Ctrl-digit stays Unavailable.
- Reserved matching (#497 class): `reserves` compares the modifiers as `ReservedKeys` does and the key by
  `characters(byApplyingModifiers: [])` or `charactersIgnoringModifiers`, lowercased, falling back to the binding
  character's US key code when the typed character is not ASCII; Caps Lock changes nothing.
- While the conflict notice is open, Cmd and Ctrl keys are swallowed (they used to reach the panes and the main
  menu); Return and Escape keep the existing binding; Tab and Space still work inside it.
- Reset All Shortcuts... asks first on the shared dialog sheet: "Reset all shortcuts to their defaults?", Reset All
  (destructive, no Return key) and Cancel (default; Escape answers it).
- Storage: entries for action ids this build does not list are kept and written back (a #946 build's overrides
  survive this build's saves); Reset All removes them too. Use Shortcut clears a conflicting action through
  `setBinding(nil)`, so an action whose default is no shortcut stores nothing.
- Duplicate with a multi-selection: a pane row is never selectable (`SidebarOutlineController.isSelectable`), so a
  selection reaches Duplicate with the split row, which duplicates the split whole (#374); a test pins it, no code
  change.
- Routing before the page: only a real override is reserved (`ShortcutCatalog.reserves`); a default keeps main's
  routing, so Cmd-S stays the focused page's first (an editor's Save), and a cleared action reserves nothing.
- A saved key the rules refuse (a Ctrl-A or a Cmd-Left saved by an earlier build) loads Unavailable ("used by text
  editing") and stays stored for repair; Reset or a new recording fixes it.
- Hidden aliases of an editable selector take the same binding as their visible item and are cleared with it (from
  the deleted test notes).
- `SettingsWindowTests.testConflictReturnDefaultAndFocusedUseSpaceActivation` skips with a reason when the Settings
  window is not key (macOS 27 cooperative activation, local only); its assertions are unchanged when it is (#953).
- Deleted: `docs/shortcut-wiring-test-notes.md` (stale) and `ShellKit/Probes/ProtectedShortcutProbe.swift` (never
  compiled; `ShortcutMenuBindingTests` covers its checks).

### Extension Shortcuts in Settings, Shortcuts (#597)

- Settings > Shortcuts gains "Extension Shortcuts" after the app sections: first "Cycle through pinned extensions"
  (Cmd-E, read-only until #599), then one group per extension; each command with its title and description line
  ("Open <extension>" over "The main action" for the action command; `chrome.commands` gives other commands one
  string), its shortcut as keycaps or Set Shortcut when unset, and an In Arkt / All Apps pop-up (maintainer review
  on #957: match the design). Shown only when the engine runs extensions
  (`SettingsServices.extensions`). `ExtensionShortcutsModel` holds the logic; the engine holds the commands.
- The recorder is #828's: the window key route, `ShortcutEditorModel.rejection` plus the keys `chrome.commands` can
  name and no Option with Cmd or Ctrl, Esc cancels, Delete clears, Tab leaves. Its conflict notice is the row under
  the command (`shortcuts-conflict`): Keep Existing is the mustard pill and the default (#590), Use a quiet link. The
  app recorder keeps #828's panel. Use on an app shortcut clears it first and restores it if the engine refuses.
- Conflict owners both ways: an extension command conflicts with the editor's shortcuts, the main-menu items and keys
  Arkt keeps (`ShortcutCatalog.keptOwners`, plus Ctrl-Tab and Ctrl-Shift-Tab from `ReservedKeys`) and the other
  extension commands; `ShortcutEditorModel.extensionOwners` makes extension commands owners for app shortcuts (Use
  there changes nothing when the engine keeps the extension's shortcut). Shift with a digit, comma or period matches
  both the unshifted key and the character the current layout types with Shift (`UCKeyTranslate`; "/" for Shift-7 on
  German). Keys go by what the layout prints (Dvorak's "," is Comma, its "'" is no extension key), the digit row by
  key code. A pane rebuild reads the commands and the owners once (`OwnerIndex`).
- A scope change ends a recording in progress; command changes that arrive while a recorder listens show when it
  stops.
- `EngineExtensions.setExtensionShortcutHandlingSuspended(_:)` (no-op default; InMemoryEngine records it; ChromiumEngine
  in #954). Settings derives it from both recorders and sends it only on a change.
- The scope chosen for an unset command stays in the row until a shortcut is set (the facade ignores scope when
  clearing). Engine answers: `.rejected` and `.unknownCommand` show a notice line, a late `.conflict` opens the notice.
- Follow-up: "Not set: Arkt uses this shortcut" with the extension's suggested key needs `suggestedShortcut` on
  `ArktExtensionCommand` and `ExtensionCommand` (#922 review); not in this change.

### Cmd-E cycles pinned extensions (#599, KB-047)

- Hold Command and tap E: each tap opens the next pinned extension's popup in pin order, wrapping
  (`PinnedExtensionCycle`); the release leaves the popup open, and the next hold starts at the first pinned extension.
  With none pinned nothing happens. A held E (key repeat) steps nothing.
- Maintainer decision (2026-11-24, #599): Arkt takes Cmd-E before the page only while at least one extension is
  pinned; with none pinned the page keeps it. A disabled menu item still swallows its key equivalent (found in #948),
  so the reservation is not a menu item: `ShellWindow.keyEquivalentHandler` asks the controller first, which takes
  Cmd-E only while an extension is pinned and no sheet is up. The View menu's hidden item has no live key
  (`allowsKeyEquivalentWhenHidden` off); it only names Cmd-E's owner for both recorders (#597), and validates on the
  same condition. Cmd-E is not in `ReservedKeys.arkt`.
- Cmd-E is Arkt's, and active, while an extension is pinned; the recorders keep it protected either way.
- Later taps: the engine makes the popup the key window and its `HandleKeyboardEvent` keeps nothing, so the later taps,
  the release, and the first tap of the next hold while the last popup is still open never reach the browser window.
  An app event monitor (`keyDown`, `flagsChanged`), live for the window's whole life, routes them
  (`ExtensionsPanelController.handleCycleEvent`); with no hold it takes only a Cmd-E in a window hanging off the
  browser window, and only while an extension is pinned. No Cmd-E is taken while the first run covers the
  window. It continues the hold only for an event with no window, the browser window, or a window
  whose parent chain reaches it (the engine popup); a tap in Little Arkt, Settings or another browser window ends the
  hold and passes on. The hold also ends on the Command release, on any key without Command (a release missed during
  menu tracking), when the app resigns active (Cmd-Tab away mid-hold), and when the window closes.
- Anchor: the Extensions button while the sidebar shows, docked or revealed over the page; with it hidden, the page
  card.
- In a Little Arkt window the page keeps Cmd-E.
- The engine closes the open popup when the next opens (`ShowPopover` resets the current popup); no engine or facade
  change. The real-app check of the close behaviour (#18) is #963 (status:needs-user).
- Listed in Settings through the Pinned extensions row, not `ShortcutCatalog.sections` (the item is hidden).
- No "Use Selection for Find" item exists on `main` (dropped in week 3), so nothing moved off Cmd-E.

### Settings > Extensions (#600)

- The placeholder is replaced by the pane in `design/settings` (`extensions`, `extensions-empty`). The installed list
  is one row per extension, sorted by name: its 20 pt icon (or the puzzle tile), the name, "Version X. <short
  description>" ("Turned off." when off, "Installed by your organization." for policy), the pin toggle and the
  switch. Under it are the note, then Get more extensions (a neutral Open Chrome Web Store) and Developer mode. With no
  extensions the pane shows the empty state, and its Open Chrome Web Store is the pane's one primary.
- Details: a click on a row (a clear `SettingsRowButton` over the row, so the keyboard and VoiceOver reach it) opens a
  block under it with the description, "Version X · <origin>", Options... (with an options page), Keyboard
  Shortcuts... (with commands; it opens Shortcuts searched for the extension) and Remove... (the #720 sheet; only when
  the user may remove it, Report abuse only for a Web Store extension). One block is open at a time. These parts are
  not drawn in the design; the questions are on #600.
- Developer mode on shows the add row Load Unpacked... (the folder panel). A failed load shows the shared dialog
  sheet with one answer and the engine's reason; a loaded extension's details open.
- The pane shows what the engine reports. It rebuilds on `.installedExtensionsChanged`, after its own pin and
  developer mode calls, and when Settings becomes key, and only when what it shows changed. Keyboard focus stays on
  the same control. A refused switch snaps back. A failed uninstall leaves the row, and a remove sheet whose
  extension went away closes.
- Manage routing: the panel's Manage Extensions... opens the pane; an action's Manage Extension... passes its
  extension id (`ExtensionsPanelController.onManage`, `ShellWindowController.onManageExtensions`,
  `AppSession.showSettings(pane:extensionID:)`), and the pane opens with those details shown and scrolled into view.
  The install toast offers only Pin (design/extensions `toast-pin`), so it has no Manage to route.
- EngineAPI (the split with #964): `installedExtensions` (`InstalledExtensionInfo`, `ExtensionOrigin`),
  `setExtensionEnabled(_:enabled:) -> ExtensionEnableResult`, `isExtensionDeveloperModeEnabled` /
  `setExtensionDeveloperModeEnabled(_:)`, `loadUnpackedExtension(at:) async -> UnpackedExtensionResult`,
  `openExtensionOptionsPage(_:)` and `EngineExtensionEvent.installedExtensionsChanged`. Each has a default that
  refuses or does nothing; InMemoryEngine implements them, and `installExtension` / `uninstallExtension` keep the list
  in step with the windows' actions. ChromiumEngine gets them in #964.
- From the #966 review: `ExtensionEnableResult.needsPermissionApproval` (Chromium's kNeedsPermissionApproval). The
  switch stays off and a one-answer sheet says the extension needs new permissions. Turning developer mode off while
  unpacked extensions are on asks first ("Turn off developer mode?", Turn Off / Cancel), because Chromium turns them
  off. `loadUnpackedExtension(at:)` takes an absolute file URL only. The doc of `.installedExtensionsChanged` now
  says one event may carry several changes and a late icon comes as its own event.
- #969 review and the maintainer's decisions (2026-11-24):
  - The caption is the design's site-access line, built from `InstalledExtensionInfo.siteAccess`
    (`InstalledExtensionSiteAccess`: `allSites`, `someSites(count:)`, `onClick`, `noHostAccess`). The short
    description shows only without site access.
  - The new-permissions sheet's Review Permissions opens `chrome://extensions/?id=<id>` in a browser window
    (`SettingsServices.openInBrowser`; a new window when none is open).
  - The developer-mode-off copy says the extensions come back on, and gives no count.
  - `canDisable` now means the switch is actionable (false only where the engine says NotAllowed). InMemoryEngine's
    developer mode matches Chromium: off locks the unpacked extensions it turned off, and on turns them back on with
    one event. Such a row reads "Turned off while developer mode is off.".
  - InMemoryEngine's `setExtensionEnabled` removes or restores the extension's actions.
  - Rows update in place when only their state changed; icons are decoded once per extension and PNG.
  - A load that finishes after Settings closed is ignored.
- Re-review: InMemoryEngine locks every unpacked extension while developer mode is off. Ones already off are locked
  too, and turning it back on unlocks them but leaves them off. Each unpacked load counts its own answer (a token). The
  icon cache is keyed by id and compares the PNG bytes. A caption that appears or goes rebuilds the row. Settings'
  browser links go to the most recent regular window (`ShellWindowSet.primaryRegular`).
- Not in this change: the per-extension incognito allowance (after #558).

## Imported theme fields: intensity, vibrancy, translucency, content appearance (#624) (2026-12-22)

- **Model.** `SidebarModel.SpaceTheme` gains `intensity`, `isVibrant`, `translucencyStyle` and `contentAppearance`, all
  optional; nil means the source had no value. The sidebar document is format version 6 (frozen `sidebar-v6.json`),
  which writes each only when set. Versions 3 to 5 decode through the older theme shape and leave them nil.
- **Import.** The values are stored as the file holds them, for one-color and gradient themes. Unknown strings and any
  number are kept, because their sets and ranges are not established (questions on #624). A value of the wrong type is
  left nil and reported as `unsupportedValue`; the theme is kept. The texture strength is still #420.
  A re-import leaves existing Spaces as they are, so they do not gain the fields.
- **Rendering.** None of the four is drawn: the theme creator has controls for colours, texture, amount and opacity
  only. `isDark` still comes from the content appearance, as before.
- **Edits.** `SpaceThemeInfo` carries the fields through the bridge, so an edit in the theme creator writes them back.
  New colours clear `contentAppearance`, which described the imported ones.
- **Chrome palette.** `docs/design/theme-palette-comparison.md` compares fixed alphas with a per-theme palette.

## Favorites in use stay loaded (#376, #996) (2027-01-02)

- **Rule.** `ShellWindowController.pageIsInUse(_:)` is true for a page that plays or records, has open Developer Tools,
  or would ask before it closes, and for one whose hidden Peek does. The unloading of Favorites (BH-049) and a Clear
  that meets a page of another window both use it. Before, the limit of eight closed a Favorite with open tools, and a
  Favorite with unsaved text showed its leave-site question from a page that was not on screen.
- A page that is no longer in use unloads the next time a Favorite is opened past the limit, as the oldest.
- Not covered: typed text in a page that does not ask before it closes (the engine does not report it), and running
  downloads, which none of the rules for closing pages look at.
