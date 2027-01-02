import AppKit
import EngineAPI

public struct ContractViolation: Error, CustomStringConvertible {
  public let description: String
}

/// A contract rule that needs a harness driver the engine's harness does not provide. Reported as not applicable,
/// never as passed: the XCTest runner turns it into a skip, the in-app runner lists it.
public struct ContractNotApplicable: Error, CustomStringConvertible {
  public let driver: String
  public var description: String { "not applicable: the harness has no \(driver) driver" }
}

/// Everything an engine-specific test needs to drive the shared contract.
@MainActor
public struct EngineHarness {
  /// Makes the engine open a tab on its own in `window` (a link with `target=_blank`, `window.open`,
  /// `chrome.tabs.create`), opened by `opener` when given, and returns it once it is listed.
  public typealias EngineCreateTab = @MainActor (_ engine: any EngineClient, _ window: EngineWindowID,
                                                 _ opener: TabID?, _ active: Bool) async throws -> TabID
  /// Makes the engine (the page or an extension) close `id` on its own.
  public typealias EngineTabAction = @MainActor (_ engine: any EngineClient, _ id: TabID) async throws -> Void
  public typealias UseMedia = @MainActor (_ engine: any EngineClient, _ id: TabID, _ use: TabMediaUse) async throws
    -> Void
  /// Makes an extension close `window` on its own (`chrome.windows.remove`).
  public typealias EngineWindowAction = @MainActor (_ engine: any EngineClient, _ window: EngineWindowID) async throws
    -> Void
  /// Makes a page in `opener` open a window of its own on `url` (`window.open` with window features), and returns
  /// its tab once it is listed.
  public typealias EngineOpenWindow = @MainActor (_ engine: any EngineClient, _ opener: EngineWindowID, _ url: URL)
    async throws -> TabID
  /// Answers the pending leave-site dialog of `id`: stay (`false`) or leave (`true`).
  public typealias AnswerDialog = @MainActor (_ engine: any EngineClient, _ id: TabID, _ accept: Bool) async throws
    -> Void
  /// Makes the page of `id` raise an `alert()`, `confirm()` or `prompt()` with `message` (and a prompt's default text).
  public typealias RaiseDialog = @MainActor (_ engine: any EngineClient, _ id: TabID, _ kind: JavaScriptDialog.Kind,
                                             _ message: String, _ defaultText: String?) async throws -> Void

  /// Makes the page of `id` ask for `kinds`.
  public typealias RaisePagePrompt = @MainActor (_ engine: any EngineClient, _ id: TabID,
                                                 _ request: PagePrompt.Request) async throws -> Void
  public typealias RaisePermission = @MainActor (_ engine: any EngineClient, _ id: TabID, _ kinds: [PermissionKind])
    async throws -> Void

  /// Makes the engine add an infobar with `message` to `id` (OK and Cancel buttons, closeable).
  public typealias RaiseInfobar = @MainActor (_ engine: any EngineClient, _ id: TabID, _ message: String) async throws
    -> Void

  /// Makes every window of `windows` list an extension the user may uninstall, and returns its extension id (rule 27).
  public typealias RemovableExtension = @MainActor (_ engine: any EngineClient, _ windows: [EngineWindowID])
    async throws -> String
  public typealias PausePermission = @MainActor (_ engine: any EngineClient, _ kind: SitePermissionKind,
                                                  _ origin: String) async throws -> Void

  /// Opens the tab's Developer Tools docked at a side, or moves them there (rule 39).
  public typealias DockTools = @MainActor (_ engine: any EngineClient, _ id: TabID, _ side: DockedToolsSide)
    async throws -> Void

  /// A page with `occurrences` copies of `EngineContract.findWord` in its text and one link, with the text
  /// `EngineContract.findLinkText`, to `link` (rules 22, 23).
  public typealias FindPage = @MainActor (_ occurrences: Int, _ link: URL) throws -> URL
  public typealias RedirectingPage = @MainActor (_ engine: any EngineClient, _ target: URL) throws -> URL
  /// The text selected in the page of `id` (`window.getSelection().toString()`).
  public typealias SelectedText = @MainActor (_ engine: any EngineClient, _ id: TabID) async throws -> String
  /// Selects the paragraph of a `findPage` page, or with `selects` false removes the page's selection (rule 34).
  public typealias SelectText = @MainActor (_ engine: any EngineClient, _ id: TabID, _ selects: Bool) async throws
    -> Void

  public let makeEngine: @MainActor () -> any EngineClient
  /// A URL whose page has `<title>title</title>` and needs no network.
  public let pageURL: @MainActor (_ title: String) throws -> URL
  /// Drives (in-memory) or waits for (real engines) the end of the current load of `id`.
  public let settle: @MainActor (_ engine: any EngineClient, _ id: TabID) async throws -> Void
  /// Changes the loaded document's title the way page script would (`document.title = title`).
  public let retitle: @MainActor (_ engine: any EngineClient, _ id: TabID, _ title: String) async throws -> Void
  /// Two pages on different hosts, each declaring a favicon the engine will pick up.
  public let pagesOnTwoHosts: @MainActor () throws -> (URL, URL)
  /// A host for `createWindow(host:)` (rules 11, 12, 13, 15, 16).
  public let makeWindowHost: @MainActor () -> any EngineWindowHosting

  // Drivers for engine-side behaviour (rules 13, 14, 16). A rule whose driver is nil is not applicable.
  public let engineCreateTab: EngineCreateTab?
  public let engineCloseTab: EngineTabAction?
  /// Makes the engine activate `id` on its own (an extension's `chrome.tabs.update({active: true})`).
  public let engineActivate: EngineTabAction?
  /// Makes the page register a `beforeunload` handler with sticky user activation, so an honouring close holds.
  public let holdClose: EngineTabAction?
  /// Makes the page register a `pagehide` handler and no `beforeunload` one, with sticky user activation. Nil for an
  /// engine that cannot tell such a page from one that may ask.
  public let listenForLeaving: EngineTabAction?
  public let answerDialog: AnswerDialog?
  /// Makes the page of `id` play sound (rule 17), for example `EngineContract.toneScript` run with a user gesture.
  public let makeAudible: EngineTabAction?
  /// Makes the page of `id` use exactly these (rule 45). Nil for an engine that cannot (a real engine needs a
  /// permission and a device for tests).
  public let useMedia: UseMedia?
  /// Makes the page of `id` play a video that can go into its own window (rule 45). Nil: not applicable.
  public let playVideo: EngineTabAction?
  /// Makes an extension close the window (rule 11, #401).
  public let engineCloseWindow: EngineWindowAction?
  /// Shows the page of `id` on screen at a real size, as the shell mounts a window's active tab (rule 18). An engine
  /// that draws without being shown passes a closure that does nothing.
  public let showPage: EngineTabAction?
  /// Makes the page raise a JavaScript dialog (rule 19). An engine that cannot (a real engine needs its tab
  /// foremost) leaves it nil.
  public let raiseDialog: RaiseDialog?
  /// Makes the page ask for a permission (rule 20). Nil for an engine that cannot (a real engine needs its tab
  /// foremost and a user gesture).
  public let raisePermission: RaisePermission?
  /// Makes the engine show an infobar on a tab (rule 21). Nil for an engine that cannot (a real engine shows them for
  /// its own reasons: a debugging extension, a flag, a changed setting).
  public let raiseInfobar: RaiseInfobar?
  /// A page to search and to hover a link on (rules 22, 23). Nil: not applicable.
  public let findPage: FindPage?
  /// Reads the page's selection (rule 22). Nil: not applicable.
  public let selectedText: SelectedText?
  /// Selects text in the page as the user would, and clears it as the user would, by a click (rule 34). An engine
  /// without pointer input may use a script if it reports the same. Nil: not applicable.
  public let selectText: SelectText?
  /// Puts the pointer over the link of a `findPage` page, and takes it away again (rule 23). A real engine that cannot take
  /// pointer input may focus and blur the link, which reaches the same renderer report. Nil: not applicable.
  public let hoverLink: EngineTabAction?
  public let leaveLink: EngineTabAction?
  /// Makes the engine's downloads happen (rule 24). Nil: not applicable (an engine with no downloads).
  public let downloads: DownloadDrivers?
  /// Makes the page process of `id` go away (rule 25, #576): a crash or a kill. Nil: not applicable.
  public let crashTab: EngineTabAction?
  /// An extension the engine can uninstall, listed in the given windows (rule 27, #721). Nil: not applicable.
  public let removableExtension: RemovableExtension?
  /// An address that sends the browser on to `target` (rule 28, #612). Nil: not applicable.
  public let redirectingPage: RedirectingPage?
  /// Makes the engine open a window from another one (rule 36, #645). Nil: not applicable.
  public let engineOpenWindow: EngineOpenWindow?
  /// Makes the engine block a permission of a site by itself, as after questions nobody answered (rule 43).
  public let pausePermission: PausePermission?
  /// Docks the tab's Developer Tools (rule 39, #996). Nil: not applicable.
  public let dockTools: DockTools?
  /// Makes the page of `id` take the screen, as `requestFullscreen()` with a user gesture does (rule 33, #613). Nil:
  /// not applicable (a real engine needs a real screen for it).
  public let enterFullScreen: EngineTabAction?
  /// Makes pages show notifications and the user click them (rule 38, #627). Nil: not applicable.
  public let notifications: NotificationDrivers?
  /// Makes the page of `id` ask for something (rule 31, #122), with the request's own values: a `mayRemember` that is
  /// not kept would let the check open an app. Nil: not applicable.
  public let raisePagePrompt: RaisePagePrompt?
  /// Site data to clear (rule 44, #630). Nil: not applicable.
  public let siteData: SiteDataDrivers?
  /// Sends a key down to the page of a tab, which uses it or not (rule 40, #441).
  /// For Chromium a real press, in the page and in a cross-site frame of it: only that makes the extra events of one
  /// press, and the frame's own answers. Nil: not applicable.
  public typealias PressPageKey = @MainActor (_ engine: any EngineClient, _ id: TabID, _ event: NSEvent,
                                              _ used: Bool) async throws -> Void
  public let pressPageKey: PressPageKey?

  public init(makeEngine: @escaping @MainActor () -> any EngineClient,
              pageURL: @escaping @MainActor (String) throws -> URL,
              settle: @escaping @MainActor (any EngineClient, TabID) async throws -> Void,
              retitle: @escaping @MainActor (any EngineClient, TabID, String) async throws -> Void,
              pagesOnTwoHosts: @escaping @MainActor () throws -> (URL, URL),
              makeWindowHost: @escaping @MainActor () -> any EngineWindowHosting = { StubWindowHost() },
              engineCreateTab: EngineCreateTab? = nil,
              engineCloseTab: EngineTabAction? = nil,
              engineActivate: EngineTabAction? = nil,
              holdClose: EngineTabAction? = nil,
              listenForLeaving: EngineTabAction? = nil,
              answerDialog: AnswerDialog? = nil,
              makeAudible: EngineTabAction? = nil,
              engineCloseWindow: EngineWindowAction? = nil,
              showPage: EngineTabAction? = nil,
              raiseDialog: RaiseDialog? = nil,
              raisePermission: RaisePermission? = nil,
              raiseInfobar: RaiseInfobar? = nil,
              findPage: FindPage? = nil,
              selectedText: SelectedText? = nil,
              selectText: SelectText? = nil,
              hoverLink: EngineTabAction? = nil,
              leaveLink: EngineTabAction? = nil,
              downloads: DownloadDrivers? = nil,
              crashTab: EngineTabAction? = nil,
              removableExtension: RemovableExtension? = nil,
              redirectingPage: RedirectingPage? = nil,
              engineOpenWindow: EngineOpenWindow? = nil,
              pausePermission: PausePermission? = nil,
              dockTools: DockTools? = nil,
              enterFullScreen: EngineTabAction? = nil,
              notifications: NotificationDrivers? = nil,
              raisePagePrompt: RaisePagePrompt? = nil,
              siteData: SiteDataDrivers? = nil,
              useMedia: UseMedia? = nil,
              playVideo: EngineTabAction? = nil,
              pressPageKey: PressPageKey? = nil) {
    self.makeEngine = makeEngine; self.pageURL = pageURL; self.settle = settle
    self.retitle = retitle; self.pagesOnTwoHosts = pagesOnTwoHosts; self.makeWindowHost = makeWindowHost
    self.engineCreateTab = engineCreateTab; self.engineCloseTab = engineCloseTab
    self.engineActivate = engineActivate; self.holdClose = holdClose; self.answerDialog = answerDialog
    self.listenForLeaving = listenForLeaving
    self.makeAudible = makeAudible; self.engineCloseWindow = engineCloseWindow
    self.showPage = showPage
    self.raiseDialog = raiseDialog
    self.raisePermission = raisePermission
    self.raiseInfobar = raiseInfobar
    self.findPage = findPage; self.selectedText = selectedText
    self.selectText = selectText
    self.hoverLink = hoverLink; self.leaveLink = leaveLink
    self.downloads = downloads
    self.crashTab = crashTab
    self.removableExtension = removableExtension
    self.redirectingPage = redirectingPage
    self.engineOpenWindow = engineOpenWindow
    self.pausePermission = pausePermission
    self.dockTools = dockTools
    self.enterFullScreen = enterFullScreen
    self.notifications = notifications
    self.raisePagePrompt = raisePagePrompt
    self.siteData = siteData
    self.useMedia = useMedia; self.playVideo = playVideo
    self.pressPageKey = pressPageKey
  }

  /// In-memory pages: the title is the last path component; every finished load carries a favicon. Every driver is
  /// present. `prepare` gets each engine before its check, for what an earlier one left behind.
  public static func inMemory(prepare: @escaping @MainActor (InMemoryEngine) -> Void = { _ in }) -> EngineHarness {
    EngineHarness(
      makeEngine: {
        let engine = InMemoryEngine()
        engine.offersBrowsingHistory = true
        engine.fullScreen = InMemoryFullScreen(of: engine)
        engine.webNotifications = InMemoryWebNotifications(of: engine)
        engine.developerCommands = InMemoryDeveloperCommands(engine: engine)
        engine.preferences = InMemoryPreferences()
        engine.defaultAutoPictureInPicture = true
        engine.reportsPageKeys = true
        prepare(engine)
        return engine
      },
      pageURL: { title in URL(string: "arkt-test://page/\(title)")! },
      settle: { engine, id in
        guard let engine = engine as? InMemoryEngine, let url = engine.snapshot(of: id)?.url else { return }
        engine.finishLoad(id, title: url.lastPathComponent, favicon: Data("icon:\(url.absoluteString)".utf8))
      },
      retitle: { engine, id, title in (engine as? InMemoryEngine)?.setDocumentTitle(id, title) },
      pagesOnTwoHosts: {
        (URL(string: "arkt-test://alpha.test/Alpha")!, URL(string: "arkt-test://beta.test/Beta")!)
      },
      engineCreateTab: { engine, window, opener, active in
        try inMemory(engine).engineCreateTab(url: nil, in: window, opener: opener, active: active)
      },
      engineCloseTab: { engine, id in try inMemory(engine).engineCloseTab(id, reason: .page) },
      engineActivate: { engine, id in try inMemory(engine).engineActivate(id) },
      holdClose: { engine, id in try inMemory(engine).holdClose(id) },
      listenForLeaving: { engine, id in try inMemory(engine).listenForLeaving(id) },
      answerDialog: { engine, id, accept in
        guard try inMemory(engine).answerDialog(id, accept: accept) else {
          throw ContractViolation(description: "no pending dialog in \(id)")
        }
      },
      makeAudible: { engine, id in try inMemory(engine).setAudible(id, true) },
      engineCloseWindow: { engine, window in try inMemory(engine).engineCloseWindow(window, reason: .extension) },
      // In-memory pages draw without a window.
      showPage: { _, _ in },
      raiseDialog: { engine, id, kind, message, defaultText in
        guard try inMemory(engine).raiseDialog(in: id, kind: kind, message: message, defaultPromptText: defaultText)
          != nil else { throw ContractViolation(description: "no dialog raised in \(id)") }
      },
      raisePermission: { engine, id, kinds in
        guard try inMemory(engine).askPermission(in: id, kinds: kinds) != nil else {
          throw ContractViolation(description: "no permission asked in \(id)")
        }
      },
      raiseInfobar: { engine, id, message in
        guard try inMemory(engine).raiseInfobar(in: id, message: message) != nil else {
          throw ContractViolation(description: "no infobar raised in \(id)")
        }
      },
      findPage: { occurrences, link in InMemoryEngine.findPageURL(occurrences: occurrences, link: link) },
      selectedText: { engine, id in try inMemory(engine).selectedText(id) },
      selectText: { engine, id, selects in
        try inMemory(engine).setSelectedText(id, selects ? EngineContract.findWord : nil)
      },
      hoverLink: { engine, id in try inMemory(engine).hoverLink(id) },
      leaveLink: { engine, id in try inMemory(engine).leaveLink(id) },
      downloads: .inMemory(),
      crashTab: { engine, id in try inMemory(engine).crash(id, status: .crashed) },
      removableExtension: { engine, windows in
        let engine = try inMemory(engine)
        let action = ExtensionAction(id: "contract-removable", name: "Contract removable")
        for window in windows { engine.setExtensionActions(engine.extensionActions(in: window) + [action], in: window) }
        return action.extensionID
      },
      redirectingPage: { engine, target in
        let url = URL(string: "arkt-test://redirect.test/Redirect")!
        try inMemory(engine).redirects[url] = target
        return url
      },
      engineOpenWindow: { engine, opener, url in
        let engine = try inMemory(engine)
        engine.windowHostProvider = engine.windowHostProvider ?? { _ in StubWindowHost() }
        let request = EngineWindowRequest(kind: .page, openerWindow: opener, profile: EngineProfileID("Default"),
                                          initialURL: url, isPopup: true)
        guard let window = engine.openEngineWindow(request), let tab = engine.activeTab(in: window) else {
          throw ContractViolation(description: "no window opened from \(opener)")
        }
        return tab
      },
      pausePermission: { engine, kind, origin in try inMemory(engine).pausePermission(kind, forOrigin: origin) },
      dockTools: { engine, id, side in try inMemory(engine).dockTools(of: id, side) },
      enterFullScreen: { engine, id in (try inMemory(engine).fullScreen as? InMemoryFullScreen)?.enter(id) },
      notifications: NotificationDrivers(
        send: { engine, tab, title, tag in
          guard let id = (try inMemory(engine).webNotifications as? InMemoryWebNotifications)?
            .send(from: tab, title: title, tag: tag) else {
            throw ContractViolation(description: "no notification shown by \(tab)")
          }
          return id
        },
        click: { engine, id in (try inMemory(engine).webNotifications as? InMemoryWebNotifications)?.click(id) },
        pageClicks: { engine, tab in
          (engine.webNotifications as? InMemoryWebNotifications)?.clicksInPage.count { $0.tab == tab } ?? 0
        }),
      raisePagePrompt: { engine, id, request in
        guard try inMemory(engine).raisePagePrompt(in: id, request) != nil else {
          throw ContractViolation(description: "no page prompt raised in \(id)")
        }
      },
      siteData: .inMemory(),
      useMedia: { engine, id, use in try inMemory(engine).setMediaUse(id, use) },
      playVideo: { engine, id in
        try inMemory(engine).setPlayback(id, TabPlayback(state: .playing, pictureInPicture: .available))
      },
      pressPageKey: { engine, tab, event, used in try inMemory(engine).pressPageKey(event, in: tab, used: used) }
    )
  }

  private static func inMemory(_ engine: any EngineClient) throws -> InMemoryEngine {
    guard let engine = engine as? InMemoryEngine else {
      throw ContractViolation(description: "the in-memory harness needs an InMemoryEngine, got \(type(of: engine))")
    }
    return engine
  }
}

/// The engine contract (design section 1). Every engine runs these checks:
/// 1. `createTab` lists the tab (creation order) and emits `.tabCreated` before any other event for it.
/// 2. `navigate` emits `.urlChanged` then `.loadingChanged(true)`. A title present in the document when
///    loading ends is reported before `.loadingChanged(false)`; `.titleChanged` may also arrive later
///    (for example a title set by script). `snapshot(of:)` agrees with the last events.
/// 3. `contentView(for:)` keeps its identity for the life of the tab.
/// 4. `closeTab` is terminal: `.tabClosed` once, then nothing for that tab, even when the tab is closed
///    from inside an observer; every observer sees the same order.
/// 5. Cancelling or dropping an `EngineObservation` stops delivery to that handler only.
/// 6. When a navigation commits on a different host, the old favicon is cleared
///    (`.faviconChanged(nil)`) before that load's `.loadingChanged(false)`.
/// 7. `goBack` / `goForward` move through the tab's history and report the URL they land on with `.urlChanged`,
///    like a navigation; at either end of the history they do nothing.
/// 8. `snapshot(of:)` carries `canGoBack` / `canGoForward`: false for a new tab, Back available once a second page
///    is shown, Forward available after `goBack`. Every change is announced with `.historyChanged`, and the snapshot
///    agrees with the last one. Its position relative to `.urlChanged` and `.loadingChanged` is not fixed.
/// 9. `history(of:)` lists `back` and `forward` entries nearest-first (nil once closed), and `goToHistory(_:offset:)`
///    jumps across multiple entries (`-2` = two steps back, `+2` = two steps forward); `0` or out-of-range offsets do
///    nothing (#81, GS-024).
/// 10. `duplicateTab(_:)` creates a new tab with the source tab's URL, title and back/forward history (#81, BH-027,
///     GS-026); nil for an unknown or closed tab. The copy is parked until it is shown (#380): it is not active, it
///     loads only once activated (or navigated, or moved), and an extension never sees it in the meantime.
/// 11. A window from `createWindow(host:)` is listed in `windowIDs` and announced with `.windowOpened`; every tab's
///     snapshot names its window; `closeWindow` (or the host's `onCloseRequested`) closes its tabs
///     (`.tabClosed(reason: .windowClosing)` each) and then reports `.windowClosed` with reason `.userClose`. A window
///     whose last tab moved to another window closes with `.lastTabClosed`; one an extension closes reports its tabs
///     and itself with `.extension` (needs `engineCloseWindow`). Quitting reports `.appQuit` (#401).
/// 12. `activateTab` makes the tab its window's active tab: `.activeTabChanged(id)` and `isActive` in the snapshot,
///     with exactly one active tab per window that has tabs (the first tab of a window is active; closing the
///     active tab activates another).
/// 13. A tab the engine creates on its own is announced with `.tabCreated` and its snapshot has `origin == .engine`,
///     its window, its opener (when there is one) and `isActive`; an engine-side activation is announced with
///     `.activeTabChanged`. Needs `engineCreateTab` and `engineActivate`.
/// 14. A tab the engine closes on its own ends with one `.tabClosed` with reason `.page` or `.extension`, and nothing
///     after it, as rule 4. Needs `engineCloseTab`.
/// 15. `createTab(url:)` without a window lands in the most recently active window.
/// 16. A held close keeps the tab listed with `isClosing` until `.tabClosed(reason: .client)`; a cancelled close
///     reports `.closeCancelled` and leaves the tab open with no `.tabClosed`; `.skipUnloadHandlers` never holds on a
///     `beforeunload` page. A window close with a held tab that is cancelled keeps the window and its tabs open (no
///     `.windowClosed`). Needs `holdClose` and `answerDialog`. `mayAskBeforeClosing` is true for such a page and false
///     for one that only listens for its end, which closes without a question (needs `listenForLeaving`).
/// 17. `setMuted(_:muted:)` sets `isMuted` in the snapshot and reports each change with one `.mutedChanged`; setting
///     the state the tab already has reports nothing (#364). A page that plays sound reports `.audibleChanged(true)`
///     and `isAudible` (needs `makeAudible`).
/// 18. `pageImage(of:_:)` gives a loaded, shown tab's image within the request's pixel and byte caps, decodable at the
///     size it reports; `.fullFrame` is at least as large as `.thumbnail`. An unknown or closed tab gives nil (#370,
///     #352). Needs `showPage`.
/// 19. A page's `alert()`, `confirm()` or `prompt()` is reported with `.dialogRequested` carrying the engine's strings
///     (an alert has no cancel title, a prompt its default text); `respond(to:accepted:userInput:)` ends it with one
///     `.dialogEnded` and a second answer does nothing; a dialog still pending when its tab closes ends before the
///     tab's `.tabClosed` (#400); a `confirm()` or `prompt()` still pending when its tab stops being the window's
///     active tab ends with `.dialogEnded`, as Chromium answers it false or null when the tab is hidden (an `alert()`
///     stays). Needs `raiseDialog`.
/// 20. A site's permission request is reported with `.permissionRequested` carrying the engine's strings and the kinds
///     asked for; `respond(toPermission:choice:)` ends it with one `.permissionEnded` and a second answer does nothing;
///     a request still pending when its tab closes ends before the tab's `.tabClosed`; a navigation ends it; a tab
///     that stops being its window's active tab ends it unanswered, and asks again with a new request when it is
///     active again (#400). Needs `raisePermission`.
/// 21. An infobar is reported with `.infobarsChanged` carrying the tab's whole list and the engine's strings;
///     `act(on:action:)` runs the engine's delegate, which removes the infobar with a new, shorter list, and an action
///     on an infobar that is gone does nothing; infobars stay with their tab while it is hidden and the list is
///     independent of the other tabs'; a tab's infobars are reported empty before its `.tabClosed` (#400). Needs
///     `raiseInfobar`.
///
/// 22. `findInPage(_:text:forward:matchCase:)` reports `.findResult` with the match count and the active match's
///     ordinal: a new search starts at match 1, the same search forward and backward moves the ordinal and wraps at the
///     ends, a changed text or case starts over, `stopFinding` ends the session so the next search starts at match 1,
///     empty text clears and is reported once as 0 of 0, request ids never go back. `stopFinding(.keep)` leaves the
///     active match selected, `.clear` leaves nothing selected, `.activate` follows a matched link (#134). Needs
///     `findPage`; the second check also `selectedText`.
/// 23. A link under the pointer is reported with `.targetURLChanged(url)` once, and leaving it with
///     `.targetURLChanged(nil)` once; nothing is reported while it does not change, and the engine delays and
///     merges nothing (#114). Needs `findPage`, `hoverLink` and `leaveLink`.
///
/// 24. A download is reported with `.downloadCreated` carrying the engine's values, then `.downloadUpdated` as bytes
///     arrive (the received count never goes backwards) and once more when it is complete, with its end time and
///     target. `cancel` ends an active download as `.cancelled` once; `pause` holds the bytes until `resume`; an
///     interrupted download carries its reason and `retry` starts it again (in place when it can resume, else as a
///     new download that replaces it); `remove` reports `.downloadRemoved` once and keeps the file; a dangerous
///     download is held until `keepDangerous` (its type becomes user validated) or `discardDangerous` (the file is
///     deleted and the item removed), and a blocked one cannot be kept; the save preference decides the folder (or
///     the chooser's answer in `.ask` mode, and the default folder when the chosen one is missing). A command on an
///     unknown id or a state it does not apply to does nothing. Needs `downloads`.
///
/// 25. Tab state (#576). `zoomIn` and `zoomOut` report each step with one `.zoomChanged(userInitiated: true)` and
///     nothing at either end of the steps; `resetZoom` returns to the default zoom once. A tab whose page process goes
///     away is reported with one `.tabCrashed`, stays listed with `crash` in its snapshot, and a reload recovers it with
///     one `.tabRecovered`, after the `.tabCrashed` and no later than the reload's `.loadingChanged(false)`. Needs
///     `crashTab` for the crash checks.
///
/// 26. Page info and per-site permissions (#582). A settled page on a site has page info naming its tab, its site
///     (two hosts are two origins) and its permissions, each listed once with a setting among its options; an unknown
///     or closed tab has none. `setPermission` and `resetPermissions` change the profile of the tab they come from
///     and apply at once: the next `pageInfo(of:)` and `sitesWithPermissions()` (the normal profile) read the change,
///     it is announced with `.pageInfoChanged` on the site's tabs and no other site's, another site keeps its
///     settings, and reset restores the default. Nothing is raised while the panel is open; `pageInfoDidClose(tab:)`
///     after changes from that tab raises the reload infobar once, on that tab only. Not applicable to an engine whose
///     `siteSettings` is nil.
///
/// 27. Uninstalling an extension (#721). `uninstallExtension` of an extension the user may remove takes its action out
///     of every window that listed it, announced with `.extensionActionsChanged` on each; with Report abuse off it
///     opens no tab. An id the engine does not have changes nothing. Not applicable to an engine without
///     `EngineExtensions` or without the `removableExtension` driver.
/// 28. Browsing history (#631). A page that loaded is listed by `browsingHistory` with its address and title, newest
///     first and once a day; a page of a window whose host is private never is, nor does it change the title or the
///     icon of a visit. Text matches the starts of words of titles and addresses; in a title "lodz" and "\u{141}\u{F3}d\u{17A}"
///     are the same word (`SearchText.fold`). Pages of a list neither repeat nor skip a visit and add up to
///     `count(matching:)`. `delete(_:source:)` removes the page's visits of that day and source,
///     `delete(matching:listedAt:)` those the query lists, an interval without its end, and nothing else. Visits from
///     `listedAt` on stay: a page visited before and after it on one day is then listed at the later visit. Observers
///     hear of both. `visited(among:)` names the pages a list still shows: a page that only redirected to another one
///     is neither listed nor named. Not applicable to an engine whose `browsingHistory` is nil; the check for letters
///     needs `EngineImporting`.
///
/// 29. Capture (#646). `captureFullPage(of:progress:)` gives an image of the whole page, at least as tall as the
///     visible part, decodable at the size it reports; its progress only grows and ends at the last part. A closed tab
///     gives nil, and so does a capture whose task is cancelled, also after its first part. A tab that goes to
///     another document meanwhile gives nil too, one whose address changes within its document does not (neither is
///     checked: when that happens is the engine's timing). Not applicable to an engine whose `pageCapture` is nil or
///     does not capture full pages. Needs `showPage`.
///
/// 30. Clearing browsing data (#637). `clear` removes the kinds it is asked for and no other, and has removed them when
///     it returns: the next estimate counts none. What is older than the start date stays. It names the kinds it could
///     not remove. Open tabs stay. Not applicable to an engine whose `dataClearing` is nil.
///
/// 31. Page prompts (#122). What a page asks for is reported with `.pagePromptRequested` and is over with exactly one
///     `.pagePromptEnded`: after one answer, before the `.tabClosed` of its tab, or with a navigation that starts after
///     it. Only the offer to save a password outlives one: a sign-in is followed by a navigation. An answer that does
///     not fit a prompt ends it as `.dismiss`; a second one changes nothing. A tab can have several open, and each ends
///     on its own.
///     Not applicable to an engine whose `pagePrompts` is nil. Needs `raisePagePrompt`.
///
/// 32. Engine settings (#616, #629). Third-party cookies are blocked until the user allows them; Safe Browsing is
///     standard until the user chooses and takes only the levels it offers; each default permission reads back what was
///     set and refuses what the user may not choose (Allow, for all but pop-ups). A reset forgets the choice. Not
///     applicable to an engine whose `preferences` is nil, and each check without its setting.
///
/// 33. Full screen (#613, #626). A page that takes the screen is reported on its window, and on no other, with
///     `.exclusiveAccessChanged`, naming the tab and its site's host. `exitFullScreen(in:)` returns before anything is
///     left; then the window reports nil. For a window that is not in full screen, or not the engine's, it reports
///     nothing. Needs `enterFullScreen`. Not applicable to an engine whose `fullScreen` is nil.
///
/// 34. The page's selection (#568). `selectedText(of:)` is nil until text is selected in the tab's page, then that
///     text, and nil again once the user clears it by a click, a new document commits or the tab closes; another tab
///     keeps its own. A script that removes the selection is not covered: Chromium may go on reporting the old text.
///     Needs `findPage` and `selectText`.
///
/// 35. Bookmarks by text (#639). `bookmarks(matching:limit:)` finds a bookmark when every word of the text starts a
///     word of its title, its address or the name of a folder around it; the middle of a word finds nothing, and
///     neither does a text without a word. Titles and folder names are compared by `SearchText.fold`, addresses only
///     without case. Never more than the limit. Each has its address, its own title and its folders, the outermost
///     first, an imported one under `BookmarkMatch.importFolder`. The name of that folder is not searched, and what
///     matches only by it does not count for the limit. Needs `EngineImporting`.
///     `bookmarks(matching:limit:of:)` finds those of one profile (#101): an import into Default adds none to another.
///
/// 36. Boosts (#645). Every settled page on a host has that host's one site name, another host another; an unknown or
///     closed tab has none, and neither has a tab of an excluded window, where picking does not start, nor a tab of a
///     window the engine opens from one. The site is that of the page on screen, not of one that loads: `.pageReplaced`
///     comes when another document takes its place, also after a reload and for a page out of the back/forward cache;
///     by then `site(of:)` names that page or a later one. A move inside the document (a fragment, `pushState`) sends
///     nothing. What an old script did to a cached page may still be there; that is the engine's to avoid. Picking
///     starts only on a site's page, and `.ended` comes once when that page leaves, never after `stopPicking(in:)`. No
///     check covers a load that leaves the page (a download, a 204, a cancelled one): it sends no `.pageReplaced` and
///     ends no picking. Not applicable to an engine whose `boosts` is nil.
///
/// 37. A saved back and forward list (#612). `createTab(history:in:)` opens a tab on the list's current entry with the
///     entries before and after it as its back and forward list, nearest first; Back and Forward move in it, and
///     `historyList(of:)` reads the same list again. A list whose index is outside it opens no tab and answers nil. Not
///     applicable to an engine whose `restoresTabHistory` is false.
///
/// 38. Web notifications (#627). A page's notification is listed in `shown` and reported to the `shell` with the
///     tab and the host of the origin that asked, whatever text the page wrote. The same tag on one site replaces, on
///     another site it does not. `close(_:)` takes one away and reports it once. A click waits until there is a
///     `shell`, goes to it before the page gets it, and takes the notification away; when the page is gone the engine
///     opens the site only if the shell answered false. Each carries the profile, which also keeps two profiles with
///     one tag apart, and the private mark: `isPrivate` of the window's host, taken when the tab is made, stored with
///     the notification, also on disk, and nil when it is not known. The shell withdraws a private window's
///     notifications with `close(_:)` when that window closes, and any it cannot prove normal. The same holds for what
///     service workers show: with the page's tab and mark when a page asked. One the worker shows by itself is private
///     if the worker served a private page since it last started, or if only private pages ever registered or used it;
///     the first use by a normal page clears that second, stored part. Needs `notifications`; the mark also needs a
///     `StubWindowHost`. Workers are not checked here. Not applicable to an engine whose `webNotifications` is nil.
///
/// 39. Docked Developer Tools (#996). `dockedTools(of:)` is nil until the tab's tools dock, then has the same view for
///     as long as they stay docked, on whatever side; each change is one or more `.dockedToolsChanged` of that tab and
///     no other. The page's rectangle lies inside the tools; it is the last one the tools measured in their mounted
///     view, so a new size brings a new one with an event, and before the first the page has all the room. While
///     `dockedTools(of:)` is not nil, the engine keeps no height free for infobars in that tab's page; the shell places
///     the page below its strip. Before docked tools go (closed, undocked, docking refused), the engine takes their
///     view out of its superview, and only then announces it. A tab moved to another window takes them along with
///     their view, or closes them, announced. A closed tab has none, and `.tabClosed` stays its last event.
///     The shell refuses docking for a tab in a Peek and in Little Arkt, and allows it again on a window's own card;
///     the engine only follows. Refused tools go on in a window of their own, and a try to dock them leaves them there;
///     those that opened while it was refused may stay there until they are opened again. `hasOpenTools(_:)` is true
///     for docked and undocked tools alike, and false without any and for a closed tab. Undocked tools leave a view for
///     the bar of device mode, also while device mode is off and the page covers it; it is another view than the docked
///     one, and its side is `.deviceBarOnly`. Keys: the tools get every key while they have the keyboard, except
///     extensions' shortcuts, Quit, Close Tab, Close Window, New Tab, New Window and New Incognito Window, and
///     Control-Tab, the tab switcher. A key they do not use, with or without Command, the engine gives to the main menu
///     (a command in no menu, as Command-E, stays out of reach), and an unused F6 to `handleUnhandledKeyDown` with the
///     inspected tab. Not applicable to an engine whose `dockedTools` is nil.
///
/// 40. Shortcuts in a page (#441). With `reportsPageKeys` each key down with Command or Control, and each F1 to F20,
///     that goes to a page is told to its window's host once, with the tab: `keyDownUsedByPage` when the page used it
///     (`preventDefault`, or an editing command of its own), else `handleUnhandledKeyDown`. An unused one with Command
///     goes to the main menu instead. Typing is never told. Three presses may stay untold: one an extension's shortcut
///     took, one the page never answers, and an unused one whose page was hidden before it answered. Needs
///     `pressPageKey`. Not applicable to an engine whose `reportsPageKeys` is false.
///
/// 41. Deleting a profile (#101, #611). `deleteProfile` is false, and changes nothing, for Default and while a window
///     of the profile is open. Once its windows are closed it is true, and the profile is not open any more. Not
///     applicable while `offersProfiles` is false. An engine that offers profiles names the profile of the page that
///     started a download in `DownloadItem.profile` (needs the `startIn` download driver): Settings does not delete a
///     profile with a running one.
///
/// 42. Each profile's own history (#101, #631), extensions and site permissions (#610). `browsingHistory(of:)` is
///     the object of `browsingHistory` for Default. For another profile it is nil until that is open and once it is
///     deleted, and one object in between, whether or not it has a window; asking opens nothing. Rule 28 holds for
///     each: a page is listed only in the history of its window's profile, and deleting there leaves the others. Not
///     applicable while `offersProfiles` is false or `browsingHistory` is nil. `extensions(of:)` and
///     `siteSettings(of:)` are there and gone in the same way; the engine keeps the objects, callers hold them weakly.
///     Each lists, changes and reports what is in its profile only: pins, commands, developer mode, the installed list,
///     permissions of sites. A call that names a window or a tab acts in that window's or tab's profile; an uninstall
///     that names a window of another profile changes nothing. `setExtensionShortcutHandlingSuspended` holds for every
///     profile.
///
/// 43. A site's permissions without a tab (#629), for Settings' list of sites. `setPermission(_:to:forOrigin:)` and
///     `resetPermissions(forOrigin:)` change the normal profile, whether the site is open or not. Called
///     outside a nested run loop (an open menu, a modal alert), `sitesWithPermissions()` reads a setting that is not
///     the default right away; inside one an engine may make the change a turn later. A reset takes away what was set
///     for exactly that origin, so the site leaves the list unless a wider setting (a whole domain, a policy) holds.
///     Only this scheme, host and port change; its neighbors keep what they have. A permission given for one visit is
///     not on the list. The list and the reset cover every permission the engine's own prompts can store for a site,
///     devices the user gave it (USB, serial, HID, Bluetooth) among them: until then the engine answers false. What has
///     no `SitePermissionKind` shows as `hasOtherPermissions`. Known gap: access to files and folders that a site keeps
///     is neither listed nor reset. The list is that of the engine's own profile, never a private one; whether an open
///     private tab follows a change is up to the engine.
///     An open tab of the site in the normal profile hears of it with `.pageInfoChanged`, another site's tab does not.
///     A permission the engine blocks for a week by itself is on the list as Block with
///     `isBlockedAfterUnansweredQuestions`. Any choice ends that, Block too, which then lasts; so does a reset. Where
///     the engine has Auto Picture in Picture, a site that differs from the default is on the list for it alone, and
///     `setAutoPictureInPicture(_:forOrigin:)` and the reset change it. These calls alone lead to no reload infobar,
///     not even when a page info panel closes. Not applicable to an engine whose `changesSitesWithoutTab` is false.
///
/// 44. Developer commands (#630). The two clears take one kind of data of one site with every host under it, from the
///     tab's own profile or private windows only, and reload the tab unless it shows another site by then. A tab
///     without an http or https page is refused, with nothing removed. They need the `siteData` driver.
///     `openNetworkInspector` opens that tab's tools, in a window of their own where docking is refused, and leaves
///     open ones as and where they are; a closed tab opens nothing. That needs `dockedTools`, and which panel is shown
///     is for a check by hand. Not applicable to an engine whose `developerCommands` is nil.
///
/// 45. Media (#117). A page that starts or stops using the camera, the microphone or a shared screen is reported once
///     with `.mediaUseChanged` carrying all it uses now, also in `mediaUse`; a new document and a crashed
///     page use and play nothing.
///     `media` pauses and continues the page's player and moves its video into its own window and back, each reported
///     with `.playbackChanged`; a page without a player ignores the commands. A muted page keeps
///     its state and can be paused. Needs `useMedia`, `playVideo` (one video with sound, over 5 seconds) and
///     `crashTab`; the commands are not applicable to an engine whose `media` is nil.
///
/// Engines may deliver events one main-actor turn after the call that caused them (the Chromium engine does, except
/// for the synchronous parts of rules 1 and 4), so rules 11-16 wait for events and snapshot values.
@MainActor
public enum EngineContract {
  static func require(_ condition: Bool, _ message: @autoclosure () -> String) throws {
    if !condition { throw ContractViolation(description: message()) }
  }

  /// Polls while yielding the main actor, so run-loop driven engines (WKWebView) make progress.
  public static func waitUntil(timeout: Duration, _ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
      if ContinuousClock.now > deadline { throw ContractViolation(description: "timed out after \(timeout)") }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  public static func createdTabIsListedAndAnnounced(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let recorder = EventRecorder(engine)
    let id = engine.createTab(url: nil)
    try require(engine.tabIDs == [id], "tabIDs should be [id], got \(engine.tabIDs)")
    try require(recorder.events(for: id).first == .tabCreated(id), "first event must be tabCreated")
    try require(engine.snapshot(of: id) != nil, "snapshot of a live tab must exist")
  }

  public static func navigateReportsURLLoadingAndTitle(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let recorder = EventRecorder(engine)
    let id = engine.createTab(url: nil)
    let url = try h.pageURL("ContractPage")
    engine.navigate(id, to: url)
    try await h.settle(engine, id)
    let events = recorder.events(for: id)
    let urlIndex = events.firstIndex { if case .urlChanged(_, let u) = $0 { return u == url }; return false }
    let startIndex = events.firstIndex(of: .loadingChanged(id, isLoading: true))
    let endIndex = events.lastIndex(of: .loadingChanged(id, isLoading: false))
    let titleIndex = events.firstIndex(of: .titleChanged(id, "ContractPage"))
    try require(urlIndex != nil && startIndex != nil && endIndex != nil && titleIndex != nil,
                "missing url/loading/title events: \(events)")
    try require(urlIndex! < startIndex!, "urlChanged must precede loadingChanged(true): \(events)")
    try require(startIndex! < endIndex!, "load must finish after it starts: \(events)")
    try require(titleIndex! < endIndex!, "title must be reported before loading ends: \(events)")
    let snap = try requireValue(engine.snapshot(of: id))
    try require(snap.url == url && snap.title == "ContractPage" && !snap.isLoading, "snapshot disagrees: \(snap)")
  }

  public static func titleChangedAfterLoadIsReported(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let recorder = EventRecorder(engine)
    let id = engine.createTab(url: try h.pageURL("Before"))
    try await h.settle(engine, id)
    let loadedAt = recorder.events(for: id).count
    try await h.retitle(engine, id, "After")
    try await waitUntil(timeout: .seconds(5)) { engine.snapshot(of: id)?.title == "After" }
    let later = recorder.events(for: id).dropFirst(loadedAt)
    try require(later.contains(.titleChanged(id, "After")), "late title not reported: \(Array(later))")
  }

  public static func contentViewIsStable(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let id = engine.createTab(url: nil)
    let first = try requireValue(engine.contentView(for: id))
    let host = NSView()
    host.addSubview(first)
    try require(engine.contentView(for: id) === first, "contentView must keep its identity")
  }

  public static func closeIsTerminal(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let recorder = EventRecorder(engine)
    let id = engine.createTab(url: nil)
    engine.closeTab(id)
    let late = try h.pageURL("AfterClose")
    engine.navigate(id, to: late)
    engine.closeTab(id)
    try await Task.sleep(for: .milliseconds(50))
    try require(!engine.tabIDs.contains(id), "closed tab still listed")
    try require(engine.snapshot(of: id) == nil && engine.contentView(for: id) == nil, "closed tab still resolvable")
    let closes = recorder.events(for: id).filter { $0 == .tabClosed(id, reason: .client) }.count
    try require(closes == 1 && recorder.events(for: id).last == .tabClosed(id, reason: .client),
                "tabClosed(reason: .client) must be last and once")
  }

  /// An observer closes the tab while the title is being delivered; a second observer must still see
  /// the same sequence, ending with exactly one tabClosed.
  public static func closeInsideObserverKeepsOrder(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let id = engine.createTab(url: nil)
    var closer: [EngineEvent] = []
    let closing = engine.observe { event in
      guard event.tabID == id else { return }
      closer.append(event)
      if case .titleChanged = event { engine.closeTab(id) }
    }
    let watcher = EventRecorder(engine)
    engine.navigate(id, to: try h.pageURL("ClosedWhileLoading"))
    try await h.settle(engine, id)
    try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: id) == nil }
    try await Task.sleep(for: .milliseconds(50))
    let seen = watcher.events(for: id)
    try require(seen == closer, "observers disagree:\n closer \(closer)\n watcher \(seen)")
    try require(seen.last == .tabClosed(id, reason: .client)
                  && seen.filter { $0 == .tabClosed(id, reason: .client) }.count == 1,
                "tabClosed must be last and once: \(seen)")
    closing.cancel()
  }

  public static func cancelledObservationStopsDelivery(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    var count = 0
    var other = 0
    let token = engine.observe { _ in count += 1 }
    let otherToken = engine.observe { _ in other += 1 }
    engine.createTab(url: nil)
    token.cancel()
    engine.createTab(url: nil)
    try require(count == 1, "expected 1 event before cancel, got \(count)")
    try require(other == 2, "cancel must not affect other observers, got \(other)")
    otherToken.cancel()
  }

  public static func droppedObservationStopsDelivery(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    var count = 0
    var token: EngineObservation? = engine.observe { _ in count += 1 }
    engine.createTab(url: nil)
    try require(token != nil, "token must be alive before the drop")
    token = nil
    engine.createTab(url: nil)
    try require(count == 1, "expected 1 event before the token was dropped, got \(count)")
  }

  public static func tabIDsKeepCreationOrder(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let a = engine.createTab(url: nil), b = engine.createTab(url: nil), c = engine.createTab(url: nil)
    engine.closeTab(b)
    try require(engine.tabIDs == [a, c], "order broken: \(engine.tabIDs)")
  }

  public static func hostChangeClearsFavicon(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let recorder = EventRecorder(engine)
    let (first, second) = try h.pagesOnTwoHosts()
    let id = engine.createTab(url: first)
    try await h.settle(engine, id)
    try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: id)?.faviconData != nil }
    let mark = recorder.events(for: id).count
    engine.navigate(id, to: second)
    try await h.settle(engine, id)
    let later = Array(recorder.events(for: id).dropFirst(mark))
    let cleared = later.firstIndex(of: .faviconChanged(id, nil))
    let finished = later.firstIndex(of: .loadingChanged(id, isLoading: false))
    try require(cleared != nil && finished != nil, "missing faviconChanged(nil) or load end: \(later)")
    try require(cleared! < finished!, "favicon must be cleared before the new load ends: \(later)")
  }

  public static func historyMovesBackAndForward(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let recorder = EventRecorder(engine)
    let (first, second) = (try h.pageURL("HistoryFirst"), try h.pageURL("HistorySecond"))
    let id = engine.createTab(url: first)
    try await h.settle(engine, id)
    engine.goBack(id)                                   // nothing behind the first page
    try await Task.sleep(for: .milliseconds(50))
    try require(engine.snapshot(of: id)?.url == first, "goBack at the start must do nothing")
    engine.navigate(id, to: second)
    try await h.settle(engine, id)
    let mark = recorder.events(for: id).count
    engine.goBack(id)
    try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: id)?.url == first }
    try await h.settle(engine, id)
    let back = Array(recorder.events(for: id).dropFirst(mark))
    try require(back.contains(.urlChanged(id, first)), "goBack must report the URL it lands on: \(back)")
    engine.goForward(id)
    try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: id)?.url == second }
    try await h.settle(engine, id)
    engine.goForward(id)                                // nothing ahead of the last page
    try await Task.sleep(for: .milliseconds(50))
    try require(engine.snapshot(of: id)?.url == second, "goForward at the end must do nothing")
  }

  public static func historyAvailabilityIsReported(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let recorder = EventRecorder(engine)
    let (first, second) = (try h.pageURL("AvailabilityFirst"), try h.pageURL("AvailabilitySecond"))
    let id = engine.createTab(url: nil)
    let fresh = try requireValue(engine.snapshot(of: id))
    try require(!fresh.canGoBack && !fresh.canGoForward, "a new tab has no history: \(fresh)")
    engine.navigate(id, to: first)
    try await h.settle(engine, id)
    try await expectHistory(engine, recorder, id, back: false, forward: false, "after the first page")
    engine.navigate(id, to: second)
    try await h.settle(engine, id)
    try await expectHistory(engine, recorder, id, back: true, forward: false, "after the second page")
    engine.goBack(id)
    try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: id)?.url == first }
    try await h.settle(engine, id)
    try await expectHistory(engine, recorder, id, back: false, forward: true, "after goBack")
    engine.goForward(id)
    try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: id)?.url == second }
    try await h.settle(engine, id)
    try await expectHistory(engine, recorder, id, back: true, forward: false, "after goForward")
    let announced = recorder.events(for: id).compactMap { event -> (Bool, Bool)? in
      if case .historyChanged(_, let back, let forward) = event { return (back, forward) }
      return nil
    }
    try require(announced.contains { $0 == (false, true) }, "Forward becoming available was not announced")
  }

  public static func historyEntriesAndOffsetNavigation(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let (first, second, third) = (
      try h.pageURL("HistoryOne"), try h.pageURL("HistoryTwo"), try h.pageURL("HistoryThree"))
    let id = engine.createTab(url: nil)
    try require(engine.history(of: id) == TabHistory(), "a new tab starts with empty history")
    engine.navigate(id, to: first)
    try await h.settle(engine, id)
    engine.navigate(id, to: second)
    try await h.settle(engine, id)
    engine.navigate(id, to: third)
    try await h.settle(engine, id)
    let atThird = try requireValue(engine.history(of: id), "history at third")
    try require(atThird.back.map(\.url) == [second, first], "back must be nearest-first: \(atThird.back)")
    try require(atThird.back.map(\.title) == ["HistoryTwo", "HistoryOne"],
                "back entries must carry titles: \(atThird.back)")
    try require(atThird.forward.isEmpty, "forward must be empty at third: \(atThird.forward)")

    // Jump two steps back in one move (`offset = -2`).
    engine.goToHistory(id, offset: -2)
    try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: id)?.url == first }
    try await h.settle(engine, id)
    let atFirst = try requireValue(engine.history(of: id), "history at first")
    try require(atFirst.back.isEmpty, "back must be empty at first: \(atFirst.back)")
    try require(atFirst.forward.map(\.url) == [second, third], "forward must be nearest-first: \(atFirst.forward)")

    // Jump two steps forward (`offset = 2`), and check 0 / out-of-range offsets are no-ops.
    engine.goToHistory(id, offset: 2)
    try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: id)?.url == third }
    try await h.settle(engine, id)
    engine.goToHistory(id, offset: 0)
    engine.goToHistory(id, offset: 5)
    engine.goToHistory(id, offset: -5)
    try await Task.sleep(for: .milliseconds(50))
    try require(engine.snapshot(of: id)?.url == third, "out-of-range offsets must do nothing")

    engine.closeTab(id)
    try require(engine.history(of: id) == nil, "closed tab history must be nil")
  }

  public static func duplicateTabCopiesURLTitleAndHistory(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let recorder = EventRecorder(engine)
    try require(engine.duplicateTab(TabID()) == nil, "duplicating an unknown tab must return nil")

    let (first, second, third) = (
      try h.pageURL("DupOne"), try h.pageURL("DupTwo"), try h.pageURL("DupThree"))
    let id = engine.createTab(url: first)
    try await h.settle(engine, id)
    engine.navigate(id, to: second)
    try await h.settle(engine, id)
    engine.navigate(id, to: third)
    try await h.settle(engine, id)
    engine.goBack(id)
    try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: id)?.url == second }
    try await h.settle(engine, id)

    let copy = try requireValue(engine.duplicateTab(id), "duplicateTab of a live tab")
    try require(copy != id && engine.tabIDs == [id, copy], "duplicate must be listed after original: \(engine.tabIDs)")
    try require(recorder.events(for: copy).first == .tabCreated(copy), "first event for duplicate must be tabCreated")
    // #380: a duplicate is a parked copy. It never takes the window's active tab and loads only once shown, so
    // the contract shows it (activates it) before it waits for the load.
    try require(engine.snapshot(of: copy)?.isActive != true, "a duplicate must not take the active tab")
    engine.activateTab(copy)
    if engine.snapshot(of: copy)?.window != nil {
      try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: copy)?.isActive == true }
    }
    try await h.settle(engine, copy)
    let copySnap = try requireValue(engine.snapshot(of: copy), "duplicate snapshot")
    try require(copySnap.url == second && copySnap.canGoBack && copySnap.canGoForward,
                "duplicate snapshot must carry URL and history flags: \(copySnap)")
    let copyHistory = try requireValue(engine.history(of: copy), "duplicate history")
    try require(copyHistory.back.map(\.url) == [first] && copyHistory.forward.map(\.url) == [third],
                "duplicate must copy back and forward stacks: \(copyHistory)")

    // Moving in the duplicate leaves the original tab untouched.
    engine.goBack(copy)
    try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: copy)?.url == first }
    try require(engine.snapshot(of: id)?.url == second, "original tab must stay on second")
  }

  // MARK: Rule 17 (#364)

  /// A page that plays a tone through Web Audio, for the `makeAudible` driver of a real engine. It needs a user
  /// gesture (the autoplay policy), so run it as one. It answers the context's state at once (`running` with the
  /// gesture); the test API does not wait for promises.
  public static let toneScript = """
    (() => { const c = new AudioContext(); const o = c.createOscillator(); const g = c.createGain(); \
    g.gain.value = 0.05; o.connect(g).connect(c.destination); o.start(); c.resume(); window.arktTone = c; \
    return c.state; })()
    """

  public static func muteIsReportedOnce(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let id = engine.createTab(url: try h.pageURL("Muted"))
    try await h.settle(engine, id)
    let recorder = EventRecorder(engine)
    try require(engine.snapshot(of: id)?.isMuted == false, "a new tab must not be muted")
    engine.setMuted(id, muted: true)
    try await waitUntil(timeout: .seconds(5)) { engine.snapshot(of: id)?.isMuted == true }
    engine.setMuted(id, muted: true)
    engine.setMuted(id, muted: false)
    try await waitUntil(timeout: .seconds(5)) { engine.snapshot(of: id)?.isMuted == false }
    // A redundant call that an engine reported anyway would arrive by now (one batch after the calls).
    try await Task.sleep(for: .milliseconds(100))
    let mutes = recorder.events(for: id).filter { if case .mutedChanged = $0 { true } else { false } }
    try require(mutes == [.mutedChanged(id, isMuted: true), .mutedChanged(id, isMuted: false)],
                "each mute change must be reported once: \(mutes)")
  }

  public static func audibleStateIsReported(_ h: EngineHarness) async throws {
    let makeAudible = try driver(h.makeAudible, "makeAudible")
    let engine = h.makeEngine()
    let id = engine.createTab(url: try h.pageURL("Tone"))
    try await h.settle(engine, id)
    let recorder = EventRecorder(engine)
    try require(engine.snapshot(of: id)?.isAudible == false, "a silent page must not be audible")
    try await makeAudible(engine, id)
    try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: id)?.isAudible == true }
    try require(recorder.events(for: id).contains(.audibleChanged(id, isAudible: true)),
                "the audible start must be reported: \(recorder.events(for: id))")
    engine.closeTab(id, mode: .skipUnloadHandlers)
  }

  // MARK: Rule 19 (#400)

  static func requestedDialogs(_ recorder: EventRecorder, _ id: TabID) -> [JavaScriptDialog] {
    recorder.events(for: id).compactMap { if case .dialogRequested(let dialog) = $0 { dialog } else { nil } }
  }

  static func endedDialogs(_ recorder: EventRecorder, _ id: TabID) -> [DialogID] {
    recorder.events(for: id).compactMap { if case .dialogEnded(_, let dialog) = $0 { dialog } else { nil } }
  }

  public static func dialogIsReportedAnsweredAndEndedOnce(_ h: EngineHarness) async throws {
    let raise = try driver(h.raiseDialog, "raiseDialog")
    let engine = h.makeEngine()
    let id = engine.createTab(url: try h.pageURL("Dialog"))
    try await h.settle(engine, id)
    let recorder = EventRecorder(engine)
    try await raise(engine, id, .prompt, "Your name?", "Ada")
    try await waitUntil(timeout: .seconds(10)) { !requestedDialogs(recorder, id).isEmpty }
    let dialog = try requireValue(requestedDialogs(recorder, id).first, "dialog")
    try require(dialog.tab == id && dialog.kind == .prompt && dialog.message == "Your name?"
                  && dialog.defaultPromptText == "Ada" && !dialog.title.isEmpty && !dialog.acceptTitle.isEmpty
                  && dialog.cancelTitle?.isEmpty == false, "the dialog must carry the engine's values: \(dialog)")
    engine.respond(to: dialog.id, accepted: true, userInput: "Grace")
    engine.respond(to: dialog.id, accepted: false, userInput: nil)
    try await waitUntil(timeout: .seconds(10)) { !endedDialogs(recorder, id).isEmpty }

    // Events arrive in order: if the second answer had ended it again, that end would come before this request.
    try await raise(engine, id, .alert, "Saved", nil)
    try await waitUntil(timeout: .seconds(10)) { requestedDialogs(recorder, id).count == 2 }
    try require(endedDialogs(recorder, id) == [dialog.id], "an answered dialog must end once: \(recorder.events(for: id))")
    let alert = try requireValue(requestedDialogs(recorder, id).last, "alert")
    try require(alert.kind == .alert && alert.cancelTitle == nil && alert.defaultPromptText == nil,
                "an alert has OK only: \(alert)")
    engine.closeTab(id, mode: .skipUnloadHandlers)
  }

  public static func pendingDialogEndsBeforeItsTabCloses(_ h: EngineHarness) async throws {
    let raise = try driver(h.raiseDialog, "raiseDialog")
    let engine = h.makeEngine()
    let id = engine.createTab(url: try h.pageURL("Dialog"))
    try await h.settle(engine, id)
    let recorder = EventRecorder(engine)
    try await raise(engine, id, .confirm, "Leave?", nil)
    try await waitUntil(timeout: .seconds(10)) { !requestedDialogs(recorder, id).isEmpty }
    let dialog = try requireValue(requestedDialogs(recorder, id).first, "dialog")
    engine.closeTab(id, mode: .skipUnloadHandlers)
    try await waitUntil(timeout: .seconds(10)) { recorder.events(for: id).contains { if case .tabClosed = $0 { true } else { false } } }
    let tail = Array(recorder.events(for: id).suffix(2))
    try require(tail == [.dialogEnded(id, dialog.id), .tabClosed(id, reason: .client)],
                "the dialog must end before the tab closes: \(tail)")
    engine.respond(to: dialog.id, accepted: true, userInput: nil)    // ended: nothing happens
  }

  public static func hiddenTabEndsItsConfirmAndPrompt(_ h: EngineHarness) async throws {
    let raise = try driver(h.raiseDialog, "raiseDialog")
    let engine = h.makeEngine()
    let window = engine.createWindow(host: h.makeWindowHost())
    let shown = engine.createTab(url: try h.pageURL("Dialog"), in: window)
    let other = engine.createTab(url: try h.pageURL("Other"), in: window)
    try await h.settle(engine, shown)
    try await h.settle(engine, other)
    try await wait("the first tab to be active") { engine.activeTab(in: window) == shown }
    let recorder = EventRecorder(engine)
    for (kind, message) in [(JavaScriptDialog.Kind.confirm, "Leave?"), (.prompt, "Name?")] {
      try await raise(engine, shown, kind, message, kind == .prompt ? "Ada" : nil)
      try await waitUntil(timeout: .seconds(10)) { requestedDialogs(recorder, shown).count == (kind == .confirm ? 1 : 2) }
      let dialog = try requireValue(requestedDialogs(recorder, shown).last, "dialog")
      engine.activateTab(other)
      try await waitUntil(timeout: .seconds(10)) { endedDialogs(recorder, shown).contains(dialog.id) }
      try require(endedDialogs(recorder, shown).filter { $0 == dialog.id }.count == 1,
                  "a hidden tab's \(kind) must end once: \(recorder.events(for: shown))")
      engine.respond(to: dialog.id, accepted: true, userInput: nil)           // ended: nothing happens
      engine.activateTab(shown)
      try await wait("the tab to be active again") { engine.activeTab(in: window) == shown }
    }
  }

  // MARK: Rule 20 (#400)

  static func requestedPermissions(_ recorder: EventRecorder, _ id: TabID) -> [PermissionRequest] {
    recorder.events(for: id).compactMap { if case .permissionRequested(let request) = $0 { request } else { nil } }
  }

  static func endedPermissions(_ recorder: EventRecorder, _ id: TabID) -> [PermissionRequestID] {
    recorder.events(for: id).compactMap { if case .permissionEnded(_, let request) = $0 { request } else { nil } }
  }

  public static func permissionIsReportedAnsweredAndEndedOnce(_ h: EngineHarness) async throws {
    let raise = try driver(h.raisePermission, "raisePermission")
    let engine = h.makeEngine()
    let id = engine.createTab(url: try h.pageURL("Permission"))
    try await h.settle(engine, id)
    let recorder = EventRecorder(engine)
    try await raise(engine, id, [.geolocation, .microphone])
    try await waitUntil(timeout: .seconds(10)) { !requestedPermissions(recorder, id).isEmpty }
    let request = try requireValue(requestedPermissions(recorder, id).first, "permission request")
    try require(request.tab == id && request.kinds == [.geolocation, .microphone] && request.items.count == 2
                  && !request.title.isEmpty && !request.origin.isEmpty && !request.allowTitle.isEmpty
                  && !request.blockTitle.isEmpty, "the request must carry the engine's values: \(request)")
    engine.respond(toPermission: request.id, choice: .allow)
    engine.respond(toPermission: request.id, choice: .block)
    try await waitUntil(timeout: .seconds(10)) { !endedPermissions(recorder, id).isEmpty }

    // Events arrive in order: if the second answer had ended it again, that end would come before this request.
    try await raise(engine, id, [.notifications])
    try await waitUntil(timeout: .seconds(10)) { requestedPermissions(recorder, id).count == 2 }
    try require(endedPermissions(recorder, id) == [request.id],
                "an answered request must end once: \(recorder.events(for: id))")
    let second = try requireValue(requestedPermissions(recorder, id).last, "second request")
    try require(second.kinds == [.notifications], "the second ask is notifications: \(second)")
    engine.closeTab(id, mode: .skipUnloadHandlers)
  }

  public static func pendingPermissionEndsBeforeItsTabCloses(_ h: EngineHarness) async throws {
    let raise = try driver(h.raisePermission, "raisePermission")
    let engine = h.makeEngine()
    let id = engine.createTab(url: try h.pageURL("Permission"))
    try await h.settle(engine, id)
    let recorder = EventRecorder(engine)
    try await raise(engine, id, [.camera])
    try await waitUntil(timeout: .seconds(10)) { !requestedPermissions(recorder, id).isEmpty }
    let request = try requireValue(requestedPermissions(recorder, id).first, "permission request")
    engine.closeTab(id, mode: .skipUnloadHandlers)
    try await waitUntil(timeout: .seconds(10)) { recorder.events(for: id).contains { if case .tabClosed = $0 { true } else { false } } }
    let tail = Array(recorder.events(for: id).suffix(2))
    try require(tail == [.permissionEnded(id, request.id), .tabClosed(id, reason: .client)],
                "the request must end before the tab closes: \(tail)")
    engine.respond(toPermission: request.id, choice: .allow)        // ended: nothing happens
  }

  public static func navigationEndsItsPermission(_ h: EngineHarness) async throws {
    let raise = try driver(h.raisePermission, "raisePermission")
    let engine = h.makeEngine()
    let id = engine.createTab(url: try h.pageURL("Permission"))
    try await h.settle(engine, id)
    let recorder = EventRecorder(engine)
    try await raise(engine, id, [.geolocation])
    try await waitUntil(timeout: .seconds(10)) { !requestedPermissions(recorder, id).isEmpty }
    let request = try requireValue(requestedPermissions(recorder, id).first, "permission request")
    engine.navigate(id, to: try h.pageURL("Elsewhere"))
    try await waitUntil(timeout: .seconds(10)) { endedPermissions(recorder, id).contains(request.id) }
    engine.respond(toPermission: request.id, choice: .allow)        // ended: nothing happens
    try require(endedPermissions(recorder, id) == [request.id], "a navigation ends it once: \(recorder.events(for: id))")
    engine.closeTab(id, mode: .skipUnloadHandlers)
  }

  public static func hiddenTabEndsItsPermissionAndAsksAgain(_ h: EngineHarness) async throws {
    let raise = try driver(h.raisePermission, "raisePermission")
    let engine = h.makeEngine()
    let window = engine.createWindow(host: h.makeWindowHost())
    let shown = engine.createTab(url: try h.pageURL("Permission"), in: window)
    let other = engine.createTab(url: try h.pageURL("Other"), in: window)
    try await h.settle(engine, shown)
    try await h.settle(engine, other)
    try await wait("the first tab to be active") { engine.activeTab(in: window) == shown }
    let recorder = EventRecorder(engine)
    try await raise(engine, shown, [.geolocation])
    try await waitUntil(timeout: .seconds(10)) { requestedPermissions(recorder, shown).count == 1 }
    let first = try requireValue(requestedPermissions(recorder, shown).first, "permission request")
    engine.activateTab(other)
    try await waitUntil(timeout: .seconds(10)) { endedPermissions(recorder, shown).contains(first.id) }
    engine.respond(toPermission: first.id, choice: .allow)                  // ended: nothing happens
    engine.activateTab(shown)
    try await waitUntil(timeout: .seconds(10)) { requestedPermissions(recorder, shown).count == 2 }
    let again = try requireValue(requestedPermissions(recorder, shown).last, "second request")
    try require(again.id != first.id && again.items == first.items && again.kinds == first.kinds,
                "a shown tab asks again with a new request: \(recorder.events(for: shown))")
    try require(endedPermissions(recorder, shown) == [first.id], "the first request ended once: \(recorder.events(for: shown))")
    engine.respond(toPermission: again.id, choice: .block)
  }

  // MARK: Rule 21 (#400)

  static func infobarLists(_ recorder: EventRecorder, _ id: TabID) -> [[Infobar]] {
    recorder.events(for: id).compactMap { if case .infobarsChanged(_, let list) = $0 { list } else { nil } }
  }

  public static func infobarIsReportedActedOnAndRemoved(_ h: EngineHarness) async throws {
    let raise = try driver(h.raiseInfobar, "raiseInfobar")
    let engine = h.makeEngine()
    let id = engine.createTab(url: try h.pageURL("Infobar"))
    try await h.settle(engine, id)
    let recorder = EventRecorder(engine)
    try await raise(engine, id, "Hello")
    try await waitUntil(timeout: .seconds(10)) { !infobarLists(recorder, id).isEmpty }
    let infobar = try requireValue(infobarLists(recorder, id).last?.first, "infobar")
    try require(infobar.tab == id && infobar.message.contains("Hello") && infobar.ok != nil && infobar.isCloseable,
                "the infobar must carry the engine's values: \(infobar)")
    engine.act(on: infobar.id, action: .ok)
    try await waitUntil(timeout: .seconds(10)) { infobarLists(recorder, id).last?.isEmpty == true }
    engine.act(on: infobar.id, action: .close)                 // gone: nothing happens

    // Events arrive in order: had the second action reported again, it would come before this second infobar.
    try await raise(engine, id, "Again")
    try await waitUntil(timeout: .seconds(10)) { infobarLists(recorder, id).count == 3 }
    try require(infobarLists(recorder, id).map(\.count) == [1, 0, 1],
                "an acted-on infobar must leave once: \(recorder.events(for: id))")
    let second = try requireValue(infobarLists(recorder, id).last?.first, "second infobar")
    try require(second.id != infobar.id, "a new infobar has a new id")
    engine.closeTab(id, mode: .skipUnloadHandlers)
  }

  public static func infobarsStayWithTheirTabWhileHidden(_ h: EngineHarness) async throws {
    let raise = try driver(h.raiseInfobar, "raiseInfobar")
    let engine = h.makeEngine()
    let window = engine.createWindow(host: h.makeWindowHost())
    let first = engine.createTab(url: try h.pageURL("First"), in: window)
    let second = engine.createTab(url: try h.pageURL("Second"), in: window)
    try await h.settle(engine, first)
    try await h.settle(engine, second)
    try await wait("the first tab to be active") { engine.activeTab(in: window) == first }
    let recorder = EventRecorder(engine)
    try await raise(engine, first, "Mine")
    try await waitUntil(timeout: .seconds(10)) { !infobarLists(recorder, first).isEmpty }
    let infobar = try requireValue(infobarLists(recorder, first).last?.first, "infobar")
    engine.activateTab(second)
    try await wait("the second tab to be active") { engine.activeTab(in: window) == second }
    engine.activateTab(first)
    try await wait("the first tab to be active again") { engine.activeTab(in: window) == first }
    try require(infobarLists(recorder, first).count == 1 && infobarLists(recorder, second).isEmpty,
                "switching tabs must not change either list: \(recorder.events)")
    engine.act(on: infobar.id, action: .ok)
    try await waitUntil(timeout: .seconds(10)) { infobarLists(recorder, first).last?.isEmpty == true }
    engine.closeTab(first, mode: .skipUnloadHandlers)
    engine.closeTab(second, mode: .skipUnloadHandlers)
  }

  public static func pendingInfobarsEndBeforeTheirTabCloses(_ h: EngineHarness) async throws {
    let raise = try driver(h.raiseInfobar, "raiseInfobar")
    let engine = h.makeEngine()
    let id = engine.createTab(url: try h.pageURL("Infobar"))
    try await h.settle(engine, id)
    let recorder = EventRecorder(engine)
    try await raise(engine, id, "Hello")
    try await waitUntil(timeout: .seconds(10)) { !infobarLists(recorder, id).isEmpty }
    let infobar = try requireValue(infobarLists(recorder, id).last?.first, "infobar")
    engine.closeTab(id, mode: .skipUnloadHandlers)
    try await waitUntil(timeout: .seconds(10)) { recorder.events(for: id).contains { if case .tabClosed = $0 { true } else { false } } }
    let tail = Array(recorder.events(for: id).suffix(2))
    try require(tail == [.infobarsChanged(id, []), .tabClosed(id, reason: .client)],
                "the list must empty before the tab closes: \(tail)")
    engine.act(on: infobar.id, action: .ok)                    // gone: nothing happens
  }

  /// Waits for the snapshot to show the expected availability, then checks the last event agrees with it.
  static func expectHistory(_ engine: any EngineClient, _ recorder: EventRecorder, _ id: TabID,
                            back: Bool, forward: Bool, _ when: String) async throws {
    do {
      try await waitUntil(timeout: .seconds(10)) {
        engine.snapshot(of: id).map { $0.canGoBack == back && $0.canGoForward == forward } ?? false
      }
    } catch {
      throw ContractViolation(description: "\(when): snapshot \(String(describing: engine.snapshot(of: id))), "
                                + "want back \(back) forward \(forward)")
    }
    let last = recorder.events(for: id).last { if case .historyChanged = $0 { return true }; return false }
    if back || forward || last != nil {
      try require(last == .historyChanged(id, canGoBack: back, canGoForward: forward),
                  "\(when): last historyChanged \(String(describing: last)) disagrees with the snapshot")
    }
  }

  static func requireValue<T>(_ value: T?, _ what: String = "value") throws -> T {
    guard let value else { throw ContractViolation(description: "missing \(what)") }
    return value
  }
}
