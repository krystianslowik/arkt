# Engine briefs: profiles, private windows, session and quit

Status: research, 2026-12-25. Issues: #610, #101, #557, #558, #705, #612, #790, #791, #928, #975, #977. Lane:
`lane:engine`. Written while no engine build was possible, so that the work can start from here.

**Nothing in this document was compiled or run.** Chromium was read on the web at our pin, 156.0.8078.48. The Arkt side
was read at `9b8b7767`, and the open pull request #1223 on its branch.

Every claim about how something behaves carries a mark:

- **(read)**: read in the source, not run.
- **(built)**: works in Arkt already, in the product or in the self-test.
- **(assumed)**: neither. Test it first.

A sentence without a mark is a proposal or follows from the marked ones next to it. "Not found" means: not found in the
files read, not proven absent from Chromium.

- Links such as [profile_manager.cc:835] go to the upstream file at the pin. Section 12 lists every Chromium name with
  its full path. None of the linked files is changed by patches 0001-0017, so the line numbers also hold in `$CR`.
- `$CR` and `$REPO` are the variables of `engine/README.md`.
- Sizes: S is one small pull request; M is one pull request with engine, Swift and smoke work; L is several.

## 1. Summary

**No new Chromium patch is expected for any of the eleven issues.** The budget stays at 17 patch files. All engine work
is in the overlay and the facade.

What changes our plans:

1. **Decided: a window has several Chromium browsers, one per profile.** The picked design (`design/profiles`) shows
   the Spaces of all profiles in one window. A Chromium `Browser` belongs to one profile (read), so the window needs one
   `Browser` for each profile it has pages of. Only the one in front holds the real macOS window. This makes #101 large.
   Most of it is shell work that needs no engine build: **section 4.4 is written to start before 6 January**, as
   soon as #1223, #1226 and #1217 are merged.
2. **A profile id comes first.** Chromium starts in the last used profile, not in Default. With a second profile,
   imports, extensions, downloads and passwords would go to whichever one that was (section 3).
3. **All private windows of a profile share one cookie jar, as in Chrome.** Extensions run only in the primary
   off-the-record profile. It ends about when its last window closes (section 5).
4. **#790 needs no kept pages.** The list of addresses and titles from #612 is enough, and it is more private.
5. **Quitting needs no patch**, but `applicationShouldTerminate`, the hook named in #975, does not exist in Chromium
   (section 9).

### Order

| Step | Issue | What | Size | Needs |
|---|---|---|---|---|
| 0 | #101, part 1 | Shell: an engine window per profile, no engine build (4.4) | L | #1223, #1226, #1217 |
| 1 | #977 | Release the DevTools keep-alive when the app ends | S | - |
| 2 | #928, #975 | Facade quit call, Arkt's question, the quit Apple event | M | the alert design for #928 |
| 3 | #705 | `isOffTheRecord` on the window request | S | - |
| 4 | #610, part 1 | Start in Default; profile id on requests and windows; refuse moves between profiles | S | - |
| 5 | #557 | Private windows on the off-the-record profile | M | 3, 4 |
| 6 | #558 | "Allow in Incognito" per extension | S | 5 |
| 7 | #612 | Restore a tab with its history | M | shell part: #116 (draft #829) |
| 8 | #791 | Window close began | S | 5 for the private case |
| 9 | #790 | Reopened private windows keep their history | S | 7, 8 |
| 10 | #610, part 2 | Create, open and delete profiles; profile-wide calls per profile | L | 4 |
| 11 | #101, part 2 | Engine: several browsers in one macOS window (4.2) | L | 0, 10 |
| 12 | #101, part 3 | Show profiles; keep Arc's profiles apart in the import | M | 11, #611 |

Steps 1 to 4 are independent of each other apart from the shared facade header. Put 3 and 4 into one build, and 1 and 2
into another. Step 0 touches the same shell files as #1223, #1226 and #1217, so it starts when they are merged.

### Facade additions at a glance

All are additive. New embedder and host methods are `@optional`: `RespondsToEmbedderSelectors` rejects an embedder that
lacks a required one. The next free event kind is 34. A new event kind also needs `FakeEngine`, `InMemoryEngine` and the
scripted facade in `ChromiumEngineKitTests`.

| Where | Addition | Issue |
|---|---|---|
| `ArktWindowRequest` | `isOffTheRecord` | #705 |
| `ArktBrowserHandle` | `profileId`, `isOffTheRecord` | #610, #557 |
| `ArktEngine` | `createBrowserWithHost:profileId:offTheRecord:`, nil when that profile is not open | #610, #557 |
| `ArktEngine` | `openProfile:completion:`, `deleteProfile:completion:`, `profileWithId:` | #610 |
| new `ArktProfileHandle` | the profile-wide calls of `ArktEngine`, for one profile | #610 |
| `ArktInstalledExtension` | `canRunInIncognito`, `runsInIncognito`, and a call to set it | #558 |
| `ArktBrowserHandle` | `createTabWithHistory:currentIndex:active:` | #612 |
| event 34 `WindowWillClose` | window, `windowCloseReason`, `closingTabs` for private windows | #791, #790 |
| `ArktEngine` | `runningDownloadCount`, `quit` with a result | #928, #975 |
| `ArktBrowserHandle`, `ArktWindowHost` | `replaceHost:`; optional `activationRequested` | #101 |

### Smoke runs

Launch flags, throwaway data folder and mock keychain: `engine/README.md`, "Launch flags". Engine-only runs use
`--no-startup-window --arkt-facade-selftest --arkt-engine-test-api`; a page title `arkt-selftest <command>` runs a
command. All servers are on loopback.

| Issue | Commands that exist | Commands to add |
|---|---|---|
| #705 | `incognito`, `private-window` | none; log `offTheRecord` with the request |
| #610 | `new-window`, `ext-list` | `open-profile <id>`, `new-window-in <id> <url>`, `delete-profile <id>`, `move` |
| #101 | `new-window`, `close-window` | `swap-host <window>` |
| #557 | `incognito-download`, `incognito-close`, `incognito-state`, `duplicate` | `new-private-window <url>` |
| #558 | `ext-list`, `private-window` | `ext-incognito <id> on\|off` |
| #612 | `history`, `goto-history`, `quit` | `restore-tab <index> <url>...` |
| #791 | `private-window`, `history` | none; the self-test logs every event |
| #928, #975, #977 | `quit` | `facade-quit`, `running-downloads`; Dock and `osascript` need the Engine app |

The existing `quit` command calls `AllowBrowserToClose()` itself, so it cannot show the bug of #977.

## 2. #705: tell the shell that a window is off the record

**Size S. Public API, no patch.**

- **Engine.** `Embedder::AskHost` (`engine/arkt/api/arkt_embedder.mm`) has the `browser` in hand. Set
  `request.isOffTheRecord = browser->GetProfile()->IsOffTheRecord()`. The same function hard-codes
  `profileId = @"default"`; section 3 replaces that (read).
- **Swift.** `ChromiumEngine.engineRequest(from:)` passes it on. `EngineWindowRequest.isOffTheRecord` and
  `ShellWindowSet.host(for:)` already handle it (built).
- **Sources covered.** The native window factory already takes off-the-record browsers (built). The self-test opens one
  this way (`arkt_stub_probe.mm`). `chrome.windows.create({incognito: true})` picks the profile in [tabs_api.cc:1033],
  before the window exists (read).
- **Trap: logs.** The window request log lines print the address (read). An off-the-record request must not log it.
  Check every `url=` log line in the embedder and the facade, also for tabs of private windows.
- **Trap: held windows.** Requests queued before the shell is ready go through `Replay()` (read). Set the value there
  too.
- **Test.** Scripted facade test for the mapping. Smoke: the self-test's `incognito` command, then
  `chrome.windows.create({incognito: true})` from the probe extension; the host log shows `offTheRecord=yes`, no
  address.
- **Not covered.** The request still has no `opener` (read). The factory call does not carry one; it was not traced
  further.

**Read:** the embedder, the adapter, the self-test and the profile choice in `tabs_api.cc`. **Assumed:** page popups and
Chromium's "open in incognito" commands reach the same factory call.

## 3. #610: more than one profile

### 3.1 Part 1: identity (size S)

**Why first.** [startup_browser_creator.cc:1606] picks the profile at start. With `--no-startup-window` the picker is
skipped ([startup_browser_creator.cc:997]) and the last used profile is loaded (read). Chromium updates "last used"
whenever a browser of another profile becomes active (read). `ArktBrowserMainExtraParts::PostProfileInit` stores only
the initial profile as the embedder profile. All profile-wide facade calls then use that one (read).

- **Fix.** Add `--profile-directory=Default` in `EngineLaunchArguments`. The path at [startup_browser_creator.cc:1635]
  then wins over "last used" (read); that it does so in our launch path is not tried (assumed). Keep a
  `--profile-directory` that a test run passes itself.
- **Profile id.** The facade speaks only Arkt's profile id, never a folder name. One function maps each way: `"default"`
  is the folder `Default`; any other id is the folder `Arkt-` plus the id, and back. A folder without that prefix has no
  id: return nil, log it, and open no Arkt window for it. Return the id from the request and from
  `ArktBrowserHandle.profileId`. An off-the-record window returns its parent profile's id.
- **Moves.** `moveToBrowser:` detaches a tab from one strip and inserts it into another. Neither
  [tab_strip_model.cc:360] nor `TabModel::OnAddedToModel` compares profiles, so the page would go on with the old
  profile's cookies in the wrong window (read). The facade must refuse when the two profiles differ, and say so:
  `moveToBrowser:` returns nothing today, so a refused move would be invisible. The shell compares the profiles before
  it calls, and a new optional result covers the rest. Compare `Profile*`, so private to normal is refused too. Today
  both kinds of window have the same profile, so the shell must reopen by address wherever it moves a page in or out of
  a private window.
- **Test.** Two folders in a throwaway user data folder: make the second one active, quit, start again. The log shows
  that the embedder profile is Default. A move between a normal and an off-the-record window is refused; both stay.
- **Requests from outside.** Chromium remembers the profile of the window that was last main
  ([app_controller_mac.mm:1127] and the lines after it). Dock reopen, New Window from Chromium and links from other apps
  use that profile (read). The shell must read the profile id of the request, never take Default for granted.

**Read:** the start-up choice, the move, the app controller. **Assumed:** the command line switch is honoured in our
launch path as it is in Chrome's.

### 3.2 Part 2: open, create and delete (size L)

**Which functions**

| Need | Function | Notes |
|---|---|---|
| Open or create | `ProfileManager::CreateProfileAsync` [profile_manager.cc:835] | asynchronous |
| Already open? | `ProfileManager::GetProfileByPath` [profile_manager.cc:1007] | synchronous, null when not loaded |
| Window | `CreateBrowserWindow` [create_browser_window.h:246] | needs a loaded profile |
| Window allowed? | `GetBrowserWindowCreationStatusForProfile` [create_browser_window.h:273] | ask first |
| Delete | `MaybeScheduleProfileForDeletion` [delete_profile_helper.cc:109] | on `GetDeleteProfileHelper()` |

- **Use our own folder name, not `CreateMultiProfileAsync`** ([profile_manager.cc:1037]). That one picks "Profile N" and
  reports it only when done; a crash in between leaves a folder nobody knows (read). `CreateProfileAsync` accepts any
  direct child of the user data folder ([profile_manager.cc:993]). A name derived from the Arkt profile id makes "open"
  safe to repeat, and there is no table to keep in step.
- **Check the id.** Accept only `[A-Za-z0-9-]`, at most 64 characters, and put the prefix `Arkt-` of section 3.1 before
  it, which keeps clear of Chromium's own folders. Ids that differ only in case would be one folder on a normal Mac
  disk, so two profiles would share cookies. `openProfile` and the core therefore refuse an id that equals an existing
  one when case is ignored. Do not change the case of an id: the way back would no longer give the stored one. Ids from
  `Sidebar.addProfile` are UUIDs. The Arc importer builds `profile-<case>-<uuid>`; the merge drops these ids today, but
  part 3 of #101 would use them, and the middle part comes from Arc's file: check it.
- **Never call `ProfileManager::GetProfile()`** for a profile that is not loaded. It loads synchronously on the main
  thread (read).
- **The shell's flow is asynchronous**: open the profile, then create the window. `openProfile` answers with an error
  when the callback brings a null profile.

**Profile-wide calls.** About 30 places in `arkt_engine_facade.mm` use `EmbedderProfile()`: import, installed
extensions, pins, commands, developer mode, download settings, site permissions and the crash marker. The functions
below them mostly take a `Profile*` already (read).

- Add `ArktProfileHandle` with these calls. The existing `ArktEngine` methods stay and mean Default.
- `DownloadWatcher`, `ExtensionInstallWatcher`, `ExtensionCommandsWatcher` and `InstalledExtensionsWatcher` become one
  set per profile. Create it in `PostProfileInit`, which runs for every regular profile, and also for profiles loaded
  before the facade exists.
- Events that are profile-wide need the profile id: downloads, installed extensions, commands, install results.

**Lifetime**

- `DestroyProfileOnBrowserClose` is off in `EngineLaunchArguments`, so a regular profile stays loaded until the app
  quits (read). Without that switch, the raw `Profile*` in the embedder would need a `ScopedProfileKeepAlive`. Such a
  keep-alive is not allowed on an off-the-record profile (read).
- Watchers go in `ProfileObserver::OnProfileWillBeDestroyed`, not later.

**Deleting**

- `MaybeScheduleProfileForDeletion` cancels downloads and closes the profile's windows. A "Stay" on a leave-site
  question cancels the deletion, and **our callback never runs** (read). The facade therefore refuses while any browser
  of the profile exists, private ones included. #611 already keeps Delete off in that case.
- Browsing data is wiped at once (read). The folder itself goes at the next start
  ([delete_profile_helper.cc:247]). Until then the same folder cannot be created again, which our UUIDs avoid.
- Deleting the only profile makes Chromium create another one (read). Refuse Default in the facade as well as in the
  core.

**Tests.** Contract checks in `EngineContract+Windows.swift`, so `InMemoryEngine` and `FakeEngine` follow the same
rules: open twice gives the same profile; create fails for a profile that is not open; delete is refused while a window
is open. Smoke with two profiles and a loopback page: a cookie set in one is absent in the other; an extension
installed in one is not listed in the other; delete, restart, the folder is gone; Default is untouched.

**Read:** the functions above, `EngineLaunchArguments`, the embedder and the facade. **Assumed:** no Chromium code needs
the "Profile N" form of the folder name; opening a second profile shows no Chromium window of its own.

## 4. #101: Spaces open in their profile

**Size L. No patch expected.** Three parts, in this text only; no new issues yet:

- **Part 1, shell** (4.4): an engine window per profile, against `InMemoryEngine`. Needs no engine build.
- **Part 2, engine** (4.2): several browsers in one macOS window. Needs #610 and part 1.
- **Part 3, visible**: Settings shows profiles (#611), and the import can keep Arc's profiles apart. Needs part 2.

### 4.1 The problem

`ShellWindowController` has one `engineWindow` (read). A `Browser` has one profile for its whole life (read). A window
that shows Spaces of two profiles therefore needs two browsers, and only one of them is visible at a time: a Split View
and a Peek stay in one Space, so in one profile.

Chromium expects one macOS window per browser. `BrowserCollection::FindBrowserWithWindow` ([browser_collection.cc:82])
returns the first match, and the app controller uses it when a window becomes main ([app_controller_mac.mm:1127]).
`ArktBrowserWindow` also treats the window as its own. If two shared it:

- both would become active with the window, so "last active browser" would depend on the order of notifications (read);
- closing one would hide the window (`Close()` and `UnbindHost()` order it out) (read);
- both would answer extension shortcuts through their key monitors (read);
- the hidden one would overwrite the window title (read);
- extensions of both profiles would see their window as focused (read).

### 4.2 Recommendation: only the front browser holds the real window

`ArktBrowserWindow::ReplaceHost` already moves a browser from one host to another; windows held at start use it (built).
The Swift `WindowHostAdapter.detach()` already has a stand-in window that is never shown (built). Combine them: the
browser of the Space in front has the real host, every other browser of that shell window has a stand-in host with a
hidden window of the same frame. One macOS window then always belongs to one browser, and Chromium's lookups stay right
(assumed).

Facade: `-[ArktBrowserHandle replaceHost:]`, and an optional `activationRequested` block or method on `ArktWindowHost`.

What `ReplaceHost` does not do yet:

1. `UnbindHost()` orders the old host's window out (read). In a swap, that is the visible window. Move the `orderOut` to
   the destructor and to the replacement of a placeholder.
2. The key observers are removed without a "resigned key" message (read). Call `DidBecomeInactive()` for the browser
   that goes back. Call `DidBecomeActive()` for the one that comes forward when the window is key. Tell the extension
   key registry in both cases.
3. `Show()`, `Activate()` and `ShowInactive()` on a stand-in would show an empty window (read). Ask the host instead:
   the shell brings that Space forward, or marks it.
4. **Required work: keep the per-tab dialog hosts across a swap.** `ReplaceHost` clears `tab_modal_dialog_hosts_`, and
   `~ArktModalDialogHost` sends `OnHostDestroying`, which closes the dialogs (read). So today a swap closes a tab dialog
   that is up. Keep the hosts of tabs that stay in the browser, and only tell them that their position changed. Do this
   first, with its test; it decides whether the design holds.
5. Nothing handles a page in full screen. **The swap has to end it itself**, on the old browser, before its host changes:
   `ExclusiveAccessManager::From(browser)->OnTabDeactivated(browser->GetTabStripModel()->GetActiveWebContents())`,
   skipped without an active tab. Chromium makes this call when the active tab of a browser changes (read, 156 and 160:
   `Browser::OnTabStripModelChanged`); a swap changes no tab, and hiding the page does not end it (read in the browser
   process only).
   - **What it ends:** the page's full screen, and its pointer or keyboard lock. A window the user put in full screen
     stays there (read, `FullscreenController::ExitFullscreenModeForTab`). A page whose tab is being captured is left
     alone, as at a tab change. Not `ExitExclusiveAccess()`: without a page in full screen it ends the user's own.
   - **Tell both browsers afterwards.** `UnbindHost()` removes the full screen observers, and leaving is an animation
     that ends after the swap, so the old browser would stay "in transition". Once both hosts are bound, call
     `ArktBrowserWindow::OnFullscreenChanged()` on each browser whose `IsFullscreen()` changed, and always on the old one
     if its page was in full screen or about to be.
   - **A page that is just entering.** The call does nothing to the window then, and the real window would go on into
     full screen. Before the swap, `IsWindowFullscreenForTabOrPending()` is true and `IsFullscreen()` false: leave full
     screen once the window has entered. When AppKit sets the style bit was not checked.
   - **Hand over `bounds_before_fullscreen_`** when the user's window stays in full screen, or the new browser's
     `GetRestoredBounds()` answers the full screen size.
   - Leaving can destroy the page: hold it by a weak pointer.
   - The shell cannot do any of this: the swap runs in one turn, and `EngineFullScreen.exitFullScreen(in:)` (#613) leaves
     in a later one and takes the user's own full screen with it.
   - **Smoke:** a video in full screen, then a Space of another profile, with the window in full screen before and not;
     the same during the animation into full screen; go back and start full screen again in the first profile. Where the
     user's window was in full screen, it stays, and View > Exit Full Screen works in the new Space.

Order of a swap: end the page's full screen, old browser to its stand-in, new browser to the real host, tell both about
full screen, then the shell mounts the tab view. All of
it happens in one main-thread turn, outside a notification (`CheckNotInNotification`).

**Data that is already there.** Nothing has to be moved. Every Space is in Default today: the Arc import puts all Spaces
and Favorites into Default (`ArcImportMerge.mergeSpaces`), and new Spaces get it too (read). The imported cookies,
passwords and history are in Default as well (built). A Space opens in another engine profile only after the user gives
it one, and that profile starts empty: signed out everywhere, no history, no extensions. The question before the change
(#611) names the other sign-ins and cookies already.

### 4.3 The fallback

One profile per window: a Space of another profile opens or brings forward another window. No swap, little shell work.
It contradicts the picked design, so it is only for the case that point 4 of the list above cannot be solved.

### 4.4 Part 1: the shell, buildable without an engine

**Start** when #1223, #1226 and #1217 are merged. #1223 moves the close state into `WindowLifecycle`, and the steps
below use its names. Draft #829 changes `ShellWindowController` and `ShellWindowSet` too: agree on the order first.

**Nothing becomes visible.** Every Space stays in Default, so users keep one engine window per window. Two profiles
exist only in tests.

#### What it is today

- `ShellWindowController` has one `engineWindow` and one `engineHost` (read). Its own files, `ShellWindowSet`,
  `PeekController` and, through a closure, `ExtensionsPanelController` use them.
- A private window and a Little Arkt window need no slots: each has pages of one profile only. "Open in" from Little
  Arkt to a Space of another profile is a move between profiles, as below.
- `ShellEngineHost` holds one `forward` and one `onCloseRequested`; the engine sets both per engine window (read). Two
  engine windows on one host would overwrite each other, so each needs its own host object. Both name the same window
  and card.
- `SidebarController.profile` is a constant. `spaces` lists only the Spaces of that profile (read).
- `openEngineTab(for:)` returns the tab at once, but opening a profile will be asynchronous (section 3.2).

#### Order of steps

Each step is a commit that passes the whole test suite. Steps 1 to 4 change no behaviour.

1. **`EngineAPI`, additive, with defaults**, so that `ChromiumEngineKit` and `FakeEngineKit` compile unchanged:

   | Addition | Default |
   |---|---|
   | `EngineProfileID.default` (`"default"`) | - |
   | `isProfileOpen(_:)`, `openProfile(_:) async -> Bool` | true only for Default |
   | `createWindow(host:profile:) -> EngineWindowID?` | Default: `createWindow(host:)`; else nil |
   | `profile(of: EngineWindowID)` | Default |
   | `bringToFront(_:)`, `sendToBack(_:)`, each for an `EngineWindowID` | do nothing |

   Contract rules: a window for a profile that is not open is nil; `moveTab` between profiles does nothing; opening
   twice is the same as once.

   Front and back, for engine windows whose hosts name the same `NSWindow`: at most one is in front, and only that one
   uses the real window. A new one is in front when no other is, else it starts at the back. `bringToFront` sends the
   other one back first. After `sendToBack`, or when the front one closes, none is in front until the next call or the
   next new window. On the engine day both calls become `replaceHost:`, so `EngineAPI` does not change again.

2. **`InMemoryEngine`**: the rules above, and test drivers. A profile can open late or fail. It keeps the front and back
   state and records both calls. `engineQuit()` closes all windows as Chromium does: all leave-site questions first,
   then the windows.
3. **One value per engine window.** `EngineWindowSlot`: host, `EngineWindowID?`, engine-active tab, the two
   observations, and what #1223 calls `EngineSide` (keeps the window, reactivation). `WindowLifecycle` keeps the phase
   of the shell window. The controller gets `slots: [EngineProfileID: EngineWindowSlot]` and `frontProfile`.
   `engineWindow` and `engineHost` stay as computed properties of the front slot, so most readers do not change.
4. **Fix the readers for which "front" is the wrong question** (table below). Still one slot.
5. **Profile of a row.** `engineProfile(of: NodeID)`: the profile of its Space, or of its Favorites. `openEngineTab`,
   `adoptHandedOffTab`, Peek and Little Arkt's "Open in" use the slot of the row, never the front one.
6. **The Space chooses the front.** `SidebarController.profile` becomes the profile of the current Space, `spaces` lists
   all Spaces, and the Favorites change with the Space. This is a criterion of #611. Take it over here, as nothing after
   this can be tested without it; the lead has to confirm that, so that it is not built twice. On a change of profile:
   close Peek, find bar, extension panel and page info; set `frontProfile`; point `ShellWindow.commandHost` at the new
   host; then mount the page. When the new slot has an engine window, call `bringToFront` before mounting. When it has
   none yet, call `sendToBack` for the old one; the window made later is then in front by itself. Without this, the old
   profile's extensions would go on answering keys.
7. **A profile that is not open yet.** Default is always open, so its path stays synchronous. For another one the card
   shows the loading state, `openProfile` runs, and the row is activated again if it is still current. When opening
   fails, a page notice with "Try Again". Never fall back to Default: it would show the page with the wrong sign-ins.
8. **Closing and quitting** with two slots, as below.
9. **Moving a page to a Space of another profile**, as below.

| Reader | With several slots |
|---|---|
| `engineDidCreateTab`, `placeOpenedTab` | any slot; the row goes into that profile's last shown Space |
| `engineDidActivate`, `.activeTabChanged` | store it in the tab's slot; show the page only when the slot is in front |
| `releaseLiveTab`, `.lastPageLeft`, `tabsByNode.isEmpty` | the pages of that slot, not of the window |
| `windowClosed` with `.lastTabClosed` | drops the slot; the window stays |
| `ShellWindowSet`: opener, private opener, target Space | the window that has the opener in any slot |
| `ShellWindowSet.host(for:)`, `windowOpened` | host and Space of `request.profile`; match hosts over all slots |
| Dock reopen, "has no engine window" | no slot has one |
| `windowShouldClose` | any slot has one |
| `ExtensionsPanelController`, command bar, Escape | front slot, as today; refresh when the front changes |
| `PeekController.observe` | the slot of the source page |

An engine tab that appears in a back slot must not land in the Space in front: it would mix the two profiles.

#### What stays the same with one profile

- One `createWindow` per window, on the first page, with the same host object. No `openProfile`, `bringToFront` or
  `sendToBack`.
- The same order of engine calls and events; the same close, Stay, quit and Dock reopen.
- Saved sessions and the sidebar file are byte for byte the same. No new row, menu item or question.

#### Tests

**Nothing changes with one profile.** The proof is that these pass without an edit to an existing test:
`WindowLifecycleTests`, `ShellWindowSetTests`, `TabHandoffTests`, `LeaveSiteDialogWindowTests`, `PeekWindowTests`,
`ExtensionsPanelTests`, `LittleArktWindowTests`, `LittleArktQuitTests`, `SessionRestoreTests`, `PrivatePagesTests`,
`PrivateWindowTargetTests`, `WindowSessionTests`, `EngineContract`, and from #1223 `WindowCloseSequenceTests` and
`WindowLifecycleStateTests`. No existing test builds a window or a sidebar controller with a second profile (read), so
step 6 should not touch one either. The last one may need a new type name when `EngineSide` moves; no expected value may
change.

Add one test before step 3: a recording engine writes down every engine call while a window opens three pages, switches
Space, moves a page to another window and back, meets a Stay, and closes. The list must be the same after step 9.

**Two profiles** (new `ProfileWindowTests`, `InMemoryEngine`, Spaces A in Default and B in "work"):

1. Showing B makes a second engine window with its own host; going back to A makes none.
2. Commands, extension actions, new pages and Escape reach the slot in front.
3. A page opened by a page of B while A is in front becomes a row in B, and A stays in front.
4. The engine activates a page in the back slot: nothing on screen changes; it is current when B is shown.
5. The last page of B closes: the window stays, A keeps its pages, B makes a new engine window later.
6. B's profile opens late, and the user has gone back to A: B's page does not come forward. It fails: the notice shows.
7. Going to B while B has no page: no engine window is in front; B's first page makes one, and it is in front.
8. Swapping 50 times leaves two engine windows and no extra observation; closed controllers are released.
9. A move to a profile that fails to open: the page stays live, the row stays, a message shows.
10. The close, quit and move cases below, one test per row.

#### A held close with two engine windows

The shell closes one engine window after the other. The order matters because a Stay cannot bring back pages that have
already closed. So: first the slots with a page whose `wouldHoldClose` is true, then the others; the front one first in
each group. Before a back slot is asked, its Space comes forward, as the question lies over its page.

| Case | What happens |
|---|---|
| no page holds | both close, then the window; shown tabs are stamped once, the session is saved once, before |
| one holds, Stay | nothing has closed; the window is open again with that Space in front |
| one holds, Leave | that slot closes, then the other, then the window |
| both hold, Leave then Stay | the first slot is gone, the window stays; its rows remain and load again when selected |
| both hold, Leave twice | all closed, one after the other |
| an extension closes one slot | only its pages close; the window stays when another slot has pages |

`WindowLifecycle` stays in `closeRequested` until the last slot is gone. Only then does it get `engineWindowClosed`. Any
Stay sends `closeCancelled` and stops the rest.

The fourth row loses typed text on the first profile's pages after the user already answered Leave for them. On the
engine day this can be avoided: `UnloadController::RunBeforeUnloadForShutdown` ([unload_controller.cc:499]) asks without
closing, so both could be asked first (assumed). A Stay must then call `ResetBeforeUnloadForShutdown`
([unload_controller.cc:524]) on every browser that was asked, as `BrowserCloseManager::CancelBrowserClose` does, or they
stay in the confirmed state (read).

#### A quit with two engine windows

- **The engine closes all windows, not the shell.** `BrowserCloseManager` asks every leave-site question before it
  closes any browser ([browser_close_manager.cc:90], read). So a Stay during a quit loses nothing, however many
  profiles.
- It asks in the order in which the browsers were made (read), so the question can belong to a back slot. The shell
  brings that Space forward, as for a close.
- "Warn before quitting", unsaved changes and downloads are asked once for the app, not per profile. Chromium counts the
  downloads of all profiles (read).
- `saveSessionsForTermination()` runs once, before the first page closes (built). `.appQuit` arrives per slot; the shell
  window closes with the last one. After a Stay, `resumeSessions()` runs as today.

#### Moving a page to a Space of another profile

A live page cannot change its profile, so **the page opens again from its address**. For the user:

| Lost | Kept |
|---|---|
| text typed into the page | the row, its name and its place |
| back and forward history | the address the page showed last |
| the sign-in, unless the other profile has one there | the old profile's cookies and visited pages |
| scroll position, playing media, the tab's session storage | |

- The picked design already asks before every such move and says that the page reloads and typed text is lost. It also
  names the other profile's sign-ins and cookies. It does not name the back and forward history; that sentence needs the
  user's word (section 10).
- Order: ask; open the new profile; when that worked, close the old page with `.skipUnloadHandlers`, as the question has
  been answered; move the row; open the address when the row is shown. **When the profile does not open, nothing
  changes**: the live page and the row stay, and a message says why. A page that is not open only moves its row, also
  after the profile opened. If the page or its row is gone by then, stop.
- Undo opens the page once more, without a question, as the design says.
- With #612 the list of addresses could go along. Recommendation: do not. It would carry visits of one profile into the
  other, and that separation is why the user has profiles.
- A Space that gets another profile does this for all its pages. The old slot closes when it has no page left.

#### If the swap fails on the engine day

Part 1 starts before anyone has tried point 4 of 4.2, the page dialog that must survive a swap. If it cannot be solved,
4.3 applies. Steps 1, 2, 5, 7 and 9 are needed there too. Steps 3, 4 and 8 stay correct with one slot, but would not
have been necessary. Step 6 would have to be undone, and the design picked again.

**Read:** the shell files named here, `InMemoryEngine`, #1223, `browser_close_manager.cc`. **Assumed:** closing the
panels at a change of profile is acceptable; keeping them open would need them per slot.

#### Browsing history of each profile

The shell's half is built: `EngineClient.browsingHistory(of:)`, contract rule 42. The engine's half has to follow before
`offersProfiles` is true. `EngineClient.browsingHistory` (#631) stays the history of Default.

- **Engine.** One history for each open profile. A visit is listed only in the profile of its window; an Incognito or
  Blank window writes none.
- **Suggestions.** The command bar searches the history of the profile whose Space is in front.
- **Library.** It shows one profile at a time, picked left of the search field (section 10, question 10). A page opens in
  a Space of its profile (question 11).
- **Delete.** A visit, a day or everything goes in the shown profile only, with the saved back and forward lists of that
  profile (#612). The other profiles keep theirs.

#### Before `offersProfiles` becomes true

- **Extensions and site permissions.** The shell's half is built: `EngineClient.extensions(of:)` and `siteSettings(of:)`,
  contract rule 42. Settings shows one profile at a time in Extensions, Extension Shortcuts and Sites; the window's
  panel and the command bar use the one in front. A key an app command records is asked about in every open profile, as
  the same key can belong to an extension in each. The engine's half has to follow.
- **Archive entries of Little Arkt.** `ArchiveCoordinator.archiveLittleArkt` keeps no profile, so a page of Work that is
  restored from the Archive opens with the sign-ins of the Space it goes to. Reopen Closed Tab does know the profile.
- **Bookmarks.** The command bar must ask for those of the profile in front (#639).

### 4.5 Part 2: smoke

Swap 50 times between two browsers in one window with a page dialog, a permission question and an extension popup open;
close either browser; quit from each; hold a close in each.

**Assumed:** nothing else in Chromium keeps the macOS window of a browser across the swap. Search for
`GetNativeWindow()` callers that store the result before building.

## 5. Private windows

### 5.1 #557: own cookies, storage and cache (size M)

**API.** `profile->GetPrimaryOTRProfile(/*create_if_needed=*/true)` ([profile.h:264]), then `CreateBrowserWindow` with
it. No patch. The self-test has proven that Arkt windows work this way (built).

**Ask first.** `CreateBrowserWindow` ends the process when a window is not allowed
([create_browser_window_non_android.cc:142], a `CHECK`), for example when a policy turns private windows off (read).
Call `GetBrowserWindowCreationStatusForProfile` before it and return nil. The shell needs the answer too, to disable New
Incognito Window.

**One jar per profile, not per window.** Chromium refuses browser windows on other off-the-record profiles
([profile.cc:123]; DevTools and media router are exceptions), and [profile.h:92] says such profiles are only for cases
where extensions must not run (read). So two private windows of one profile share logins until the last one closes. The
issue says "discarded when it closes", which is true for the last window. This is Chrome's behaviour.

**Lifetime.** When the last browser of the off-the-record profile is deleted, `BrowserManagerService` starts its end
([browser_manager_service.cc:161]). The destroyer waits for the renderer processes, at most one second
([profile_destroyer.cc:37]), and then deletes the profile in any case ([profile_destroyer.cc:445]) (read).
Developer Tools in their own window count as a browser of the profile. Tools of a service worker would keep the profile,
and its sign-ins, after the last private window has closed; the engine closes them with it (#996).

- **Trap: a new private window during that second.** `GetPrimaryOTRProfile` returns the existing object as long as the
  parent holds it (`ProfileImpl::GetOffTheRecordProfile`, [profile_impl.cc:1063]). No check for "already ending" was
  found (read). The new window would get the old cookies and then lose its profile (assumed). Do not call
  `ProfileDestroyer::DestroyOTRProfileImmediately`: it can reach a `CHECK` in `~ProfileDestroyer` exactly when a
  renderer process is still there (read). Instead the engine asks `profile->ShutdownStarted()` and refuses the window
  (nil), and the shell tries again for up to two seconds. A window that Chromium opens itself in that time, as with
  `chrome.windows.create({incognito: true})`, is closed unseen. Test that route in the first second as well.
- **Trap: page copies.** Copies for Reopen Closed Tab (`ParkDuplicate`) are `WebContents` outside every strip. They
  close with their window (`CloseParkedOf`), before the browser is deleted (built). Keep that order. No copy may outlive
  the last private window.
- **Trap: watchers.** `PostProfileInit` does not run for off-the-record profiles ([profile_manager_observer.h:21])
  (read). Observe each regular profile and use `ProfileObserver::OnOffTheRecordProfileCreated`
  ([profile_observer.h:20]). Without this, downloads in private windows stay invisible to the facade. `DownloadWatcher`
  holds a raw download manager, so it must go in `OnProfileWillBeDestroyed`. It reports each private download as
  removed there, before Chromium ends the download manager.
- **Trap: which window asks.** `IsExtensionApiCallInFlight` looks at the browser's own profile (read). An extension in
  "spanning" mode runs in the regular profile, so its `chrome.windows.remove` on a private window would read as a user's
  close (assumed). Ask for `GetOriginalProfile()` as well.

**On disk.** The profile itself is in memory. Check these separately: addresses in Arkt's logs; the shell's session,
archive, page pictures and download list; crash reports. Downloaded files stay, as in Chrome. The regular profile's
closed-tab service is not made for off-the-record profiles ([tab_restore_service_factory.cc:22]) (read).

**Downloads.** Closing the last private window cancels its downloads (read). The shell asks before it closes
the last private window of a profile, and so before the engine hears of it (#1268).
`ConfirmBrowserCloseWithPendingDownloads` keeps answering "go on" (#589); a question there would be the second one for
the same close. A close by an extension asks nothing. Also look at the Save panel that came up in the #589 runs although the prompt setting was off.

**Shell.** `ensureEngineWindow()` creates the private engine window with `offTheRecord: true`. A Blank window stays on
the normal profile. Any path that moves a live page between a private and a normal window must reopen by address.

**Smoke.** Loopback page that sets a cookie, local storage and a cached response. Log in privately: not visible in a
normal window, visible in a second private window, gone after both closed and a new one opened, at once and after three
seconds. Close with three tabs, a running download and a kept copy: no crash. Then search the profile folder for the
loopback address; nothing may be found.

**Read:** profile creation and destruction, the browser service, the close and download code on both sides. **Assumed:**
the trap of the first second can really be hit; test this first. The Save panel was not traced.

### 5.2 #558: extensions only when allowed (size S)

**Chromium does the gating once #557 is in.** Events and actions follow `extensions::util::IsIncognitoEnabled`
([extension_util.cc:115] in `extensions/browser`) (read), and so do content scripts (assumed). `ToolbarActionsModel`
lists only allowed extensions for a private window and treats pins as read-only there (read).

- **Facade.** `runsInIncognito` and `canRunInIncognito` (from `CanBeIncognitoEnabled`, [extension_util.cc:109]) on
  `ArktInstalledExtension`. A setter calls `SetIsIncognitoEnabled` ([extension_util.cc:187] in `chrome/browser`) with
  the regular profile. `InstalledExtensionsChanged` follows.
- **Trap.** The setter reloads the extension (read). Its popups and pages close, and any pointer to the extension is
  invalid afterwards. Run it through `RunOrDefer` and look the extension up again by id.
- **Trap.** Pinning from a private window must go to the regular profile; Chromium has a debug check against the other
  (read).
- **Extension shortcuts.** The key registry is made per window. Test that a shortcut of a forbidden extension does
  nothing in a private window.
- **Shell.** An "Allow in Incognito" switch in Settings > Extensions, off by default. Text: an extension that may run
  there can record what is visited there.
- **Smoke.** The tabs probe extension: not running and not listed in a private window; allow it; it runs there; forbid
  it with the window open; it stops.

**Read:** both `extension_util.cc` files and the toolbar model. **Assumed:** content scripts follow the same check.

## 6. #612: back and forward history after a restart

**Size M. Public API, no patch. The reading half exists already**: `backEntries` and `forwardEntries` give address and
title, nearest first, and the current index follows from their counts (built).

**Restore.** `-[ArktBrowserHandle createTabWithHistory:currentIndex:active:]`:

1. Build one `sessions::SerializedNavigationEntry` per entry: index, virtual address, title.
2. Pass them to `chrome::AddRestoredTab` ([browser_tabrestore.cc:268]) with `from_session_restore = true`. It converts
   them ([content_serialized_navigation_builder.cc:73]), calls `NavigationController::Restore`
   ([navigation_controller.h:473]) and inserts the tab.
3. Do it inside the same binding that `createTab` uses, so the tab gets its handle and origin `client`.

Only a visible tab loads ([browser_tabrestore.cc:113]) (read). A background tab keeps its list and loads when the shell
shows it (assumed), which also makes a restart cheap.

**Leave the page state out.** `PageState` ([page_state.h:30]) holds form values and scroll positions. Chromium removes
password data only for entries with post data (read). Saved with the list, it would be a new kind of private data on
disk. Without it, Chromium builds the state from the address: Back works, pages open at the top, and
an entry that was a form post loads as a plain address (read).

**Traps**

- An index out of range makes `Restore` return without doing anything (read). Check it and the count in the facade.
- The addresses come from our own file, not from Chromium. Apply the same filter as `navigateToURL:` and drop the rest,
  correcting the index.
- With `from_session_restore = false` and an active tab, the function activates the window (read).
- `GetURL()` and the virtual address can differ, for example on a new tab page (read). Save what the menus show today.
- Chromium limits a tab's list to 50 entries (`kMaxSessionHistoryEntries`) (read). Limit it on our side as well, around
  the current entry.

**Shell.** Save the lists in a small database file of their own, off the main thread and with a delay: not in our
database, whose backups would keep deleted addresses. Time Machine leaves the file out. A restored
row that was never shown keeps its saved list; do not overwrite it with an empty one. Never save lists of private or
Blank windows. Clear history must clear the saved lists too, or the menus show deleted addresses.

**Deletions the shell does not make.** The shell takes a page out of the saved lists when it is deleted in the Library.
An extension can delete from the history too (`chrome.history`), and Chromium itself drops old visits. Rows that are not
open would keep such a page. The engine must report deletions (`HistoryServiceObserver::OnHistoryDeletions`), and say
which are only visits that got too old: those stay in the lists. A deletion of all history names no addresses.

**Entries without a time.** `NavigationEntryRemover` takes deleted pages out of the lists of open tabs, but never the
page shown (read). For a time range it compares the time of each entry. Our lists store none, and a restored
entry has none until it loads (read), so it stays in the Back menu after a deletion by time. The engine has to take such
entries out itself.

**Addresses with a user name and password.** The saved lists hold them without. `visited(among:)` should name a page
whether or not its address in the history has them.

**Test.** Contract check for both fakes: create with five entries at index 2; back has two, forward has two. Smoke:
visit four loopback pages, go back one, quit, start; both menus are right; Back loads the page; the server log shows no
request for a tab that was not shown.

**Read:** the restore path from `AddRestoredTab` to `NavigationController::Restore`, and the entry format. **Assumed:**
a hidden restored tab loads when the shell shows it, as in Chrome; our tab container must not break that.

**Dependency.** #116 is open; draft #829 holds its work. The engine half does not need it.

## 7. #791: a window close began

**Size S. No patch.** The facade already observes every tab strip (built). Add `TabStripModelObserver::WillCloseAllTabs`
([tab_strip_model_observer.h:596]); it runs before the first tab goes ([tab_strip_model.cc:4017]) (read). Events are
delivered in order, so event 34 `WindowWillClose` arrives before every `TabClosed` of the window.

- **Take the pages inside the notification.** Events reach the shell from a posted task, when the pages are already
  gone. The event therefore carries `closingTabs` with address, title, history and "was active" for each tab. Fill it
  for private windows only.
- **Why not `ArktBrowserWindow::Close()`.** After a leave-site question, `UnloadController::ProcessPendingTabs` closes
  the window without going through it (read).
- **Trap: closing the last tab also calls it**, not only a window close (read). Send the reason, using `closing_all()`
  and `IsClosedByExtension()`, and let the shell decide.
- **Trap: "canceled" does not mean the user stayed.** `CloseAllTabsStopped` reports it whenever a tab's unload handler
  delays the close (read). Do not send an event for it; the existing `CloseCancelled` covers a real Stay. A second
  `WindowWillClose` for the same window is possible, and the later one wins.
- **Trap: who closed it.** See "which window asks" in 5.1.
- **Shell.** `holdClosingPrivateWindow()` takes the pages from the event instead of from tabs that may be gone.
- **Smoke.** Probe extension: `chrome.windows.remove` on a private window with three tabs, one with an unload handler.
  The log shows 34, three times `TabClosed`, `WindowClosed`. `chrome.tabs.remove` on one of three tabs sends no 34.

**Read:** the observer, the close code of the strip and the facade's close reasons. **Assumed:** the history can be read
safely inside this notification. `UnloadController` closes tabs through the same function on every route that was read.

## 8. #790: reopened private windows keep their history

**Size S once #612 and #791 are in. No engine work of its own.**

The issue asks to keep page copies in the same off-the-record profile. That works only while another private window is
open. After the last one closes, Chromium deletes the profile, and a `WebContents` that still points to it is a
use-after-free (assumed). Keeping the profile alive instead would keep the logins too, against #557.

**Recommendation: keep addresses and titles, in memory, in the shell.**

- `ClosedPrivateWindow.pages` holds a history per page instead of an address. The source is `engine.history(of:)` when
  the user closes the window, and event 34 when an extension does.
- Reopening calls the restore of #612 in an off-the-record window.
- Extensions cannot see it, as there is no page. Nothing reaches the disk. The limit of 20 windows stays.
- What is lost against page copies: scroll position, form text and session storage.

**Privacy.** Today the list lives as long as the app. The maintainer chose that in #746 on
2026-11-07 ("for as long as the app runs"), and it stands until there is a new answer. Recommendation: drop the list when
the last private window closes, together with the cookies, as #557 says that nothing survives closing. That would change
what #746 does today, so it is a decision for the maintainer.

**Test.** Swift tests with `InMemoryEngine`; a check that `ClosedPrivateWindow` cannot be encoded.

## 9. Quitting

### 9.1 How Chromium quits on the Mac

`BrowserCrApplication` overrides `terminate:`. Its comment says that `applicationShouldTerminate:` is not supported
([chrome_browser_application_mac.mm:310]) (read). It calls `tryToTerminateApplication` ([app_controller_mac.mm:937]),
which:

1. asks "hold to quit", which Arkt has switched off;
2. returns when a quit is already under way;
3. shows Chromium's downloads alert ([app_controller_mac.mm:1421]);
4. calls `chrome::OnClosingAllBrowsers(true)` and `chrome::CloseAllBrowsersAndQuit()`.

All of this happens inside the call (read). This answers the question left open in #1145: when `quit()` returns,
`isTerminating` is set if a quit began.

### 9.2 #928: Arkt's own question about downloads (size M with #975)

**Facade.** `runningDownloadCount` from `DownloadCoreService::BlockingShutdownCountAllProfiles()`
([download_core_service.h:99]). `quit` makes the two calls of step 4 itself ([application_lifetime_desktop.h:41],
[application_lifetime_desktop.h:64]) and returns `started`, `alreadyQuitting` or `deferred` (called in a nested loop).
Chromium's alert is then never reached (read).

- **Do not cancel the downloads first.** A Stay on a leave-site question would keep the app open with its downloads
  lost. The quit cancels them at the end by itself (read).
- **Do not drop `OnClosingAllBrowsers(true)`**, or the shell never hears that a quit began.
- **Restart in the update banner** must use the same call. `chrome::AttemptRestart` goes through `terminate:` and would
  ask a second time (read). This answers the check noted in #928: yes, as built today the user would be asked twice.
- **One question.** `QuitWarningGate` gets a downloads question. Suggested order: unsaved changes, downloads, "Warn
  before quitting". One quit shows the first that applies.
- **What counts.** Every download in progress, which includes paused ones (read). Not counted: one that waits for the
  user's answer because it looks dangerous or insecure. Such a file is lost in a quit without a question, as in Chrome.
- **Blocked by design.** The alert has to be drawn in `design/alerts-sheets-toasts` and picked first.

**Read:** the app controller, the two calls and the download count. **Assumed:** the other steps of
`tryToTerminateApplication` (first run, Chrome apps) do not matter for Arkt.

### 9.3 #975: Dock, Apple events, logout

The shell can take these itself; no Chromium hook is needed. After launch, install a handler for
`kCoreEventClass`/`kAEQuitApplication` on `NSAppleEventManager`:

- `SystemQuit.isCurrent` (the event has a quit reason): save, then the facade's `quit`, never a question. Do not use
  `terminate:` here: Chromium's downloads alert could hold up the logout.
- Otherwise: `requestQuit()`, the path of Cmd-Q. It covers the unsaved changes of #1069 as well.

**Assumed, test first:** that the Dock and `osascript` arrive as this event; that a handler installed after launch
replaces AppKit's; and that logout continues when the handler returns before the app has ended. If logout needs a
delayed reply, use `suspendCurrentAppleEvent` and resume it when the quit is certain. `SIGTERM` does not come this way
and never asks.

**Smoke.** Loopback download running, "Warn before quitting" on. Quit from the Dock, by `osascript` and by Cmd-Q: one
Arkt alert each time, never Chromium's. Cancel keeps the download. Quit ends the process once. A real logout is a manual
check.

### 9.4 #977: the process stays with a debugging port (size S)

With `--no-startup-window` and a remote debugging port, Chromium takes a keep-alive
([chrome_devtools_manager_delegate.cc:205]) that only DevTools releases (read). That this keeps the process alive after
a quit is not reproduced (assumed). The public
`ChromeDevToolsManagerDelegate::AllowBrowserToClose()` ([chrome_devtools_manager_delegate.h:59]) drops it; the self-test
already uses it (built).

- **Fix.** Call it in `Embedder::OnAppTerminating`. Not in `quit`: a Stay can still cancel the quit there, and a test
  run would lose its keep-alive.
- **Effect without the flag:** none; there is nothing to release (read).
- **Smoke.** The Engine app with `--remote-debugging-port=0`, Cmd-Q: the process ends. Before the fix it stays; record
  both. Repeat with no window open.

**Read:** the keep-alive, and that deleting the last browser during a quit announces the end while this keep-alive is
held. **Assumed:** the same with no window open. The bug itself was inferred in #977 and has not been reproduced.

## 10. For the maintainer

| # | Question | Recommendation |
|---|---|---|
| 1 | Text before a move to another profile: say that Back and Forward are lost too? | Yes, a few words more. |
| 2 | Private windows of one profile share logins until the last closes? | Yes, as Chrome; else no extensions. |
| 3 | Which profile does a new private window belong to? | The profile of the Space in front. |
| 4 | Forget closed private windows when the last private window closes? | Open; recommendation: yes (section 8). The answer in #746 (2026-11-07) is no: "for as long as the app runs". |
| 5 | Ask before closing the last private window cancels a download? | Yes, in the shell (#1268). |
| 6 | Restore only addresses and titles, without scroll position and form text? | Yes (section 6). |
| 7 | An extension closes "its" window: only the pages of its profile go? | Yes; the window stays (4.4). |
| 8 | Does a Blank window stay on the normal profile? | Yes: its sign-ins, but no visit is written (#631). |
| 9 | Import: keep Arc's profiles apart, or all in Default as today? | Offer it once #101 is done (part 3). |
| 10 | How does the Library choose whose history it shows? | Decided 2026-12-27: one profile at a time, with a picker left of the search field. |
| 11 | A page opened from the history of another profile than the Space in front has: where? | Open; built as recommended: in the Space of the picked profile that was shown last, and in the Space in front only when that profile has none. Otherwise the page has the wrong sign-ins and is written to the other history. |

**Decided, no answer needed:** several browsers per window (4.2), from the picked design of 2026-12-25. The risk that is
left: the swap has not been tried. If it fails, the design has to be picked again (end of 4.4). Questions 1, 7
and 9 do not hold up part 1 of #101: nothing of it is visible before part 3.

## 11. Changes to the issues

- #101: three parts as in section 4, and the several browsers per window. Not split into issues yet.
- #975: `applicationShouldTerminate` is not available; replace it with the Apple event handler.
- #790: page copies in the off-the-record profile are not safe after its last window closes; build on #612 and #791.
- #610: add "start in Default" and "refuse moves between profiles".
- #557: "discarded when the last private window of the profile closes".

## 12. Chromium names and paths

All at 156.0.8078.48, and all **read**. Sorted by path. An entry without a name in code style points to a rule, not to
one function.

- `AppController::tryToTerminateApplication`: [chrome/browser/app_controller_mac.mm:937]
- profile of the last main window: [chrome/browser/app_controller_mac.mm:1127]
- downloads alert: [chrome/browser/app_controller_mac.mm:1421]
- `kDestroyProfileOnBrowserClose`: [chrome/browser/browser_features.h:47]
- `BrowserCrApplication terminate:`: [chrome/browser/chrome_browser_application_mac.mm:310]
- `ChromeBrowserMainExtraParts::PostProfileInit`: [chrome/browser/chrome_browser_main_extra_parts.h:41]
- DevTools keep-alive: [chrome/browser/devtools/chrome_devtools_manager_delegate.cc:205]
- `ChromeDevToolsManagerDelegate::AllowBrowserToClose`: [chrome/browser/devtools/chrome_devtools_manager_delegate.h:59]
- `DownloadCoreService::BlockingShutdownCountAllProfiles`: [chrome/browser/download/download_core_service.h:99]
- `chrome.windows.create`, choice of profile: [chrome/browser/extensions/api/tabs/tabs_api.cc:1033]
- `extensions::util::SetIsIncognitoEnabled`: [chrome/browser/extensions/extension_util.cc:187]
- `chrome::CloseAllBrowsersAndQuit`: [chrome/browser/lifetime/application_lifetime_desktop.cc:335]
- `chrome::AttemptRestart`: [chrome/browser/lifetime/application_lifetime_desktop.cc:361]
- `chrome::OnClosingAllBrowsers`: [chrome/browser/lifetime/application_lifetime_desktop.cc:469]
- `BrowserCloseManager::TryToCloseBrowsers`: [chrome/browser/lifetime/browser_close_manager.cc:90]
- `DeleteProfileHelper::MaybeScheduleProfileForDeletion`: [chrome/browser/profiles/delete_profile_helper.cc:109]
- folder removed at the next start: [chrome/browser/profiles/delete_profile_helper.cc:247]
- `ScopedProfileKeepAlive`: [chrome/browser/profiles/keep_alive/scoped_profile_keep_alive.h:28]
- off-the-record profiles that may have windows: [chrome/browser/profiles/profile.cc:123]
- no extensions in other off-the-record profiles: [chrome/browser/profiles/profile.h:92]
- `Profile::IsOffTheRecord`: [chrome/browser/profiles/profile.h:222]
- `Profile::GetPrimaryOTRProfile`: [chrome/browser/profiles/profile.h:264]
- `Profile::GetOriginalProfile`: [chrome/browser/profiles/profile.h:280]
- one second for renderer processes: [chrome/browser/profiles/profile_destroyer.cc:37]
- `ProfileDestroyer::DestroyOTRProfileImmediately`: [chrome/browser/profiles/profile_destroyer.cc:176]
- profile deleted in any case: [chrome/browser/profiles/profile_destroyer.cc:445]
- `ProfileImpl::GetOffTheRecordProfile`: [chrome/browser/profiles/profile_impl.cc:1063]
- `ProfileManager::GetProfile`: [chrome/browser/profiles/profile_manager.cc:792]
- `ProfileManager::CreateProfileAsync`: [chrome/browser/profiles/profile_manager.cc:835]
- allowed profile paths: [chrome/browser/profiles/profile_manager.cc:993]
- `ProfileManager::GetProfileByPath`: [chrome/browser/profiles/profile_manager.cc:1007]
- `ProfileManager::CreateMultiProfileAsync`: [chrome/browser/profiles/profile_manager.cc:1037]
- `ProfileManager::GetDeleteProfileHelper`: [chrome/browser/profiles/profile_manager.cc:1977]
- `ProfileManagerObserver`, no off-the-record calls: [chrome/browser/profiles/profile_manager_observer.h:21]
- `ProfileObserver::OnOffTheRecordProfileCreated`: [chrome/browser/profiles/profile_observer.h:20]
- `ProfileObserver::OnProfileWillBeDestroyed`: [chrome/browser/profiles/profile_observer.h:31]
- closed-tab service, no private profiles: [chrome/browser/sessions/tab_restore_service_factory.cc:22]
- `Browser`, one profile for its life: [chrome/browser/ui/browser.h:102]
- `BrowserActiveStateManager::DidBecomeActive`:
  [chrome/browser/ui/browser_active_state_manager/browser_active_state_manager.cc:52]
- `BrowserActiveStateManager::DidBecomeInactive`:
  [chrome/browser/ui/browser_active_state_manager/browser_active_state_manager.cc:60]
- `BrowserManagerService`, last private browser gone: [chrome/browser/ui/browser_manager_service.cc:161]
- load only when visible: [chrome/browser/ui/browser_tabrestore.cc:113]
- `AddRestoredTab`: [chrome/browser/ui/browser_tabrestore.cc:268]
- `BrowserWindow::ConfirmBrowserCloseWithPendingDownloads`: [chrome/browser/ui/browser_window.h:384]
- `BrowserCollection::FindBrowserWithWindow`: [chrome/browser/ui/browser_window/internal/browser_collection.cc:82]
- `CreateBrowserWindow`, the check: [chrome/browser/ui/browser_window/internal/create_browser_window_non_android.cc:142]
- `BrowserWindowInterface::GetProfile`: [chrome/browser/ui/browser_window/public/browser_window_interface.h:95]
- `CreateBrowserWindow`: [chrome/browser/ui/browser_window/public/create_browser_window.h:246]
- `GetBrowserWindowCreationStatusForProfile`: [chrome/browser/ui/browser_window/public/create_browser_window.h:273]
- picker skipped with `--no-startup-window`: [chrome/browser/ui/startup/startup_browser_creator.cc:997]
- profile at start: [chrome/browser/ui/startup/startup_browser_creator.cc:1606]
- `--profile-directory`: [chrome/browser/ui/startup/startup_browser_creator.cc:1635]
- `TabModel::OnAddedToModel`: [chrome/browser/ui/tabs/tab_model.cc:79]
- `TabStripModel`, insert a detached tab: [chrome/browser/ui/tabs/tab_strip_model.cc:360]
- `WillCloseAllTabs` is sent: [chrome/browser/ui/tabs/tab_strip_model.cc:4017]
- `TabStripModel::closing_all`: [chrome/browser/ui/tabs/tab_strip_model.h:258]
- `TabStripModelObserver::WillCloseAllTabs`: [chrome/browser/ui/tabs/tab_strip_model_observer.h:596]
- `TabStripModelObserver::CloseAllTabsStopped`: [chrome/browser/ui/tabs/tab_strip_model_observer.h:597]
- `ToolbarActionsModel::ShouldAddExtension`: [chrome/browser/ui/toolbar/toolbar_actions_model.cc:344]
- `ToolbarActionsModel::IncognitoPopulate`: [chrome/browser/ui/toolbar/toolbar_actions_model.cc:674]
- `UnloadController::ResetBeforeUnloadForShutdown`: [chrome/browser/ui/unload_controller.cc:524]
- `UnloadController::RunBeforeUnloadForShutdown`: [chrome/browser/ui/unload_controller.cc:499]
- `UnloadController::ProcessPendingTabs`: [chrome/browser/ui/unload_controller.cc:745]
- `ContentSerializedNavigationBuilder`: [components/sessions/content/content_serialized_navigation_builder.cc:73]
- `sessions::SerializedNavigationEntry`: [components/sessions/core/serialized_navigation_entry.h:34]
- `NavigationControllerImpl::Restore`: [content/browser/renderer_host/navigation_controller_impl.cc:899]
- `NavigationController::Restore`: [content/public/browser/navigation_controller.h:473]
- `NavigationEntry::GetURL`: [content/public/browser/navigation_entry.h:72]
- `NavigationEntry::GetVirtualURL`: [content/public/browser/navigation_entry.h:100]
- `content::WebContents`: [content/public/browser/web_contents.h:179]
- `extensions::util::CanBeIncognitoEnabled`: [extensions/browser/extension_util.cc:109]
- `extensions::util::IsIncognitoEnabled`: [extensions/browser/extension_util.cc:115]
- `blink::kMaxSessionHistoryEntries`: [third_party/blink/public/common/history/session_history_constants.h:11]
- `blink::PageState`: [third_party/blink/public/common/page_state/page_state.h:30]
- `ui::BaseWindow::GetNativeWindow`: [ui/base/base_window.h:41]
- `ui::BaseWindow::Show`: [ui/base/base_window.h:56]
- `ui::BaseWindow::ShowInactive`: [ui/base/base_window.h:66]
- `ui::BaseWindow::Activate`: [ui/base/base_window.h:74]

[browser_tabrestore.cc:113]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/browser_tabrestore.cc#L113
[profile_manager_observer.h:21]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_manager_observer.h#L21
[app_controller_mac.mm:1127]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/app_controller_mac.mm#L1127
[app_controller_mac.mm:1421]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/app_controller_mac.mm#L1421
[app_controller_mac.mm:937]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/app_controller_mac.mm#L937
[application_lifetime_desktop.h:41]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/lifetime/application_lifetime_desktop.h#L41
[application_lifetime_desktop.h:64]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/lifetime/application_lifetime_desktop.h#L64
[browser_collection.cc:82]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/browser_window/internal/browser_collection.cc#L82
[browser_manager_service.cc:161]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/browser_manager_service.cc#L161
[browser_tabrestore.cc:268]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/browser_tabrestore.cc#L268
[chrome_browser_application_mac.mm:310]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/chrome_browser_application_mac.mm#L310
[chrome_devtools_manager_delegate.cc:205]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/devtools/chrome_devtools_manager_delegate.cc#L205
[chrome_devtools_manager_delegate.h:59]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/devtools/chrome_devtools_manager_delegate.h#L59
[content_serialized_navigation_builder.cc:73]: https://github.com/chromium/chromium/blob/156.0.8078.48/components/sessions/content/content_serialized_navigation_builder.cc#L73
[create_browser_window.h:246]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/browser_window/public/create_browser_window.h#L246
[create_browser_window.h:273]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/browser_window/public/create_browser_window.h#L273
[delete_profile_helper.cc:109]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/delete_profile_helper.cc#L109
[delete_profile_helper.cc:247]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/delete_profile_helper.cc#L247
[download_core_service.h:99]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/download/download_core_service.h#L99
[extension_util.cc:109]: https://github.com/chromium/chromium/blob/156.0.8078.48/extensions/browser/extension_util.cc#L109
[extension_util.cc:115]: https://github.com/chromium/chromium/blob/156.0.8078.48/extensions/browser/extension_util.cc#L115
[extension_util.cc:187]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/extensions/extension_util.cc#L187
[navigation_controller.h:473]: https://github.com/chromium/chromium/blob/156.0.8078.48/content/public/browser/navigation_controller.h#L473
[page_state.h:30]: https://github.com/chromium/chromium/blob/156.0.8078.48/third_party/blink/public/common/page_state/page_state.h#L30
[profile.cc:123]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile.cc#L123
[profile.h:264]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile.h#L264
[profile_destroyer.cc:37]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_destroyer.cc#L37
[profile_destroyer.cc:445]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_destroyer.cc#L445
[profile_manager.cc:1007]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_manager.cc#L1007
[profile_manager.cc:1037]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_manager.cc#L1037
[profile_manager.cc:835]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_manager.cc#L835
[profile_manager.cc:993]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_manager.cc#L993
[profile_observer.h:20]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_observer.h#L20
[startup_browser_creator.cc:1606]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/startup/startup_browser_creator.cc#L1606
[startup_browser_creator.cc:1635]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/startup/startup_browser_creator.cc#L1635
[startup_browser_creator.cc:997]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/startup/startup_browser_creator.cc#L997
[tab_restore_service_factory.cc:22]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/sessions/tab_restore_service_factory.cc#L22
[tab_strip_model.cc:360]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/tabs/tab_strip_model.cc#L360
[tab_strip_model.cc:4017]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/tabs/tab_strip_model.cc#L4017
[tab_strip_model_observer.h:596]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/tabs/tab_strip_model_observer.h#L596
[tabs_api.cc:1033]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/extensions/api/tabs/tabs_api.cc#L1033
[unload_controller.cc:499]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/unload_controller.cc#L499
[browser_close_manager.cc:90]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/lifetime/browser_close_manager.cc#L90
[chrome/browser/ui/browser_tabrestore.cc:268]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/browser_tabrestore.cc#L268
[chrome/browser/ui/browser_tabrestore.cc:113]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/browser_tabrestore.cc#L113
[chrome/browser/app_controller_mac.mm:937]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/app_controller_mac.mm#L937
[chrome/browser/app_controller_mac.mm:1421]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/app_controller_mac.mm#L1421
[chrome/browser/app_controller_mac.mm:1127]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/app_controller_mac.mm#L1127
[chrome/browser/chrome_browser_application_mac.mm:310]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/chrome_browser_application_mac.mm#L310
[chrome/browser/lifetime/application_lifetime_desktop.cc:469]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/lifetime/application_lifetime_desktop.cc#L469
[chrome/browser/lifetime/application_lifetime_desktop.cc:335]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/lifetime/application_lifetime_desktop.cc#L335
[chrome/browser/lifetime/application_lifetime_desktop.cc:361]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/lifetime/application_lifetime_desktop.cc#L361
[chrome/browser/lifetime/browser_close_manager.cc:90]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/lifetime/browser_close_manager.cc#L90
[chrome/browser/ui/browser_active_state_manager/browser_active_state_manager.cc:52]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/browser_active_state_manager/browser_active_state_manager.cc#L52
[chrome/browser/ui/browser_active_state_manager/browser_active_state_manager.cc:60]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/browser_active_state_manager/browser_active_state_manager.cc#L60
[chrome/browser/ui/browser_window/internal/browser_collection.cc:82]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/browser_window/internal/browser_collection.cc#L82
[chrome/browser/ui/browser_manager_service.cc:161]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/browser_manager_service.cc#L161
[chrome/browser/ui/browser_window/public/create_browser_window.h:246]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/browser_window/public/create_browser_window.h#L246
[chrome/browser/ui/browser_window/public/create_browser_window.h:273]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/browser_window/public/create_browser_window.h#L273
[chrome/browser/devtools/chrome_devtools_manager_delegate.h:59]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/devtools/chrome_devtools_manager_delegate.h#L59
[chrome/browser/devtools/chrome_devtools_manager_delegate.cc:205]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/devtools/chrome_devtools_manager_delegate.cc#L205
[chrome/browser/download/download_core_service.h:99]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/download/download_core_service.h#L99
[chrome/browser/browser_features.h:47]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/browser_features.h#L47
[chrome/browser/extensions/api/tabs/tabs_api.cc:1033]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/extensions/api/tabs/tabs_api.cc#L1033
[chrome/browser/extensions/extension_util.cc:187]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/extensions/extension_util.cc#L187
[extensions/browser/extension_util.cc:109]: https://github.com/chromium/chromium/blob/156.0.8078.48/extensions/browser/extension_util.cc#L109
[extensions/browser/extension_util.cc:115]: https://github.com/chromium/chromium/blob/156.0.8078.48/extensions/browser/extension_util.cc#L115
[chrome/browser/ui/toolbar/toolbar_actions_model.cc:344]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/toolbar/toolbar_actions_model.cc#L344
[chrome/browser/ui/toolbar/toolbar_actions_model.cc:674]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/toolbar/toolbar_actions_model.cc#L674
[chrome/browser/profiles/profile.h:264]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile.h#L264
[chrome/browser/profiles/profile.cc:123]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile.cc#L123
[chrome/browser/profiles/profile_impl.cc:1063]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_impl.cc#L1063
[chrome/browser/profiles/profile_destroyer.cc:176]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_destroyer.cc#L176
[chrome/browser/profiles/profile_destroyer.cc:37]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_destroyer.cc#L37
[chrome/browser/profiles/profile_destroyer.cc:445]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_destroyer.cc#L445
[chrome/browser/profiles/profile_manager.cc:792]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_manager.cc#L792
[chrome/browser/profiles/profile_manager.cc:835]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_manager.cc#L835
[chrome/browser/profiles/profile_manager.cc:993]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_manager.cc#L993
[chrome/browser/profiles/profile_manager.cc:1007]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_manager.cc#L1007
[chrome/browser/profiles/profile_manager.cc:1037]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_manager.cc#L1037
[chrome/browser/profiles/profile_manager.cc:1977]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_manager.cc#L1977
[chrome/browser/profiles/delete_profile_helper.cc:109]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/delete_profile_helper.cc#L109
[chrome/browser/profiles/delete_profile_helper.cc:247]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/delete_profile_helper.cc#L247
[chrome/browser/profiles/profile_manager_observer.h:21]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_manager_observer.h#L21
[chrome/browser/profiles/profile_observer.h:20]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_observer.h#L20
[chrome/browser/profiles/profile_observer.h:31]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_observer.h#L31
[chrome/browser/profiles/keep_alive/scoped_profile_keep_alive.h:28]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/keep_alive/scoped_profile_keep_alive.h#L28
[chrome/browser/sessions/tab_restore_service_factory.cc:22]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/sessions/tab_restore_service_factory.cc#L22
[chrome/browser/ui/startup/startup_browser_creator.cc:1606]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/startup/startup_browser_creator.cc#L1606
[chrome/browser/ui/startup/startup_browser_creator.cc:1635]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/startup/startup_browser_creator.cc#L1635
[chrome/browser/ui/startup/startup_browser_creator.cc:997]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/startup/startup_browser_creator.cc#L997
[chrome/browser/ui/tabs/tab_model.cc:79]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/tabs/tab_model.cc#L79
[chrome/browser/ui/tabs/tab_strip_model.cc:360]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/tabs/tab_strip_model.cc#L360
[chrome/browser/ui/tabs/tab_strip_model.cc:4017]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/tabs/tab_strip_model.cc#L4017
[chrome/browser/ui/tabs/tab_strip_model.h:258]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/tabs/tab_strip_model.h#L258
[chrome/browser/ui/tabs/tab_strip_model_observer.h:596]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/tabs/tab_strip_model_observer.h#L596
[chrome/browser/ui/tabs/tab_strip_model_observer.h:597]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/tabs/tab_strip_model_observer.h#L597
[chrome/browser/ui/unload_controller.cc:499]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/unload_controller.cc#L499
[chrome/browser/ui/unload_controller.cc:745]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/unload_controller.cc#L745
[components/sessions/core/serialized_navigation_entry.h:34]: https://github.com/chromium/chromium/blob/156.0.8078.48/components/sessions/core/serialized_navigation_entry.h#L34
[components/sessions/content/content_serialized_navigation_builder.cc:73]: https://github.com/chromium/chromium/blob/156.0.8078.48/components/sessions/content/content_serialized_navigation_builder.cc#L73
[content/public/browser/navigation_controller.h:473]: https://github.com/chromium/chromium/blob/156.0.8078.48/content/public/browser/navigation_controller.h#L473
[content/browser/renderer_host/navigation_controller_impl.cc:899]: https://github.com/chromium/chromium/blob/156.0.8078.48/content/browser/renderer_host/navigation_controller_impl.cc#L899
[third_party/blink/public/common/page_state/page_state.h:30]: https://github.com/chromium/chromium/blob/156.0.8078.48/third_party/blink/public/common/page_state/page_state.h#L30
[third_party/blink/public/common/history/session_history_constants.h:11]: https://github.com/chromium/chromium/blob/156.0.8078.48/third_party/blink/public/common/history/session_history_constants.h#L11
[chrome/browser/ui/browser.h:102]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/browser.h#L102
[chrome/browser/ui/browser_window.h:384]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/browser_window.h#L384
[chrome/browser/ui/browser_window/public/browser_window_interface.h:95]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/browser_window/public/browser_window_interface.h#L95
[chrome/browser/profiles/profile.h:222]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile.h#L222
[chrome/browser/profiles/profile.h:280]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile.h#L280
[chrome/browser/profiles/profile.h:92]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile.h#L92
[chrome/browser/chrome_browser_main_extra_parts.h:41]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/chrome_browser_main_extra_parts.h#L41
[ui/base/base_window.h:41]: https://github.com/chromium/chromium/blob/156.0.8078.48/ui/base/base_window.h#L41
[content/public/browser/web_contents.h:179]: https://github.com/chromium/chromium/blob/156.0.8078.48/content/public/browser/web_contents.h#L179
[content/public/browser/navigation_entry.h:72]: https://github.com/chromium/chromium/blob/156.0.8078.48/content/public/browser/navigation_entry.h#L72
[content/public/browser/navigation_entry.h:100]: https://github.com/chromium/chromium/blob/156.0.8078.48/content/public/browser/navigation_entry.h#L100
[ui/base/base_window.h:56]: https://github.com/chromium/chromium/blob/156.0.8078.48/ui/base/base_window.h#L56
[ui/base/base_window.h:74]: https://github.com/chromium/chromium/blob/156.0.8078.48/ui/base/base_window.h#L74
[ui/base/base_window.h:66]: https://github.com/chromium/chromium/blob/156.0.8078.48/ui/base/base_window.h#L66
[profile.h:92]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile.h#L92
[profile_impl.cc:1063]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/profiles/profile_impl.cc#L1063
[chrome/browser/ui/browser_window/internal/create_browser_window_non_android.cc:142]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/browser_window/internal/create_browser_window_non_android.cc#L142
[create_browser_window_non_android.cc:142]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/browser_window/internal/create_browser_window_non_android.cc#L142
[chrome/browser/ui/unload_controller.cc:524]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/unload_controller.cc#L524
[unload_controller.cc:524]: https://github.com/chromium/chromium/blob/156.0.8078.48/chrome/browser/ui/unload_controller.cc#L524
