import AppKit

/// Opaque per-tab identity issued by the engine.
public struct TabID: Hashable, Sendable, CustomStringConvertible {
  public let rawValue: UUID
  public init(_ rawValue: UUID = UUID()) { self.rawValue = rawValue }
  public var description: String { rawValue.uuidString }
}

/// Who created a tab.
public enum TabOrigin: Equatable, Sendable {
  /// This client: `createTab`, `duplicateTab`.
  case client
  /// The engine on its own: a link with `target=_blank`, `window.open`, `chrome.tabs.create`, a startup URL.
  case engine
}

/// How a close treats the page's unload handlers (Decision 11).
public enum CloseMode: Equatable, Sendable {
  /// Chrome's behaviour: a `beforeunload` handler may hold the close behind a leave-site dialog. Cmd-W.
  case honourUnloadHandlers
  /// Closes without firing `beforeunload`; never held by a page. Unload handlers still run without blocking.
  case skipUnloadHandlers
}

/// Where the keyboard enters a page from outside it (#930): its first focusable element, as Tab into it does, or its
/// last, as Shift-Tab does.
public enum PageFocusEdge: Equatable, Sendable {
  case first
  case last
}

/// Why a tab closed (Decision 12). The shell removes a sidebar row only for `.page` and `.extension`;
/// `.windowClosing` and `.appTerminating` only unload.
public enum CloseReason: Equatable, Sendable {
  /// This client asked (`closeTab`).
  case client
  /// The page closed itself (`window.close()`).
  case page
  /// An extension closed it (`chrome.tabs.remove`, `chrome.windows.remove`).
  case `extension`
  /// Its window is being closed (`closeWindow`, the window's close button).
  case windowClosing
  /// The application is quitting.
  case appTerminating
}

/// Latest known state of a tab. Value type; safe to hand to any layer.
public struct TabSnapshot: Equatable, Sendable {
  public var id: TabID
  public var url: URL?
  public var title: String
  /// Raw favicon bytes (PNG or ICO). Data, not NSImage, so snapshots stay Sendable.
  public var faviconData: Data?
  public var isLoading: Bool
  /// The tab's history has an entry behind the current one (Toolbar Back; contract rule 8).
  public var canGoBack: Bool
  /// The tab's history has an entry ahead of the current one (Toolbar Forward; contract rule 8).
  public var canGoForward: Bool
  /// The window the tab is in (contract rule 11). Nil only for a tab created with `createTab(url:)` while the engine
  /// has no window, which in-process engines (InMemoryEngine, FakeEngine) allow.
  public var window: EngineWindowID?
  /// The tab that opened it, when there is one (contract rule 13).
  public var opener: TabID?
  public var origin: TabOrigin
  /// The tab is its window's active tab (contract rule 12).
  public var isActive: Bool
  /// A held close is pending: the tab stays listed until `.tabClosed` or `.closeCancelled` (contract rule 16).
  public var isClosing: Bool
  /// A close with `.honourUnloadHandlers` would be held now, be it only for the moment the page's handlers run
  /// (`beforeunload`, `pagehide`, `unload`), as on most pages with analytics.
  public var wouldHoldClose: Bool
  /// The close could show a leave-site question: a frame has a `beforeunload` handler and the user has used that frame.
  /// Never true without `wouldHoldClose`. The handler decides only when it runs, so true is not a promise to ask.
  /// Auto-archive and Clear leave such a tab alone (Decision 11).
  public var mayAskBeforeClosing: Bool
  /// The page is playing sound now (contract rule 17). Chromium keeps it true for a muted page that plays, so a
  /// muted tab can be audible; the shell shows the muted state first.
  public var isAudible: Bool
  /// The tab's sound is muted (`setMuted(_:muted:)`, contract rule 17).
  public var isMuted: Bool
  // Tab state (#576, EngineTabState.swift).
  /// Why the page's process went away; nil while the page is alive or after it recovered.
  public var crash: TabTerminationStatus?
  /// The page zoom.
  public var zoom: TabZoom
  /// An element of the page fills the screen (HTML `requestFullscreen`, not the window's own full screen).
  public var isTabFullscreen: Bool
  /// What the page uses now (#117): the camera, the microphone, a shared screen. A quiet call plays nothing, so
  /// `isAudible` says nothing about it.
  public var mediaUse: TabMediaUse
  /// The page's player and its Picture in Picture window (#117).
  public var playback: TabPlayback

  public init(id: TabID, url: URL? = nil, title: String = "", faviconData: Data? = nil, isLoading: Bool = false,
              canGoBack: Bool = false, canGoForward: Bool = false, window: EngineWindowID? = nil,
              opener: TabID? = nil, origin: TabOrigin = .client, isActive: Bool = false, isClosing: Bool = false,
              wouldHoldClose: Bool = false, mayAskBeforeClosing: Bool? = nil,
              isAudible: Bool = false, isMuted: Bool = false,
              crash: TabTerminationStatus? = nil, zoom: TabZoom = .default, isTabFullscreen: Bool = false,
              mediaUse: TabMediaUse = [], playback: TabPlayback = .none) {
    self.id = id; self.url = url; self.title = title; self.faviconData = faviconData; self.isLoading = isLoading
    self.canGoBack = canGoBack; self.canGoForward = canGoForward
    self.window = window; self.opener = opener; self.origin = origin; self.isActive = isActive
    self.isClosing = isClosing; self.wouldHoldClose = wouldHoldClose
    self.mayAskBeforeClosing = mayAskBeforeClosing ?? wouldHoldClose    // not known: it may
    self.isAudible = isAudible; self.isMuted = isMuted
    self.crash = crash; self.zoom = zoom; self.isTabFullscreen = isTabFullscreen
    self.mediaUse = mediaUse; self.playback = playback
  }
}

/// One entry in a tab's back or forward history (#81, GS-024, GS-025).
public struct HistoryEntry: Equatable, Sendable {
  public var url: URL
  public var title: String

  public init(url: URL, title: String = "") {
    self.url = url
    self.title = title
  }
}

/// Back and forward history of a tab, ordered nearest-first (`back.first` is one step back; `forward.first` is one
/// step forward; #81, GS-024, GS-025).
public struct TabHistory: Equatable, Sendable {
  public var back: [HistoryEntry]
  public var forward: [HistoryEntry]

  public init(back: [HistoryEntry] = [], forward: [HistoryEntry] = []) {
    self.back = back
    self.forward = forward
  }
}

public enum EngineEvent: Equatable, Sendable {
  case tabCreated(TabID)
  /// Terminal: nothing follows for the tab (contract rule 4). Carries why it closed (Decision 12).
  case tabClosed(TabID, reason: CloseReason)
  case urlChanged(TabID, URL?)
  case titleChanged(TabID, String)
  case faviconChanged(TabID, Data?)
  case loadingChanged(TabID, isLoading: Bool)
  /// Back or Forward availability changed; carries both, as in the snapshot (contract rule 8).
  case historyChanged(TabID, canGoBack: Bool, canGoForward: Bool)
  /// The tab became its window's active tab, by `activateTab` or by the engine (contract rules 12, 13).
  case activeTabChanged(TabID)
  /// A held close was cancelled (the user stayed on the page); the tab stays open (contract rule 16).
  case closeCancelled(TabID)
  /// The page started or stopped playing sound (contract rule 17).
  case audibleChanged(TabID, isAudible: Bool)
  /// The tab was muted or unmuted (contract rule 17).
  case mutedChanged(TabID, isMuted: Bool)
  /// The page started or stopped using the camera, the microphone or a shared screen (contract rule 45): all of what
  /// it uses now. A page that starts two at once may report twice.
  case mediaUseChanged(TabID, TabMediaUse)
  /// The page's player started, paused or went away, or its video entered or left its own window (contract rule 45).
  case playbackChanged(TabID, TabPlayback)
  /// The page raised an `alert()`, `confirm()` or `prompt()` (contract rule 19). At most one is pending per tab; a
  /// later one ends the earlier first.
  case dialogRequested(JavaScriptDialog)
  /// The dialog is over, however it ended: the shell answered it, or the engine ended it (a navigation, a later
  /// dialog, the tab closing, a confirm or prompt in a tab that was hidden). Exactly one per request, and before the
  /// `.tabClosed` of its tab (contract rule 19).
  case dialogEnded(TabID, DialogID)
  /// A site asks for a permission (contract rule 20). At most one is pending per tab. A tab that stops being shown ends
  /// its request unanswered and gets a new request, with a new id, when it is shown again.
  case permissionRequested(PermissionRequest)
  /// The permission request is over, however it ended: the shell answered it, or the engine ended it (a navigation,
  /// the tab hidden or closing, the site withdrawing it). Exactly one per request, and before the `.tabClosed` of its
  /// tab (contract rule 20).
  case permissionEnded(TabID, PermissionRequestID)
  /// A page asks for something else the shell draws (contract rule 31, #122, EnginePagePrompts.swift): saving a
  /// password, a device, signing in. A tab can have several. Only from an engine with `pagePrompts`.
  case pagePromptRequested(PagePrompt)
  /// A prompt that is still open has other values (a device was found); same id, tab and kind of request.
  case pagePromptChanged(PagePrompt)
  /// The prompt is over, however it ended: the shell answered it, or the engine ended it (a navigation, the tab
  /// closing, the page answering again). Exactly one per request, and before the `.tabClosed` of its tab.
  case pagePromptEnded(TabID, PagePromptID)
  /// The tab's infobars changed (contract rule 21, #400): the whole list in the engine's order, empty when the last
  /// one went. A tab keeps its infobars while it is hidden or moved to another window (the new list follows the move).
  /// The list is empty before the tab's `.tabClosed`.
  case infobarsChanged(TabID, [Infobar])
  /// A find-in-page reply (contract rule 22, #134): the search `requestID` it answers, the 1-based `ordinal` of the active
  /// match (0 when there is none), the number of matches `count` so far, and whether the reply `isFinal` for that
  /// request. Replies arrive for `findInPage` only, never for `stopFinding`; a reply for a search the engine already
  /// replaced is dropped. Empty text clears the search and reports `ordinal` 0, `count` 0 and `isFinal` once.
  case findResult(TabID, requestID: Int, ordinal: Int, count: Int, isFinal: Bool)
  /// The link under the pointer changed (contract rule 23, #114): its URL, or nil when the pointer left it. Reported
  /// for each change as the page sees it, with no delay or smoothing; the shell decides when to show it.
  case targetURLChanged(TabID, URL?)

  // MARK: Tab state (#576, EngineTabState.swift)

  /// The page's process went away (a crash, a kill, out of memory, a failed launch). The tab stays listed; a load in
  /// progress ends first, and so does HTML fullscreen. Reported once until the tab recovers.
  case tabCrashed(TabID, TabTerminationStatus)
  /// A crashed tab has a live page again (a reload or a new navigation). Reported once the reloaded or new page has a
  /// live process, no later than that navigation's commit; it may follow that load's `.loadingChanged(true)`.
  case tabRecovered(TabID)
  /// The page zoom changed: by `zoomIn`, `zoomOut`, `resetZoom` or a zoom command (`userInitiated`), or by the engine
  /// (a site's saved zoom on navigation, another tab on the same site was zoomed, a changed default; Chromium keeps
  /// zoom per host). Reported once per change.
  case zoomChanged(TabID, TabZoom, userInitiated: Bool)
  /// An element of the page entered or left HTML fullscreen (`requestFullscreen`), as opposed to the window's own full
  /// screen. A navigation or a crash leaves it. The engine writes `isTabFullscreen` into the tab's snapshot before it
  /// emits this, so `snapshot(of:)` inside the handler already agrees with the event (#581).
  case tabFullscreenChanged(TabID, isFullscreen: Bool)

  // MARK: Page info (#582, EnginePageInfo.swift)

  /// What `EngineSiteSettings.pageInfo(of:)` reports for the tab changed: a permission of its site was set or reset,
  /// the connection's state changed without a navigation (mixed content appeared), or the site data count arrived.
  case pageInfoChanged(TabID)

  // MARK: Boosts (#645, EngineBoosts.swift)

  /// Another document is the tab's page now, also after a reload or out of the back/forward cache (contract rule 36).
  /// `EngineBoosts.site(of:)` and `scheme(of:)` name it already, or a later one: read them when this arrives. It comes
  /// when a load commits: `.urlChanged` and `.loadingChanged(true)` come when it starts, and a load that ends as a
  /// download, without an answer (204) or cancelled leaves the page and never sends this. Nor does a move inside the
  /// document (a fragment, `pushState`). Only an engine with `boosts` has to send it.
  case pageReplaced(TabID)

  // MARK: Docked Developer Tools (#996, EngineDockedTools.swift)

  /// The tab's docked tools came, went, changed sides or moved their divider: the shell reads `dockedTools(of:)` again.
  /// Before tools go, the engine takes their view out of its superview (contract rule 39). Nothing announces a tab
  /// switch.
  case dockedToolsChanged(TabID)

  public var tabID: TabID {
    switch self {
    case .tabCreated(let id), .tabClosed(let id, _), .urlChanged(let id, _), .titleChanged(let id, _),
         .faviconChanged(let id, _), .loadingChanged(let id, _), .historyChanged(let id, _, _),
         .activeTabChanged(let id), .closeCancelled(let id), .audibleChanged(let id, _), .mutedChanged(let id, _),
         .mediaUseChanged(let id, _), .playbackChanged(let id, _),
         .dialogEnded(let id, _), .permissionEnded(let id, _), .pagePromptEnded(let id, _), .infobarsChanged(let id, _),
         .findResult(let id, _, _, _, _), .targetURLChanged(let id, _):
      return id
    case .tabCrashed(let id, _), .tabRecovered(let id), .zoomChanged(let id, _, _), .tabFullscreenChanged(let id, _),
         .pageInfoChanged(let id), .pageReplaced(let id), .dockedToolsChanged(let id):
      return id
    case .dialogRequested(let dialog):
      return dialog.tab
    case .permissionRequested(let request):
      return request.tab
    case .pagePromptRequested(let prompt), .pagePromptChanged(let prompt):
      return prompt.tab
    }
  }
}

/// Handle returned by `observe`. Delivery stops on `cancel()` or when the handle is released,
/// so keep it alive for as long as you want events.
@MainActor
public final class EngineObservation {
  private var onCancel: (@MainActor () -> Void)?
  init(onCancel: @escaping @MainActor () -> Void) { self.onCancel = onCancel }
  public func cancel() { onCancel?(); onCancel = nil }
  isolated deinit { onCancel?() }
}

/// The only surface the UI uses to talk to a browser engine (design section 1).
/// Implementations: FakeEngine (WKWebView stand-in), InMemoryEngine (tests), ChromiumEngine (ChromiumEngineKit).
/// The behavioral contract every implementation must meet is spelled out and checked in
/// `EngineAPITestSupport/EngineContract.swift`.
@MainActor
public protocol EngineClient: AnyObject {
  /// Open tabs in creation order.
  var tabIDs: [TabID] { get }
  /// Creates a tab in the most recently active window (contract rule 15): the window that last got `createWindow`,
  /// `createTab(url:in:)` or an activation. With no window the tab has none (in-process engines only; the Chromium
  /// engine requires a window). Kept for the existing contract checks; shell code calls `createTab(url:in:)`
  /// (lint test in ShellUITests).
  @discardableResult func createTab(url: URL?) -> TabID
  /// Creates a tab in `window`, which must be listed in `windowIDs`. The first tab of a window becomes its active
  /// tab; later tabs leave the active tab alone until `activateTab`.
  @discardableResult func createTab(url: URL?, in window: EngineWindowID) -> TabID
  /// Same as `closeTab(_:mode: .honourUnloadHandlers)`.
  func closeTab(_ id: TabID)
  /// Closes the tab. Not held: `.tabClosed(reason: .client)` before the call returns (contract rule 4). Held (a
  /// `beforeunload` page with `.honourUnloadHandlers`): the tab stays listed with `isClosing` until
  /// `.tabClosed(reason: .client)` or `.closeCancelled` (contract rule 16); another close while held does nothing.
  /// Closing a window's active tab makes another tab of that window active (`.activeTabChanged`).
  func closeTab(_ id: TabID, mode: CloseMode)
  func navigate(_ id: TabID, to url: URL)
  /// A navigation the user typed in the address field (Cmd-L, #784), sent as Chrome's omnibox sends it. Unlike
  /// `navigate(_:to:)`, the URL the tab already shows loads again as a new navigation, not as a reload (the back list
  /// does not grow either way), and the history marks the visit as from the address bar; both count it as typed.
  /// Browser debug URLs (`chrome://gpucrash` and the like) stay unreachable unless the engine runs with
  /// `--arkt-engine-test-api`. Default: `navigate(_:to:)`, for an engine with no address-bar transition.
  func navigateFromAddressBar(_ id: TabID, to url: URL)
  /// `navigateFromAddressBar(_:to:)`, telling a web search from a typed address (#819). `isSearch`: the user typed
  /// words or picked a suggestion and `url` is the search made from them, which Chrome's omnibox records as generated,
  /// not as an address the user typed. Default: the call without the flag.
  func navigateFromAddressBar(_ id: TabID, to url: URL, isSearch: Bool)
  func reload(_ id: TabID)
  /// Moves one entry back in the tab's history (Toolbar Back); no-op when there is none (contract rule 7).
  func goBack(_ id: TabID)
  /// Moves one entry forward in the tab's history (Toolbar Forward); no-op when there is none (contract rule 7).
  func goForward(_ id: TabID)
  /// Moves `offset` entries in the tab's history (`-1` is one step back, `+1` is one step forward); `0` or an
  /// out-of-range offset is a no-op (#81, GS-024, contract rule 9).
  func goToHistory(_ id: TabID, offset: Int)
  /// The tab's back and forward entries (nearest-first); nil once closed (#81, GS-024, GS-025, contract rule 9).
  func history(of id: TabID) -> TabHistory?
  /// The tab's whole list, the page it shows included (#612); nil for an unknown tab and one without a page.
  func historyList(of id: TabID) -> TabHistoryList?
  /// Whether `createTab(history:in:)` is available (#612). While it is not, the shell saves no lists.
  var restoresTabHistory: Bool { get }
  /// Opens a tab with a saved list (contract rule 37, #612). It shows the current entry, loads it when it is first
  /// shown, and loads no other entry before the user goes there. Nil, and no tab, for an index outside the list and
  /// where `restoresTabHistory` is false.
  @discardableResult func createTab(history: TabHistoryList, in window: EngineWindowID) -> TabID?
  /// Creates a new tab copying `id`'s current URL, title and back/forward history (#81, GS-026, BH-027, contract rule
  /// 10), in `id`'s window; nil when `id` is unknown or closed.
  @discardableResult func duplicateTab(_ id: TabID) -> TabID?
  func snapshot(of id: TabID) -> TabSnapshot?
  /// The view that draws the tab's page. Same instance for the tab's whole life; nil once closed.
  func contentView(for id: TabID) -> NSView?
  /// Gives the tab's page the keyboard focus (#313: a Peek's page, the source page after a close). The default makes
  /// `contentView(for:)` its window's first responder; an engine whose content view is a container focuses the page
  /// inside it.
  func focusPage(of id: TabID)
  /// Gives the tab's page the keyboard focus on its first focusable element, or on its last (#930): what Tab into the
  /// page from before it, or Shift-Tab from after it, does. The default gives the page the keyboard as
  /// `focusPage(of:)` does.
  func focusPage(of id: TabID, at edge: PageFocusEdge)
  /// Moves the tab, with its page, history and content view, to the end of `window`'s tabs and makes it active there,
  /// without a reload (#314, Little Arkt's Open in). The tab keeps its id; the move itself has no event, the tab's
  /// later events go to `window`, starting with its `.activeTabChanged`. A window left without tabs closes
  /// (`.windowClosed` with `.lastTabClosed`, no `.tabClosed`). A running find ends as `stopFinding(_:action: .clear)` does, with no event
  /// (a find session cannot cross windows, #134). A no-op for an unknown or closing tab, an unknown window, or the tab's own
  /// window. Default: a no-op, for an engine that cannot move tabs.
  func moveTab(_ id: TabID, to window: EngineWindowID)
  /// Whether `moveTab(_:to:)` can take the tab to `window`: both are open and have the same engine profile
  /// (#610). Ask before the shell moves its own row; when false, open the address there instead. It does not replace
  /// the shell's check for a private window: until #557 the shell's own are on the normal profile. Default: true.
  func canMoveTab(_ id: TabID, to window: EngineWindowID) -> Bool
  /// Mutes or unmutes the tab's sound (#364, BH-126, contract rule 17): `isMuted` in the snapshot and one
  /// `.mutedChanged` per change; setting the state the tab already has reports nothing. The page keeps playing and
  /// keeps its `isAudible`. A no-op for an unknown or closed tab.
  func setMuted(_ id: TabID, muted: Bool)
  /// Starts or continues a find in the tab's page (#134, contract rule 22). The first call, a changed `text` or a
  /// changed `matchCase` starts a new search from the top of the page; the same `text` and `matchCase` again moves to
  /// the next match (`forward` true, Cmd-G) or the previous one (`forward` false, Shift-Cmd-G), wrapping at either end.
  /// Replies come as `.findResult`. Empty `text` ends the search like `stopFinding(_:action: .clear)` and is reported
  /// once. A no-op for an unknown or closed tab. Default: a no-op, for an engine that cannot search.
  func findInPage(_ id: TabID, text: String, forward: Bool, matchCase: Bool)
  /// Ends the tab's find (Esc, #134, contract rule 22): `.clear` removes the highlight and the selection, `.keep` turns
  /// the active match into the page's selection, `.activate` also clicks it when it is a link. The next `findInPage`
  /// starts a new search. Reports nothing. A no-op for an unknown or closed tab. Default: a no-op. `moveTab(_:to:)` ends a
  /// running find the same way (`.clear`, nothing reported), so the shell closes its find bar when it moves a tab.
  func stopFinding(_ id: TabID, action: FindStopAction)
  /// Answers a pending JavaScript dialog (#400, contract rule 19): `accepted` is OK (true) or Cancel (false); `userInput`
  /// is a prompt's text; for a leave-site prompt (`.beforeUnload`, #584) true is Leave and false is Stay. Reported with
  /// one `.dialogEnded`, before the `.tabClosed` or `.closeCancelled` a leave-site answer to a held close brings; for a
  /// held navigation, Stay reports nothing more and Leave lets the navigation proceed. Leave on one tab of a window
  /// close or quit that several tabs hold makes the engine activate and prompt the next one (one prompt at a time, on
  /// a shown tab). A no-op for a dialog that already ended, so a click that races the engine's own end does nothing.
  /// Default: a no-op, for an engine that raises no dialogs.
  func respond(to dialog: DialogID, accepted: Bool, userInput: String?)
  /// Answers a pending permission request (#400, contract rule 20). Reported with one `.permissionEnded`. A no-op for a
  /// request that already ended or was answered, so a click that races the engine's own end does nothing. Default: a
  /// no-op, for an engine that raises none.
  func respond(toPermission request: PermissionRequestID, choice: PermissionChoice)
  /// Page prompts (#122, EnginePagePrompts.swift); nil for an engine that draws its own. Default: nil.
  var pagePrompts: (any EnginePagePrompts)? { get }
  /// Acts on an infobar of a tab: a button, its link or its close button (#400, contract rule 21). The engine's
  /// delegate decides whether the infobar goes; the shell sees the next `.infobarsChanged`. A no-op for an infobar
  /// that is gone, so a click that races the engine's own removal does nothing. Default: a no-op, for an engine that
  /// shows none.
  func act(on infobar: InfobarID, action: InfobarAction)
  /// An image of the tab's current frame within `request`'s caps (#370 thumbnails, #352 Little Arkt's flight; contract
  /// rule 18). The copy, scale and encode run off the main thread; the caller only awaits. Nil for an unknown or closed
  /// tab and for a tab with no frame to copy (not drawn yet, hidden long enough to be evicted, discarded); the tab is
  /// never shown, woken or reloaded for it. Default: nil, for an engine that cannot copy frames.
  func pageImage(of id: TabID, _ request: PageImageRequest) async -> PageImage?
  /// Capture (#646, EnginePageCapture.swift); nil for an engine whose pages cannot be captured, so the shell offers no
  /// Capture. Default: nil.
  var pageCapture: (any EnginePageCapture)? { get }
  /// The text selected in the tab's main-frame page now (#404, BH-193: Copy URL offers a link to it), whitespace as the
  /// page reports it; nil for no selection, an unknown or closed tab, and after a new document commits. A read only:
  /// never focuses, wakes or reloads the tab. Default: nil, for an engine that does not report selections.
  func selectedText(of id: TabID) -> String?
  /// Runs one of the shell's own reader scripts in the tab's main-frame page and returns the text it answers with
  /// (#650, site previews). The page cannot see or change the script (an isolated world). Nil when the page's host is
  /// not `host`, before the script runs or when its answer arrives; for an unknown, closed or discarded tab, which is
  /// never woken or loaded for it; and for a script that fails. The answer is the page's text: untrusted. Default: nil,
  /// for an engine that cannot run scripts.
  func readPage(of id: TabID, script: String, onHost host: String) async -> String?

  // MARK: Tab state (#576, EngineTabState.swift)

  /// Zooms the tab's page one step in, out, or back to the default, as Cmd-+, Cmd-- and Cmd-0 do: one
  /// `.zoomChanged(userInitiated: true)` per change, nothing at either end of the steps or when already at the
  /// default. A no-op for an unknown or closed tab. Default: a no-op, for an engine that cannot zoom.
  func zoomIn(_ id: TabID)
  func zoomOut(_ id: TabID)
  func resetZoom(_ id: TabID)
  /// The crashed-session prompt's state; nil for an engine that keeps no session. Default: nil.
  var sessionRecovery: (any EngineSessionRecovery)? { get }

  // MARK: Page info (#582, EnginePageInfo.swift)

  /// Page info and per-site permissions; nil for an engine that offers neither, so the shell shows no page info
  /// panel. Default: nil.
  var siteSettings: (any EngineSiteSettings)? { get }
  /// Hints and leaving for full screen and hidden pointers (#613, #626); nil when the engine reports none of it, and
  /// then the shell shows no hint and leaves Esc as it is. Default (`EngineFullScreen.swift`): nil.
  var fullScreen: (any EngineFullScreen)? { get }

  /// Notifications of pages (#627, EngineWebNotifications.swift); nil for an engine that reports none. Default: nil.
  var webNotifications: (any EngineWebNotifications)? { get }

  // MARK: Settings (#616, #628, #629, EnginePreferences.swift)

  /// The engine settings the Settings window edits; nil for an engine that has none. Default: nil.
  var preferences: (any EnginePreferences)? { get }

  // MARK: Media (#117, EngineMedia.swift)

  /// Commands for the players of pages; nil for an engine that reports none, so the shell offers none. Default: nil.
  var media: (any EngineMedia)? { get }

  // MARK: Browsing history (#631, EngineBrowsingHistory.swift)

  /// Default's history; nil for an engine whose history the shell cannot read: the Library's History section then
  /// shows its placeholder. Default: nil.
  var browsingHistory: (any EngineBrowsingHistory)? { get }
  /// The history of `profile` (contract rule 42): for Default the object of `browsingHistory`, for another profile one
  /// of its own, the same each time while it is open. Nil while the profile is not open: this never opens one. Default
  /// answer: nil for every profile but Default.
  func browsingHistory(of profile: EngineProfileID) -> (any EngineBrowsingHistory)?

  // MARK: Extensions and site settings of a profile (#610)

  /// The extensions of `profile` (contract rule 42): for Default the engine itself, when it has extensions; for another
  /// profile one object of its own, the same each time while it is open. The engine keeps it. Nil while the profile is
  /// not open: this never opens one. Default answer: nil for every profile but Default.
  func extensions(of profile: EngineProfileID) -> (any EngineExtensions)?
  /// The same for its permissions per site: for Default the object of `siteSettings`. A call that names a tab acts in
  /// the profile of that tab, on every object. Default answer: nil for every profile but Default.
  func siteSettings(of profile: EngineProfileID) -> (any EngineSiteSettings)?

  // MARK: Clearing browsing data (#637, EngineDataClearing.swift)

  /// Counts and clears browsing data; nil for an engine that cannot, so the shell offers no Clear browsing data.
  /// Default: nil.
  var dataClearing: (any EngineDataClearing)? { get }

  /// The same for `profile`: for Default the object of `dataClearing`, for another profile one of its own, which leaves
  /// the others alone, also their downloads (`DownloadItem.profile`). Nil while the engine has no data of
  /// that profile to clear. Default: nil for all but Default.
  func dataClearing(of profile: EngineProfileID) -> (any EngineDataClearing)?

  // MARK: Bookmarks (#639, EngineBookmarks.swift)

  /// At most `limit` bookmarks of Default in which every word of `text` starts a word of the title, the address or
  /// a folder's name, the engine's best first (contract rule 35). Titles and folders are compared by
  /// `SearchText.fold`; in an address only case is ignored. The name of the import's own folder,
  /// `BookmarkMatch.importFolder`, is not searched. None for a text without a word, and none while the bookmarks are
  /// still being read: it never waits for them. A private window asks the same; reading writes nothing. Default: none.
  func bookmarks(matching text: String, limit: Int) async -> [BookmarkMatch]
  /// The same for the bookmarks of `profile` (#101); the call above answers for Default. None while the profile is not
  /// open: this never opens one. Default answer: none for every profile but Default.
  func bookmarks(matching text: String, limit: Int, of profile: EngineProfileID) async -> [BookmarkMatch]

  // MARK: Boosts (#645, EngineBoosts.swift)

  /// The user's changes to sites; nil for an engine that cannot apply them, so the shell offers none. Default: nil.
  var boosts: (any EngineBoosts)? { get }

  // MARK: Docked Developer Tools (#996, EngineDockedTools.swift)

  /// Developer Tools docked in the page's card; nil for an engine whose tools are always in their own window. Default:
  /// nil.
  var dockedTools: (any EngineDockedTools)? { get }

  // MARK: Developer commands (#630, EngineDeveloperCommands.swift)

  /// View > Developer's site commands; nil for an engine that has none, so the menu does not list them. Default: nil.
  var developerCommands: (any EngineDeveloperCommands)? { get }

  /// Whether the engine tells a window's host what became of each shortcut that went to its page (#441,
  /// `NSEvent.isPageShortcut`): `keyDownUsedByPage` when the page used it, `handleUnhandledKeyDown` when it did not. An
  /// unused one with Command still goes to the main menu instead. Default: false, and only an unused Esc or F6 is told.
  var reportsPageKeys: Bool { get }

  /// Ordered, main-thread delivery of every event. Delivery is synchronous, except that an
  /// event emitted from inside a handler is queued behind the event being delivered, so it
  /// arrives after the call that caused it returns. During queued delivery `snapshot(of:)`
  /// may already reflect a newer state than the event a handler is receiving.
  func observe(_ handler: @escaping @MainActor (EngineEvent) -> Void) -> EngineObservation

  // MARK: Windows (contract rules 11, 12, 15)

  /// Open windows in creation order.
  var windowIDs: [EngineWindowID] { get }
  /// Creates an engine window hosted by `host`, synchronously, and announces it with `.windowOpened`. The engine
  /// sets the host's `forward` and `onCloseRequested`.
  @discardableResult func createWindow(host: any EngineWindowHosting) -> EngineWindowID

  // MARK: Profiles (#101, EngineProfiles.swift)

  /// Whether windows of `profile` can be created now. Default is always open. Default answer: only that one is.
  func isProfileOpen(_ profile: EngineProfileID) -> Bool
  /// Opens `profile`, and creates it when it is new. True once it is open, at once when it already was; false when the
  /// engine could not open it. Default answer: true only for Default.
  func openProfile(_ profile: EngineProfileID) async -> Bool
  /// `createWindow(host:)` for a window of `profile`; nil, and nothing happens, while that profile is not open. Default
  /// answer: `createWindow(host:)` for Default, else nil.
  func createWindow(host: any EngineWindowHosting, profile: EngineProfileID) -> EngineWindowID?
  /// The engine can have profiles besides Default. While false the shell shows nothing about profiles (#611). True only
  /// for an engine that deletes them too, and names the profile of every download (`DownloadItem.profile`): a running
  /// one keeps its profile from being deleted (contract rule 41). Default answer: false.
  var offersProfiles: Bool { get }
  /// Deletes `profile` with its history, cookies, passwords and extensions. True once it is gone; false, and nothing
  /// is deleted, for Default, while a window of it is open, and when the engine could not. Default answer: false.
  func deleteProfile(_ profile: EngineProfileID) async -> Bool
  /// The profile the window was created in; Default for an unknown window. Default answer: Default.
  func profile(of window: EngineWindowID) -> EngineProfileID
  /// One shell window can have an engine window of each profile: their hosts name the same `NSWindow`, and at most one
  /// of them is in front and uses it. A new one is in front when no other is, else it starts at the back. This sends
  /// the one in front back, then brings `window` forward. A no-op for an unknown window. Default: a no-op.
  func bringToFront(_ window: EngineWindowID)
  /// The window gives up the front. None is in front until the next `bringToFront` or the next new window; the same
  /// when the one in front closes. A no-op for an unknown window. Default: a no-op.
  func sendToBack(_ window: EngineWindowID)

  // MARK: Closing and activation

  /// Closes the window: unload processing for its tabs first. Then `.tabClosed(reason: .windowClosing)` for each
  /// tab and `.windowClosed` (`.userClose`). If a tab holds and its close is cancelled, the window stays open: `.closeCancelled`
  /// for that tab and no `.windowClosed`.
  func closeWindow(_ id: EngineWindowID)
  /// Makes the tab its window's active tab: `.activeTabChanged` and `isActive` (contract rule 12); no event when it
  /// already is.
  func activateTab(_ id: TabID)
  /// The window's active tab; nil when the window has no tabs or is unknown.
  func activeTab(in window: EngineWindowID) -> TabID?
  /// The engine's latest active tab, including changes whose events have not arrived yet. A read only: never
  /// adopts tabs or emits events. Nil for an unknown window, no active tab, or a live tab not mapped by this client.
  /// Batched engines override this query; `activeTab(in:)` and snapshots retain their event-consistent semantics.
  func latestActiveTab(in window: EngineWindowID) -> TabID?
  /// Window events (`EngineWindowEvent`), through the same FIFO as `observe`.
  func observeWindows(_ handler: @escaping @MainActor (EngineWindowEvent) -> Void) -> EngineObservation
  /// Per-window routing: only the events of tabs that were in `window` when the event was emitted, including their
  /// `.tabCreated` (engine-origin ones too) and `.tabClosed`. Events of window-less tabs reach only `observe`.
  func observe(window: EngineWindowID, _ handler: @escaping @MainActor (EngineEvent) -> Void) -> EngineObservation
}

extension EngineClient {
  public func navigateFromAddressBar(_ id: TabID, to url: URL) { navigate(id, to: url) }
  public func navigateFromAddressBar(_ id: TabID, to url: URL, isSearch: Bool) { navigateFromAddressBar(id, to: url) }

  public func focusPage(of id: TabID) {
    guard let view = contentView(for: id) else { return }
    view.window?.makeFirstResponder(view)
  }

  public func focusPage(of id: TabID, at edge: PageFocusEdge) { focusPage(of: id) }

  public func moveTab(_ id: TabID, to window: EngineWindowID) {}

  public func findInPage(_ id: TabID, text: String, forward: Bool, matchCase: Bool) {}

  public func stopFinding(_ id: TabID, action: FindStopAction) {}

  public func respond(to dialog: DialogID, accepted: Bool, userInput: String?) {}

  public func respond(toPermission request: PermissionRequestID, choice: PermissionChoice) {}

  public func act(on infobar: InfobarID, action: InfobarAction) {}

  public func pageImage(of id: TabID, _ request: PageImageRequest) async -> PageImage? { nil }

  public func selectedText(of id: TabID) -> String? { nil }

  public func readPage(of id: TabID, script: String, onHost host: String) async -> String? { nil }

  /// Immediate-state engines already expose the latest selection through `activeTab(in:)`.
  public func latestActiveTab(in window: EngineWindowID) -> TabID? { activeTab(in: window) }
}
