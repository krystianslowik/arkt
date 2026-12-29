# Engine briefs: pages, links, media and privacy

Build-ready briefs for #114, #613, #616, #630, #650, #117, #646 and #645, written on 2026-12-25 while no engine build
was possible. Nothing here was compiled or run. Each claim about the engine carries one of these marks:

- **read in source:** seen in Chromium's or our code at the pin, but not run by us;
- **built before:** already works in Arkt;
- **assumption:** inferred. Turn it into a smoke result before building on it.

Facade names, shell work, sizes and smoke cases are proposals and carry no mark. Each name links to its file, or is
listed under "Files" at the end of its brief.

All Chromium links are at our pin, `156.0.8078.48`. Overlay means `engine/arkt/browser`, facade means `engine/arkt/api`.
The background is `docs/plans/2026-11-07-engine-connector-design.md`.

## 1. Summary

**By reading, six of the eight issues need no Chromium patch.** The external protocol dialog (#114) needs the hook
already planned for batch E3b, or a seam named for tests. For Boosts (#645) one small new patch is recommended; a route
without it exists.

| Order | Work | Issue | Size | Patch | Waits for |
|---|---|---|---|---|---|
| 1 | Try the auto Picture in Picture flag (no code) | #117 | S | none | nothing |
| 2 | Developer commands | #630 | S | none | nothing |
| 3 | Third-party cookies, and the preferences bridge | #616 | S | none | nothing |
| 4 | Camera and microphone state | #117 | S | none | nothing |
| 5 | Full screen hint and Esc | #613 | M | none | nothing |
| 6 | Cmd-Opt-click, and the Opt-click check | #114 | S | none | the move to 160, with #907 |
| 7 | Region capture | #646 | S | none | nothing |
| 8 | Full page capture | #646 | M | none | 7 |
| 9 | Pinned-site previews (mail, calendar) | #650 | M | none | nothing |
| 10 | Auto Picture in Picture | #117 | M | none | 1, and the preferences bridge from 3 |
| 11 | Boosts: CSS first, then scripts and the picker | #645 | L | 1 new, small | decision 3 |
| 12 | External protocol "always allow" | #114 | M | 0 or 1 hunk | batch E3b |
| - | Safe Browsing row | #616 | S | none | a decision about an API key |
| - | Link previews with a snapshot | #650 | M | none | a decision about network requests |
| - | Window drag from the page top | #114 | S | none | shell only, no engine work |

Sizes: S is up to a day of engine work, M is two to four days, L is a week or more, each with its smoke run. They are
estimates.

### Decisions needed from the maintainer

1. **Safe Browsing (#616).** Without a Google API key the threat lists never download, so the setting would do nothing.
   A key is free for non-commercial use, but Google's pages disagree on shipping one in a public app. Proposed: leave the
   row out and ask Google first. Facts in section 4.2.
2. **Link previews (#650).** The design promises "Nothing is fetched for a preview", but a picture of a link's target
   has to load that target. The two cannot both hold.
3. **A new patch for Boosts (#645).** Proposed: yes, route A in section 10.
4. **Boosts in private windows (#645).** Proposed: off.
5. **Full page capture in private windows (#646).** The recommended service does not exist for private profiles.
   Proposed: region capture only there.
6. **JavaScript Boosts in the first release (#645),** still open in the design. Proposed: CSS first.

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

### Names on Chromium 160

Links and names are at our pin, 156.0.8078.48. The engine moves to 160.0.8195.45, and these names differ there. (read in source)

| Section | At our pin | On 160 |
|---|---|---|
| 4.2 | `chrome/browser/safe_browsing/chrome_sb_protocol_config_provider.cc` | `chrome/browser/safe_browsing/db/chrome_sb_protocol_config_provider.cc` |
| 6.2 | `WindowOpenDisposition::NEW_SPLIT_VIEW` | `WindowOpenDisposition::kNewSplitView`, defined in `ui/base/mojom/window_open_disposition.mojom` |
| 7.1 | the observer class is inside `MediaStreamCaptureIndicator` | it moved to the base class `webrtc::MediaCaptureIndicator`; keep writing `MediaStreamCaptureIndicator::Observer`, which works on both |
| 7.2 | `chrome/browser/ui/tab_helpers.cc` creates `AutoPictureInPictureTabHelper` | `chrome/browser/ui/tabs/tab_features.cc` creates it |

The other linked names still exist on 160. That they behave the same was not checked.

**Check when moving to 160: the tab sharing bar.** `arkt_infobars.mm` casts the bar's delegate to `TabSharingInfoBarDelegate`. On 160
the feature parameter `kMigratedTabSharing` (`chrome/browser/infobars/infobar_features.h`) moves this bar to a new shared framework, and
the cast would then be wrong. It is off by default. (read in source) Check that it is still off, or test the delegate's type first.

<details><summary>Files</summary>

- `InstalledExtensionsChanged = 33`: `engine/arkt/api/arkt_engine.h`
- `RunOrDefer`: `engine/arkt/api/arkt_engine_facade.mm`
- `WebContents`: [content/public/browser/web_contents.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/web_contents.h#179)
- `runCommand:onTab:`: `engine/arkt/api/arkt_selftest_embedder.mm`

</details>

## 3. Developer commands (#630)

**Result:** no patch. All three commands use public calls. (read in source)

**Clear cookies or cache, then reload**

- Get the remover with `BrowserContext::GetBrowsingDataRemover()`, on the context of the tab's own `WebContents` and never on the normal
  profile: that keeps private and normal data apart once Incognito has a profile of
  its own (#557). Until then Incognito is on the normal profile, and Blank windows stay on it for good, so a clear there would sign the user
  out everywhere: the shell offers no clear in private windows. Incognito can have them back with #557, Blank not. Call
  [`BrowsingDataRemover::RemoveWithFilterAndReply`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_remover.h#240). (read in source)
- Filter with [`BrowsingDataFilterBuilder::Create`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_filter_builder.h#69)`(Mode::kDelete,
  OriginMatchingMode::kOriginAndThirdParty)`; the default mode leaves what the site stored inside other sites (read in source),
  and [`AddRegisterableDomain`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_filter_builder.h#90). `AddOrigin` does not work for
  cookies. Use the registrable domain, or the host itself for localhost and IP addresses. (read in source)
- Cookies: `DATA_TYPE_COOKIES`, with `DATA_TYPE_AVOID_CLOSING_CONNECTIONS` so other tabs keep their connections. (read in source)
- Cache: `DATA_TYPE_CACHE`, plus `DATA_TYPE_CACHE_STORAGE` if a service worker's cache should go too. (read in source)
- Origin type: `ORIGIN_TYPE_UNPROTECTED_WEB`. (read in source)
- The call takes a `BrowsingDataRemover::Observer`, not a callback. Add our observer first, keep it alive until
  `OnBrowsingDataRemoverDone`, then remove it. (read in source) The observer must not belong to the tab, which may close
  first. Answer the completion exactly once in every case: false for a page that is no website, for a failure Chromium reports, and when
  the profile goes first. In the last two a part may be gone already.
- Reload when it is done: `ReloadType::NORMAL` after cookies, `ReloadType::BYPASSING_CACHE` after cache. (read in source)
  Pass true for `check_for_repost`, so a page that came from a form asks before it is sent again.

**Network panel**

- Call the [`DevToolsWindow::OpenDevToolsWindow`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/devtools/devtools_window.h#154) overload that takes
  `DevToolsOptions`, with `DevToolsOptions("network")`. The value becomes `&panel=network` in the
  [DevTools address](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/devtools/devtools_window.cc#1463). (read in source) `network` is
  [the panel's id](https://chromium.googlesource.com/devtools/devtools-frontend/+/bdaddeea1247953d5fea726d2e7a6af5e8c423ea/front_end/panels/network/network-meta.ts#229) on 160. (read in source)
- The tools dock or open their own window by the same rules as any others (brief data, section 11). Where docking is refused they
  open in a window of their own. Use the overload with a profile and pass null: it then takes the tab's own. (read in source)

**Facade:** `clearSiteCookiesAndReload(completion:)`, `clearSiteCacheAndReload(completion:)` and
`openNetworkInspector()` on the tab. No event.

**Traps**

- The panel applies only when the DevTools window is created. If DevTools is already open for the tab, it stays on its
  current panel, comes forward and takes the keyboard. (read in source) Accept this in the first version.
- `OpenDevToolsWindow` also makes the inspected tab its window's active one, from a posted task. (read in source) The shell calls it only
  for the active tab.
- Cookies in frames of other sites on the page belong to those sites and stay. Partitioned cookies of the site go on every
  page that embeds it, because the filter sets no partition. (read in source)
- When a policy forbids the tools, Chromium 160 shows a dialog of its own on the tab. (read in source) How it looks over
  Arkt's window was not checked.
- The remover works for the whole site: cookies on `a.example.com` and `b.example.com` both go. (read in source) The menu
  text should say "site".
- The tab may have moved to another site before the reply. Reload only if the registrable domain is still the same.
- Decline on `chrome://`, extension and `file:` pages.
- The data is gone before the reload. A page that asks before it is left can keep its old state; nothing brings the data back.

**Smoke:** a loopback page sets a cookie and logs the `Cookie` header it receives. Clear, then expect the reload without
it, and a cookie of a second host still present. For the cache, count server hits on a resource with a long
`max-age`. For the panel, check that the DevTools address contains `panel=network`. Then:

1. Network Inspector with no tools open, at the side used last: the Network panel shows, and typing goes to the tools.
2. Again with the tools at Elements: they stay there and get the keyboard. Again with the tools in their own window: it comes forward.
3. In a Peek and in Little Arkt: a window of its own, on the Network panel.
4. Both clears with tools docked: the tools stay, their console says that the page was loaded again, and Network lists the new requests.
5. Clear cookies while the page stands at a breakpoint: the page goes on or loads again, and nothing hangs.
6. In an Incognito and in a Blank window both clears are gray and Network Inspector works. After #557: offered in Incognito, and a clear there
   leaves the site signed in in a normal window, and the other way round.
7. Close the tab, and quit, right after choosing Clear Cache and Refresh on a large cache: no crash.
8. After launch the three items are in View > Developer once, a shortcut changed in Settings still works, the Window menu lists the
   windows and Services is filled: the menu is installed a second time when the engine turns out to have the commands.
9. With a page open, change to an empty Space: all three items are gray.

**Shell (built, hidden until the engine has it):** three items under View > Developer, the clears enabled only on http(s) pages of windows that are
not private, Network Inspector on every page. In an empty Space all three are off: the engine keeps its
last tab active there, and nobody sees it. They appear once `EngineClient.developerCommands` is not nil: `ChromiumEngine` has to answer it when the facade
gets the three selectors, it does not do so by itself. Contract rule 44; its checks for this engine wait for #630 in `ContractCheck.chromiumDeferredRules`.

<details><summary>Files</summary>

- `BrowserContext::GetBrowsingDataRemover()`: [content/public/browser/browser_context.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browser_context.h#149)
- `WebContents`: [content/public/browser/web_contents.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/web_contents.h#179)
- `check_for_repost`: [content/public/browser/navigation_controller.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/160.0.8195.45/content/public/browser/navigation_controller.h#703)
- `AddOrigin`: [content/public/browser/browsing_data_filter_builder.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_filter_builder.h#82)
- `DATA_TYPE_COOKIES`: [content/public/browser/browsing_data_remover.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_remover.h#88)
- `DATA_TYPE_AVOID_CLOSING_CONNECTIONS`: [content/public/browser/browsing_data_remover.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_remover.h#101)
- `DATA_TYPE_CACHE`: [content/public/browser/browsing_data_remover.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_remover.h#89)
- `DATA_TYPE_CACHE_STORAGE`: [content/public/browser/browsing_data_remover.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_remover.h#73)
- `ORIGIN_TYPE_UNPROTECTED_WEB`: [content/public/browser/browsing_data_remover.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_remover.h#179)
- `BrowsingDataRemover::Observer`: [content/public/browser/browsing_data_remover.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_remover.h#190)
- `OnBrowsingDataRemoverDone`: [content/public/browser/browsing_data_remover.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_remover.h#197)
- `ReloadType::NORMAL`: [content/public/browser/reload_type.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/reload_type.h#17)
- `ReloadType::BYPASSING_CACHE`: [content/public/browser/reload_type.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/reload_type.h#19)
- `DevToolsOptions`: [content/public/browser/devtools_manager_delegate.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/devtools_manager_delegate.h#32)
- `DevToolsOptions("network")`: [content/public/browser/devtools_manager_delegate.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/devtools_manager_delegate.h#32)

</details>

## 4. Third-party cookies and Safe Browsing (#616)

**Result:** no patch. Cookies can ship now. Safe Browsing needs a decision first; section 4.2 has the facts for it.

### 4.1 Third-party cookies

- Pref: [`prefs::kCookieControlsMode`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/content_settings/core/common/pref_names.h#19). Block is
  [`CookieControlsMode`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/content_settings/core/browser/cookie_settings.h#41)`::kBlockThirdParty` (1), allow is
  `kIncognitoOnly` (2). (read in source)
- Chromium's default is `kIncognitoOnly`; the design wants block. (read in source)
- **Every profile (decided):** the switch counts for all profiles, also for ones created later. The pref is one per profile, so:
  - Set our default with `SetDefaultPrefValue` in `ArktBrowserMainExtraParts::PostProfileInit`, for each profile and not only the
    initial one. Chromium calls it for every loaded profile and for each one added later. (read in source) Else another profile
    allows third-party cookies while Settings says they are blocked.
  - Keep the user's choice once for the browser, in local state. A change writes it there and to every loaded profile, and
    `PostProfileInit` gives it to the profile that comes. (proposal)
  - A different choice made on Chromium's own settings page is replaced at the next start, once the user has chosen or reset in Arkt.
    Without that the profile's own value stays. (proposal)
  - Reading: the browser's choice, or the default when there is none. Managed: as the normal profile has it. (proposal)
- Reset removes the choice from local state and from every profile with `ClearPref`, also while a policy decides: it removes the user's
  value whatever the policy says, so the old choice does not come back when the policy goes. (read in source) A profile that is
  not loaded then loses its value in `PostProfileInit`. (proposal)
- `CookieSettings` observes the pref, so a change applies without a relaunch. Private windows block third-party cookies
  whatever the switch says. (read in source)
- Per-site exceptions exist when a design asks for them:
  [`SetThirdPartyCookieSetting`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/content_settings/core/browser/cookie_settings.h#132) and
  `ResetThirdPartyCookieSetting`. (read in source)

### 4.2 Safe Browsing: facts for the decision

The setting itself is simple.
[`GetSafeBrowsingState`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/safe_browsing/core/common/safe_browsing_prefs.h#439) and
[`SetSafeBrowsingState`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/safe_browsing/core/common/safe_browsing_prefs.h#448) cover Enhanced, Standard and No
protection, and a change applies at once. (read in source) The question is the key behind it. Google's documents below
were read on 2026-12-25. This is a reading of public pages, not legal advice.

**Which key and which API**

- One Google API key, the GN argument `google_api_key` or the environment variable `GOOGLE_API_KEY`, with the "Safe
  Browsing API" enabled in its Google Cloud project. (read in source, and
  [Chromium's key guide](https://www.chromium.org/developers/how-tos/api-keys/))
- At our pin the lists come from **v4**: the switch to v5,
  [`kLocalListsUseSBv5`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/safe_browsing/core/common/features.cc#392), is off. (read in source)
- v5 is used for Chrome's real-time check, which runs
  [only in Chrome-branded builds](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/safe_browsing/core/common/hashprefix_realtime/hash_realtime_utils.cc#24).
  (read in source)
- Without a key Chromium sends the placeholder ["dummytoken"](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/google_apis/default_api_keys.h#19). (read in source) Both
  versions refused it with HTTP 400, "API key not valid". (tested once, 2026-12-25)
- [`google_apis::HasAPIKeyConfigured`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/google_apis/google_api_keys.h#72) tells the shell whether a key is there. (read in
  source)

**May Arkt use it, and at what price**

| Question | What Google's pages say |
|---|---|
| Who may use it | Non-commercial use only, explained as "not for sale or revenue generating purposes" ([usage limits](https://developers.google.com/safe-browsing/v4/usage-limits)). Other use needs a separate agreement ([terms](https://developers.google.com/safe-browsing/terms)). |
| A third-party browser | Not excluded by name in the pages read. Chromium's key guide lists the API for custom builds and forks, and adds that many of its APIs are "not intended for use in derived products", without saying which. |
| Price | Free ([pricing](https://developers.google.com/safe-browsing/v4/pricing)). |
| Quota | A default per project, with no number published; it is shown in the project's console. More can be requested and is reviewed. |
| Paid alternative | Web Risk, for commercial use. List updates are free; checks of a possible match cost $50 per 1,000 ([pricing](https://cloud.google.com/web-risk/pricing)). It is a different API, and no support for it was seen in the files read. |

All Arkt users would share one key and one quota. Chromium asks for list updates about every 30 minutes, so roughly 48
requests per user and day. (interval read in source; the total is an estimate)

**What we would have to do** ([terms](https://developers.google.com/safe-browsing/terms),
[usage limits](https://developers.google.com/safe-browsing/v4/usage-limits),
[API terms](https://developers.google.com/terms))

- Tell users that protection is not perfect **before** it starts. With Standard as the default, that means in the first
  setup, not only in Settings.
- Word warnings as a possible risk and add "Advisory provided by Google" with a link. Chromium's own warning pages need
  a check against this.
- Publish a privacy policy that says what is sent to Google.
- Not misrepresent the client. Chromium sends the client name
  ["chromium"](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/safe_browsing/chrome_sb_protocol_config_provider.cc#31) for every build that is not
  Chrome's. (read in source) Whether that is fine for Arkt is a question for Google.

**What leaves the Mac with Standard protection**

| When | What | To |
|---|---|---|
| about every 30 minutes | the state of the local lists, no browsing data; [cookies from a separate Safe Browsing store](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/safe_browsing/core/browser/db/v4_update_protocol_manager.cc#232) are allowed | Google |
| an address matches a local list | [a 4-byte part of its hash](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/safe_browsing/core/browser/db/v4_get_hash_protocol_manager.cc#336), not the address | Google |
| some downloads | [address, file hash, size, file name, signature and the pages that led there](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/safe_browsing/download_protection/download_request_maker.cc#208) | Google |

- The contents of all three requests are read in source. Which downloads trigger the third one in a build like ours is
  an assumption: that some do.
- Each request carries the user's IP address, as any request does. Chrome hides it behind a relay for its real-time
  check, but that check does not run in our build, so **Arkt would have less privacy and less protection than Chrome
  describes**. (read in source) Do not copy Chrome's description of Standard protection.
- Enhanced protection sends full addresses and samples of page content
  ([Chrome help](https://support.google.com/chrome/answer/9890866)). Leave it out of a first version.

**May the key be in a public app**

The pages do not agree:

- Chromium's key guide says "Software distribution with keys acquired for yourself is allowed", but the keys may not be
  shared outside the legal entity that accepted the terms.
- The same guide later says the keys "are not for distribution purposes".
- Google's API terms ask to keep keys confidential, and say they "may not be embedded in open source projects".

Anyone can read a key out of a downloaded app. A key in this repository would clearly break the terms; a key added only
to the release build is a gray area. What other Chromium browsers do was not researched.

**Proposal:** ship the cookies row and leave the Safe Browsing row out of alpha.2 and the next version. If the user
wants it, ask Google first whether a free, open source browser may ship a key and under which client name. Then add the
key to the release build only, show the notice in the first setup, and offer Standard and No protection.

### 4.3 Building it

**Facade:** `blocksThirdPartyCookies` (read and write) and `isThirdPartyCookieSettingManaged` on the engine, next to
`downloadPromptsForLocation`. Later, if decided, `safeBrowsingLevel` and `safeBrowsingAvailable`. No event is needed
while Settings is the only writer. (proposal)

**Traps**

- `SetDefaultPrefValue` must run before the first page loads. (assumption: `PostProfileInit` is early enough)
- When a policy manages a pref, the write does nothing. Show the row dimmed. (assumption for cookies; for Safe Browsing,
  [`IsSafeBrowsingPolicyManaged`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/safe_browsing/core/common/safe_browsing_prefs.h#478) is read in source)
- Several further lists sync only in Chrome-branded builds. (read in source)

**Smoke:** a page on `127.0.0.1` embeds a frame from `localhost` that sets a `SameSite=None; Secure` cookie (over https,
or it is refused for another reason). Expect it missing with the switch on and present after switching off, with no
relaunch. Restart with the same profile and read the value back. Then load a second profile and create a third: both follow the
switch. Contract rule 32 covers the values, not the clears of section 3.

**Shell:** one row in Settings > Privacy, joining "Reset all settings" (#617). This also creates the engine preferences
bridge of `docs/design/settings.md`, section 8, which brief 7 reuses. The maintainer's real `args.gn` and environment
were not checked for a key.

<details><summary>Files</summary>

- `kBlockThirdParty`: [components/content_settings/core/browser/cookie_settings.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/content_settings/core/browser/cookie_settings.h#43)
- `kIncognitoOnly`: [components/content_settings/core/browser/cookie_settings.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/content_settings/core/browser/cookie_settings.h#42)
- `SetDefaultPrefValue`: [components/prefs/pref_service.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/prefs/pref_service.h#312)
- `ArktBrowserMainExtraParts::PostProfileInit`: `engine/arkt/browser/arkt_browser_main_extra_parts.mm`
- `PostProfileInit`: `engine/arkt/browser/arkt_browser_main_extra_parts.mm`
- `ClearPref`: [components/prefs/pref_service.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/prefs/pref_service.h#261)
- `CookieSettings`: [components/content_settings/core/browser/cookie_settings.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/content_settings/core/browser/cookie_settings.h#55)
- `ResetThirdPartyCookieSetting`: [components/content_settings/core/browser/cookie_settings.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/content_settings/core/browser/cookie_settings.h#141)
- `google_api_key`: [google_apis/BUILD.gn](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/google_apis/BUILD.gn#25)
- `GOOGLE_API_KEY`: [google_apis/google_api_keys.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/google_apis/google_api_keys.h#5)
- `downloadPromptsForLocation`: `engine/arkt/api/arkt_engine.h`

</details>

## 5. Full screen (#613)

**Result:** no patch. Holding Esc is already in Chromium and on by default. The issue is smaller than planned.

**Changed (2026-12-26): the engine no longer has to detect the double Esc or report the hold.** Points 2 and 4 below and the event
`EscapeHoldChanged` are optional. The shell's window sees each key before the page and passes every one on, so the page and Chromium still
get every Esc. The shell counts the double press and times "Keep holding". This was not tried with a Chromium build. If it fails there, the
engine event is the second source, and the shell would then need code for it.

The engine half still needs:

- `ExclusiveAccessChanged` with the kind, the tab and the site's host. The shell knows four kinds: window (also for an extension), page,
  page that takes the Esc key, and pointer. A page in full screen that also hides the pointer is reported as page.
- `exitFullScreen()` for a window. The shell calls it for a double press, and for a hold when the page has no focus.
- Chromium's own exits as they are: a hold of 1.5 s with the page focused, and one Esc for a page's full screen or a hidden pointer.

**Trap:** the shell leaves through AppKit when the engine has not started to leave 0.5 s after `exitFullScreen()`. When Chromium's
own hold did not end it, the shell calls `exitFullScreen()` 1 s later. An exit that the engine posts must therefore check, when it runs, that the window is still in full screen
and not already leaving. Else it could enter full screen again.

Still open: holding an Esc that closed Peek or the find bar, see "Traps".

**What Chromium does today**

- `BrowserWebContentsDelegate::PreHandleKeyboardEvent` hands page keys to
  [`ExclusiveAccessManager::HandleUserKeyEvent`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/exclusive_access/exclusive_access_manager.cc#196)
  before it asks our window. (read in source)
- In window full screen, one Esc goes on to the page. Holding it for
  [1.5 seconds](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/exclusive_access/exclusive_access_manager.cc#30) calls
  [`FullscreenController::HandleUserHeldEscape`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/exclusive_access/fullscreen_controller.cc#474), which
  exits. (read in source)
- In HTML element full screen (a video), one Esc exits. (read in source) That is the behavior the issue wants to keep.
- The feature is
  [`kPressAndHoldEscToExitBrowserFullscreen`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/ui_features.cc#213). (read in source)

**What to build**

1. **Hint.** `ArktExclusiveAccessContext::UpdateExclusiveAccessBubble` (`arkt_browser_window_parts.mm`) is a stub.
   Chromium calls it on entry from
   [`WindowFullscreenStateChanged`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/exclusive_access/fullscreen_controller.cc#384), again 0.5 s into a
   held Esc, and with an empty type when the hint should go. Forward it as an event. The same event carries the
   pointer lock hint (BH-176). (read in source)
2. **Double Esc.** Detect it in `ArktBrowserWindow::PreHandleKeyboardEvent`, which sees every page Esc in window full
   screen. The unhandled-key path does not: a page that uses Esc keeps it. Return `NOT_HANDLED` so the page still gets
   both presses, then post the exit. (read in source)
3. **Focus outside the page.** No page key event arrives when the sidebar or a shell field has focus. (assumption) The shell handles
   hold and double Esc there, and calls the same exit.
4. **"Keep holding".** The hint event cannot carry it: the update 0.5 s into a hold has the same kind as the one on entry, and
   letting go early in window full screen
   [reports nothing](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/exclusive_access/fullscreen_controller.cc#487). (read in source) Send `EscapeHoldChanged`
   from `ArktBrowserWindow::PreHandleKeyboardEvent`: "held" on the first key-down without a modifier, "let go" on the key-up. The
   shell shows the text after 0.5 s. Also send "let go" when the window stops being key and when full screen ends: the key-up
   can go elsewhere then, and the text would stay. (corrected 2026-12-26)
5. **New windows.** The shell enters full screen for a window created from a full screen one (BH-171).

**Facade:** event `ExclusiveAccessChanged` with the kind (none, window full screen, page full screen, pointer lock,
keyboard lock, extension full screen, page full screen with pointer lock) and the origin; event `EscapeHoldChanged` (held,
let go); `exitFullScreen()` on the browser, through `ExclusiveAccessManager::ExitExclusiveAccess`.
That call also leaves window full screen, so never follow it with `toggleFullScreen:`, which could turn full screen on
again. (read in source)

**Traps**

- **Do not add a second hold timer for page focus.** Chromium's would run as well. (read in source)
- **Holding an Esc that closed something else also leaves full screen.** With the focus in the page, Chromium's timer starts at the
  key-down, also when that press closed Peek or the find bar, and runs out while the key is held. (read in source) The same can
  happen after a tap if the key-up is lost because the focus moved. (assumption)
  Possible way out, not tried: `ArktExclusiveAccessContext` answers "no" in
  [`CanUserExitFullscreen`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/exclusive_access/exclusive_access_context.h#65) while another owner has the press.
  [`HandleUserHeldEscape`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/exclusive_access/fullscreen_controller.cc#474) asks it before it exits. (read in source)
  Answer "yes" again on the key-up, and at the latest on the next key-down or when the window becomes key, or full screen could no
  longer be left by the user.
- Ignore key-downs with auto-repeat when counting a double Esc, or a hold counts as a double. (assumption)
- Always run the hint's hide callback, once. The stub answers `kNotShown` now; keep that for a window without a host. (built before)
- `HandleUserKeyEvent` can destroy the manager while it runs. Post the exit; never call it from the key path. (read in source)
- An Esc that exits full screen must not also stop the page. Add full screen as an owner in
  `ShellWindowController.escapeStopsLoading`.

**What a page asks for (#122).** The shell keeps its sheets back while a page is in HTML full screen, because the address
that says who asks is out of sight, and shows them when `EngineWindowEvent.exclusiveAccessChanged` reports the end.
To show one sooner, the shell calls `EngineFullScreen.exitFullScreen(in:)`, the call above (contract rule 33); no second
one is needed. It also ends the window's own full screen.
Known limit until then: the sheet for a page that does not respond waits too, so a hung page in full screen says nothing
until the user leaves full screen.

**Smoke:** with real key events on a page that logs `keydown`: one Esc (page logs it, still full screen), hold 2 s
(exits), two quick presses (exits, page logs both), the same on a page that calls `preventDefault()`, one Esc in video
full screen (exits the video only), one tap for each Esc owner followed by 2 s of waiting (still full screen), and Esc held for 2 s while Peek or the find bar is
open (closes only that, still full screen; the next hold exits). Also a page that hides the pointer or fills the screen and then calls
`alert()`: does its dialog end the pointer lock or full screen first? If not, look whether the dialog covers the hint.

**Shell:** the hint as a toast with a Reduce Motion variant, Fn-F, the owner order above, and new windows.

AppKit's own Esc handling in full screen must not get in first on our `NSWindow`. (assumption; the first smoke case
answers it)

<details><summary>Files</summary>

- `BrowserWebContentsDelegate::PreHandleKeyboardEvent`: [chrome/browser/ui/browser_web_contents_delegate/browser_web_contents_delegate.cc](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/browser_web_contents_delegate/browser_web_contents_delegate.cc#312)
- `ArktExclusiveAccessContext::UpdateExclusiveAccessBubble`: `engine/arkt/browser/arkt_browser_window_parts.mm`
- `ArktBrowserWindow::PreHandleKeyboardEvent`: `engine/arkt/browser/arkt_browser_window.mm`
- `NOT_HANDLED`: [content/public/browser/keyboard_event_processing_result.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/keyboard_event_processing_result.h#21)
- `ExclusiveAccessManager::ExitExclusiveAccess`: [chrome/browser/ui/exclusive_access/exclusive_access_manager.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/exclusive_access/exclusive_access_manager.h#99)
- `ArktExclusiveAccessContext`: `engine/arkt/browser/arkt_browser_window_parts.mm`
- `kNotShown`: [chrome/browser/ui/exclusive_access/exclusive_access_bubble_hide_callback.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/exclusive_access/exclusive_access_bubble_hide_callback.h#17)
- `HandleUserKeyEvent`: [chrome/browser/ui/exclusive_access/exclusive_access_manager.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/exclusive_access/exclusive_access_manager.h#93)
- `ShellWindowController.escapeStopsLoading`: `app/ArktShell/ShellKit/Sources/ShellUI/Window/ShellWindowController+EscapeStop.swift`

</details>

## 6. Links (#114)

### 6.1 Opt-click (BH-164)

**Result:** nothing to build. An Opt-click already downloads the link: the renderer sends it to
[the download path](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/renderer/render_frame_impl.cc#5834) directly, so neither patch 0008 nor 0009 sees it. (read in
source) Our downloads UI should show it. (assumption) Add a smoke case with a real Opt-click.

### 6.2 Cmd-Opt-click

**A gap found while reading.** Chromium maps Cmd-Opt-click to
[`NEW_SPLIT_VIEW`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/ui/base/window_open_disposition_utils.cc#28). Patch 0009's hook ignores that value, so Chromium
[makes a split in its own tab strip](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/navigator/browser_navigator.cc#1008), which the shell knows
nothing about. (read in source) Later Cmd-Opt-clicks in that tab then
[navigate the other half](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/browser_web_contents_delegate/browser_web_contents_delegate.cc#555) before
our hook runs. (read in source)

**Chosen for the build on 2026-12-26; the maintainer can change it** (`2026-12-engine-briefs-menus.md`, decision 3): this click opens Little Arkt, not Split View. The shell has used it for that since #356, with a
setting that is on by default. Only Open Link in Split View in the page menu makes a split (#907).

- Add `NEW_SPLIT_VIEW` (`kNewSplitView` on 160) to the switch in `ShouldDropLinkOpenedFromTab`, to `ModifierFlagsForDisposition` in the facade
  (Command and Option), and to `EngineDisposition` in Swift. The menu item needs the same switch and passes no modifiers:
  build both together, as `2026-12-engine-briefs-menus.md`, section 3, describes.
- With the setting on, the shell answers "cancel" and opens Little Arkt. With it off, it answers "navigate", and the link
  opens in a background tab.
- A link with this value must not pass our hook, or Chromium makes its own split again. (read in source) Neither may the links the hook
  filters out (not http(s), or not a user's click). For both, the hook drops the link and opens it in a background tab
  itself: section 3, step 4, of the same document. A page that calls `window.open` during the click does not pass the hook
  and still makes a split: see the known gap there.

### 6.3 External protocol "always allow" (BH-169)

**Result:** storage is free; the dialog needs work.

- [`ExternalProtocolHandler::SetBlockState`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/external_protocol/external_protocol_handler.cc#470) stores
  the choice per site and scheme in the profile, and
  [`GetBlockState`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/external_protocol/external_protocol_handler.cc#390) already honors it. (read in source)
- Only a trustworthy origin may be remembered
  ([`MayRememberAllowDecisionsForThisOrigin`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/external_protocol/external_protocol_handler.cc#383)), so
  hide the checkbox on plain http pages. (read in source)
- Launch with [`LaunchUrlWithoutSecurityCheck`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/external_protocol/external_protocol_handler.cc#614). (read in source)

| Way to draw the dialog | Patch | Cost |
|---|---|---|
| **Hook in [`RunExternalProtocolDialog`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/views/external_protocol_dialog.cc#95) (recommended)** | 1 hunk, planned in E3b | gets every argument |
| [`SetDelegateForTesting`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/external_protocol/external_protocol_handler.h#101) | none | a test seam; it does not pass the initiating document, and our delegate must also take over the block state and launch steps |

Both ways are read in source, and neither was tried.

**Facade:** event `ExternalProtocolRequested` with tab, request id, app name, scheme, origin and `mayRemember`;
`respondToExternalProtocol(_:open:remember:)`; a list and a remove call for the saved pairs.

**Traps:** the request comes back from a worker, so the tab may be gone. (read in source) Cancel it on navigation and on close. Ignore
clicks for a moment after the dialog appears, as Chromium's dialogs do, so a page cannot steal one.

**Smoke:** register a test scheme for a small test app; ask once, choose "always", and expect the second link to open
without asking. A second site must still ask.

### 6.4 Window drag from the top of the page (BH-168)

**Result:** shell only. Watch for a mouse-down in the top strip of the page, wait for a small drag distance, then call
`performWindowDragWithEvent:`. Holding Cmd opts out, and it is off in full screen.

A transparent view over the strip is the wrong tool: the page under it would lose hover and clicks. Watch the event in
the window's `sendEvent:` instead, and pass it on when no drag starts. This is an assumption and was not tried.
The hard case is a page control that uses dragging itself, such as a slider at the top of the page.

<details><summary>Files</summary>

- `NEW_SPLIT_VIEW`: [ui/base/window_open_disposition.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/ui/base/window_open_disposition.h#30)
- `ShouldDropLinkOpenedFromTab`: `engine/arkt/browser/arkt_link_activation.cc`
- `ModifierFlagsForDisposition`: `engine/arkt/api/arkt_engine_facade.mm`
- `EngineDisposition`: `app/ArktShell/ShellKit/Sources/EngineAPI/EngineCommand.swift`

</details>

### 6.5 What the shell's prompts need from the engine (#122)

The shell has the sheets and cards; the values are in `EnginePagePrompts.swift`, the rules in contract rule 31. These
are easy to miss:

- **An answer that does not fit ends the prompt as `.dismiss`.** The values can change while the user answers (a device is
  gone, a new password became an update). The shell has let go of the prompt by then, so one that stayed open would leave
  its page waiting.
- **`SignInPrompt.startedByUser`** (HTTP and proxy sign-in): true when the user started the load that asks, by an address, a
  bookmark or a link. Only then does the sheet take the keyboard at once. False when the page went on by itself, and when
  the engine cannot tell: the sheet then waits for a pause in typing, so keys meant for one site never land in another's
  password. Likely source: the navigation's own "started by the browser" and "had a user gesture". (assumption, to be read)
- **`SignInPrompt.isForPage`**: false for a picture or a frame. True empties the page under the sheet, since what is still
  loaded can be another site's.
- **`AccountPrompt.privacyPolicy` and `.termsOfService`**: the links of the site one signs in to, not of the service. The
  shell writes "See this site's ..." itself, so `disclosure` must come without that sentence, or it stands there twice.
  Chromium has a text without links (`..._NO_PP_OR_TOS`). (read on Chromium's main, not at our version)
- **Bluetooth**: `.bluetoothOff` and `.bluetoothBlocked` (macOS does not let Arkt use it) are two states, each with its own pane:
  `openBluetoothSettings()` and `openBluetoothPrivacySettings()`. The prompt stays open and goes back to `.searching` when
  Bluetooth is there.

## 7. Media (#117)

### 7.1 Camera and microphone state (BH-189)

**Result:** no patch, and independent of Picture in Picture. Screen sharing comes from the same place.

- Observe
  [`MediaStreamCaptureIndicator::Observer`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/media/webrtc/media_stream_capture_indicator.h#54), reached
  through
  [`MediaCaptureDevicesDispatcher::GetMediaStreamCaptureIndicator`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/media/webrtc/media_capture_devices_dispatcher.h#149).
  (read in source)
- `IsCapturingVideo` and `IsCapturingAudio` give the state for a new handle;
  [`StopMediaCapturing`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/media/webrtc/media_stream_capture_indicator.h#117) is there for a later Stop
  button. (read in source)

- **Screen sharing:** the same observer reports when a tab shares another tab, a window or a whole display
  ([`OnIsCapturingWindowChanged`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/media/webrtc/media_stream_capture_indicator.h#64) and its two neighbors), and
  `IsCapturingTab`, `IsCapturingWindow` and `IsCapturingDisplay` give the state. "Window" also stands for shared desktop sound.
  `StopMediaCapturing` with `kDisplayMedia` ends only the sharing. (read in source)
- An extension that records a tab is not reported here. (read in source by the engine lane)
- `IsBeingMirrored` is the other direction: this tab is what is being shared. (read in source)

**Facade:** event 42, `MediaUseChanged`, and `mediaUse` on the tab: camera, microphone and screen, any of them together.
"Screen" is one value for a tab, a window and a display, because the shell draws one sign for all three. Report the whole
value on each change, only when it differs from the last, and nothing after the tab closed. The shell's side is contract
rule 45 (`EngineContract+Media.swift`), which the in-memory engine passes.

**Traps:** the observer list checks at shutdown that it is empty, so remove ours before that. (read in source) Callbacks may name a
`WebContents` without a tab handle, such as a DevTools window or a page inside another: ignore it or map it to its tab.
(assumption)

**Smoke:** `--use-fake-device-for-media-stream --use-fake-ui-for-media-stream`, a page that starts and stops each
device, and closing the tab while both are on. Share a tab, a window and a display once each, stop from the page and by closing the
tab. The first share needs a person, because macOS asks for screen recording.

### 7.1a Player state and commands (BH-183, BH-184)

The media tray and the Picture in Picture menu items need three things from each tab. `content::MediaSession` gives part of
them. It does not know every player, so follow the players as well. "Read in source" here means that nothing was tried on a
running engine yet.

- **Who has a session:** a player gets one only while it plays with sound in a page that is
  [not muted](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/media/session/media_session_controller.cc#273), or while the page has a video in Picture in
  Picture, or during remote playback. Muting the page takes its players out of the session. (read in source) So a muted
  page and a video without sound are missing there.
- **State:** nothing to play, playing or paused. Follow the players with `MediaStartedPlaying` and `MediaStoppedPlaying` of
  [`WebContentsObserver`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/web_contents_observer.h#928). (read in source) A muted page that plays still
  counts as playing, so our own code keeps its player while the session has none. In the session's info read `state` first: inactive means nothing from the session, suspended means
  paused. [`playback_state`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/media/session/media_session_impl.cc#1155) alone is not enough, it also says
  paused for an inactive session. (read in source)
- **Paused or gone:** `MediaStoppedPlaying` comes for a pause, at the end and when the player goes away. Its reason only
  tells the end of the stream from everything else. (read in source) For a muted page our code must find out which it was,
  or a removed player leaves a "paused" row in the tray. After each stop, ask every frame in an isolated world whether
  something still plays or can go on: many players sit in a frame of another site. The script has to walk open shadow
  roots itself.
- **Which silent players count:** `MediaStartedPlaying` also comes for players without sound, so a looping background video
  would give its page a row. Count a player once it has had sound (`has_audio`). Muting the tab does not change that flag. It
  [turns false](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/third_party/blink/renderer/platform/media/web_media_player_impl.cc#1231) when the page mutes the player or
  sets its volume to 0. (read in source) Follow
  [`MediaMetadataChanged`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/web_contents_observer.h#944)
  too: a player unmuted while it plays reports its sound only there. (read in source) A silent video in Picture in Picture needs no rule of ours: the session keeps
  its player, also in a muted tab. (read in source)
- **Commands:** play and pause. `Resume` and [`Suspend`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/media/session/media_session_impl.cc#739) of the session
  with `SuspendType::kUI` go to the page's own play or pause handler if it has one, otherwise to the players. `Suspend` does
  nothing without an active session. (read in source) So a muted page needs another way to pause. Chromium's session pauses
  a player through `RequestPause` of the player's own interface, inside `content/`. (read in source) No patch is
  needed for players in the document: the same script, in every frame, can pause them. It does not reach
  `new Audio()` outside the document or players in closed shadow roots. (read in source)
- **Picture in Picture:** "active" is `picture_in_picture_state` of the session's info, which also counts a document in
  Picture in Picture. "Available" needs [exactly one normal player](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/media/session/media_session_impl.cc#2116) in
  the session, so a page with two videos reports unavailable. (read in source) In a muted tab it is
  therefore unavailable, unless the video is out already; rule 45 allows that. The command is
  [`EnterPictureInPicture`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/media/session/media_session_impl.cc#1326) of the session, and
  [`ExitPictureInPicture`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/media/session/media_session_impl.cc#1351)
  for the way back. A page with its own handler gets the first as a user action. (read in source)
  The way back [closes the one open window](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/picture_in_picture/picture_in_picture_window_manager.cc#250),
  whichever tab it belongs to. (read in source) So call it only while this tab's video is out.
- **Short sounds:** a player of [5 seconds or less](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/media/base/media_content_type.cc#12) is transient. A session with only such players is not
  controllable. (read in source) Leave them out of the tray, and give the contract driver `playVideo` one video with
  sound that is longer than 5 seconds.
- **Crash:** a crashed page uses and plays nothing. Report both events.
- **Sleeping tabs:** Chromium's own rule for putting tabs to sleep already
  [spares](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/performance_manager/policies/discard_eligibility_policy.cc#287)
  pages with sound, capture or Picture in Picture. (read in source) Add nothing for it.

**Facade:** event 44, `MediaPlaybackChanged`, `playback` on the tab with both values, `setPlaying:` and
`setPictureInPicture:`. A command that does not fit the state does nothing. Each change comes back as the event, also one
the page or Chromium's own window made. Contract rule 45 covers it. Make the new header members optional: an engine without
them counts as "none" and "unavailable".

**Until then** the engine offers no `media` object. The shell then hides the menu bar item, and has no tray and no signs.

**Smoke:** a page with a video: play, pause and end it from the page and through the facade, also while the page is
muted; move it out and back both ways;
close the tab while it is out.

### 7.2 Auto Picture in Picture (BH-183, BH-185 to BH-188)

**Result:** no patch so far, but **Chromium's default does not cover ordinary videos.**

[`AutoPictureInPictureTabHelper`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/tab_helpers.cc#289) is attached to each tab. (read in
source) It should follow our tab strip. (assumption) It
[enters only when](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/picture_in_picture/auto_picture_in_picture_tab_helper.cc#663) all of these hold (read in source):

- the page is https or a file, and the site registered the `enterpictureinpicture` media action;
- it uses the camera or microphone, or it plays sound, has audio focus, passed a URL safety check, and the user visits
  it often enough or allowed it in the site's setting;
- no other Picture in Picture window is open.

So calls and sites with support can work. Any other video needs the feature
[`BrowserInitiatedAutomaticPictureInPicture`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/third_party/blink/renderer/platform/runtime_enabled_features.json5#990),
marked experimental at our pin. (read in source)

**First step, before any code:** launch with `--enable-features=BrowserInitiatedAutomaticPictureInPicture`, play a video
with sound on an https page without the media action, and switch tabs. Repeat it with Safe Browsing set to No
protection: the
[safety check](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/picture_in_picture/auto_picture_in_picture_safe_browsing_checker_client.cc#106) answers
"unsafe" when it times out (read in source), and our lists are empty without a key (section 4.2). If the flag does not work, stop and bring
the result back; do not write our own trigger without a decision.

**Then**

- **On and off:** the content setting `AUTO_PICTURE_IN_PICTURE` through `HostContentSettingsMap`. Allow as the default
  skips the visit-count rule and Chromium's own first-use question; Block per site covers BH-185. (read in source)
- **State:** [`PictureInPictureWindowManager::Observer`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/picture_in_picture/picture_in_picture_window_manager.h#60)
  for enter and exit. (read in source)
- **Keys:** Space and the arrow keys are handled by Chromium's own window (KB-087). (read in source) The hardware play
  key (KB-088) was not checked.

**Facade:** `autoPictureInPictureEnabled` on the engine, a per-site value in the site settings, the
Picture in Picture state of section 7.1a.

**Traps**

- In private windows "ask" counts as "block", so auto Picture in Picture is off there. A default of Allow would turn it
  on. Keep the default at "ask" for private profiles. (read in source; that a private profile takes over the default is an
  assumption)
- `EngineLaunchArguments` merges `--disable-features` only. Give `--enable-features` the same merge, or a second value
  replaces the first. (read in source for ours; Chromium's part is an assumption)
- Triggers are tab switches. Hiding the window, or switching Spaces without changing Chromium's active tab, triggers
  nothing. (read in source; the Spaces case is an assumption)
- [The saved position](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/picture_in_picture/picture_in_picture_bounds_cache.h#30) is per tab. "Opens where
  it was last" across tabs (BH-187) has no Chromium support and needs its own small brief. (read in source)
- "Back to tab" ends in `BrowserWebContentsDelegate::ActivateContents`, which activates the tab and window. (read in source) Check that
  the shell also switches to the right Space.

**Smoke:** the first step above as a repeatable case, a call page with fake devices, a site set to Block, and "back to
tab" from another Space.

**Shell:** the setting and the per-site switch. The signs, the media tray (BH-184) and the menu commands are built and wait
for sections 7.1 and 7.1a.

Two more assumptions: that the feature works on our windows at all, and that a muted tab is excluded.

<details><summary>Files</summary>

- `IsCapturingVideo`: [chrome/browser/media/webrtc/media_stream_capture_indicator.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/media/webrtc/media_stream_capture_indicator.h#97)
- `IsCapturingAudio`: [chrome/browser/media/webrtc/media_stream_capture_indicator.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/media/webrtc/media_stream_capture_indicator.h#100)
- `IsCapturingTab`: [chrome/browser/media/webrtc/media_stream_capture_indicator.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/media/webrtc/media_stream_capture_indicator.h#107)
- `IsCapturingWindow`: [chrome/browser/media/webrtc/media_stream_capture_indicator.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/media/webrtc/media_stream_capture_indicator.h#110)
- `IsCapturingDisplay`: [chrome/browser/media/webrtc/media_stream_capture_indicator.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/media/webrtc/media_stream_capture_indicator.h#113)
- `kDisplayMedia`: [chrome/browser/media/webrtc/media_stream_capture_indicator.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/media/webrtc/media_stream_capture_indicator.h#47)
- `IsBeingMirrored`: [chrome/browser/media/webrtc/media_stream_capture_indicator.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/media/webrtc/media_stream_capture_indicator.h#104)
- `WebContents`: [content/public/browser/web_contents.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/web_contents.h#179)
- `enterpictureinpicture`: [chrome/browser/picture_in_picture/auto_picture_in_picture_tab_helper.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/picture_in_picture/auto_picture_in_picture_tab_helper.h#48)
- `AUTO_PICTURE_IN_PICTURE`: [components/content_settings/core/common/content_settings_types.mojom](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/content_settings/core/common/content_settings_types.mojom#346)
- `HostContentSettingsMap`: [components/content_settings/core/browser/host_content_settings_map.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/content_settings/core/browser/host_content_settings_map.h#76)
- `EngineLaunchArguments`: `app/ArktShell/ShellKit/Sources/ChromiumEngineKit/EngineLaunchArguments.swift`
- `BrowserWebContentsDelegate::ActivateContents`: [chrome/browser/ui/browser_web_contents_delegate/browser_web_contents_delegate.cc](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/browser_web_contents_delegate/browser_web_contents_delegate.cc#744)

</details>

## 8. Capture (#646)

**Result:** no patch for either.

### 8.1 Region

The facade's `CopyFrame` already calls
[`RenderWidgetHostView::CopyFromSurface`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/render_widget_host_view.h#249) with an empty source
rectangle, meaning the whole view. (built before) Add a rectangle. (read in source)

**Facade:** `copyFrame(rect:maxPixelSize:completion:)`, with the rectangle in points from the page view's top left.

**Traps:** clamp the rectangle to the view. Copy the frame when the selection starts, or the page may move under it.
Shell overlays are not in the result, which is what we want. (assumption)

### 8.2 Full page

Record the page once with
[`PaintPreviewBaseService::CapturePaintPreview`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/paint_preview/browser/paint_preview_base_service.h#160), in memory and
without a clip, then paint strips of that one recording with
[`PaintPreviewCompositorClient::BitmapForMainFrame`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/paint_preview/public/paint_preview_compositor_client.h#54). The
painting runs in a separate process. The page is not scrolled or resized. (read in source) That fits the design's
"Scroll stays where it is".

- The strips give the design's "Part 3 of 7". One recording means no seams between them. (read in source)
- The recording states the page's size, so no script in the page is needed. (read in source)
- Join and encode on the thread pool, as `CopyFrame` does. (built before)

**Not `PageContentScreenshotService`:** it cuts the recording to `clip_rect` and then cuts the same place out of it again
([line 72](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/page_content_annotations/content/page_content_screenshot_service.cc#72),
[line 151](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/page_content_annotations/content/page_content_screenshot_service.cc#151)), so every strip but the first is
empty. It also records the page again for each request. (read in source)

**Facade:** `captureFullPage(progress:completion:)` on the tab, returning an object with `stop`. The result is one PNG
that states its density. A page over the maximum (30,000 pixels high, 100 million pixels in all) gets a smaller scale and
is never cut.

**Traps**

- The unit of the recording is device pixels. (read in source; to confirm on the first run)
- A page that hangs never answers. Stop, a closed tab and a crash must each end the capture.
- Private windows: decline (decision 5). Recording there would be possible, so this is a choice, not a limit of Chromium.
- Video, WebGL and canvas may be missing or empty in a recording. Test all three. (assumption)

**Fallback:** one request for the whole page through `PageContentScreenshotService`, without strips. After that, DevTools'
`Page.captureScreenshot` with `captureBeyondViewport`
([`page_handler.cc`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/devtools/protocol/page_handler.cc#1420)), through `DevToolsAgentHost`. It draws the
real page but resizes the view while it works, so the user may see it flicker. (read in
source; the flicker is an assumption)

**Smoke:** a page 10,000 points tall with a numbered stripe every 100 points; read the stripes back from the PNG. Add a
fixed header, a lazy image, a canvas, a WebGL scene, a cross-site frame, a closed tab during capture, and Little Arkt.

**Shell:** the frame, dock and toast of `design/capture/README.md`, and Cmd-Shift-drag, which must be taken before the
page gets it.

<details><summary>Files</summary>

- `CopyFrame`: `engine/arkt/api/arkt_engine_facade.mm`
- `PageContentScreenshotServiceFactory::GetForProfile`: [chrome/browser/page_content_annotations/page_content_screenshot_service_factory.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/page_content_annotations/page_content_screenshot_service_factory.h#26)
- `clip_rect`: [components/page_content_annotations/content/page_content_screenshot_service.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/page_content_annotations/content/page_content_screenshot_service.h#42)
- `Page.captureScreenshot`: [content/browser/devtools/protocol/page_handler.cc](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/devtools/protocol/page_handler.cc#140)
- `captureBeyondViewport`: [content/browser/devtools/protocol/page_handler.cc](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/devtools/protocol/page_handler.cc#1416)
- `DevToolsAgentHost`: [content/public/browser/devtools_agent_host.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/devtools_agent_host.h#43)

</details>

## 9. Previews (#650)

### 9.1 Mail and calendar cards

**Result:** no patch.

- **Reader:** [`RenderFrameHost::ExecuteJavaScriptInIsolatedWorld`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/render_frame_host.h#624) on
  the pinned tab's main frame, with a world id of our own. The page cannot see or change the script.
  (read in source)
- **Fallback picture:** `copyFrame` as it is. A tab hidden for a while has no frame to copy;
  [`WebContents::IncrementCapturerCount`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/web_contents.h#933) with `stay_hidden` keeps one coming
  while its returned handle lives. (read in source; that a picture is ready for a card at 500 ms is an
  assumption)

**Facade:** `readPage(script:completion:)` returning JSON text. The scripts live in the app, so a changed site needs no
engine build. Limit the call to scripts the app ships.

**Traps**

- Run the reader in Chrome's internal isolated world, `ISOLATED_WORLD_ID_CHROME_INTERNAL`
  ([ids](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/common/chrome_isolated_world_ids.h#14)), which the page cannot see. Not in world 1,
  [`ISOLATED_WORLD_ID_CONTENT_END`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/common/isolated_world_ids.h#19): script Boosts run there, and
  the page-size script and the element picker share it, so keep their variable names apart. Extensions count up from 6.
  (read in source)
- Check that the page's host matches the reader before running it and again in the reply.
- Never wake a discarded tab for a preview: that makes a network request. (assumption)
- Treat the result as untrusted text. Limit its size and never render it as HTML.
- Hold the capture handle for one picture only, or the hidden tab keeps drawing. (read in source)

**Smoke:** a loopback page with a fake message list: the reader returns it, a page script cannot see the reader's
variables, and a hidden tab still gives a picture. Log server hits and expect none.

### 9.2 Link previews

**Blocked by decision 2.** The hover event exists (`TargetURLChanged`, patch 0010). (built before) A picture of the target needs a
hidden page that really loads it: requests, scripts and possibly side effects of opening a link.

| Choice | Network | What the card shows |
|---|---|---|
| **Only what is already open (recommended first)** | none | title and picture if the target is open in a tab, otherwise title from history and the host |
| Load on Shift only | yes, asked for by the user | a real picture, from a private profile without cookies |
| Load after a pause | yes, for any hovered link | as designed, but the copy must change |

<details><summary>Files</summary>

- `copyFrame`: `engine/arkt/api/arkt_engine.h`
- `stay_hidden`: [content/public/browser/web_contents.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/web_contents.h#935)
- `TargetURLChanged`: `engine/arkt/api/arkt_engine.h`

</details>

## 10. Boosts (#645)

**Result:** two routes can work. **Recommended: our own small class in the page process, for one new patch.** The
built-in extension needs no patch but has more traps. Neither was tried.

| | A. Our own engine code | B. Built-in extension |
|---|---|---|
| Patch | 1 patch file, 2 upstream files, 1 code hunk; 2 hunks with scripts | none, or 1 line if its first check fails |
| Which pages | the browser sends a Boost only to a frame of its host | the extension may run everywhere; we must limit it |
| CSS strength | generated CSS can win over the page's `!important` | page rules can win |
| First page after launch | rules go out with each navigation, no waiting | the shell must wait for a load |
| Our own code | more: a class, an interface, a browser part | less, but on a loader meant for developers |

Route A takes the budget to 18 patch files, 25 upstream files and 9 seam files, before E3a and E3b. E3 is planned to end
near the cap of 12 seam files, so this needs the maintainer's yes (decision 3).

### 10.1 Route A: our own engine code

1. A class in the overlay, `arkt/renderer/boost_agent`, derived from
   [`content::RenderFrameObserver`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/renderer/render_frame_observer.h), with one small interface of ours
   (rules in, nothing out). (proposal)
2. The patch: create it in
   [`ChromeContentRendererClient::RenderFrameCreated`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/renderer/chrome_content_renderer_client.cc), where Chrome
   creates about twenty classes of the same kind, and add the dependency to `chrome/renderer/BUILD.gn`. (the place is
   read in source) CSS alone needs only this hunk.
3. In the browser, an observer per tab sends the matching rules in
   [`ReadyToCommitNavigation`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/web_contents_observer.h#356) through
   [`RenderFrameHost::GetRemoteAssociatedInterfaces`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/render_frame_host.h#689). Chromium's ad
   filter [does the
   same](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/subresource_filter/content/browser/content_subresource_filter_throttle_manager.cc#189) for the page about to load. (read in source) That the rules arrive before the new page starts follows from
   this, but is an assumption for ours.
4. In [`DidCreateDocumentElement`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/renderer/render_frame_observer.h#129), add the CSS with
   [`WebDocument::InsertStyleSheet`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/third_party/blink/public/web/web_document.h#152), as two sheets of different
   [`WebCssOrigin`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/third_party/blink/public/web/web_css_origin.h):
   - **CSS we generate** (colors, fonts, hidden elements) at `kUser`, every rule with `!important`. It then wins over the page.
   - **The user's own CSS** from the code pane at `kAuthor`. At `kUser`, a rule without `!important` loses to every rule of the
     page, so ordinary CSS would often do nothing.

   (calls read in source; the timing before first paint is an assumption)
5. **Scripts do not run there.** Chromium calls `DidCreateDocumentElement` in a
   [plain loop over its observers](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/renderer/render_frame_impl.cc#4262), and a script can delete the frame. Use
   [`ChromeContentRendererClient::RunScriptsAtDocumentStart`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/renderer/chrome_content_renderer_client.cc#1488), a second hunk
   in the same file. (read in source) Run them with `ExecuteScriptInIsolatedWorld`, in world 1 (see section 9.1).
   [`JsCommunication`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/js_injection/renderer/js_communication.cc) does the same. (read in source)
   The extensions' call already there can delete the frame too. Take a weak pointer to our agent before it, run ours after it, and
   check the pointer before our first script and after each one.
6. Live preview uses the same interface: remove the old sheet, add the new one. (assumption)

**Also looked at**

- **`js_injection`,** Chromium's ready-made part for this, used by
  [Android's WebView](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/android_webview/renderer/aw_content_renderer_client.cc#274). It has document start, host rules and
  separate worlds, but Chrome does not create it. It needs the same patch with two or three hunks and handles scripts
  only, not CSS. Better than our own class only if script Boosts become the main case. (read in source)
- **From the browser only, no patch:** run a script through `ExecuteJavaScriptInIsolatedWorld` when a navigation
  finishes. It arrives after the page has begun, so the page can flash without its Boost. Good for the element picker,
  not for Boosts. (the call is read in source; the flash is an assumption)

### 10.2 Route B: a built-in extension

1. Ship a folder in the app with a manifest only: a fixed `key`, `<all_urls>` host permission and `scripting`.
2. Load it with [`ComponentLoader::AddOrReplace`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/extensions/component_loader.cc#389). A comment calls it a
   developer tool, and no caller outside its tests was found. If it does not hold, add our id to
   [the allowlist](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/extensions/component_extensions_allowlist/allowlist.cc) and use `Add`. (read in source)
3. Get its loader from
   [`UserScriptManager::GetUserScriptLoaderForExtension`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/extensions/browser/user_script_manager.h#52). (read in source)
4. For each Boost, build a `UserScript` with the host's patterns, document start and inline CSS or script, then call
   [`AddPendingDynamicScriptIDs`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/extensions/browser/extension_user_script_loader.h#68) and
   [`AddDynamicScripts`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/extensions/browser/extension_user_script_loader.h#86). (calls read in source; that they reach
   normal pages for a built-in extension is an assumption)

Chromium's embedder scripts would be simpler, but reach
[guest processes only](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/extensions/browser/user_script_loader.cc#553). (read in source)

**Traps of route B only**

- **A manifest without a `key` stops the browser at startup.**
  [`GenerateId`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/extensions/component_loader.cc#130) checks for it. (read in source)
- **A built-in extension may run on every page.**
  [`PermissionsData`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/extensions/common/permissions/permissions_data.cc) exempts it from the restricted list, which covers
  `chrome://` pages, the Web Store and other extensions. (read in source)
- Each script id must start with `kDynamicContentScriptPrefix` or `kDynamicUserScriptPrefix`. Any other id stops the
  browser. (read in source)
- Pass an empty set of persistent ids to `AddDynamicScripts`, or the scripts are stored between sessions. (read in source)
- A script stays out of private windows unless `set_incognito_enabled(true)` is set on it, so "off" is the default.
  (read in source)
- The manifest is read on the UI thread, and scripts load later. The shell waits for the completion before it opens the
  first window. (read in source)
- An empty script or stylesheet is taken for a file and read from disk. Never add one. (read in source)
- CSS is added at the page's own level, so a page rule with `!important` can win. (read in source)
- Keep it out of our extension list, "Reset" and import. (assumption: component extensions are already left out of the
  list, which was built before)

### 10.3 Both routes

**First check (half a day):** on one page, one CSS Boost at first paint with route A. Try route B only if the patch is
declined.

**Facade:** `setBoosts(_:completion:)` with the full list (id, host, CSS, script, enabled), `previewBoostCSS(_:)` and
`pickElement(completion:)` on the tab. (proposal) The picker is a script in an isolated world that returns a selector,
stored as a CSS rule.

**Traps**

- **Private windows (decision 4).** While Boosts are off there, our browser part sends nothing to a tab whose profile is off the
  record. Check it in the one place that sends, so preview and picker follow it as well. (proposal)
- Accept http(s) hosts only, and refuse the Web Store, in one place in the overlay. (proposal)
- Decide what happens to frames from other hosts inside a page. Proposed: a Boost applies to the page's own host only.
- A page can move to another host, or a frame can be reused, between sending and loading. Clear old rules on every
  navigation. (assumption)
- "A broken script cannot crash the tab" holds for errors. An endless loop still hangs the page, so a Boost needs an off
  switch that works while its page is stuck. (assumption)
- Pages restored from the back-forward cache keep the CSS they had. Update them when shown, or keep them out of the
  cache after a Boost changes. (assumption)

**Smoke:** CSS visible at first paint, another host untouched, off and on without a restart, a script that throws, a script that removes its own frame, a page
with a strict content policy, the user's CSS without `!important` on a plain page, a page with `!important` rules, a private window, the Web Store and `chrome://version`
untouched, back and forward, and the first page after a restart.

**Shell:** the panel and code pane of `design/boosts/README.md`, and the model in ArktCore.

<details><summary>Files</summary>

- `chrome/renderer/BUILD.gn`: [chrome/renderer/BUILD.gn](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/renderer/BUILD.gn#1)
- `kUser`: [third_party/blink/public/web/web_css_origin.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/third_party/blink/public/web/web_css_origin.h#10)
- `kAuthor`: [third_party/blink/public/web/web_css_origin.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/third_party/blink/public/web/web_css_origin.h#10)
- `DidCreateDocumentElement`: [content/public/renderer/render_frame_observer.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/renderer/render_frame_observer.h#129)
- `ExecuteScriptInIsolatedWorld`: [third_party/blink/public/web/web_local_frame.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/third_party/blink/public/web/web_local_frame.h#404)
- `js_injection`: [components/js_injection/renderer/js_communication.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/js_injection/renderer/js_communication.h#13)
- `ExecuteJavaScriptInIsolatedWorld`: [content/public/browser/render_frame_host.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/render_frame_host.h#624)
- `Add`: [chrome/browser/extensions/component_loader.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/extensions/component_loader.h#86)
- `UserScript`: [extensions/common/user_script.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/extensions/common/user_script.h#32)
- `kDynamicContentScriptPrefix`: [extensions/common/user_script.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/extensions/common/user_script.h#62)
- `kDynamicUserScriptPrefix`: [extensions/common/user_script.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/extensions/common/user_script.h#65)
- `AddDynamicScripts`: [extensions/browser/extension_user_script_loader.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/extensions/browser/extension_user_script_loader.h#86)
- `set_incognito_enabled(true)`: [extensions/common/user_script.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/extensions/common/user_script.h#260)

</details>

## 11. What was read, and how

- Chromium files at the tag, fetched one by one from the public mirror. Links point to the lines used.
- In this repository: the connector design, the overlay window and link code, patches 0008 to 0010, the facade and its
  header, the smoke runner, `EngineAPI`, and the designs for settings, previews, capture and Boosts.
- One outside test: one request to each public Safe Browsing endpoint with Chromium's placeholder key.
- Google's public pages linked in section 4.2, read on 2026-12-25. No sign-up and no key request.
- Not done: no build and no run.
