import AppKit
import ImageIO
import ArktEngineABI
import EngineAPI
import EngineAPITestSupport

// A scripted Swift implementation of the facade protocols (arkt_engine.h), modelled on the real facade's recorded
// behaviour (week-3 results, W3-3 to W3-5 and #258): events are recorded as plain values and delivered in one batch
// on the next main-actor turn, never from inside the call that caused them; a close answers `closed` or `held`; a
// call made while `isNested` is set is deferred (pending handle, `held` close) and runs before the next batch; the
// test API's `evaluateScript` understands the few scripts the contract drivers send.

final class ScriptedEvent: NSObject, ArktEngineEvent {
  let kind: ArktEngineEventKind
  let tab: (any ArktTabHandle)?
  let browser: (any ArktBrowserHandle)?
  var closeReason: ArktCloseReason = .none
  var windowCloseReason: ArktWindowCloseReason = .none
  var url: URL?
  var title: String?
  var faviconPNG: Data?
  var isLoading = false
  var canGoBack = false
  var canGoForward = false
  var opener: (any ArktTabHandle)?
  var origin: ArktTabOrigin = .client
  var isActive = false
  var isAudible = false
  var isMuted = false
  var dialog: (any ArktJavaScriptDialog)?
  var permission: (any ArktPermissionRequest)?
  var infobars: [any ArktInfobar]?
  var findRequestId = 0
  var findOrdinal = 0
  var findCount = 0
  var findIsFinal = false
  var download: (any ArktDownloadItem)?
  var terminationStatus: ArktTerminationStatus = .none
  var zoomPercent = 0
  var zoomIsDefault = false
  var zoomIsUserInitiated = false
  var isTabFullscreen = false
  var extensionID: String?
  var extensionName: String?

  init(_ kind: ArktEngineEventKind, tab: (any ArktTabHandle)?, browser: (any ArktBrowserHandle)?) {
    self.kind = kind; self.tab = tab; self.browser = browser
  }
}

/// A page's alert, confirm or prompt (#400): plain values and the one answer. `answers` records what the page's call
/// would have returned.
final class ScriptedDialog: NSObject, ArktJavaScriptDialog {
  let kind: ArktDialogKind
  let tab: any ArktTabHandle
  let title: String
  let message: String
  let defaultPromptText: String?
  let acceptTitle: String
  let cancelTitle: String?
  private(set) var isEnded = false
  private(set) var answer: (accepted: Bool, userInput: String?)?
  var onEnd: (() -> Void)?
  /// A leave-site dialog's answer reaches the held close after the end is recorded, as the real facade orders it.
  var onAnswer: ((Bool) -> Void)?

  /// A leave-site dialog has Chromium's strings ("Leave site?", Leave) and no decline title: the shell draws Stay.
  init(kind: ArktDialogKind, tab: any ArktTabHandle, title: String, message: String, defaultPromptText: String?) {
    self.kind = kind; self.tab = tab; self.title = title; self.message = message
    self.defaultPromptText = kind == .prompt ? (defaultPromptText ?? "") : nil
    acceptTitle = kind == .beforeUnload ? "Leave" : "OK"
    cancelTitle = kind == .alert || kind == .beforeUnload ? nil : "Cancel"
  }

  func respond(accepted: Bool, userInput: String?) -> Bool {
    guard !isEnded else { return false }
    answer = (accepted, userInput)
    end()
    onAnswer?(accepted)
    return true
  }

  /// The engine's own end, or the end after an answer: once, reported with `DialogEnded`.
  func end() {
    guard !isEnded else { return }
    isEnded = true
    onEnd?()
  }
}

/// A site's permission request (#400): plain values and the one answer. `choice` records what the shell answered.
final class ScriptedPermission: NSObject, ArktPermissionRequest {
  let tab: any ArktTabHandle
  let origin: String
  let kinds: [NSNumber]
  let title: String
  let items: [String]
  let allowTitle: String
  let allowThisTimeTitle: String?
  let blockTitle: String
  private(set) var isEnded = false
  private(set) var choice: ArktPermissionChoice?
  var onEnd: (() -> Void)?

  init(tab: any ArktTabHandle, origin: String, kinds: [ArktPermissionKind], items: [String], oneTime: Bool) {
    self.tab = tab; self.origin = origin; self.kinds = kinds.map { NSNumber(value: $0.rawValue) }
    self.items = items
    title = "\(origin) wants to"
    allowTitle = oneTime ? "Allow while visiting the site" : "Allow"
    allowThisTimeTitle = oneTime ? "Allow this time" : nil
    blockTitle = oneTime ? "Never allow" : "Block"
  }

  func respond(choice: ArktPermissionChoice) -> Bool {
    guard !isEnded else { return false }
    self.choice = choice
    end()
    return true
  }

  /// The engine's own end, or the end after an answer: once, reported with `PermissionEnded`.
  func end() {
    guard !isEnded else { return }
    isEnded = true
    onEnd?()
  }
}

/// An infobar (#400): plain values and the shell's actions. `actions` records what reached the delegate; Ok, Cancel and
/// Close remove the infobar (the delegate returned true), a link keeps it.
final class ScriptedInfobar: NSObject, ArktInfobar {
  private static var counter: UInt = 0
  let infobarId: UInt
  let tab: any ArktTabHandle
  var kind: ArktInfobarKind = .other
  var message: String
  var messageLinkRanges: [NSValue] = []
  var linkTitle: String?
  var linkAccessibilityLabel: String?
  var linkBeforeButtons = false
  var okTitle: String? = "OK"
  var okTooltip: String?
  var okEnabled = true
  var cancelTitle: String? = "Cancel"
  var cancelTooltip: String?
  var cancelEnabled = true
  var closeAccessibilityLabel: String? = "Close"
  var iconPNG: Data?
  private(set) var isEnded = false
  private(set) var actions: [(action: ArktInfobarAction, linkIndex: UInt)] = []
  /// The tab removes the infobar from its list and reports the new one.
  var onRemoved: ((ScriptedInfobar) -> Void)?

  init(tab: any ArktTabHandle, message: String) {
    Self.counter += 1
    infobarId = Self.counter
    self.tab = tab; self.message = message
  }

  func act(_ action: ArktInfobarAction, linkIndex: UInt) -> Bool {
    guard !isEnded else { return false }
    actions.append((action, linkIndex))
    switch action {
    case .link, .messageLink: break
    case .ok, .cancel, .close: remove()
    @unknown default: break
    }
    return true
  }

  /// The infobar is gone, whoever removed it.
  func remove() {
    guard !isEnded else { return }
    isEnded = true
    onRemoved?(self)
  }
}

final class ScriptedHistoryEntry: NSObject, ArktHistoryEntry {
  let url: URL
  let title: String
  init(url: URL, title: String) { self.url = url; self.title = title }
}

final class ScriptedAction: NSObject, ArktExtensionAction {
  let actionId: String
  let name: String
  let iconPNG: Data?
  let isEnabled: Bool
  let canUninstall: Bool
  let canReportAbuse: Bool
  /// Set by the facade's listing from its profile pins (#593).
  let isPinned: Bool
  let hasOptionsPage: Bool
  let siteAccess: ArktExtensionSiteAccess
  init(actionId: String, name: String, iconPNG: Data? = nil, isEnabled: Bool = true, canUninstall: Bool = true,
       canReportAbuse: Bool = true, isPinned: Bool = false, hasOptionsPage: Bool = false,
       siteAccess: ArktExtensionSiteAccess = .none) {
    self.actionId = actionId; self.name = name; self.iconPNG = iconPNG; self.isEnabled = isEnabled
    self.canUninstall = canUninstall; self.canReportAbuse = canReportAbuse
    self.isPinned = isPinned; self.hasOptionsPage = hasOptionsPage; self.siteAccess = siteAccess
  }

  /// This action as the listing shows it with `pinned`.
  func listed(pinned: Bool) -> ScriptedAction {
    ScriptedAction(actionId: actionId, name: name, iconPNG: iconPNG, isEnabled: isEnabled, canUninstall: canUninstall,
                   canReportAbuse: canReportAbuse, isPinned: pinned, hasOptionsPage: hasOptionsPage,
                   siteAccess: siteAccess)
  }
}

/// One installed extension the scripted facade lists (#964).
final class ScriptedInstalledExtension: NSObject, ArktInstalledExtension {
  let extensionID: String
  let name: String
  let version: String
  let shortDescription: String
  let iconPNG: Data?
  let isEnabled: Bool
  let mayChangeEnabled: Bool
  let siteAccess: ArktExtensionSiteAccessSummary
  let siteAccessSiteCount: Int
  let source: ArktExtensionSource
  let hasOptionsPage: Bool
  let canUninstall: Bool
  let canReportAbuse: Bool
  init(extensionID: String, name: String, version: String, shortDescription: String = "", iconPNG: Data? = nil,
       isEnabled: Bool = true, mayChangeEnabled: Bool = true, siteAccess: ArktExtensionSiteAccessSummary = .none,
       siteAccessSiteCount: Int = 0, source: ArktExtensionSource = .webStore, hasOptionsPage: Bool = false,
       canUninstall: Bool = true, canReportAbuse: Bool = true) {
    self.extensionID = extensionID; self.name = name; self.version = version
    self.shortDescription = shortDescription; self.iconPNG = iconPNG; self.isEnabled = isEnabled
    self.mayChangeEnabled = mayChangeEnabled; self.siteAccess = siteAccess
    self.siteAccessSiteCount = siteAccessSiteCount; self.source = source; self.hasOptionsPage = hasOptionsPage
    self.canUninstall = canUninstall; self.canReportAbuse = canReportAbuse
  }
}

/// One extension command the scripted facade lists (#598).
final class ScriptedExtensionCommand: NSObject, ArktExtensionCommand {
  let extensionID: String
  let commandName: String
  let extensionName: String
  let commandDescription: String
  let shortcut: String?
  let isGlobal: Bool
  init(extensionID: String, commandName: String, extensionName: String, commandDescription: String,
       shortcut: String?, isGlobal: Bool) {
    self.extensionID = extensionID; self.commandName = commandName; self.extensionName = extensionName
    self.commandDescription = commandDescription; self.shortcut = shortcut; self.isGlobal = isGlobal
  }
}

/// The scripted facade's answer to `setExtensionCommandShortcut` (#598).
final class ScriptedShortcutChange: NSObject, ArktExtensionShortcutChange {
  let result: ArktExtensionShortcutResult
  let conflictExtensionID: String?
  let conflictCommandName: String?
  init(result: ArktExtensionShortcutResult, conflictExtensionID: String? = nil, conflictCommandName: String? = nil) {
    self.result = result; self.conflictExtensionID = conflictExtensionID; self.conflictCommandName = conflictCommandName
  }
}

/// One context menu item the scripted facade returns (#593).
final class ScriptedMenuItem: NSObject, ArktMenuItem {
  let kind: ArktMenuItemKind
  let title: String
  let command: Int
  let isEnabled: Bool
  let isChecked: Bool
  let children: [any ArktMenuItem]
  init(title: String, command: ArktExtensionContextCommand, isEnabled: Bool = true, isChecked: Bool = false) {
    kind = .command; self.title = title; self.command = command.rawValue; self.isEnabled = isEnabled
    self.isChecked = isChecked; children = []
  }
  /// An extension's own item (#915), whose command is in the custom range.
  init(title: String, rawCommand: Int, isEnabled: Bool = true, isChecked: Bool = false) {
    kind = .command; self.title = title; command = rawCommand; self.isEnabled = isEnabled
    self.isChecked = isChecked; children = []
  }
  init(title: String, children: [ScriptedMenuItem]) {
    kind = .submenu; self.title = title; command = 0; isEnabled = true; isChecked = false; self.children = children
  }
  private init(separator: Void) {
    kind = .separator; title = ""; command = 0; isEnabled = false; isChecked = false; children = []
  }
  static func separator() -> ScriptedMenuItem { ScriptedMenuItem(separator: ()) }
}

final class ScriptedRequest: NSObject, ArktWindowRequest {
  let kind: ArktWindowRequestKind
  let opener: (any ArktBrowserHandle)?
  let bounds: NSRect
  let hasBounds: Bool
  let profileId = "Default"
  let initialURL: URL?
  let isPopup: Bool
  init(kind: ArktWindowRequestKind, opener: (any ArktBrowserHandle)? = nil, bounds: NSRect? = nil,
       initialURL: URL? = nil, isPopup: Bool = false) {
    self.kind = kind; self.opener = opener; self.bounds = bounds ?? .zero; self.hasBounds = bounds != nil
    self.initialURL = initialURL; self.isPopup = isPopup
  }
}

/// What a leave-site dialog, when answered, decides.
enum PendingDialog {
  /// A single tab close with the reason it reports when accepted.
  case tab(ArktCloseReason)
  /// The tab's window is closing.
  case window
}

final class ScriptedTab: NSObject, ArktTabHandle {
  unowned let facade: ScriptedFacade
  let containerView = NSView()
  private(set) var contentsView = NSView()
  var sessionId: Int32
  weak var owner: ScriptedBrowser?
  var browser: (any ArktBrowserHandle)? { owner }
  var url: URL?
  var title = ""
  var faviconPNG: Data?
  var isLoading = false
  /// Nearest first, as the header specifies.
  var back: [(url: URL, title: String)] = []
  var forward: [(url: URL, title: String)] = []
  var backEntries: [any ArktHistoryEntry] { back.map { ScriptedHistoryEntry(url: $0.url, title: $0.title) } }
  var forwardEntries: [any ArktHistoryEntry] { forward.map { ScriptedHistoryEntry(url: $0.url, title: $0.title) } }
  var canGoBack: Bool { !back.isEmpty }
  var canGoForward: Bool { !forward.isEmpty }
  let opener: (any ArktTabHandle)?
  let origin: ArktTabOrigin
  var isActive: Bool { owner?.active === self }
  var isClosing = false
  /// A `beforeunload` handler registered with sticky user activation.
  var wouldHoldClose = false
  /// Sound (#364). Set directly, they model a tab that was already playing or muted when it was inserted.
  var isAudible = false
  var isMuted = false
  /// Tab state (#577). Set directly, they model a tab that was already crashed, zoomed or fullscreen when it was
  /// inserted; the methods under "Tab state" record the events.
  var terminationStatus: ArktTerminationStatus = .none
  var zoomPercent = 100
  var zoomIsDefault: Bool { zoomPercent == 100 }
  var isTabFullscreen = false
  var dialog: PendingDialog?
  /// Inserted later (a deferred createTab); calls queue until then.
  var isPending = false
  var queued: [() -> Void] = []
  /// Showing the initial about:blank, which is replaced by the first navigation and never kept in the history.
  var isInitialBlank = false
  /// Find in page and link hover (ScriptedFind.swift).
  var findSession: FindSession?
  var findRequests = 0
  var pageSelection = ""
  var hoveredLink: URL?
  /// The title the current load will report.
  private var loadingTitle: String?
  private var committedHost: String?
  private var lastHistory = (false, false)

  init(facade: ScriptedFacade, owner: ScriptedBrowser, opener: (any ArktTabHandle)?, origin: ArktTabOrigin) {
    self.facade = facade; self.owner = owner; self.opener = opener; self.origin = origin
    sessionId = facade.nextId()
    super.init()
    containerView.addSubview(contentsView)
  }

  private var current: (url: URL, title: String)? { url.map { ($0, title) } }

  // MARK: JavaScript dialogs (#400)

  /// The pending alert, confirm or prompt.
  private(set) var jsDialog: ScriptedDialog?

  /// The page raises a dialog: the earlier one ends first, as Chromium's manager closes it.
  @discardableResult
  func raiseDialog(_ kind: ArktDialogKind, message: String, defaultText: String? = nil) -> ScriptedDialog {
    endJSDialog()
    let dialog = ScriptedDialog(kind: kind, tab: self, title: "\(url?.host() ?? "This page") says", message: message,
                                defaultPromptText: defaultText)
    dialog.onEnd = { [weak self, unowned dialog] in
      guard let self else { return }
      if jsDialog === dialog { jsDialog = nil }
      record(.dialogEnded) { $0.dialog = dialog }
    }
    jsDialog = dialog
    record(.dialogRequested) { $0.dialog = dialog }
    return dialog
  }

  /// The tab stopped being its window's active tab: Chromium's manager answers a confirm or prompt false or null
  /// (`kTabHidden`) and closes it; an alert already ran its callback and stays.
  func hidden() {
    guard let kind = jsDialog?.kind, kind != .alert else { return }
    endJSDialog()
  }

  /// The engine ends the pending dialog (a navigation, a later dialog, the tab closing).
  func endJSDialog() { jsDialog?.end() }

  // MARK: Leave-site dialogs (#585)

  /// The held close's leave-site dialog, when the facade reports them (`reportsLeaveSiteDialogs`).
  private(set) var leaveSiteDialog: ScriptedDialog?

  /// Chromium's app-modal queue raises the leave-site dialog of a held close: the tab comes forward first, and the
  /// answer reaches the held close after the dialog's end is recorded.
  @discardableResult
  func raiseLeaveSiteDialog() -> ScriptedDialog {
    owner?.activate(self)
    let dialog = ScriptedDialog(kind: .beforeUnload, tab: self, title: "Leave site?",
                                message: "Changes you made may not be saved.", defaultPromptText: nil)
    dialog.onEnd = { [weak self, unowned dialog] in
      guard let self else { return }
      if leaveSiteDialog === dialog { leaveSiteDialog = nil }
      record(.dialogEnded) { $0.dialog = dialog }
    }
    dialog.onAnswer = { [weak self] accept in _ = self?.answerHeldClose(accept: accept) }
    leaveSiteDialog = dialog
    record(.dialogRequested) { $0.dialog = dialog }
    return dialog
  }

  /// The tab's contents go: the queue ends its dialog without an answer.
  func endLeaveSiteDialog() { leaveSiteDialog?.end() }

  // MARK: Permission requests (#400)

  /// The pending request, and what asked for it (kept so a hidden tab can ask again, as Chromium's manager does).
  private(set) var permission: ScriptedPermission?
  private var permissionAsk: (origin: String, kinds: [ArktPermissionKind], items: [String], oneTime: Bool)?

  /// The page asks for a permission: the earlier request ends first. Shown only while the tab is its window's active
  /// tab (a hidden tab's ask stays pending until it is shown).
  @discardableResult
  func askPermission(_ kinds: [ArktPermissionKind], items: [String], oneTime: Bool) -> ScriptedPermission? {
    endPermission()
    permissionAsk = (url?.host() ?? "This page", kinds, items, oneTime)
    return showPermission()
  }

  private func showPermission() -> ScriptedPermission? {
    guard let ask = permissionAsk, isActive else { return nil }
    let request = ScriptedPermission(tab: self, origin: ask.origin, kinds: ask.kinds, items: ask.items,
                                     oneTime: ask.oneTime)
    request.onEnd = { [weak self, unowned request] in
      guard let self else { return }
      if permission === request { permission = nil }
      record(.permissionEnded) { $0.permission = request }
    }
    permission = request
    record(.permissionRequested) { $0.permission = request }
    return request
  }

  /// The tab stopped being its window's active tab: Chromium's manager deletes the prompt and keeps the ask pending.
  func permissionHidden() { endPermissionView() }

  /// The tab is its window's active tab again: the pending ask gets a new prompt.
  func permissionShown() {
    guard permission == nil, permissionAsk != nil else { return }
    _ = showPermission()
  }

  /// The site withdraws the ask, or a navigation or the tab closing drops it: the prompt ends and the ask is gone.
  func endPermission() {
    permissionAsk = nil
    permission?.end()
  }

  private func endPermissionView() { permission?.end() }

  // MARK: Infobars (#400)

  /// The tab's infobars in the engine's order; they stay while the tab is hidden.
  private(set) var infobars: [ScriptedInfobar] = []

  private func makeInfobar(_ message: String, _ configure: (ScriptedInfobar) -> Void) -> ScriptedInfobar {
    let infobar = ScriptedInfobar(tab: self, message: message)
    configure(infobar)
    infobar.onRemoved = { [weak self] removed in
      guard let self else { return }
      infobars.removeAll { $0 === removed }
      reportInfobars()
    }
    return infobar
  }

  /// The engine adds an infobar and reports the tab's whole list.
  @discardableResult
  func addInfobar(_ message: String, configure: (ScriptedInfobar) -> Void = { _ in }) -> ScriptedInfobar {
    let infobar = makeInfobar(message, configure)
    infobars.append(infobar)
    reportInfobars()
    return infobar
  }

  /// The tab moved to another window: its infobars come back as one list of new infobars; the old objects are gone and
  /// refuse every action.
  func moveInfobarsToNewPresenter() {
    let old = infobars
    for previous in old { previous.onRemoved = nil; previous.remove() }
    infobars = old.map { previous in makeInfobar(previous.message) { _ in } }
    reportInfobars()
  }

  private func reportInfobars() {
    let list = infobars
    record(.infobarsChanged) { $0.infobars = list }
  }

  func record(_ kind: ArktEngineEventKind, _ fill: (ScriptedEvent) -> Void = { _ in }) {
    let event = ScriptedEvent(kind, tab: self, browser: owner)
    fill(event)
    facade.record(event)
  }

  /// Runs now, or after the deferred insert.
  private func whenInserted(_ call: @escaping () -> Void) {
    if isPending { queued.append(call) } else { call() }
  }

  // MARK: Tab state (#577)

  /// `PrimaryMainFrameRenderProcessGone` as the facade reports it: HTML fullscreen left (Chromium exits it before the
  /// observers hear of the crash) and a load in progress ended, then one `TabCrashed`. A no-op for a crashed tab.
  func crash(status: ArktTerminationStatus = .crashed) {
    guard owner != nil, terminationStatus == .none, status != .none else { return }
    setTabFullscreen(false)
    if isLoading {
      isLoading = false
      record(.loadingChanged) { $0.isLoading = false }
    }
    terminationStatus = status
    record(.tabCrashed) { $0.terminationStatus = status }
  }

  /// A new live page process for a crashed tab (the reload's or navigation's frame host), reported once.
  private func recoverIfCrashed() {
    guard terminationStatus != .none else { return }
    terminationStatus = .none
    record(.tabRecovered)
  }

  /// `zoom::PageZoom::Zoom` on Chromium's preset steps: one user-initiated `ZoomChanged` per change, nothing at
  /// either end, for a reset at the default, or for a crashed page.
  func zoom(_ command: ArktZoomCommand) {
    whenInserted { [self] in
      guard owner != nil, terminationStatus == .none else { return }
      let steps = TabZoom.steps
      let next: Int? = switch command {
      case .zoomIn: steps.first { $0 > zoomPercent }
      case .zoomOut: steps.last { $0 < zoomPercent }
      case .reset: 100
      @unknown default: nil
      }
      guard let next, next != zoomPercent else { return }
      setZoom(next, userInitiated: true)
    }
  }

  /// The zoom changes as Chromium reports it: by this tab's own zoom controller (`userInitiated`), or from the host
  /// zoom map (a site's saved zoom, another tab of the host zoomed).
  func setZoom(_ percent: Int, userInitiated: Bool) {
    zoomPercent = percent
    let isDefault = zoomIsDefault
    record(.zoomChanged) {
      $0.zoomPercent = percent; $0.zoomIsDefault = isDefault; $0.zoomIsUserInitiated = userInitiated
    }
  }

  /// `DidToggleFullscreenModeForTab`: one `TabFullscreenChanged` per change.
  func setTabFullscreen(_ fullscreen: Bool) {
    guard isTabFullscreen != fullscreen else { return }
    isTabFullscreen = fullscreen
    record(.tabFullscreenChanged) { $0.isTabFullscreen = fullscreen }
  }

  // MARK: Loads

  func startLoad(_ target: URL, title: String?) {
    isInitialBlank = false
    endFindAndHover()
    setTabFullscreen(false)       // a navigation leaves HTML fullscreen
    recoverIfCrashed()            // the frame host is live again (RenderFrameCreated) before the URL and load start
    url = target
    loadingTitle = title
    record(.urlChanged) { $0.url = target }
    if !isLoading {
      isLoading = true
      record(.loadingChanged) { $0.isLoading = true }
    }
    reportHistory()
  }

  /// The end of the current load: the document's title, a favicon clear on a host change, the load end, then the
  /// new favicon. With `facade.titleAfterLoadEnd` the title and the clear are recorded after the load end, in the
  /// same batch (contract rules 2 and 6 rely on ChromiumEngine's reordering). There is no separate commit here, so
  /// what Chromium does at the commit happens first.
  func finishLoad() {
    guard isLoading, let url else { return }
    facade.siteSettings.primaryPageChanged(self)  // the page info session of the old page ends (#583)
    let newTitle = loadingTitle ?? ScriptedFacade.title(of: url)
    let host = url.host ?? url.absoluteString
    let hostChanged = committedHost != nil && committedHost != host
    committedHost = host
    let clear = { [self] in
      if hostChanged, faviconPNG != nil {
        faviconPNG = nil
        record(.faviconChanged)
      }
    }
    let retitle = { [self] in
      if title != newTitle {
        title = newTitle
        record(.titleChanged) { $0.title = newTitle }
      }
    }
    if !facade.titleAfterLoadEnd { retitle(); clear() }
    isLoading = false
    record(.loadingChanged) { $0.isLoading = false }
    if facade.titleAfterLoadEnd { retitle(); clear() }
    if faviconPNG == nil {
      let png = Data("png:\(host)".utf8)
      faviconPNG = png
      record(.faviconChanged) { $0.faviconPNG = png }
    }
  }

  func setDocumentTitle(_ newTitle: String) {
    guard title != newTitle else { return }
    title = newTitle
    record(.titleChanged) { $0.title = newTitle }
  }

  func reportHistory() {
    let now = (canGoBack, canGoForward)
    guard now != lastHistory else { return }
    lastHistory = now
    record(.historyChanged) { $0.canGoBack = now.0; $0.canGoForward = now.1 }
  }

  // MARK: ArktTabHandle

  func navigate(to target: URL) { load(target, fromAddressBar: false) }

  /// #784: FROM_ADDRESS_BAR, except for a browser debug URL without the test API (`ScriptedAddressBar.swift`).
  func navigate(fromAddressBarTo target: URL) {
    load(target, fromAddressBar: !ScriptedHistory.isBrowserDebugURL(target) || facade.testAPIEnabled)
  }

  private func load(_ target: URL, fromAddressBar: Bool) {
    whenInserted { [self] in
      guard owner != nil else { return }
      if ScriptedHistory.isBrowserDebugURL(target) {   // never a navigation; run only from the address bar
        if fromAddressBar { facade.history.ran(target) }
        return
      }
      endJSDialog()                 // Chromium closes it when the navigation starts
      endPermission()               // and drops the ask
      let sameURL = current?.url == target && !isInitialBlank
      facade.history.record(ScriptedVisit(url: target, fromAddressBar: fromAddressBar,
                                          ranAsReload: sameURL && !fromAddressBar))
      if let current, current.url != target, !isInitialBlank {
        back.insert(current, at: 0)
        forward = []
      }
      startLoad(target, title: nil)
    }
  }

  func reload() {
    whenInserted { [self] in
      guard owner != nil, url != nil, !isLoading else { return }
      recoverIfCrashed()
      isLoading = true
      record(.loadingChanged) { $0.isLoading = true }
    }
  }

  func goBack() { goToHistory(offset: -1) }
  func goForward() { goToHistory(offset: 1) }

  func goToHistory(offset: Int) {
    whenInserted { [self] in
      guard owner != nil, let here = current, offset != 0 else { return }
      let target: (url: URL, title: String)
      if offset < 0, -offset <= back.count {
        let steps = -offset
        target = back[steps - 1]
        forward = Array(back[..<(steps - 1)].reversed()) + [here] + forward
        back.removeFirst(steps)
      } else if offset > 0, offset <= forward.count {
        target = forward[offset - 1]
        back = Array(forward[..<(offset - 1)].reversed()) + [here] + back
        forward.removeFirst(offset)
      } else {
        return
      }
      startLoad(target.url, title: target.title)
    }
  }

  func activate() {
    whenInserted { [self] in
      owner?.activate(self)
      unpark()
    }
  }

  func close(mode: ArktCloseMode) -> ArktCloseResult {
    // As the real facade (`ScopedSkipUnloadHandlers`), a close that skips unload handlers runs whatever close is
    // under way, a pending leave-site dialog included; ChromiumEngine lets only `.skipUnloadHandlers` through while its own close is held (`TabLifecycle`).
    guard let owner, !isClosing || mode == .skipUnloadHandlers else {
      return isClosing ? .held : .closed
    }
    if isPending || facade.isNested {
      isClosing = true
      let deferred = { [self] in
        isClosing = false
        _ = close(mode: mode)
      }
      if isPending { queued.append(deferred) } else { facade.defer(deferred) }
      return .held
    }
    if wouldHoldClose && mode == .honourUnloadHandlers {
      isClosing = true
      dialog = .tab(.client)
      if facade.reportsLeaveSiteDialogs { raiseLeaveSiteDialog() }
      return .held
    }
    owner.remove(self, reason: .client)
    return .closed
  }

  /// `WebContents::SetAudioMuted`: `MutedChanged` only when the state changes.
  func setMuted(_ muted: Bool) {
    whenInserted { [self] in
      guard owner != nil, isMuted != muted else { return }
      isMuted = muted
      record(.mutedChanged) { $0.isMuted = muted }
    }
  }

  // MARK: Frame copy (#370, #352)

  /// The page's size in points and its backing scale, for `copyFrame`.
  var frameSize = NSSize(width: 1280, height: 800)
  var frameScale: CGFloat = 2
  /// False models a tab whose surface Chromium cannot copy: hidden and evicted, discarded, or never drawn.
  var frameAvailable = true
  /// The `maxPixelSize` of every `copyFrame`, in order.
  private(set) var copyRequests: [NSSize] = []

  /// `RenderWidgetHostView::CopyFromSurface` as the facade runs it: nil without a drawn frame, else a PNG scaled down
  /// to fit `maxPixelSize` (zero: full size), answered later on the main thread.
  func copyFrame(maxPixelSize: NSSize, completion: @escaping (Data?, NSSize, CGFloat) -> Void) {
    copyRequests.append(maxPixelSize)
    let frame = owner != nil && committedHost != nil && frameAvailable ? renderFrame(fitting: maxPixelSize) : nil
    Task { @MainActor in completion(frame?.png, frame?.size ?? .zero, frame?.scale ?? 0) }
  }

  private func renderFrame(fitting cap: NSSize) -> (png: Data, size: NSSize, scale: CGFloat)? {
    var width = (frameSize.width * frameScale).rounded()
    var height = (frameSize.height * frameScale).rounded()
    if cap.width > 0, cap.height > 0 {
      let factor = min(1, cap.width / width, cap.height / height)
      width = max(1, (width * factor).rounded(.down))
      height = max(1, (height * factor).rounded(.down))
    }
    guard let context = CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
    context.setFillColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let data = NSMutableData()
    guard let image = context.makeImage(),
          let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return (data as Data, NSSize(width: width, height: height), width / frameSize.width)
  }

  /// The page starts or stops playing sound (`OnAudioStateChanged`).
  func setAudible(_ audible: Bool) {
    guard isAudible != audible else { return }
    recordAudible(audible)
  }

  /// Records `AudibleChanged` whatever the last report was.
  func recordAudible(_ audible: Bool) {
    isAudible = audible
    record(.audibleChanged) { $0.isAudible = audible }
  }

  /// How often the client asked for focus.
  private(set) var focusCount = 0
  func focus() { focusCount += 1 }
  /// The `reverse` of each tab traversal the client asked for (#930), in order.
  private(set) var traversals: [Bool] = []
  func focusThroughTabTraversal(reverse: Bool) { traversals.append(reverse) }

  /// Little Arkt's Open in (#314): `TabMoved`, then the tab becomes the target's active tab; an emptied window
  /// closes, as Chromium closes a Browser whose last tab left.
  func move(to browser: any ArktBrowserHandle) {
    whenInserted { [self] in
      guard let source = owner, let target = browser as? ScriptedBrowser, target !== source, !target.isClosed else {
        return
      }
      findSession = nil
      pageSelection = ""
      source.move(self, to: target)
      target.activate(self)
      if source.tabList.isEmpty { source.finishClose(reason: .windowClosing, window: .lastTabClosed) }
    }
  }

  /// A parked copy (#380): the page's URL, title and history, not active, and no load until it is shown (activated,
  /// navigated or moved), as the real facade holds the clone outside the tab strip.
  func duplicate() -> (any ArktTabHandle)? {
    guard let owner else { return nil }
    return owner.insertParkedCopy(of: self)
  }

  /// The load a parked copy still owes; it starts when the copy is shown.
  var parkedLoad: (url: URL, title: String?)?

  private func unpark() {
    guard let pending = parkedLoad else { return }
    parkedLoad = nil
    startLoad(pending.url, title: pending.title)
  }

  // MARK: Engine side

  /// `kReplaced` (crash recovery, prerender): new contents in the same container, a new session id. Live new
  /// contents end an earlier crash, as the facade's `ReportAll` reports it (`TabRecovered` after `TabReplaced`).
  func replaceContents(live: Bool = true) {
    contentsView.removeFromSuperview()
    contentsView = NSView()
    containerView.addSubview(contentsView)
    sessionId = facade.nextId()
    record(.tabReplaced)
    if live { recoverIfCrashed() }
  }

  /// The dialog's answer (`answerDialogInTab:accept:`): a reported leave-site dialog ends first.
  func answer(accept: Bool) -> Bool {
    if let leaveSiteDialog { return leaveSiteDialog.respond(accepted: accept, userInput: nil) }
    return answerHeldClose(accept: accept)
  }

  private func answerHeldClose(accept: Bool) -> Bool {
    guard let pending = dialog, let owner else { return false }
    dialog = nil
    switch pending {
    case .tab(let reason):
      if accept {
        owner.remove(self, reason: reason)
      } else {
        isClosing = false
        record(.closeCancelled)
      }
    case .window:
      owner.windowDialogAnswered(by: self, accept: accept)
    }
    return true
  }
}

final class ScriptedBrowser: NSObject, ArktBrowserHandle {
  unowned let facade: ScriptedFacade
  let windowId: Int32
  let host: any ArktWindowHost
  private(set) var tabList: [ScriptedTab] = []
  private(set) weak var active: ScriptedTab?
  var tabs: [any ArktTabHandle] { tabList }
  var activeTab: (any ArktTabHandle)? { active }
  private(set) var isClosingWindow = false
  private(set) var isClosed = false
  /// Commands the host forwarded (`executeCommand`).
  var executed: [(command: Int, disposition: Int)] = []

  init(facade: ScriptedFacade, host: any ArktWindowHost) {
    self.facade = facade; self.host = host
    windowId = facade.nextId()
  }

  func createTab(url: URL?, active: Bool) -> any ArktTabHandle {
    if facade.isNested {
      let tab = ScriptedTab(facade: facade, owner: self, opener: nil, origin: .client)
      tab.isPending = true
      tab.sessionId = -1
      facade.defer { [self] in
        guard !isClosed else {
          tab.isPending = false
          tab.owner = nil
          let closed = ScriptedEvent(.tabClosed, tab: tab, browser: nil)
          closed.closeReason = .windowClosing
          facade.record(closed)
          return
        }
        tab.sessionId = facade.nextId()
        insert(tab, active: active, url: url)
        tab.isPending = false
        let calls = tab.queued
        tab.queued = []
        calls.forEach { $0() }
      }
      return tab
    }
    let tab = ScriptedTab(facade: facade, owner: self, opener: nil, origin: .client)
    insert(tab, active: active, url: url)
    return tab
  }

  @discardableResult
  /// A duplicate parked for this window: reported with `TabCreated`, never active, loading only when shown.
  func insertParkedCopy(of source: ScriptedTab) -> ScriptedTab {
    let tab = ScriptedTab(facade: facade, owner: self, opener: source, origin: .client)
    tab.url = source.url
    tab.title = source.title
    tab.isInitialBlank = source.isInitialBlank
    tab.back = source.back
    tab.forward = source.forward
    if let url = source.url, !source.isInitialBlank { tab.parkedLoad = (url, source.title) }
    insert(tab, active: false, url: nil)
    tab.reportHistory()
    return tab
  }

  func insertTab(opener: (any ArktTabHandle)?, origin: ArktTabOrigin, active: Bool) -> ScriptedTab {
    let tab = ScriptedTab(facade: facade, owner: self, opener: opener, origin: origin)
    insert(tab, active: active, url: nil)
    return tab
  }

  /// `chrome::NewEmptyWindow`'s tab: Chromium's New Tab page, created already showing its URL (#299).
  /// `urlAtInsert` false: the tab is inserted before its navigation starts (TabCreated without the URL).
  @discardableResult
  func insertNewTabPage(urlAtInsert: Bool = true) -> ScriptedTab {
    let tab = ScriptedTab(facade: facade, owner: self, opener: nil, origin: .engine)
    if urlAtInsert {
      tab.url = ScriptedFacade.newTabPage
      tab.title = "New Tab"
    }
    insert(tab, active: true, url: urlAtInsert ? nil : ScriptedFacade.newTabPage)
    return tab
  }

  /// A tab without a URL shows the initial about:blank, with no load events.
  private func insert(_ tab: ScriptedTab, active: Bool, url: URL?) {
    if tab.url == nil {
      tab.url = URL(string: "about:blank")
      tab.isInitialBlank = true
    }
    tabList.append(tab)
    facade.siteSettings.bound(tab)  // the facade seeds the tab's connection when it binds it (#583)
    let created = ScriptedEvent(.tabCreated, tab: tab, browser: self)
    created.url = tab.url; created.title = tab.title; created.opener = tab.opener; created.origin = tab.origin
    facade.record(created)
    if active || self.active == nil { activate(tab) }
    created.isActive = tab.isActive
    if let url { tab.startLoad(url, title: nil) }
  }

  func activate(_ tab: ScriptedTab) {
    guard active !== tab, tabList.contains(where: { $0 === tab }) else { return }
    let previous = active
    active = tab
    facade.record(ScriptedEvent(.activeTabChanged, tab: tab, browser: self))
    previous?.hidden()
    previous?.permissionHidden()
    tab.permissionShown()
  }

  /// Removes a tab; closing the active tab activates its right neighbour, else the left one.
  func remove(_ tab: ScriptedTab, reason: ArktCloseReason, reactivate: Bool = true) {
    guard let index = tabList.firstIndex(where: { $0 === tab }) else { return }
    tabList.remove(at: index)
    tab.owner = nil
    tab.isClosing = false
    tab.dialog = nil
    let closed = ScriptedEvent(.tabClosed, tab: tab, browser: self)
    closed.closeReason = reason
    facade.record(closed)
    tab.endJSDialog()           // the manager goes with the contents, after the tab strip reported the removal
    tab.endLeaveSiteDialog()
    tab.endPermission()
    if active === tab {
      active = nil
      if reactivate, !tabList.isEmpty { activate(tabList[min(index, tabList.count - 1)]) }
    }
  }

  /// Moves a tab out to another window (`chrome.tabs.move`): same handle, same container.
  func move(_ tab: ScriptedTab, to target: ScriptedBrowser) {
    guard let index = tabList.firstIndex(where: { $0 === tab }) else { return }
    tabList.remove(at: index)
    if active === tab { active = nil }
    target.tabList.append(tab)
    tab.owner = target
    facade.record(ScriptedEvent(.tabMoved, tab: tab, browser: target))
    if target.active == nil { target.activate(tab) }
  }

  /// What the window close under way reports: its tabs' reason and its own.
  private var closing: (tabs: ArktCloseReason, window: ArktWindowCloseReason) = (.windowClosing, .user)

  /// The host's close request (the user): tabs `windowClosing`, the window `user`.
  func close() { close(tabs: .windowClosing, window: .user) }

  /// `chrome.windows.remove`: tabs and window report `extension` (Decision 12, #401).
  func closeByExtension() { close(tabs: .extension, window: .extension) }

  /// Unload processing first: a tab with a `beforeunload` handler holds the whole window close.
  private func close(tabs tabReason: ArktCloseReason, window windowReason: ArktWindowCloseReason) {
    guard !isClosed, !isClosingWindow else { return }
    closing = (tabReason, windowReason)
    let holding = tabList.filter(\.wouldHoldClose)
    guard holding.isEmpty else {
      isClosingWindow = true
      for tab in holding {
        tab.isClosing = true
        tab.dialog = .window
      }
      promptNextHeldTab()
      return
    }
    finishClose(reason: tabReason, window: windowReason)
  }

  func windowDialogAnswered(by tab: ScriptedTab, accept: Bool) {
    guard isClosingWindow else { return }
    if accept {
      tab.isClosing = false
      guard !tabList.contains(where: { $0.dialog != nil }) else {
        promptNextHeldTab()
        return
      }
      isClosingWindow = false
      finishClose(reason: closing.tabs, window: closing.window)
    } else {
      isClosingWindow = false
      for held in tabList where held.isClosing {
        held.isClosing = false
        held.dialog = nil
        facade.record(ScriptedEvent(.closeCancelled, tab: held, browser: self))
      }
    }
  }

  /// With reported leave-site dialogs, one held tab at a time: the active one first, the next after Leave.
  private func promptNextHeldTab() {
    guard facade.reportsLeaveSiteDialogs else { return }
    let held = tabList.filter { if case .window? = $0.dialog { true } else { false } }
    guard !held.contains(where: { $0.leaveSiteDialog != nil }),
          let next = held.first(where: { $0 === active }) ?? held.first else { return }
    next.raiseLeaveSiteDialog()
  }

  func finishClose(reason: ArktCloseReason, window windowReason: ArktWindowCloseReason) {
    for tab in tabList { remove(tab, reason: reason, reactivate: false) }
    isClosed = true
    facade.closed(self, reason: windowReason)
  }
}

/// The facade. One instance per test; several `ChromiumEngine`s may share it.
final class ScriptedFacade: NSObject, ArktEngine {
  private var lastId: Int32 = 100
  private var pending: [any ArktEngineEvent] = []
  private var deferred: [() -> Void] = []
  private var sinks: [(token: NSObject, sink: ([any ArktEngineEvent]) -> Void)] = []
  private var flushScheduled = false
  private(set) var browserList: [ScriptedBrowser] = []
  private(set) var batches: [[any ArktEngineEvent]] = []
  private(set) var ready = false
  private(set) var failed = false
  private(set) var ranActions: [(id: String, window: Int32, anchor: NSView)] = []
  private var actions: [ObjectIdentifier: [ScriptedAction]] = [:]

  /// While set, mutators defer their work to the next batch (a nested run loop is up).
  var isNested = false
  /// Records a load's title and favicon clear after its load end (Risk 2).
  var titleAfterLoadEnd = false
  /// While set, batches wait for `flush()`.
  var holdsBatches = false
  /// A held close reports its leave-site dialog (#585), as the real facade does for a window whose host presents
  /// dialogs. Off: the close is held with `isClosing` alone and `answerDialog` ends it.
  var reportsLeaveSiteDialogs = false
  var testAPIEnabled = true
  /// The visits navigations record and the browser debug URLs that ran (#784, `ScriptedAddressBar.swift`).
  let history = ScriptedHistory()
  /// Answers engine window requests (`-hostForEngineWindowRequest:` on the embedder).
  var hostProvider: ((any ArktWindowRequest) -> any ArktWindowHost)?

  /// Downloads (`ScriptedDownloads.swift`): the list, the prefs, and what Open and Show in Finder were asked of.
  var scriptedDownloads: [ScriptedDownloadItem] = []
  var openedDownloads: [String] = []
  var revealedDownloads: [String] = []
  var downloadPromptsForLocation = false
  var downloadDestinationHandler: ((String, URL, @escaping (URL?) -> Void) -> Void)?
  /// Page info and per-site permissions (#583, `ScriptedPageInfo.swift`): the profile's content settings.
  let siteSettings = ScriptedSiteSettings()
  /// The crashed-session prompt (#577): set to model a profile whose last run crashed.
  var lastSessionCrashed = false
  private(set) var sessionDismissals = 0
  func dismissLastSession() {
    sessionDismissals += 1
    lastSessionCrashed = false
  }
  /// The default folder is a fresh temporary one, so a test never writes to the real Downloads folder.
  let defaultDownloadDirectory = FileManager.default.temporaryDirectory
    .appending(path: "arkt-scripted-downloads-\(UUID().uuidString)")
  lazy var downloadDirectory: URL = defaultDownloadDirectory

  deinit { try? FileManager.default.removeItem(at: defaultDownloadDirectory) }

  var browsers: [any ArktBrowserHandle] { browserList.filter { !$0.isClosed } }
  /// No event waits for delivery.
  var isIdle: Bool { pending.isEmpty && deferred.isEmpty && !flushScheduled }

  func nextId() -> Int32 { lastId += 1; return lastId }

  func record(_ event: any ArktEngineEvent) {
    pending.append(event)
    scheduleFlush()
  }

  func `defer`(_ work: @escaping () -> Void) {
    deferred.append(work)
    scheduleFlush()
  }

  private func scheduleFlush() {
    guard !flushScheduled, !holdsBatches else { return }
    flushScheduled = true
    Task { @MainActor in self.flush() }
  }

  /// Runs deferred work, then delivers one batch to every sink, in order.
  func flush() {
    flushScheduled = false
    let work = deferred
    deferred = []
    work.forEach { $0() }
    guard !pending.isEmpty else { return }
    let batch = pending
    pending = []
    batches.append(batch)
    for entry in sinks { entry.sink(batch) }
  }

  func closed(_ browser: ScriptedBrowser, reason: ArktWindowCloseReason) {
    browser.host.closeRequested = nil
    browser.host.validateCommand = nil
    browser.host.executeCommand = nil
    let event = ScriptedEvent(.windowClosed, tab: nil, browser: browser)
    event.windowCloseReason = reason
    record(event)
  }

  // MARK: ArktEngine

  func embedderReady() { ready = true }
  func embedderFailed() { failed = true }

  func createBrowser(host: any ArktWindowHost) -> any ArktBrowserHandle {
    makeBrowser(host: host)
  }

  @discardableResult
  private func makeBrowser(host: any ArktWindowHost) -> ScriptedBrowser {
    let browser = ScriptedBrowser(facade: self, host: host)
    browserList.append(browser)
    host.closeRequested = { [unowned browser] in browser.close() }
    host.validateCommand = { $0 > 0 }
    host.executeCommand = { [unowned browser] command, disposition in
      browser.executed.append((command, disposition))
    }
    record(ScriptedEvent(.windowOpened, tab: nil, browser: browser))
    return browser
  }

  /// The listing as the real facade orders it (#593): pinned actions first in `pinnedIDs` order, then the rest in
  /// their own order, each with `isPinned` from the profile.
  func extensionActions(in browser: any ArktBrowserHandle) -> [any ArktExtensionAction] {
    let list = actions[ObjectIdentifier(browser)] ?? []
    let pinned = pinnedIDs.compactMap { id in list.first { $0.actionId == id }?.listed(pinned: true) }
    return pinned + list.filter { !pinnedIDs.contains($0.actionId) }.map { $0.listed(pinned: false) }
  }

  // MARK: Pins and the context menu (#593)

  /// The profile's pins, in order; tests may set them directly (a profile's stored pins).
  var pinnedIDs: [String] = []
  var pinnedExtensionIDs: [String] { pinnedIDs }
  private(set) var pinCalls: [(extensionID: String, pinned: Bool)] = []
  private(set) var moveCalls: [(extensionID: String, index: Int)] = []
  /// The menu `extensionContextMenu` returns per action id.
  var contextMenus: [String: [ScriptedMenuItem]] = [:]
  private(set) var contextMenuCalls: [(actionId: String, window: Int32)] = []
  private(set) var performedContextCommands: [(command: Int, actionId: String, window: Int32)] = []

  /// As the real facade: nothing for an unknown id or one already in that state; otherwise the pin list changes and
  /// every window that lists the action gets `ExtensionActionsChanged`, inside the call
  /// (`OnToolbarPinnedActionsChanged` fires inside `SetActionVisibility`).
  func setExtensionPinned(_ extensionID: String, pinned: Bool) {
    pinCalls.append((extensionID, pinned))
    guard isListed(extensionID), pinnedIDs.contains(extensionID) != pinned else { return }
    if pinned { pinnedIDs.append(extensionID) } else { pinnedIDs.removeAll { $0 == extensionID } }
    announcePins(of: extensionID)
  }

  func movePinnedExtension(_ extensionID: String, to index: Int) {
    moveCalls.append((extensionID, index))
    guard let from = pinnedIDs.firstIndex(of: extensionID) else { return }
    let to = min(max(index, 0), pinnedIDs.count - 1)
    guard to != from else { return }
    pinnedIDs.remove(at: from)
    pinnedIDs.insert(extensionID, at: to)
    announcePins(of: extensionID)
  }

  func extensionContextMenu(forAction actionId: String, in browser: any ArktBrowserHandle) -> [any ArktMenuItem] {
    contextMenuCalls.append((actionId, browser.windowId))
    return contextMenus[actionId] ?? []
  }

  func performExtensionContextCommand(_ command: Int, forAction actionId: String, in browser: any ArktBrowserHandle) {
    performedContextCommands.append((command, actionId, browser.windowId))
  }

  private func isListed(_ extensionID: String) -> Bool {
    browserList.contains { actions[ObjectIdentifier($0)]?.contains { $0.actionId == extensionID } == true }
  }

  private func announcePins(of extensionID: String) {
    for browser in browserList where actions[ObjectIdentifier(browser)]?.contains(where: {
      $0.actionId == extensionID
    }) == true {
      record(ScriptedEvent(.extensionActionsChanged, tab: nil, browser: browser))
    }
  }

  func runExtensionAction(_ actionId: String, in browser: any ArktBrowserHandle, anchor: NSView) {
    ranActions.append((actionId, browser.windowId, anchor))
  }

  func addEventSink(_ sink: @escaping ([any ArktEngineEvent]) -> Void) -> any NSObjectProtocol {
    let token = NSObject()
    sinks.append((token, sink))
    return token
  }

  func removeEventSink(_ token: any NSObjectProtocol) {
    sinks.removeAll { $0.token === token }
  }

  var sinkCount: Int { sinks.count }

  /// The scripts the harness drivers send, as the W3-9 runner will through the real test API.
  func evaluateScript(_ script: String, in tab: any ArktTabHandle, userGesture: Bool,
                      completion: @escaping (Any?, (any Error)?) -> Void) {
    let answer: (Any?, (any Error)?)
    if !testAPIEnabled {
      answer = (nil, NSError(domain: "ScriptedFacade", code: 1,
                             userInfo: [NSLocalizedDescriptionKey: "the test API is disabled"]))
    } else if let tab = tab as? ScriptedTab, tab.owner != nil {
      answer = (run(script, in: tab, userGesture: userGesture), nil)
    } else {
      answer = (nil, NSError(domain: "ScriptedFacade", code: 2,
                             userInfo: [NSLocalizedDescriptionKey: "The page went away before the script answered"]))
    }
    // The real facade answers from a posted task.
    Task { @MainActor in completion(answer.0, answer.1) }
  }

  private func run(_ script: String, in tab: ScriptedTab, userGesture: Bool) -> Any? {
    if let title = script.firstMatch(of: #/^document\.title = "(.*)"$/#)?.output.1 {
      tab.setDocumentTitle(String(title))
      return String(title)
    }
    if script.hasPrefix("window.onbeforeunload") {
      // Chromium shows the leave-site dialog only with sticky user activation.
      tab.wouldHoldClose = userGesture
      return true
    }
    if let target = script.firstMatch(of: #/^window\.open\("(.*)"\)$/#)?.output.1, let url = URL(string: String(target)) {
      guard userGesture, let owner = tab.owner else { return false }
      let opened = owner.insertTab(opener: tab, origin: .engine, active: true)
      opened.startLoad(url, title: nil)
      return true
    }
    if script == EngineContract.toneScript {
      // The autoplay policy lets a page start sound only with a user gesture.
      guard userGesture else { return "suspended" }
      tab.setAudible(true)
      return "running"
    }
    if script == "window.getSelection().toString()" { return tab.pageSelection }
    if script == "window.close()" {
      engineCloseTab(tab, reason: .page)
      return NSNull()
    }
    if script == "({sum: 1 + 2, list: [1, \"two\", null], ok: true})" {
      return ["sum": NSNumber(value: 3), "list": [NSNumber(value: 1), "two", NSNull()], "ok": NSNumber(value: true)]
    }
    return nil
  }

  // MARK: Import (#512)

  /// What one import call carried, read through the lending blocks as the engine reads it.
  struct ScriptedImportedCookie: Equatable {
    var hostKey: String, name: String, path: String, value: String
    var expires: Date, creation: Date?, lastAccess: Date?
    var isSecure: Bool, isHTTPOnly: Bool, sameSite: Int, priority: Int, sourceScheme: Int, sourcePort: Int
    var partitionKey: String
  }
  struct ScriptedImportedLogin: Equatable {
    var originURL: String, actionURL: String?, signonRealm: String, username: String, password: String
    var dateCreated: Date?, dateLastUsed: Date?
  }
  struct ScriptedImportedHistoryEntry: Equatable {
    var url: String, title: String, visitTimes: [Date], visitTransitions: [Int]
  }
  struct ScriptedImportedBookmark: Equatable {
    var url: String, title: String, guid: String?, dateAdded: Date?, folderPath: [String]
  }
  private final class ScriptedImportResult: NSObject, ArktImportResult {
    let written: Int, skipped: Int, failed: Int
    let failureReason: String?
    let lastVisitTime: Date?
    init(written: Int, skipped: Int, failed: Int, failureReason: String?, lastVisitTime: Date? = nil) {
      self.written = written; self.skipped = skipped; self.failed = failed; self.failureReason = failureReason
      self.lastVisitTime = lastVisitTime
    }
  }

  private(set) var importedCookieBatches: [[ScriptedImportedCookie]] = []
  private(set) var importedLoginBatches: [[ScriptedImportedLogin]] = []
  private(set) var importedHistoryBatches: [[ScriptedImportedHistoryEntry]] = []
  /// The watermark each history call carried.
  private(set) var importedHistoryWatermarks: [Date?] = []
  private(set) var importedBookmarkBatches: [[ScriptedImportedBookmark]] = []
  /// The newest visit time the scripted history answer reports.
  var importLastVisitTime: Date?
  /// The answer to an import: every record written, unless a test sets this.
  var importAnswer: (written: Int?, skipped: Int, failed: Int, failureReason: String?) = (nil, 0, 0, nil)

  /// When true, a history answer is delivered twice, as a facade that answers a dropped barrier and then the barrier
  /// itself would.
  var importHistoryAnswersTwice = false

  private func importResult(count: Int) -> any ArktImportResult {
    let written = importAnswer.written ?? count - importAnswer.skipped - importAnswer.failed
    return ScriptedImportResult(written: written, skipped: importAnswer.skipped, failed: importAnswer.failed,
                                failureReason: importAnswer.failureReason, lastVisitTime: importLastVisitTime)
  }

  func importCookies(_ cookies: [any ArktImportCookie], completion: @escaping (any ArktImportResult) -> Void) {
    importedCookieBatches.append(cookies.map { cookie in
      var value = ""
      cookie.withValueBytes { bytes, count in
        value = String(decoding: UnsafeRawBufferPointer(start: bytes, count: Int(count)), as: UTF8.self)
      }
      return ScriptedImportedCookie(
        hostKey: cookie.hostKey, name: cookie.name, path: cookie.path, value: value, expires: cookie.expires,
        creation: cookie.creation, lastAccess: cookie.lastAccess, isSecure: cookie.isSecure,
        isHTTPOnly: cookie.isHTTPOnly, sameSite: cookie.sameSite, priority: cookie.priority,
        sourceScheme: cookie.sourceScheme, sourcePort: cookie.sourcePort, partitionKey: cookie.partitionKey)
    })
    let result = importResult(count: cookies.count)
    // The real facade answers from a posted task.
    Task { @MainActor in completion(result) }
  }

  func importPasswords(_ logins: [any ArktImportLogin], completion: @escaping (any ArktImportResult) -> Void) {
    importedLoginBatches.append(logins.map { login in
      var password = ""
      login.withPasswordBytes { bytes, count in
        password = String(decoding: UnsafeRawBufferPointer(start: bytes, count: Int(count)), as: UTF8.self)
      }
      return ScriptedImportedLogin(
        originURL: login.originURL, actionURL: login.actionURL, signonRealm: login.signonRealm,
        username: login.username, password: password, dateCreated: login.dateCreated,
        dateLastUsed: login.dateLastUsed)
    })
    let result = importResult(count: logins.count)
    Task { @MainActor in completion(result) }
  }

  func importHistory(
    _ entries: [any ArktImportHistoryEntry], after: Date?, completion: @escaping (any ArktImportResult) -> Void
  ) {
    importedHistoryWatermarks.append(after)
    importedHistoryBatches.append(entries.map { entry in
      ScriptedImportedHistoryEntry(
        url: entry.url, title: entry.title, visitTimes: entry.visitTimes, visitTransitions: entry.visitTransitions.map(\.intValue))
    })
    let result = importResult(count: entries.reduce(0) { $0 + $1.visitTimes.count })
    let twice = importHistoryAnswersTwice
    Task { @MainActor in
      completion(result)
      if twice { completion(result) }
    }
  }

  func importBookmarks(_ bookmarks: [any ArktImportBookmark], completion: @escaping (any ArktImportResult) -> Void) {
    importedBookmarkBatches.append(bookmarks.map { bookmark in
      ScriptedImportedBookmark(
        url: bookmark.url, title: bookmark.title, guid: bookmark.guid, dateAdded: bookmark.dateAdded,
        folderPath: bookmark.folderPath)
    })
    let result = importResult(count: bookmarks.count)
    Task { @MainActor in completion(result) }
  }

  /// What each `installExtensions` call received.
  private(set) var installedExtensionBatches: [[String]] = []
  /// The scripted result per id; an id not in it is installed.
  var extensionAnswers: [String: (status: ArktExtensionInstallStatus, reason: String?)] = [:]

  final class ScriptedExtensionResult: NSObject, ArktExtensionInstallResult {
    let extensionID: String
    let status: ArktExtensionInstallStatus
    let failureReason: String?
    init(_ id: String, _ status: ArktExtensionInstallStatus, _ reason: String?) {
      extensionID = id; self.status = status; failureReason = reason
    }
  }

  /// A scripted batch stays open until `finishHeldExtensionBatch()` or `cancelExtensionInstalls()`.
  var holdsExtensionBatch = false
  private(set) var extensionCancelCount = 0
  private var heldBatch: (ids: [String], completion: ([any ArktExtensionInstallResult]) -> Void)?

  func installExtensions(
    _ ids: [String], completion: @escaping ([any ArktExtensionInstallResult]) -> Void
  ) {
    installedExtensionBatches.append(ids)
    if holdsExtensionBatch {
      heldBatch = (ids, completion)
      return
    }
    let results: [any ArktExtensionInstallResult] = ids.map { id in
      let answer = extensionAnswers[id] ?? (.installed, nil)
      return ScriptedExtensionResult(id, answer.status, answer.reason)
    }
    Task { @MainActor in completion(results) }
  }

  /// Ends the held batch with the scripted answers (an id not in `extensionAnswers` is installed).
  func finishHeldExtensionBatch() {
    guard let held = heldBatch else { return }
    heldBatch = nil
    let results: [any ArktExtensionInstallResult] = held.ids.map { id in
      let answer = extensionAnswers[id] ?? (.installed, nil)
      return ScriptedExtensionResult(id, answer.status, answer.reason)
    }
    Task { @MainActor in held.completion(results) }
  }

  /// The profile's extension commands (#598), as `extensionCommands` returns them.
  var extensionCommandList: [ScriptedExtensionCommand] = []
  var extensionCommands: [any ArktExtensionCommand] { extensionCommandList }
  /// What `setExtensionCommandShortcut` answers; nothing changes in `extensionCommandList`.
  var shortcutAnswer = ScriptedShortcutChange(result: .applied)
  /// What each `setExtensionCommandShortcut` call received, in order.
  private(set) var shortcutCalls:
    [(shortcut: String?, commandName: String, extensionID: String, global: Bool, replacing: Bool)] = []

  func setExtensionCommandShortcut(_ shortcut: String?, forCommand commandName: String, ofExtension extensionID: String,
                                   global: Bool, replacingConflict: Bool) -> any ArktExtensionShortcutChange {
    shortcutCalls.append((shortcut, commandName, extensionID, global, replacingConflict))
    return shortcutAnswer
  }

  /// What each `setExtensionShortcutHandlingSuspended` call received, in order (#954).
  private(set) var shortcutSuspensionCalls: [Bool] = []

  func setExtensionShortcutHandlingSuspended(_ suspended: Bool) {
    shortcutSuspensionCalls.append(suspended)
  }

  // MARK: Installed extensions (#964)

  /// The profile's installed extensions, as `installedExtensions` returns them.
  var installedList: [ScriptedInstalledExtension] = []
  var installedExtensions: [any ArktInstalledExtension] { installedList }
  /// What `setExtensionEnabled` answers; nothing changes in `installedList`.
  var enableAnswer: ArktExtensionEnableResult = .applied
  /// What each `setExtensionEnabled` call received, in order.
  private(set) var enableCalls: [(extensionID: String, enabled: Bool)] = []

  func setExtensionEnabled(_ extensionID: String, enabled: Bool) -> ArktExtensionEnableResult {
    enableCalls.append((extensionID, enabled))
    return enableAnswer
  }

  /// What each set of `extensionDeveloperMode` received, in order.
  private(set) var developerModeCalls: [Bool] = []
  /// The developer mode pref; a set takes effect at once, as the real facade's does outside a nested run loop.
  var extensionDeveloperMode = false {
    didSet { developerModeCalls.append(extensionDeveloperMode) }
  }

  /// The paths each `loadUnpackedExtension` call received, in order.
  private(set) var loadUnpackedPaths: [String] = []
  /// What the load answers: an id, or nil and a reason. The completion runs on a later turn, as the header asks.
  var loadUnpackedAnswer: (extensionID: String?, reason: String?) = (nil, "Manifest file is missing or unreadable")

  func loadUnpackedExtension(atPath path: String, completion: @escaping (String?, String?) -> Void) {
    loadUnpackedPaths.append(path)
    let answer = extensionDeveloperMode ? loadUnpackedAnswer : (nil, "Developer mode is off.")
    Task { @MainActor in completion(answer.0, answer.1) }
  }

  /// What each `openExtensionOptionsPage` call received, in order: the id and the named window (nil for none).
  private(set) var optionsPageCalls: [(extensionID: String, window: Int32?)] = []

  func openExtensionOptionsPage(_ extensionID: String, in browser: (any ArktBrowserHandle)?) {
    optionsPageCalls.append((extensionID, browser?.windowId))
  }

  /// The installed list or developer mode changed (#964): one profile-wide `InstalledExtensionsChanged`.
  func recordInstalledExtensionsChanged() {
    record(ScriptedEvent(.installedExtensionsChanged, tab: nil, browser: nil))
  }

  /// The profile's commands changed (#598): one profile-wide `ExtensionCommandsChanged`, no tab or window.
  func recordExtensionCommandsChanged() {
    record(ScriptedEvent(.extensionCommandsChanged, tab: nil, browser: nil))
  }

  /// The profile installed an extension (#592): one profile-wide `ExtensionInstalled`, no tab or window.
  func recordExtensionInstalled(_ id: String?, name: String?) {
    let event = ScriptedEvent(.extensionInstalled, tab: nil, browser: nil)
    event.extensionID = id
    event.extensionName = name
    record(event)
  }

  /// What the real facade does: every id not yet confirmed fails with "cancelled", then the completion runs.
  func cancelExtensionInstalls() {
    extensionCancelCount += 1
    guard let held = heldBatch else { return }
    heldBatch = nil
    let results: [any ArktExtensionInstallResult] = held.ids.map { ScriptedExtensionResult($0, .failed, "cancelled") }
    Task { @MainActor in held.completion(results) }
  }

  /// What each `uninstallExtension` call received, in order (#721): the id, the Report abuse state and the window
  /// id of the browser it named (nil for none).
  private(set) var uninstallCalls: [(extensionID: String, reportAbuse: Bool, window: Int32?)] = []
  /// What each `uninstallExtension` completion answered, in order.
  private(set) var uninstallAnswers: [(uninstalled: Bool, reason: String?)] = []
  /// The window ids that received a report page, one per page, in order.
  private(set) var reportPageWindows: [Int32] = []

  /// What the real facade does, as far as ChromiumEngine can tell:
  /// - "unknown extension": the scripted model has no profile, so an extension is known while a window lists its
  ///   action. The real facade asks the profile's registry, which also knows an installed extension no window lists
  ///   (a disabled one, one without an action); no ChromiumEngine behaviour depends on that difference.
  /// - "not removable": the listed action's `canUninstall` is false, the flag the real facade lists from the same
  ///   management policy check its gate applies.
  /// Both change nothing. Otherwise the action leaves every window that listed it (one `ExtensionActionsChanged`
  /// each, inside the call, as `OnToolbarActionRemoved` fires inside `UninstallExtension`) and, with `reportAbuse`
  /// and `canReportAbuse`, one report page goes to the named browser (the last listed one when none is named). The
  /// completion runs on a later turn.
  func uninstallExtension(
    _ extensionID: String, reportAbuse: Bool, in browser: (any ArktBrowserHandle)?,
    completion: @escaping (Bool, String?) -> Void
  ) {
    uninstallCalls.append((extensionID, reportAbuse, browser?.windowId))
    let listing = browserList.filter { browser in
      actions[ObjectIdentifier(browser)]?.contains { $0.actionId == extensionID } == true
    }
    let action = listing.first.flatMap { browser in
      actions[ObjectIdentifier(browser)]?.first { $0.actionId == extensionID }
    }
    let answer: (Bool, String?)
    if let action, !action.canUninstall {
      answer = (false, "not removable")
    } else if let action {
      for browser in listing {
        setActions(actions[ObjectIdentifier(browser)]?.filter { $0.actionId != extensionID } ?? [], in: browser)
      }
      if reportAbuse, action.canReportAbuse, let target = (browser as? ScriptedBrowser) ?? browsers.last {
        reportPageWindows.append(target.windowId)
      }
      answer = (true, nil)
    } else {
      answer = (false, "unknown extension")
    }
    Task { @MainActor in
      self.uninstallAnswers.append(answer)
      completion(answer.0, answer.1)
    }
  }

  func answerDialog(in tab: any ArktTabHandle, accept: Bool) -> Bool {
    guard testAPIEnabled, let tab = tab as? ScriptedTab else { return false }
    return tab.answer(accept: accept)
  }

  // MARK: Engine-side drivers (what a page, an extension or the user does)

  /// `chrome.tabs.create` from an extension.
  @discardableResult
  func engineCreateTab(in browser: ScriptedBrowser, url: URL?, opener: ScriptedTab?, active: Bool) -> ScriptedTab {
    let tab = browser.insertTab(opener: opener, origin: .engine, active: active)
    if let url { tab.startLoad(url, title: nil) }
    return tab
  }

  /// `chrome.tabs.remove` (`.extension`) or `window.close()` (`.page`); held by a `beforeunload` handler.
  func engineCloseTab(_ tab: ScriptedTab, reason: ArktCloseReason) {
    guard let owner = tab.owner else { return }
    if tab.wouldHoldClose {
      tab.isClosing = true
      tab.dialog = .tab(reason)
      return
    }
    owner.remove(tab, reason: reason)
  }

  /// `chrome.tabs.update({active: true})`.
  func engineActivate(_ tab: ScriptedTab) { tab.owner?.activate(tab) }

  /// `chrome.windows.create` and friends: asks the embedder for a host inside construction, then a first tab.
  @discardableResult
  func openEngineWindow(_ request: ScriptedRequest) -> ScriptedBrowser? {
    guard let hostProvider else { return nil }
    let browser = makeBrowser(host: hostProvider(request))
    engineCreateTab(in: browser, url: request.initialURL, opener: nil, active: true)
    return browser
  }

  /// A Dock reopen with no window (`applicationShouldHandleReopen:` -> `chrome::NewEmptyWindow`): asks the embedder
  /// for a host inside construction, then adds the New Tab page. `kind` lets a test give the same window another
  /// request kind.
  @discardableResult
  func dockReopen(kind: ArktWindowRequestKind = .reopen, urlAtInsert: Bool = true) -> (ScriptedBrowser, ScriptedTab)? {
    guard let hostProvider else { return nil }
    let browser = makeBrowser(host: hostProvider(ScriptedRequest(kind: kind)))
    return (browser, browser.insertNewTabPage(urlAtInsert: urlAtInsert))
  }

  /// Chromium's New Tab page URL.
  // A constant literal that always parses.
  static let newTabPage = URL(string: "chrome://newtab/")!

  func setActions(_ list: [ScriptedAction], in browser: ScriptedBrowser) {
    actions[ObjectIdentifier(browser)] = list
    record(ScriptedEvent(.extensionActionsChanged, tab: nil, browser: browser))
  }

  /// Quit: every tab closes with `.appTerminating`, then every window.
  func terminate() {
    for browser in browsers.compactMap({ $0 as? ScriptedBrowser }) { browser.finishClose(reason: .appTerminating, window: .appTerminating) }
  }

  /// The page's title for a test URL: its last path component.
  static func title(of url: URL) -> String {
    url.scheme == "about" ? "" : url.lastPathComponent
  }
}
