# Engine briefs: pages, links, media and privacy

Build-ready briefs for #114, #613, #616, #630, #650, #117, #646 and #645, written on 2026-12-25 while no engine build
was possible. Nothing here was compiled or run. Each brief says what was read and what is assumed; turn an assumption
into a smoke result before building on it.

All Chromium links are at our pin, `156.0.8078.48`. Overlay means `engine/arkt/browser`, facade means `engine/arkt/api`.
The background is `docs/plans/2026-11-07-engine-connector-design.md`.

## 1. Summary

**By reading, seven of the eight issues need no Chromium patch.** The external protocol dialog (#114) needs the hook
already planned for batch E3b, or a seam named for tests. Boosts (#645) may need one line if their first check fails.

| Order | Work | Issue | Size | Patch | Waits for |
|---|---|---|---|---|---|
| 1 | Try the auto Picture in Picture flag (no code) | #117 | S | none | nothing |
| 2 | Developer commands | #630 | S | none | nothing |
| 3 | Third-party cookies, and the preferences bridge | #616 | S | none | nothing |
| 4 | Camera and microphone state | #117 | S | none | nothing |
| 5 | Full screen hint and Esc | #613 | M | none | nothing |
| 6 | Cmd-Opt-click, and the Opt-click check | #114 | S | none | nothing |
| 7 | Region capture | #646 | S | none | nothing |
| 8 | Full page capture | #646 | M | none | 7 |
| 9 | Pinned-site previews (mail, calendar) | #650 | M | none | nothing |
| 10 | Auto Picture in Picture | #117 | M | none | 1, and the preferences bridge from 3 |
| 11 | Boosts: CSS first, then scripts and the picker | #645 | L | none, or 1 line | its first check |
| 12 | External protocol "always allow" | #114 | M | 0 or 1 hunk | batch E3b |
| - | Safe Browsing row | #616 | S | none | a decision about an API key |
| - | Link previews with a snapshot | #650 | M | none | a decision about network requests |
| - | Window drag from the page top | #114 | S | none | shell only, no engine work |

Sizes: S is up to a day of engine work, M is two to four days, L is a week or more, each with its smoke run. They are
estimates.

### Decisions needed from the maintainer

1. **Safe Browsing key (#616).** Without a Google API key the threat lists never download, so the setting would do
   nothing. Get a key (its terms and quota were not read), or leave the row out.
2. **Link previews (#650).** The design promises "Nothing is fetched for a preview", but a picture of a link's target
   has to load that target. The two cannot both hold.
3. **Boosts in private windows (#645).** The route below can run in them. Proposed default: off.
4. **Full page capture in private windows (#646).** The recommended service does not exist for private profiles.
   Proposed: region capture only there.
5. **JavaScript Boosts in the first release (#645),** still open in the design. Proposed: CSS first.

## 2. Rules for every brief

- **Facade.** Additive only, protocols and enums, both header copies byte-identical. The last event kind on main is
  `InstalledExtensionsChanged = 33`; take the next free number when you land, because these briefs land one by one.
  The names below are proposals.
- **Threading.** Everything here runs on the UI thread. Events are posted, completions never run inside the call, and
  a call that can arrive in a nested run loop goes through `RunOrDefer`. Keep a `WebContents` only as a `WeakPtr`
  across any asynchronous step, and check it again in the reply.
- **Observers.** Remove each one in the facade's teardown, before the profile goes away.
- **Private windows.** Profile-wide calls act on the profile the engine started with. State for each new setting what a
  private window does.
- **Little Arkt.** Each tab feature works there or declines cleanly.
- **Swift side.** New calls go into `EngineAPI` with a default that does nothing, then into `InMemoryEngine`,
  `FakeEngineKit` and `ChromiumEngineKit`. Shell work can start against the fakes.
- **Smoke.** Add each command to `runCommand:onTab:` in `engine/arkt/api/arkt_selftest_embedder.mm` and drive it from a
  page title over `engine/tools/cdp.mjs`. Launch with a throwaway `--user-data-dir` and `--use-mock-keychain`. Real
  key presses matter for #613 and #114: use the runner's key senders, not script events.

## 3. Developer commands (#630)

**Result:** no patch. All three commands use public calls.

**Clear cookies or cache, then reload**

- Get the remover with `BrowserContext::GetBrowsingDataRemover()` and call
  [`BrowsingDataRemover::RemoveWithFilterAndReply`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_remover.h#240).
- Filter with [`BrowsingDataFilterBuilder::Create`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_filter_builder.h#69)`(Mode::kDelete)`
  and [`AddRegisterableDomain`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_filter_builder.h#90). `AddOrigin` does not work for
  cookies. Use the registrable domain, or the host itself for localhost and IP addresses.
- Cookies: `DATA_TYPE_COOKIES`, with `DATA_TYPE_AVOID_CLOSING_CONNECTIONS` so other tabs keep their connections.
- Cache: `DATA_TYPE_CACHE`, plus `DATA_TYPE_CACHE_STORAGE` if a service worker's cache should go too.
- Origin type: `ORIGIN_TYPE_UNPROTECTED_WEB`.
- Reload from the completion: `ReloadType::NORMAL` after cookies, `ReloadType::BYPASSING_CACHE` after cache.

**Network panel**

- Call the [`DevToolsWindow::OpenDevToolsWindow`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/devtools/devtools_window.h#154) overload that takes
  `DevToolsOptions`, with `DevToolsOptions("network")`. The value becomes `&panel=network` in the
  [DevTools address](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/devtools/devtools_window.cc#1463).

**Facade:** `clearSiteCookiesAndReload(completion:)`, `clearSiteCacheAndReload(completion:)` and
`openNetworkInspector()` on the tab. No event.

**Traps**

- The panel applies only when the DevTools window is created. If DevTools is already open for the tab, it stays on its
  current panel. Accept this in the first version.
- The remover works for the whole site: cookies on `a.example.com` and `b.example.com` both go. The menu text should
  say "site".
- The tab may have moved to another site before the reply. Reload only if the registrable domain is still the same.
- Decline on `chrome://`, extension and `file:` pages.

**Smoke:** a loopback page sets a cookie and logs the `Cookie` header it receives. Clear, then expect the reload without
it, and a cookie of a second host still present. For the cache, count server hits on a resource with a long
`max-age`. For the panel, check that the DevTools address contains `panel=network`.

**Shell:** three items under View > Developer, enabled only on http(s) pages (Network Inspector everywhere).

**Read:** all calls above. **Assumed:** `network` is the panel's id in the DevTools front end.

## 4. Third-party cookies and Safe Browsing (#616)

**Result:** no patch. Cookies can ship now. Safe Browsing needs a decision first.

**Cookies**

- Pref: [`prefs::kCookieControlsMode`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/content_settings/core/common/pref_names.h#19). Block is
  [`CookieControlsMode`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/content_settings/core/browser/cookie_settings.h#41)`::kBlockThirdParty` (1), allow is
  `kIncognitoOnly` (2).
- Chromium's default is `kIncognitoOnly`; the design wants block. Set the default on the profile's prefs with
  `SetDefaultPrefValue` in `ArktBrowserMainExtraParts::PostProfileInit`, as `PreProfileInit` already does for local
  state. A user's own choice then still wins, and reset is `ClearPref`.
- `CookieSettings` observes the pref, so a change applies without a relaunch. Private windows always block third-party
  cookies, whatever the switch says.
- Per-site exceptions exist when a design asks for them:
  [`SetThirdPartyCookieSetting`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/content_settings/core/browser/cookie_settings.h#132) and
  `ResetThirdPartyCookieSetting`.

**Safe Browsing**

- [`GetSafeBrowsingState`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/safe_browsing/core/common/safe_browsing_prefs.h#439) and
  [`SetSafeBrowsingState`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/safe_browsing/core/common/safe_browsing_prefs.h#448) cover Enhanced, Standard and
  No protection. The service observes the prefs and applies a change at once.
- **The lists need a key.** `google_api_key` is empty by default, and Chromium then sends the placeholder
  ["dummytoken"](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/google_apis/default_api_keys.h#19). On 2026-12-25 Google's v4 and v5 endpoints both refused that
  placeholder with HTTP 400, "API key not valid". The `out/Arkt` arguments in `engine/README.md` set no key.
- Until there is one, do not enable the row. [`google_apis::HasAPIKeyConfigured`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/google_apis/google_api_keys.h#72) tells
  the shell whether to.
- A key goes in as the GN argument `google_api_key` or the `GOOGLE_API_KEY` environment variable. It is a credential:
  it never goes into this repository.
- Several further lists sync only in Chrome-branded builds, so Arkt has less coverage than Chrome even with a key.

**Facade:** `blocksThirdPartyCookies` (read and write), `safeBrowsingLevel` (read and write), `safeBrowsingAvailable`
and `...IsManaged` for each, on the engine, next to `downloadPromptsForLocation`. No event is needed while Settings is
the only writer.

**Traps**

- `SetDefaultPrefValue` must run before the first page loads. `PostProfileInit` is early enough by reading; confirm it.
- When a policy manages a pref, the write does nothing. Show the row dimmed.

**Smoke:** a page on `127.0.0.1` embeds a frame from `localhost` that sets a `SameSite=None; Secure` cookie (over https,
or it is refused for another reason). Expect it missing with the switch on and present after switching off, with no
relaunch. Restart with the same profile and read the value back.

**Shell:** two rows in Settings > Privacy; both join "Reset all settings" (#617). This also creates the engine
preferences bridge of `docs/design/settings.md`, section 8, which brief 7 reuses.

**Read:** the prefs, defaults, observers and key handling. **Assumed:** the maintainer's real build has no key either;
its `args.gn` and environment were not checked.

## 5. Full screen (#613)

**Result:** no patch. Holding Esc is already in Chromium and on by default. The issue is smaller than planned.

**What Chromium does today**

- `BrowserWebContentsDelegate::PreHandleKeyboardEvent` hands page keys to
  [`ExclusiveAccessManager::HandleUserKeyEvent`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/exclusive_access/exclusive_access_manager.cc#196)
  before it asks our window.
- In window full screen, one Esc goes on to the page. Holding it for
  [1.5 seconds](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/exclusive_access/exclusive_access_manager.cc#30) calls
  [`FullscreenController::HandleUserHeldEscape`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/exclusive_access/fullscreen_controller.cc#474), which
  exits.
- In HTML element full screen (a video), one Esc exits. That is the behavior the issue wants to keep.
- The feature is
  [`kPressAndHoldEscToExitBrowserFullscreen`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/ui_features.cc#213).

**What to build**

1. **Hint.** `ArktExclusiveAccessContext::UpdateExclusiveAccessBubble` (`arkt_browser_window_parts.mm`) is a stub.
   Chromium calls it on entry from
   [`WindowFullscreenStateChanged`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/exclusive_access/fullscreen_controller.cc#384), again 0.5 s into a
   held Esc, and with an empty type when the hint should go. Forward it as an event. The same event carries the
   pointer lock hint (BH-176).
2. **Double Esc.** Detect it in `ArktBrowserWindow::PreHandleKeyboardEvent`, which sees every page Esc in window full
   screen. The unhandled-key path does not: a page that uses Esc keeps it. Return `NOT_HANDLED` so the page still gets
   both presses, then post the exit.
3. **Focus outside the page.** No page key event arrives when the sidebar or a shell field has focus. The shell handles
   hold and double Esc there, and calls the same exit.
4. **New windows.** The shell enters full screen for a window created from a full screen one (BH-171).

**Facade:** event `ExclusiveAccessChanged` with the kind (none, window full screen, page full screen, pointer lock,
keyboard lock) and the origin; `exitFullScreen()` on the browser, through `ExclusiveAccessManager::ExitExclusiveAccess`
for page full screen and `toggleFullScreen:` for the window.

**Traps**

- **Do not add a second hold timer for page focus.** Chromium's would run as well.
- **The hold timer stops only on a key-up that reaches `HandleUserKeyEvent`.** If a tap of Esc moves the focus off the
  page before the key-up, full screen could exit 1.5 s later. Test every Esc owner: Peek, find bar, command bar.
- Ignore key-downs with auto-repeat when counting a double Esc, or a hold counts as a double.
- Always run the hint's hide callback, once. The stub answers `kNotShown` now; keep that for a window without a host.
- `HandleUserKeyEvent` can destroy the manager while it runs. Post the exit; never call it from the key path.
- An Esc that exits full screen must not also stop the page. Add full screen as an owner in
  `ShellWindowController.escapeStopsLoading`.

**Smoke:** with real key events on a page that logs `keydown`: one Esc (page logs it, still full screen), hold 2 s
(exits), two quick presses (exits, page logs both), the same on a page that calls `preventDefault()`, one Esc in video
full screen (exits the video only), and one tap for each Esc owner followed by 2 s of waiting (still full screen).

**Shell:** the hint as a toast with a Reduce Motion variant, Fn-F, the owner order above, and new windows.

**Read:** the whole key path, both controllers and our stub. **Assumed:** AppKit's own full screen Esc handling does not
get in first on our `NSWindow`; the first smoke case answers it.

## 6. Links (#114)

### 6.1 Opt-click (BH-164)

**Result:** nothing to build. An Opt-click already downloads the link: the renderer sends it to
[the download path](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/renderer/render_frame_impl.cc#5834) directly, so neither patch 0008 nor 0009 sees it. Our
downloads UI should show it. Add a smoke case with a real Opt-click.

### 6.2 Cmd-Opt-click

**A gap found while reading.** Chromium maps Cmd-Opt-click to
[`NEW_SPLIT_VIEW`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/ui/base/window_open_disposition_utils.cc#28). Patch 0009's hook ignores that value, so Chromium
[makes a split in its own tab strip](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/navigator/browser_navigator.cc#1008), which the shell knows
nothing about. Later Cmd-Opt-clicks in that tab then
[navigate the other half](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/browser_web_contents_delegate/browser_web_contents_delegate.cc#555) before
our hook runs.

- Add `NEW_SPLIT_VIEW` to the switch in `ShouldDropLinkOpenedFromTab`, to `ModifierFlagsForDisposition` in the facade
  (Command and Option), and to `EngineDisposition` in Swift.
- The shell opens the link in its own Split View and always answers "cancel". An answer of "navigate" would make
  Chromium's split again, so the facade should treat it as "open a background tab" for this value.
- Links the hook filters out (not http(s), or not a user's click) still reach Chromium's split. Check whether they need
  the same handling.

### 6.3 External protocol "always allow" (BH-169)

**Result:** storage is free; the dialog needs work.

- [`ExternalProtocolHandler::SetBlockState`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/external_protocol/external_protocol_handler.cc#470) stores
  the choice per site and scheme in the profile, and
  [`GetBlockState`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/external_protocol/external_protocol_handler.cc#390) already honors it.
- Only a trustworthy origin may be remembered
  ([`MayRememberAllowDecisionsForThisOrigin`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/external_protocol/external_protocol_handler.cc#383)), so
  hide the checkbox on plain http pages.
- Launch with [`LaunchUrlWithoutSecurityCheck`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/external_protocol/external_protocol_handler.cc#614).

| Way to draw the dialog | Patch | Cost |
|---|---|---|
| **Hook in [`RunExternalProtocolDialog`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/views/external_protocol_dialog.cc#95) (recommended)** | 1 hunk, planned in E3b | gets every argument |
| [`SetDelegateForTesting`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/external_protocol/external_protocol_handler.h#101) | none | a test seam; it does not pass the initiating document, and our delegate must also take over the block state and launch steps |

**Facade:** event `ExternalProtocolRequested` with tab, request id, app name, scheme, origin and `mayRemember`;
`respondToExternalProtocol(_:open:remember:)`; a list and a remove call for the saved pairs.

**Traps:** the request comes back from a worker, so the tab may be gone. Cancel it on navigation and on close. Ignore
clicks for a moment after the dialog appears, as Chromium's dialogs do, so a page cannot steal one.

**Smoke:** register a test scheme for a small test app; ask once, choose "always", and expect the second link to open
without asking. A second site must still ask.

### 6.4 Window drag from the top of the page (BH-168)

**Result:** shell only. Watch for a mouse-down in the top strip of the page, wait for a small drag distance, then call
`performWindowDragWithEvent:`. Holding Cmd opts out, and it is off in full screen.

A transparent view over the strip is the wrong tool: the page under it would lose hover and clicks. Watch the event in
the window's `sendEvent:` instead, and pass it on when no drag starts. This is a design suggestion and was not tried.
The hard case is a page control that uses dragging itself, such as a slider at the top of the page.

**Read:** the disposition mapping, both hooks, the protocol handler and its dialog. **Assumed:** the download from 6.1
shows up in our list.

## 7. Media (#117)

### 7.1 Camera and microphone state (BH-189)

**Result:** no patch, and independent of Picture in Picture.

- Observe
  [`MediaStreamCaptureIndicator::Observer`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/media/webrtc/media_stream_capture_indicator.h#54), reached
  through
  [`MediaCaptureDevicesDispatcher::GetMediaStreamCaptureIndicator`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/media/webrtc/media_capture_devices_dispatcher.h#149).
- `IsCapturingVideo` and `IsCapturingAudio` give the state for a new handle;
  [`StopMediaCapturing`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/media/webrtc/media_stream_capture_indicator.h#117) is there for a later Stop
  button.

**Facade:** event `CaptureStateChanged` and `isUsingCamera`, `isUsingMicrophone` on the tab.

**Traps:** the observer list checks at shutdown that it is empty, so remove ours before that. Callbacks may name a
`WebContents` without a tab handle, such as a DevTools window or a page inside another: ignore it or map it to its tab.

**Smoke:** `--use-fake-device-for-media-stream --use-fake-ui-for-media-stream`, a page that starts and stops each
device, and closing the tab while both are on.

### 7.2 Auto Picture in Picture (BH-183, BH-185 to BH-188)

**Result:** no patch so far, but **Chromium's default does not cover ordinary videos.**

[`AutoPictureInPictureTabHelper`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/tab_helpers.cc#289) is attached to each tab and follows our tab
strip. It
[enters only when](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/picture_in_picture/auto_picture_in_picture_tab_helper.cc#663) all of these hold:

- the page is https or a file, and the site registered the `enterpictureinpicture` media action;
- it uses the camera or microphone, or it plays sound, has audio focus, passed a URL safety check, and the user visits
  it often enough or allowed it in the site's setting;
- no other Picture in Picture window is open.

So calls and sites with support can work. Any other video needs the feature
[`BrowserInitiatedAutomaticPictureInPicture`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/third_party/blink/renderer/platform/runtime_enabled_features.json5#990),
marked experimental at our pin.

**First step, before any code:** launch with `--enable-features=BrowserInitiatedAutomaticPictureInPicture`, play a video
with sound on an https page without the media action, and switch tabs. Repeat it with Safe Browsing set to No
protection: the
[safety check](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/picture_in_picture/auto_picture_in_picture_safe_browsing_checker_client.cc#106) answers
"unsafe" when it times out, and our lists are empty without a key (brief 4). If the flag does not work, stop and bring
the result back; do not write our own trigger without a decision.

**Then**

- **On and off:** the content setting `AUTO_PICTURE_IN_PICTURE` through `HostContentSettingsMap`. Allow as the default
  skips the visit-count rule and Chromium's own first-use question; Block per site covers BH-185.
- **State:** [`PictureInPictureWindowManager::Observer`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/picture_in_picture/picture_in_picture_window_manager.h#60)
  for enter and exit.
- **Keys:** Space and the arrow keys are handled by Chromium's own window (KB-087).

**Facade:** `autoPictureInPictureEnabled` on the engine, a per-site value in the site settings, event
`PictureInPictureChanged`.

**Traps**

- `EngineLaunchArguments` merges `--disable-features` only. Give `--enable-features` the same merge, or a second value
  replaces the first.
- Triggers are tab switches. Hiding the window, or switching Spaces without changing Chromium's active tab, triggers
  nothing.
- [The saved position](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/picture_in_picture/picture_in_picture_bounds_cache.h#30) is per tab. "Opens where
  it was last" across tabs (BH-187) has no Chromium support and needs its own small brief.
- "Back to tab" ends in `BrowserWebContentsDelegate::ActivateContents`, which activates the tab and window. Check that
  the shell also switches to the right Space.

**Smoke:** the first step above as a repeatable case, a call page with fake devices, a site set to Block, and "back to
tab" from another Space.

**Shell:** the setting, the per-site switch, the indicators in the sidebar and tab switcher. The media tray (BH-184)
still needs a design.

**Read:** the helper, its conditions and its timeout. **Assumed:** that the feature works on our windows at all, that a
muted tab is excluded, and KB-088 (the hardware play key), which was not checked.

## 8. Capture (#646)

**Result:** no patch for either.

### 8.1 Region

The facade's `CopyFrame` already calls
[`RenderWidgetHostView::CopyFromSurface`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/render_widget_host_view.h#249) with an empty source
rectangle, meaning the whole view. Add a rectangle.

**Facade:** `copyFrame(rect:maxPixelSize:completion:)`, with the rectangle in points from the page view's top left.

**Traps:** clamp the rectangle to the view. Copy the frame when the selection starts, or the page may move under it.
Shell overlays are not in the result, which is what we want.

### 8.2 Full page

Use [`PageContentScreenshotService::RequestScreenshot`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/page_content_annotations/content/page_content_screenshot_service.h#53)
from `PageContentScreenshotServiceFactory::GetForProfile`. It records the page's drawing and paints it in a separate
process, without scrolling or resizing the page. That fits the design's "Scroll stays where it is".

- Ask for strips with `clip_rect`, one request at a time, for the design's "Part 3 of 7" and to limit memory.
- Read the page size first with a script in an isolated world (`scrollWidth`, `scrollHeight`).
- Encode on the thread pool, as `CopyFrame` does.

**Facade:** `captureFullPage(progress:completion:)` returning a cancel handle. Send strips or a file, not one huge
bitmap. State the maximum height and say so in the result when a page is cut.

**Traps**

- The bitmap is valid only during the callback. Copy it.
- The service is missing for private profiles. Decline there (decision 4).
- Each strip records the page again, so a page that changes can show a seam. Compare one large request with strips
  before choosing.
- Video, WebGL and canvas may be missing or empty in a recording. Test all three.

**Fallback:** DevTools' `Page.captureScreenshot` with `captureBeyondViewport`
([`page_handler.cc`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/devtools/protocol/page_handler.cc#1420)), through `DevToolsAgentHost`. It draws the
real page but resizes the view while it works, so the user may see it flicker.

**Smoke:** a page 10,000 points tall with a numbered stripe every 100 points; read the stripes back from the PNG. Add a
fixed header, a lazy image, a canvas, a WebGL scene, a cross-site frame, a closed tab during capture, and Little Arkt.

**Shell:** the frame, dock and toast of `design/capture/README.md`, and Cmd-Shift-drag, which must be taken before the
page gets it.

**Read:** the service, its factory and `CopyFrame`. **Assumed:** how well video, WebGL and cross-site frames come out.

## 9. Previews (#650)

### 9.1 Mail and calendar cards

**Result:** no patch.

- **Reader:** [`RenderFrameHost::ExecuteJavaScriptInIsolatedWorld`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/render_frame_host.h#624) on
  the pinned tab's main frame, with a world id of our own. The page cannot see or change the script.
- **Fallback picture:** `copyFrame` as it is. A tab hidden for a while has no frame to copy;
  [`WebContents::IncrementCapturerCount`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/web_contents.h#933) with `stay_hidden` keeps one coming
  while its returned handle lives.

**Facade:** `readPage(script:completion:)` returning JSON text. The scripts live in the app, so a changed site needs no
engine build. Limit the call to scripts the app ships.

**Traps**

- Pick the world id from the public range, and not one that
  [Chrome uses](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/common/chrome_isolated_world_ids.h#14). Few are free: list them in one overlay header.
- Check that the page's host matches the reader before running it and again in the reply.
- Never wake a discarded tab for a preview: that makes a network request.
- Treat the result as untrusted text. Limit its size and never render it as HTML.
- Hold the capture handle for one picture only, or the hidden tab keeps drawing.

**Smoke:** a loopback page with a fake message list: the reader returns it, a page script cannot see the reader's
variables, and a hidden tab still gives a picture. Log server hits and expect none.

### 9.2 Link previews

**Blocked by decision 2.** The hover event exists (`TargetURLChanged`, patch 0010). A picture of the target needs a
hidden page that really loads it: requests, scripts and possibly side effects of opening a link.

| Choice | Network | What the card shows |
|---|---|---|
| **Only what is already open (recommended first)** | none | title and picture if the target is open in a tab, otherwise title from history and the host |
| Load on Shift only | yes, asked for by the user | a real picture, from a private profile without cookies |
| Load after a pause | yes, for any hovered link | as designed, but the copy must change |

**Read:** the calls above and the design's text. **Assumed:** that a hidden tab produces a frame soon enough for a card
at 500 ms.

## 10. Boosts (#645)

**Result:** probably no patch, but this is the least certain brief. Do the first check before anything else.

**The obvious routes are closed**

- Chromium's embedder user scripts reach
  [guest processes only](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/extensions/browser/user_script_loader.cc#553), not normal tabs.
- `js_injection` needs a renderer part that Chrome does not create, so it would need a patch.
- A DevTools session could add scripts too, but every tab would need one open all the time.

**Route: a built-in extension that owns the scripts**

1. Ship a folder in the app with a manifest only: a fixed `key`, `<all_urls>` host permission and `scripting`.
2. Load it with
   [`ComponentLoader::AddOrReplace`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/extensions/component_loader.cc#389).
3. Get its loader from
   [`UserScriptManager::GetUserScriptLoaderForExtension`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/extensions/browser/user_script_manager.h#52).
4. For each Boost, build a `UserScript` with the host's URL patterns, document start and inline CSS or script, then call
   [`AddPendingDynamicScriptIDs`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/extensions/browser/extension_user_script_loader.h#68) and
   [`AddDynamicScripts`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/extensions/browser/extension_user_script_loader.h#86), or the update and remove calls.

New documents then get the Boost at document start, in an isolated world. The page's own content policy should not block
it.

**First check (half a day):** load the folder, add one CSS Boost, and see it on the first paint of a page.
`AddOrReplace` is commented as a developer tool, and no caller outside its tests was found. If it does not hold, add our
id to `component_extensions_allowlist/allowlist.cc` (one line, one patch) and use `Add`.

**The open page:** a Boost applies to documents loaded later. For the current one, use
[`extensions::ScriptExecutor`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/extensions/browser/script_executor.h#48) to add and remove CSS while the user edits.
**Hide an element:** the picker is a script in the isolated world that returns a selector, stored as a CSS rule.

**Facade:** `setBoosts(_:completion:)` with the full list (id, host, CSS, script, enabled), `previewBoostCSS(_:)` and
`pickElement(completion:)` on the tab.

**Traps**

- **A manifest without a `key` stops the browser at startup.**
  [`GenerateId`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/extensions/component_loader.cc#130) checks for it.
- **A built-in extension may run on every page.**
  [`PermissionsData`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/extensions/common/permissions/permissions_data.cc) exempts it from the restricted list, which covers
  `chrome://` pages, the Web Store and other extensions. The overlay must accept http(s) hosts only and refuse the Web
  Store itself.
- It also runs in private windows by default. Set `set_incognito_enabled(false)` on each script (decision 3), and check
  that this is enough.
- `AddOrReplace` reads the manifest on the UI thread. Call it once at startup.
- Scripts load asynchronously. The shell waits for the completion before it opens the first window, or the first page
  misses its Boost.
- Never add an empty script or stylesheet: the loader takes empty content for a file and tries to read it.
- CSS goes in as the page's own origin level, so a page rule with `!important` can win. Generate `!important` for colors,
  fonts and hidden elements.
- "A broken script cannot crash the tab" is true for errors. An endless loop still hangs the page, so a Boost needs an
  off switch that works while its page is stuck.
- Keep the extension out of our list, and test that "Reset" and extension import leave it alone.

**Smoke:** CSS visible at first paint, another host untouched, off and on without a restart, a script that throws, a
page with a strict content policy, a private window, the Web Store and `chrome://version` untouched, and the first page
after a restart.

**Shell:** the panel and code pane of `design/boosts/README.md`, the model in ArktCore, and the wait at startup.

**Read:** the loaders, the allowlist, the permission exemption and the CSS level. **Assumed:** the whole route end to
end, including that dynamic scripts of a built-in extension reach normal pages.

## 11. What was read, and how

- Chromium files at the tag, fetched one by one from the public mirror. Links point to the lines used.
- In this repository: the connector design, the overlay window and link code, patches 0008 to 0010, the facade and its
  header, the smoke runner, `EngineAPI`, and the designs for settings, previews, capture and Boosts.
- One outside test: a request to each public Safe Browsing endpoint with Chromium's placeholder key.
- Not done: no build, no run, no reading of Google's terms for an API key.
