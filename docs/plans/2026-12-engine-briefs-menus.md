# Engine briefs: link to selected text, split from the page menu, printing, parked tabs and thumbnails

Build-ready briefs for #568, #907, #906, #480 and #442, written on 2026-12-26 while no engine build was possible.
Nothing here was compiled or run. It uses the form, marks and rules of `docs/plans/2026-12-engine-briefs-pages.md`
(sections 1 and 2):

- **read in source:** seen in Chromium's or our code at the pin, but not run by us;
- **built before:** already works in Arkt;
- **assumption:** inferred. Turn it into a smoke result before building on it.

Facade names, shell work, sizes and smoke cases are proposals and carry no mark. Links are at our pin, `156.0.8078.48`.

## 1. Summary

**By reading, four of the five need no new patch file.** Two of those four take a few lines out of, or add them to,
patch 0016, which we already carry. Only printing a selection (#906, second step) needs a new one.

| Order | Work | Issue | Section | Size | Patch | Waits for |
|---|---|---|---|---|---|---|
| 1 | Selected text for Copy URL | #568 | 2 | S | none | nothing |
| 2 | Print with the macOS panel | #906 | 4.1 | S | 0016 changes, no new file | decision 1 |
| 3 | Live check of page thumbnails | #442 | 6 | S | none | nothing |
| 4 | Open Link in Split View | #907 | 3 | S | 0016 changes, no new file | decisions 3 and 4, the move to 160 |
| 5 | Parked tabs hidden from DevTools | #480 | 5 | M | none | nothing |
| 6 | Print only the selection | #906 | 4.2 | S | 1 new, 1 file | decision 2 |

Sizes: S is up to a day of engine work, M is two to four days, each with its smoke run. They are estimates.

**Budget.** On `main` at f94b270b: 17 patch files, 8 of them seam and hook patches, with a cap of about 12. Rows 1 to 5 change none of these
counts. Row 6 adds one patch file and one upstream file. **There is no free place for it.** Five more seam and hook
patches are planned already, one file each: the move to 160 (full screen), docked Developer Tools (#996), Boosts (#645),
prompts, and in-tab sheets. 8 + 5 = 13, and row 6 would make it 14.

### Decisions the maintainer can change

All four were chosen for the build on 2026-12-26, as proposed; the maintainer can change them.

1. **Printing (#906): accept the system print panel?** It is native, but it blocks the whole app while it is open, and nobody has
   looked yet at whether it shows a preview for our pages. Chosen: yes. It is Chromium's own path, and needs no new patch file.
   That the open panel blocks the whole app is proposed for the first version; the maintainer has not confirmed it.
2. **Printing a selection (#906): one small new patch?** Without it, the panel always prints the whole page. Chosen: not
   now, since the plan is already one over the cap. Ship row 2, call the menu item "Print...", and keep #906 open for
   the selection until a place is free.
3. **Opt-Cmd-click on a link (#907).** The shell's rule is Little Arkt (#356, on by default). Section 6.2 of
   `2026-12-engine-briefs-pages.md` first sent the same click to Split View; it is corrected together with this document.
   Chosen: keep Little Arkt, and let only the menu item make a split. With the Little Arkt setting off, the click opens a
   background tab.
4. **Where a split is not possible (#907).** Chosen: with four panes already open, show "Cannot Add New Pane" as the other
   split commands do. In Little Arkt, a Peek and a private window, open the link the way Open Link in New Tab does.

### Names on Chromium 160

The engine moves to 160.0.8195.45. The calls these briefs build on still exist there, with these differences. (read in source) That they behave
the same was not checked.

| Section | At our pin | On 160 |
|---|---|---|
| 3 | `WindowOpenDisposition::NEW_SPLIT_VIEW` | `WindowOpenDisposition::kNewSplitView`; the number stays 12 |
| 3 | `OpenLinkInSplitView(layout)` | `OpenLinkInSplitView()` |
| 4 | `chrome::Print` prints the active tab | it asks `GetWebContentsToPrint` which contents to print |

## 2. Selected text for Copy URL (#568)

**Result:** no patch. The page already reports its selection to the browser process, so the answer needs no question to
the page. (read in source)

**What exists**

- The page sends every change of its selection to
  [`RenderFrameHostImpl::TextSelectionChanged`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/renderer_host/render_frame_host_impl.cc#9733). That stores the text in the view and tells every
  observer through [`WebContentsObserver::OnTextSelectionChanged`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/web_contents_observer.h#978), with the frame it came from. (read in source)
- [`RenderWidgetHostView::GetSelectedText`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/render_widget_host_view.h#156) returns the stored text at once. (read in source)

**The issue's plan is not enough on its own.** It asks for `GetSelectedText()` alone. Three cases would give a wrong
link: (read in source)

- **Frames.** Frames that share the main page's process also share its view. Text selected in such a frame looks like the
  page's own.
- **Passwords.** The observer call leaves out text from
  [password fields](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/renderer_host/render_frame_host_impl.cc#9763). The view keeps what the page sent.
- **Old text.** A page with no selection at all
  [sends nothing](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/renderer/render_frame_impl.cc#6279). When the next document keeps the same view, the old text stays.

**Build**

- Our `TabObserver` is already a `WebContentsObserver`. Override `OnTextSelectionChanged` and keep one yes or no: the last
  report came from the primary main frame, and its text was not empty.
- Set it back to "no" in `DidFinishNavigation` when a new document commits in the primary main frame, and in
  `SetContents`. A move inside the same document and a cancelled load keep it.
- When asked: if "yes", return `GetSelectedText()` of the main frame's view, otherwise nil. This way we hold no second copy
  of what may be a very long text.

**Facade:** a read-only `selectedText` on the tab, nil without a selection. No event. Never log the text.

**Traps**

- A script that calls `getSelection().removeAllRanges()` leaves no selection, so by the third case above the page may
  report nothing and the old text stays. (assumption) If the smoke run shows it, accept it: the user gets an offer for text
  that was selected a moment ago.
- After Back to a page that was kept in memory, the text may still be marked while we answer nil. (assumption) No offer is
  shown, which is harmless.
- A tab that is parked, closed or not inserted yet answers nil.
- Private windows need nothing special: the text goes only into the link the user copies.

**Smoke:** select text, then Cmd-Shift-C, and open the copied link: it scrolls to the text and marks it. Then: a selection
in a frame from the same site and in one from another site, in a password field, after a click that clears it, after
`removeAllRanges()`, after a link to a new page on the same site, after a cancelled load, after Back, and after Find
ends with its match kept.

**Shell now:** the contract rule `selectionIsReported` with a `selectText` driver for `InMemoryEngine` and FakeEngine. The
runner's existing `selectedText` driver reads the page by script and stays as the second opinion. The offer itself is
built (#404) and waits only for the engine. The header member, in both copies, lands with the engine code.

<details><summary>Files</summary>

- `TabObserver`: `engine/arkt/api/arkt_engine_facade.mm`
- `selectedText(of:)`: `app/ArktShell/ShellKit/Sources/EngineAPI/EngineClient.swift`
- The offer: `app/ArktShell/ShellKit/Sources/ShellUI/Window/ShellWindowController+CopyLink.swift`
- `selectedText` driver: `app/ArktShell/App/Engine/EngineContractRunner.swift`

</details>

## 3. Open Link in Split View (#907)

Build this together with Cmd-Opt-click (#114), after the move to 160: the value has another name there, and no one spelling
works on both.

**Result:** no new patch file. The menu item is sent through the link question the shell already answers (#313, #345), so
neither the menu item nor a clicked link makes a split in Chromium. One rare way stays open (Traps).

**What exists**

- Patch 0016 hides `IDC_CONTENT_CONTEXT_OPENLINKSPLITVIEW` on Arkt windows. (built before)
- Chromium's own handler,
  [`OpenLinkInSplitView`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/renderer_context_menu/render_view_context_menu.cc#5996), opens a background tab and then
  [joins it with the active tab](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/renderer_context_menu/render_view_context_menu.cc#6045) in Chromium's tab strip. The shell knows nothing about that split. (read in source)
- A link opened with `NEW_SPLIT_VIEW` passes
  [`OpenURLFromTab`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/browser_web_contents_delegate/browser_web_contents_delegate.cc#538), where patch 0009 asks `ShouldDropLinkOpenedFromTab`. That function ignores this
  value, and everything that comes from a menu. (read in source)

**Two ways**

| Way | Patch | Cost |
|---|---|---|
| **Send the item through the link question (recommended)** | hunks in 0016's two files | no split in Chromium, one path for the shell |
| Let Chromium split, watch [`OnSplitTabChanged`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/tabs/tab_strip_model_observer.h#580), then undo it from a posted task | only the hidden item comes back in 0016 | the new tab is made and shown first, extensions see a split come and go, and the shell must move a finished tab |

**Build**

1. In patch 0016's class, take the command out of the hidden list and override `ExecuteCommand`. On a window without a
   Views widget it handles this one command: build the parameters with
   [`GetOpenURLParamsWithExtraHeaders`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/renderer_context_menu/render_view_context_menu_base.h#195), disposition `NEW_SPLIT_VIEW`, from a context menu, and call `OpenURL` on the
   page. Everything else goes to the base class. No new dependency is needed.
2. In `ShouldDropLinkOpenedFromTab`, accept `NEW_SPLIT_VIEW`. A menu's parameters
   [count as started by the browser](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/renderer_context_menu/render_view_context_menu_base.cc#537), not by the page (read in source), so for this value, when it comes from a menu, skip
   the checks for page and user gesture. All other menu items must stay unasked. This is the same switch that section 6.2
   of the pages brief (#114) changes: make it one change, in whichever of the two is built first.
3. Tell the shell which of the two it was. The menu passes no modifier keys; an Opt-Cmd-click passes Option and Command.
   `ModifierFlagsForDisposition` returns nothing for this value today, so `LinkActivation` needs one more field for it.
4. **Never let a link with `NEW_SPLIT_VIEW` pass our hook.** This stays in the overlay; patch 0009 does not change. Its hunk can only
   drop a link, so for this value the hook always answers "drop". If the shell did not take the link, or the hook filters
   it out (not http(s), a form, no user gesture), it posts a task that opens a copy of the parameters from the same page with
   `NEW_BACKGROUND_TAB`. Set `started_from_context_menu` on the copy, so that the hook does not ask the shell a second
   time. Hold the page weakly: it may be gone by then.
5. Show the menu item only for http(s) links: where patch 0016 removes its hidden items, remove this one for any other link.

**Facade:** no new call and no event. Only the comment on `disposition` in both header copies gains the new value. In Swift, add
`EngineDisposition.newSplitView` with the value 12.

**Traps**

- **Opt-Cmd-click today.** The page's process maps it to
  [split view](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/third_party/blink/renderer/core/loader/navigation_policy.cc#62), which reaches us as
  [`NEW_SPLIT_VIEW`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/renderer/render_frame_impl.cc#1303). Our hook does not handle that value, so the shell is not asked. (read in source) Chromium then
  opens a tab, [joins it with the active tab](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/navigator/browser_navigator.cc#1008) and shows it. (read in source) Little Arkt
  should therefore not open for such a click on a link in the Chromium build, although the setting is on. (assumption: we
  found no record of anyone trying it) Step 2 repairs this as well; check it in the same run.
- In a tab that is already in a Chromium split, `OpenURLFromTab`
  [navigates the other half](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/browser_web_contents_delegate/browser_web_contents_delegate.cc#555) before our hook runs. (read in source) After step 4 a tab gets into such a split only as the next
  trap says, or perhaps through an extension. (assumption)
- **Known gap: `window.open` during an Opt-Cmd-click.** Step 4 covers links that go through `OpenURLFromTab`. When a page
  calls `window.open` while such a click is handled, [the click's keys decide](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/third_party/blink/renderer/core/page/create_window.cc#323) as well, but the new page comes in through
  [`AddNewContents`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/browser_web_contents_delegate/browser_web_contents_delegate.cc#667), past our hook, and Chromium makes its split. (read in source) Proposed: accept it at first. If the smoke
  run shows that it matters, undo that split from `OnSplitTabChanged` in a posted task, as in the second way above.
- Chromium adds the item [only in normal browser windows](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/renderer_context_menu/render_view_context_menu.cc#2010). (read in source) In a Little Arkt window made from a page's popup it should
  therefore be missing. (assumption) That is fine.
- With the feature parameter [`split_view_horizontal_direct_access`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/tabs/features.cc#23), off by default, the item is a submenu that does not pass
  `ExecuteCommand`. (read in source) Keep it off.
- The item's title changes to "right view" or "left view" when the tab is in a Chromium split. Apart from
  the known gap it never is, so the title stays the normal one. (read in source)
- The shell must not call the engine before it has answered. It opens the split from the next turn, as Peek does.
- The shell opens the page by its address, so the page gets no referrer. A link opened in a Peek has the same limit.

**Smoke:** the item is in the menu of a link and not in that of a `mailto:` link. Picking it makes one new tab, no Chromium split
(`chrome.tabs.query` shows no `splitViewId`), and an Arkt split with the page on the left. Repeat in a pane of a split, in a
full split, in Little Arkt (where the item may be missing), in a private window and in a Peek. Then a real Opt-Cmd-click on a link, and one on a
button that calls `window.open` (record what happens). A Cmd-click and Open Link in New Tab must not change.

**Shell now:** all of it, against `InMemoryEngine`: the new disposition, a decision in `ShellEngineHost` before the Little Arkt
and Peek rules, and the split through `addToSplit` next to the link's own tab, not simply the focused one. FakeEngine cannot
show the menu item, but its link question can carry the value in tests.

<details><summary>Files</summary>

- `ShouldDropLinkOpenedFromTab`, `LinkActivation`: `engine/arkt/browser/arkt_link_activation.h` and `.cc`
- `ModifierFlagsForDisposition`: `engine/arkt/api/arkt_engine_facade.mm`
- The hidden list: `IsViewsFollowUpCommand` in patch 0016
- `ShellEngineHost`: `app/ArktShell/ShellKit/Sources/ShellUI/Window/ShellEngineHost.swift`
- `EngineDisposition`: `app/ArktShell/ShellKit/Sources/EngineAPI/EngineCommand.swift`
- `addToSplit`: `app/ArktShell/ShellKit/Sources/ShellUI/Sidebar/SidebarSource.swift`

</details>

## 4. Native printing (#906)

### 4.1 Print with the macOS panel

**Result:** one default setting in the overlay, and a few lines in patch 0016. Chromium can already print without its
preview.

**What exists**

- The setting [`prefs::kPrintPreviewDisabled`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/common/pref_names.h#999) turns the preview off. Each way to print follows it: (read in source)

| Way to print | Where it is read |
|---|---|
| Cmd-P | [`chrome::Print`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/browser_commands.cc#2445) |
| Page menu | [`ExecPrint`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/renderer_context_menu/render_view_context_menu.cc#5591) |
| `window.print()`, and the PDF viewer's button | the page process gets [a switch](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/chrome_content_browser_client.cc#3029) when it starts |

- Printing then goes to [`PrintNow`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/printing/print_view_manager_common.cc#90) and ends in
  [`PrintingContextMac::AskUserForSettings`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/printing/printing_context_mac.mm#433), which runs an `NSPrintPanel`. (read in source)

**Build**

- `SetDefaultPrefValue(prefs::kPrintPreviewDisabled, base::Value(true))` on the profile's prefs in
  `ArktBrowserMainExtraParts::PostProfileInit`, for every profile, not only the first. We already make the same call on the
  local state (built before); on a profile it is new to us, as in `2026-12-engine-briefs-pages.md`, section 4.1.
- Take `IDC_PRINT` out of patch 0016's hidden list. Hold the item disabled while a sheet is up, as `IsDisabledWhileModal` does for Cmd-P.
- In the same class, name the item "Print..." when text is selected too. Chromium may
  [call it a print of the selection](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/renderer_context_menu/render_view_context_menu.cc#2792), (read in source) but the whole page is printed until 4.2 is built.

**Facade:** nothing. `EngineCommand.print` stays.

**Traps**

- **The panel is [modal for the whole app](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/printing/printing_context_mac.mm#479)** and runs a nested loop. (read in source) Facade calls that arrive meanwhile should be put off by
  `RunOrDefer`, and the page should wait. (assumption) Check that events still come and that quitting works.
- **Only page processes started later get the switch.** (read in source) Our default must be set before the first one starts. If the
  first page after a launch still shows the preview from `window.print()`, set the switch at start instead: Chromium
  [turns the switch into the setting](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/prefs/chrome_command_line_pref_store.cc#85). (read in source)
- **A page that prints again and again.** Without the preview, Chromium
  [slows such calls down](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/printing/renderer/print_render_frame_helper.cc#1201), unless the user started them. (read in source) Try a page that prints in a loop.
- **Private windows** should inherit the default from their profile. (assumption)
- The job runs through Chromium's print service, a helper process. Signing and the sandbox of a Distribution build may matter there. (assumption)
- The panel takes the job's name from the title of the page's
  [window](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/printing/printing_context_mac.mm#456). (read in source) A saved PDF gets it as its name (assumption), so check that a private window's title reveals nothing it should not.

**Smoke:** never print on paper: use Save as PDF, or Cancel. Cmd-P, the page menu, an image's menu, `window.print()` on the first page after a
launch, a PDF, a page range, Cancel, a second print right after, a private window, Little Arkt, and closing the tab from
another window's script while the panel is open. In each case no `chrome://print` target exists.

### 4.2 Print only the selection

**Not now, see decision 2.**

**Result:** a new patch of one file. On the Mac the panel has no choice for the selection, and Chromium
[says so in a comment](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/printing/printing_context_mac.mm#446). (read in source) After 4.1, "Print Text Selection" would print the whole page.

- In `AskUserForSettings`: when the page has a selection, add `NSPrintPanelShowsPrintSelection` to the panel's options. After OK, copy
  the panel's `selectionOnly` to [`PrintSettings::set_selection_only`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/printing/print_settings.h#235). (proposal) The rest of the path already
  [passes it to the page](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/printing/browser/print_manager_utils.cc#58), which then
  [prints a copy of the selection](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/printing/renderer/print_render_frame_helper.cc#923). (read in source)
- Clear the page ranges in that case. The page process
  [expects none](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/printing/renderer/print_render_frame_helper.cc#2643) together with a selection. (read in source)
- A PDF has no such choice: the page process
  [does not allow it](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/printing/renderer/print_render_frame_helper.cc#924). (read in source) The panel must not offer it there.
- The panel cannot know whether the user picked "Print Text Selection" or Cmd-P, because the system path
  [drops that information](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/printing/print_view_manager_common.cc#90). (read in source) Proposed: the menu item reads "Print..." on Arkt windows, and the user picks the selection in the panel.

**Without this patch:** show the item as "Print..." only, and leave the second acceptance criterion of #906 open.

**A panel attached to its window** instead of an app-wide one would be nicer. AppKit has one with a completion block
(assumption), and it would go into the same function. Look at it only when 4.2 is built.

**Shell now:** nothing. The File menu has Print, and the page commands forward it.

<details><summary>Files</summary>

- `PostProfileInit`: `engine/arkt/browser/arkt_browser_main_extra_parts.mm`
- `IsDisabledWhileModal`: `engine/arkt/browser/arkt_browser_window.mm`
- `RunOrDefer`: `engine/arkt/api/arkt_engine_facade.mm`
- The Print menu item: `app/ArktShell/App/MainMenu.swift`

</details>

## 5. Parked tabs hidden from DevTools (#480)

**Result:** no patch, if a parked tab stops being a page at all. It becomes plain data, and turns into a page when it is shown.

**What exists**

- `ParkDuplicate` clones the tab and keeps the clone outside every tab strip. (built before)
- [`chrome.debugger.getTargets`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/extensions/api/debugger/debugger_api.cc#1266) lists what
  [`GetOrCreateAll`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/devtools/devtools_agent_host_impl.cc#179) returns, and that
  [walks every page in the process](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/devtools/render_frame_devtools_agent_host.cc#285). (read in source)
- Nothing in that path asks us. It leaves out only other profiles, tab-level targets, parts of PDFs, and
  ["privileged" pages](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/extensions/api/debugger/debugger_api.cc#1281). (read in source) That mark
  [is set at creation and never changes](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/web_contents.h#191), so a reopened tab would keep it for good. (read in source) It does not help us.

**Three ways**

| Way | Patch | Cost |
|---|---|---|
| **Keep data, not a page (recommended)** | none | more facade code; also hides the tab from `chrome://inspect` and saves its memory |
| Skip parked tabs in `getTargets` | 1 new, 1 or 2 files | small, but takes a place under the cap, and the attach check needs the same line |
| Mark the page as privileged | none | wrong: the mark stays after reopening |

**Build**

1. In `ParkDuplicate`, clone as today. Chromium
   [copies the history and the session storage](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/renderer_host/navigation_controller_impl.cc#3032) into the clone. (read in source)
2. In the same call, take from the clone: its entries, with
   [`FromNavigationEntry`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/sessions/content/content_serialized_navigation_builder.h#41); the index of the current one; its address and title; and its session storage handles, from
   [`GetSessionStorageNamespaceMap`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/navigation_controller.h#711). Then destroy the clone. An extension cannot ask in between, since all of this is one step on the UI thread.
3. When shown, make a page with
   [`CreateWithSessionStorage`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/web_contents.h#422) and fill it with
   [`Restore`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/navigation_controller.h#473), from
   [`ToNavigationEntries`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/sessions/content/content_serialized_navigation_builder.h#62). Then insert it as `unpark` does today.

**Why the clone in step 1:** two pages must never share session storage; Chromium
[warns about it](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/web_contents.h#420). (read in source) The original may still be open, as with Duplicate. The clone's storage is
[copied at once](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/dom_storage/session_storage_namespace_handle_impl.cc#78) and belongs to nobody else, and it lives as long as we hold its handle. (read in source)

**Facade:** no change in the header. A parked tab still answers address, title, history and close.

**Traps**

- `contents` is empty while a tab is parked. Each place that reads it must use the saved values or answer "nothing". Look at every
  use of `_parked`, and at the back and forward entries.
- Let go of the saved data before the profile goes away.
- A tab parked twice, or closed while parked, must report `TabClosed` exactly once, as today.
- What a clone keeps and saved data may lose: the link to the page that opened it, and an own zoom or user agent. (assumption)
  Compare a tab reopened before and after the change.
- Entries with posted form data must ask before they are sent again. (assumption: session restore uses the same calls)
- Someone who has Developer Tools or an automation tool attached can still see the clone for an instant, because Chromium then
  [announces every new page](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/devtools/render_frame_devtools_agent_host.cc#304). (read in source) Accept this.

**Smoke:** extend `parked-probe`: add the `debugger` permission, and count targets by address in `report()`. Close a tab: 0 targets for
it. Reopen it: 1. Then its history (length, Back), its scroll position, a value in `sessionStorage`, a half-filled form, a
closed Peek, a closed pane, a private tab, Duplicate with both tabs open and storage changed in one of them, closing the window with parked tabs, and quitting with some. Run contract rule 10.
Compare memory with ten parked tabs before and after.

**Shell now:** nothing changes in the shell. The probe extension can be extended now, since it is only a test page.

<details><summary>Files</summary>

- `ParkDuplicate`, `parkContents`, `unpark`, `closeParkedWithReason`: `engine/arkt/api/arkt_engine_facade.mm`
- The probe: `engine/test-extensions/parked-probe/sw.js` and `manifest.json`
- `park`: `app/ArktShell/ShellKit/Sources/ShellUI/Window/ShellWindowController+Reopen.swift`

</details>

## 6. Page thumbnails: what is left (#442)

**Result:** no engine code. What remains is one live check, with its result written into
`docs/plans/2026-10-24-engine-week3-results.md`, and the note about clearing history. The two Swift items landed with #462.

**The rule to check:** a hidden tab gives its last picture without being shown or woken; a tab whose picture is gone, or that
was discarded, gives nil.

**When Chromium drops the picture** (read in source)

- Our copy asks [`IsSurfaceAvailableForCopy`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/renderer_host/render_widget_host_view_mac.mm#700) first. It is true while the view
  [has a valid surface](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/renderer_host/delegated_frame_host.cc#260), and dropping the picture
  [takes that away](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/renderer_host/delegated_frame_host.cc#570).
- A hidden tab's picture goes when it is
  [5 minutes old](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/viz/client/frame_eviction_manager.h#95). A timer looks only every 5 minutes, so it can take up to 10.
- It also goes when too many are kept. On any current Mac the limit
  [starts at 5](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/viz/client/frame_eviction_manager.cc#45), and Chromium
  [raises it up to about twice that](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/viz/client/frame_eviction_manager.cc#55) while there is memory to spare.

**The check, in this order**

| Step | Expect |
|---|---|
| Show a page with a plain color, switch to another tab, ask for its picture at once | a picture in that color; the page's `visibilitychange` count does not go up |
| Hide it, change its color by script, ask again | the old color |
| Open and show 12 more tabs, then ask for the first | nil |
| Hide one tab and wait 11 minutes, with no other tabs | nil |
| Discard a hidden tab with `chrome.tabs.discard`, then ask | nil, and the tab stays discarded |
| Ask through `PageThumbnails` after each nil | the stored picture, if there was one |

If step 3 still gives a picture, open more tabs before calling it a failure: the limit moves with memory.

**The second item** is a line in the same results document: clearing history must also empty the page image cache. Today only
Clear Archive empties it. Proposed: let #637 (clear browsing data) do it, and note that in the line. When history is
cleared, empty `PageImageCache`, whatever period was chosen, since a picture does not say when it was visited. The branch
for #637 does not do this yet.

**Shell now:** the call in #637, with a test.

<details><summary>Files</summary>

- `copyFrame`: `engine/arkt/api/arkt_engine_facade.mm`
- `PageImageCache`, `PageThumbnails`: `app/ArktShell/ShellKit/Sources/EngineAPI/`
- The results of #370: `docs/plans/2026-10-24-engine-week3-results.md`

</details>

## 7. What was read, and how

- Chromium files at the tag, fetched one by one from the public mirror, and the same calls at 160.0.8195.45. Links point to
  the lines used.
- In this repository: patches 0009 and 0016, the overlay's link code and window, the facade, the results of #250, #370,
  #380 and #588, the connector design, and the shell's code for Copy URL, links, splits, Reopen and Little Arkt.
- Not done: no build and no run.
