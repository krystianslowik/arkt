import AppKit
import EngineAPI

/// A Little Arkt window (#314, docs/design/little-arkt.md): a small window with the brand frame around one page, whose
/// one action moves the page into a Space ("Open in <Space>", or "Open as Tab" for a popup). It hosts one engine
/// window through `engineHost`, built by `ShellWindowSet.host(for:)` for popups.
///
/// The engine owns the close: the close button, Cmd-W and Close Window animate the window out and ask the engine,
/// which closes the tabs and reports `.windowClosed`; a page that closes its popup (`window.close()`) arrives the same
/// way and fades the window out. Open in flies a snapshot of the page into the main window's content card
/// (`LittleArktFlight`, #352) and moves the tab at rest (`EngineClient.moveTab`); the engine then closes the emptied
/// window. Without the flight (Reduce Motion, no main window the user can see) the window fades out, then the tab
/// moves.
///
/// A close the user asks for (close button, Cmd-W) and the idle timer's close archive the page under the Archive's
/// Little Arkt source (#355, BH-138, BH-137) once the engine closed the window; a page that closes its own popup and a
/// hand-off archive nothing. A quit archives the page as it starts (`pageLostByQuit`, #1070).
///
/// A responder after the window (`nextResponder`), so the main menu's Archive Tab (`closeTab:`) and Reopen Closed Tab
/// (`reopenClosedTab:`) reach it.
@MainActor
public final class LittleArktWindowController: NSResponder, NSWindowDelegate {
  /// The window's one state (#877, #881). The engine window is an associated value, nil once the engine closed it
  /// while this window was still moving out, so no phase can be open without one. Data that only exists in one phase
  /// lives in it: the close held at a leave-site prompt, the page to archive, the dialog carried with the page.
  /// Changed only by `send(_:)`.
  enum Phase {
    /// Built inside the engine's window construction; not shown until its window is announced.
    case pending
    /// Showing its page. `heldClose`: a close the user or the idle timer asked for, waiting at the page's leave-site
    /// prompt (the engine has closed the tab by the time it reports the window closed, so the page is captured here).
    case open(EngineWindowID, heldClose: LittleArktClosedWindow?)
    /// Fading out before the page moves to the main window. `dialog`: the page's pending dialog, which goes with it.
    /// `heldClose`: the close held at a leave-site prompt, kept by Open in New Window for when the page comes back.
    case handingOff(EngineWindowID?, dialog: JavaScriptDialog?, heldClose: LittleArktClosedWindow?)
    /// The snapshot flies to the main window; the page moves when it lands.
    case flying(EngineWindowID?, dialog: JavaScriptDialog?, landing: FlightLanding)
    /// The page went to the main window, or closed itself on the way; the engine closes this window. `archive`: the
    /// page of a held close answered with Leave during the fade (#902); it goes to the Archive as from `closing`.
    case handedOff(EngineWindowID?, archive: LittleArktClosedWindow? = nil)
    /// Animating out for a close; the engine is asked when the motion ends. `archive`: the page that goes to the
    /// Archive once the engine closed the window (a close the user or the idle timer asked for).
    case closing(EngineWindowID?, archive: LittleArktClosedWindow?)
    /// Closed. The engine window stays named while the engine has not closed it (the window itself was closed).
    case closed(EngineWindowID?)
  }

  /// The phase without its data, for the transition log and tests.
  enum PhaseName: Equatable {
    case pending, open, handingOff, flying, handedOff, closing, closed
  }

  /// What moves the phase on. Pairs `send` does not list change nothing.
  enum Event: Equatable {
    case adopted(EngineWindowID)
    case closeRequested(idle: Bool, withMotion: Bool)
    /// The user stayed at the page's leave-site prompt.
    case closeCancelled
    /// The page this window shows closed (`window.close()`, an extension, its window closing).
    case pageClosed
    case engineClosedWindow(WindowCloseReason)
    /// The close motion ended, or the fade after the engine closed the window.
    case closeMotionEnded
    case windowWillClose
    case openIn(SpaceID?, newWindow: Bool)
    /// The fade before the page moves ended.
    case fadeEnded(TabID, SpaceID?, newWindow: Bool)
    case dialogRequested(JavaScriptDialog)
    case dialogEnded(DialogID)
    case flightLanded
    case flightAborted(LittleArktFlightAbort)
  }

  struct Transition: Equatable {
    let from: PhaseName
    let event: Event
    let to: PhaseName
  }

  /// Where the flying page lands, fixed when the flight starts.
  struct FlightLanding {
    let tab: TabID
    let node: NodeID
    weak var destination: (any LittleArktFlightDestination)?
    let spaceName: String?
  }

  public let engine: any EngineClient
  public let isPopup: Bool
  /// The page is private: it goes neither to the Archive nor to the recovery list. A safety net, false today: only a
  /// window the engine asks for gets it (`ShellWindowSet.makeLittleArkt(for:)`), `host(for:)` sends private requests
  /// elsewhere (#669), and the engine does not name them yet (#705). Not set by either `openLittleArkt`: they show
  /// links and tabs of normal windows.
  var isPrivate = false
  /// Whether a tab of any window is private; true for one no window knows. The window set answers (#122).
  var isPrivateTab: @MainActor (TabID) -> Bool = { _ in true }
  /// Opens a link of a page prompt (#122): this window has only its one page. Set by `ShellWindowSet`.
  var openPromptLink: @MainActor (URL) -> Void = { _ in }
  /// The profile its pages are in (#101).
  var profile = EngineProfileID.default
  /// Names the window for the idle timer (#355).
  public let id = UUID()
  let window: LittleArktWindow
  let rootView: LittleArktRootView
  public let engineHost: LittleArktEngineHost
  /// The engine window, from its announcement until the engine closed it.
  public var engineWindow: EngineWindowID? {
    switch phase {
    case .pending: nil
    case .open(let id, _): id
    case .handingOff(let id, _, _), .flying(let id, _, _), .handedOff(let id, _), .closing(let id, _),
         .closed(let id): id
    }
  }
  /// The tab whose page the card shows.
  public private(set) var shownTab: TabID?
  private(set) var lastTransition: LittleArktTransition?
  private(set) var phase = Phase.pending {
    didSet {
      guard phaseName != Self.name(of: oldValue) else { return }
      javaScriptDialogs.refresh()                                       // a panel goes while the window is not open
      pagePrompts.refresh()
      infobarStrips.refresh()
      capture.refresh()                                                 // #646: the page is on its way out
      messageCards.refresh()
      pageLoading.refresh()                                             // #1173: the line leaves with the window
    }
  }
  var phaseName: PhaseName { Self.name(of: phase) }

  #if DEBUG
  /// Every event `send` handled, oldest first, for tests (#877). Debug builds only; keeps the last 64.
  private(set) var transitionLog: [Transition] = []
  #endif
  /// A page's `alert()`, `confirm()` and `prompt()` as panels over its page (#471). The same presenter the main window
  /// uses: it shows the panel while the page is on screen here, and hands the dialog over (`release` / `adopt`, #467)
  /// when Open in moves the page.
  private(set) lazy var javaScriptDialogs = makeJavaScriptDialogPresenter()
  /// The page's infobars as a strip at the top of its page (#400); the engine reserves the strip's height there.
  private(set) lazy var infobarStrips = makeInfobarPresenter()
  /// The hint and Esc in full screen, and the hidden pointer's hint (#613, #626).
  private(set) lazy var fullScreen = makeFullScreen()
  /// What a site asks of the page, as a card over it (#1197). While Open in moves the page the question waits here
  /// without a card; it goes with the page, or shows again when the page stays.
  private(set) lazy var messageCards = makeMessagePresenter()
  /// What the page asks for and waits on, as sheets over it (#122). They wait here while Open in moves the page, as the
  /// question does.
  private(set) lazy var pagePrompts = makePagePromptPresenter()
  /// The crashed tab view over the page when its process went away (#683).
  private(set) lazy var crashedTabs = makeCrashedTabPresenter()
  /// The loading line on the card (#1173); see `+PageLoading`.
  private(set) lazy var pageLoading = makePageLoadingPresenter()
  /// Capture (#646); see `+Capture`.
  private(set) lazy var capture = makeCapture()
  private let animator = LittleArktAnimator(scene: .rest)
  private var tabObservation: EngineObservation?
  private var windowObservation: EngineObservation?
  /// The Open in flight while it runs, through its crossfade.
  private(set) var flight: LittleArktFlight?
  private var snapshotTask: Task<Void, Never>?
  /// The last time the user was in the window: it opened, became key or stopped being key. A page that navigates on
  /// its own (a refresh, a polling dashboard) does not count.
  public private(set) var lastActiveAt = Date.distantPast

  // MARK: Hooks (set by ShellWindowSet)

  var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  /// The Space "Open in" goes to: the frontmost main window's Space; nil while no main window has one.
  var targetSpace: @MainActor () -> SidebarSpaceInfo? = { nil }
  /// The Spaces the chooser lists, in sidebar order.
  var spaces: @MainActor () -> [SidebarSpaceInfo] = { [] }
  /// Moves `tab` into the main window as the first Today tab of `space` (nil: the target Space); false when it could
  /// not, and the page stays here. The page's pending dialog goes with it.
  var onOpenIn: @MainActor (TabID, SpaceID?, JavaScriptDialog?) -> Bool = { _, _, _ in false }
  /// Runs before a page leaves for `space` (nil: the target Space): `go` at once, or after the question when that Space
  /// has another profile (#101). `go` gets the Space the page is to land in, the one that was asked about. Without `go`
  /// the page stays.
  var prepareOpenIn: @MainActor (_ space: SpaceID?, _ go: @escaping @MainActor (SpaceID?) -> Void) -> Void = {
    space, go in go(space)
  }
  /// The chooser's Open in New Window (#356): moves `tab` into a new main window, on the Space Open in names; false
  /// when it could not, and the page stays here.
  var onOpenInNewWindow: @MainActor (TabID, SpaceID?, JavaScriptDialog?) -> Bool = { _, _, _ in false }
  /// The user resized the window: new windows use the size (BH-142).
  var onResize: @MainActor (CGSize) -> Void = { _ in }
  /// The window closed; the set forgets it.
  var onClosed: @MainActor (LittleArktWindowController) -> Void = { _ in }
  var onRecoveryPageChanged: (@MainActor () -> Void)?
  /// The page moved to a main window, where it has a Today row.
  var onHandedOff: @MainActor () -> Void = {}
  /// A close the user or the idle timer asked for ended: the page goes to the Archive and the window can be reopened.
  /// Runs before `onClosed`.
  var onArchiveClose: @MainActor (LittleArktClosedWindow) -> Void = { _ in }
  /// Reopen Closed Tab (Cmd-Shift-T) while this window is key; `canReopenClosed` enables the menu item.
  var onReopenClosed: @MainActor () -> Void = {}
  var canReopenClosed: @MainActor () -> Bool = { false }
  /// The clock `lastActiveAt` reads (tests set it).
  var now: @MainActor () -> Date = { Date() }
  /// Makes Arkt the active app for a row of the Dock menu. Tests replace it.
  var activateApp: @MainActor () -> Void = { NSApp.comeForward() }
  /// Where Copy Link writes; tests replace it.
  var pasteboard: NSPasteboard = .general
  /// The open main window Open in flies to; nil takes today's path (which opens one).
  var flightDestination: @MainActor () -> (any LittleArktFlightDestination)? = { nil }
  /// Whether the main window can take the flight (minimized, another desktop, full screen); Reduce Motion is added.
  var mainWindowConditions: @MainActor (NSWindow) -> LittleArktFlightConditions = {
    LittleArktFlightConditions(window: $0)
  }
  /// Schedules the flight's watchdog checks (tests inject a clock of their own); nil: the real clock.
  var flightWatchdog: LittleArktFlightWatchdog?
  /// The page's frame for the flight; nil asks the engine (`snapshot(of:)`).
  var snapshotSource: (@MainActor (TabID) async -> LittleArktSnapshot?)?
  /// Tests turn this off and step the motion and the flight by hand.
  var drivesDisplayLink = true {
    didSet { animator.drivesDisplayLink = drivesDisplayLink }
  }
  /// The clock the window's own motion reads (tests set it by hand).
  var motionClock: @MainActor () -> CFTimeInterval {
    get { animator.now }
    set { animator.now = newValue }
  }

  var topBar: LittleArktTopBar { rootView.topBar }
  var card: ContentCardView { rootView.card }
  public var isClosed: Bool { phaseName == .closed }
  /// Open and showing its page, not moving it out or closing.
  var isOpen: Bool { phaseName == .open }
  /// The top bar's Space chooser is up (its delegate reports the open and the close); it owns Esc meanwhile.
  var isChooserOpen = false
  var isAnimating: Bool { animator.isRunning }
  /// What the window's own motion shows now.
  var currentScene: LittleArktScene { animator.currentScene }
  var contentLayer: CALayer? { rootView.layer }

  init(engine: any EngineClient, isPopup: Bool, frame: CGRect) {
    self.engine = engine
    self.isPopup = isPopup
    window = LittleArktWindow(contentRect: frame)
    rootView = LittleArktRootView(frame: CGRect(origin: .zero, size: frame.size))
    engineHost = LittleArktEngineHost(window: window, cardView: rootView.card)
    super.init()
    window.contentView = rootView
    window.setFrame(frame, display: false)
    window.delegate = self
    window.nextResponder = self
    window.commandHost = engineHost
    window.pageHasKeyboard = { [weak self] in self?.fullScreen.isPageFocused == true }       // #441, "press twice"
    window.onKeyEquivalent = { [weak self] event in self?.handleKeyEquivalent(event) ?? false }
    window.keyViewHandoff = { [weak self] view, reverse in
      self?.messageCards.focus(leaving: view, reverse: reverse) ?? false
    }
    engineHost.controller = self
    _ = fullScreen                                             // watches the window from the start (#613)
    rootView.onLayout = { [weak self] in
      self?.javaScriptDialogs.layoutDidFinish()
      self?.infobarStrips.layoutDidFinish()
      self?.capture.layoutDidFinish()
      self?.messageCards.layoutDidFinish()
      self?.pagePrompts.layoutDidFinish()
    }
    topBar.openButton.target = self
    topBar.openButton.action = #selector(openInAction(_:))
    topBar.chooserButton.target = self
    topBar.chooserButton.action = #selector(showChooser(_:))
    topBar.copyButton.target = self
    topBar.copyButton.action = #selector(copyLink(_:))
    animator.onFrame = { [weak self] scene in self?.present(scene) }
    refreshTopBar()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  // MARK: Phase

  private static func name(of phase: Phase) -> PhaseName {
    switch phase {
    case .pending: .pending
    case .open: .open
    case .handingOff: .handingOff
    case .flying: .flying
    case .handedOff: .handedOff
    case .closing: .closing
    case .closed: .closed
    }
  }

  /// The one place the phase changes (#877). Pairs not listed change nothing.
  func send(_ event: Event) {
    #if DEBUG
    let from = phaseName
    #endif
    switch (phase, event) {
    case (.pending, .adopted(let id)):
      becomeOpen(id)

    case (.open(let id, _), .closeRequested(let idle, let withMotion)):
      beginClose(id, idle: idle, withMotion: withMotion)
    case (.flying, .closeRequested):
      flight?.abort(.closeRequested)                          // the page lands now, never stranded in a hidden window
      // Logged once, by the nested event: handed off (the engine closes the emptied window), or open again, when the
      // close goes on.
      if case .open = phase { send(event) }
      return
    case (.handedOff(_?, _), .closeRequested):
      engineHost.onCloseRequested?()                          // a page that left without its window: Cmd-W still works
    case (.open(let id, .some), .closeCancelled):
      phase = .open(id, heldClose: nil)                       // the user stayed at the leave-site prompt
    case (.handingOff(let id, let dialog, .some), .closeCancelled):
      phase = .handingOff(id, dialog: dialog, heldClose: nil)

    case (.handingOff(let id, _, let held), .pageClosed):
      phase = .handedOff(id, archive: held)                   // nothing left to move; the engine closes the window
      if id == nil { finishClose() }

    case (_, .engineClosedWindow(let reason)):
      engineClosedWindow(reason)
    case (.closing(let id, _), .closeMotionEnded):
      if id != nil { engineHost.onCloseRequested?() }         // an in-process engine may close at once
      if engineWindow == nil { finishClose() }
    case (.closed(_?), .closeMotionEnded):
      engineHost.onCloseRequested?()                          // closed under the motion: the engine closes its window
    case (.closed, .windowWillClose):
      return                                                  // closed by `finishClose`
    case (_, .windowWillClose):
      phase = .closed(engineWindow)                           // closed without the engine (a quit, a test)
      onClosed(self)

    case (.open(let id, let held), .openIn(let space, let newWindow)):
      guard let tab = shownTab else { return }
      if !newWindow, beginFlight(tab, space: space, in: id) { break }
      // No flight: the window fades out, then the page moves. Its dialog's panel goes now; the main window shows it.
      // Open in replaces a close held at a leave-site prompt; Open in New Window keeps it in case the page comes back.
      phase = .handingOff(id, dialog: javaScriptDialogs.release(tab), heldClose: newWindow ? held : nil)
      run(.fadeOut) { [weak self] completed in
        guard completed else { return }
        self?.send(.fadeEnded(tab, space, newWindow: newWindow))
      }
    case (.handingOff(let id, let dialog, let held), .fadeEnded(let tab, let space, let newWindow)):
      commitOpenIn(tab, space: space, newWindow: newWindow, window: id, dialog: dialog, heldClose: held)

    case (.handingOff(let id, _, let held), .dialogRequested(let dialog)):
      phase = .handingOff(id, dialog: dialog, heldClose: held)  // raised in the air: it goes with the page
    case (.flying(let id, _, let landing), .dialogRequested(let dialog)):
      phase = .flying(id, dialog: dialog, landing: landing)
    case (.handingOff(let id, let dialog?, let held), .dialogEnded(let ended)) where dialog.id == ended:
      phase = .handingOff(id, dialog: nil, heldClose: held)
    case (.flying(let id, let dialog?, let landing), .dialogEnded(let ended)) where dialog.id == ended:
      phase = .flying(id, dialog: nil, landing: landing)

    case (.flying(_, let dialog, let landing), .flightLanded):
      landFlight(landing, dialog: dialog)
    case (.flying(let id, let dialog, let landing), .flightAborted(let reason)):
      flightAborted(reason, landing, window: id, dialog: dialog)

    default:
      return
    }
    #if DEBUG
    transitionLog.append(Transition(from: from, event: event, to: phaseName))
    if transitionLog.count > 64 { transitionLog.removeFirst(transitionLog.count - 64) }
    #endif
  }

  // MARK: Engine window

  /// The engine window this controller's host was handed to, once announced: its page is mounted, the window comes
  /// forward as key (the main window does not) and appears.
  func adopt(engineWindow id: EngineWindowID) {
    send(.adopted(id))
  }

  private func becomeOpen(_ id: EngineWindowID) {
    lastActiveAt = now()
    tabObservation = engine.observe(window: id) { [weak self] event in self?.handle(event) }
    windowObservation = engine.observeWindows { [weak self] event in
      guard event.windowID == id else { return }
      switch event {
      case .windowClosed(_, let reason): self?.send(.engineClosedWindow(reason))
      case .exclusiveAccessChanged(_, let access): self?.fullScreen.accessChanged(access)      // #613, #626
      case .windowOpened, .extensionActionsChanged: break
      }
    }
    if let active = engine.activeTab(in: id) { mount(active) }
    phase = .open(id, heldClose: nil)
    let reduce = reduceMotion()
    animator.jump(to: LittleArktMotion.appearStart(reduceMotion: reduce))
    window.makeKeyAndOrderFront(nil)
    run(.appear) { _ in }
  }

  private func handle(_ event: EngineEvent) {
    defer { pageLoading.handle(event) }                       // #1173: once a closed page is off the card
    capture.handle(event)                                     // #646
    switch event {
    case .tabCreated(let tab) where shownTab == nil, .activeTabChanged(let tab):
      guard phaseName == .open || phaseName == .pending else { return }
      mount(tab)
    case .urlChanged(let tab, _) where tab == shownTab:
      messageCards.handle(event)
      refreshTopBar()
      onRecoveryPageChanged?()
    case .mediaUseChanged(let tab, _) where tab == shownTab:
      refreshTopBar()                                         // #117
    case .pageInfoChanged(let tab) where tab == shownTab:
      refreshTopBar()                                         // #1115: the lock follows the connection
    case .closeCancelled(let tab) where tab == shownTab:
      send(.closeCancelled)
    case .titleChanged(let tab, let title) where tab == shownTab:
      window.title = title
      onRecoveryPageChanged?()
    case .dialogRequested(let dialog) where isCarrying && dialog.tab == shownTab:
      send(.dialogRequested(dialog))
    case .dialogEnded(_, let id) where carriedDialog?.id == id:
      send(.dialogEnded(id))
    case .dialogRequested(let dialog) where dialog.kind == .beforeUnload && heldCloseIsIdle:
      engine.respond(to: dialog.id, accepted: false, userInput: nil)     // nobody is here to answer: it stays open
    case .dialogRequested, .dialogEnded:
      pagePrompts.makeRoom(for: event)
      javaScriptDialogs.handle(event)                         // #471
      pagePrompts.handle(event)                               // a sheet waits behind a dialog
    case .pagePromptRequested, .pagePromptChanged, .pagePromptEnded:
      pagePrompts.handle(event)                               // #122
    case .permissionRequested, .permissionEnded:
      messageCards.handle(event)
    case .infobarsChanged, .tabFullscreenChanged:
      infobarStrips.handle(event)                             // #400; rows hide in HTML fullscreen (#581)
      messageCards.handle(event)
      javaScriptDialogs.refresh()                             // the panels follow the rows' height
      pagePrompts.refresh()
      messageCards.refresh()
    case .tabCrashed(let tab, _) where tab == shownTab:
      refreshCrashedTab()                                     // #683
    case .tabRecovered(let tab) where tab == shownTab:
      refreshCrashedTab()
    case .tabClosed(let tab, _) where tab == shownTab:
      shownTab = nil
      messageCards.handle(event)
      onRecoveryPageChanged?()
      if card.contentView?.isDescendant(of: rootView) == true { card.setContent(nil) }
      refreshCrashedTab()
      flight?.abort(.pageClosed)                              // nothing left to land; the engine closes the window
      send(.pageClosed)                                       // nor to move after the fade (#881)
    default:
      break
    }
  }

  private var isCarrying: Bool { phaseName == .handingOff || phaseName == .flying }

  /// The pending dialog of the page on its way to the main window (Open in), from the start of the fade or flight
  /// until the page lands (it goes with it) or stays (it comes back to this window's presenter).
  private var carriedDialog: JavaScriptDialog? {
    switch phase {
    case .handingOff(_, let dialog, _), .flying(_, let dialog, _): dialog
    default: nil
    }
  }

  /// The anchor of a dialog's panel: the page of the tab this window shows, while the window is open. The anchor holds
  /// the controller weakly: the controller keeps the presenter, so a method reference here would keep both (#817).
  private func makeJavaScriptDialogPresenter() -> JavaScriptDialogPresenter {
    let presenter = JavaScriptDialogPresenter(engine: engine) { [weak self] tab in self?.pageAnchor(tab) }
    presenter.host.topInset = { [weak self] tab in self?.infobarStrips.height(of: tab) ?? 0 }
    return presenter
  }

  /// The infobars of the page this window shows, while the window is open. The anchor holds the controller weakly.
  private func makeInfobarPresenter() -> InfobarPresenter {
    let presenter = InfobarPresenter(engine: engine) { [weak self] tab in self?.pageAnchor(tab) }
    presenter.focusPage = { [weak self] tab in self?.engine.focusPage(of: tab) }
    presenter.showSiteControls = { [weak self] tab in self?.engine.openSiteSettings(of: tab) }
    presenter.heightDidChange = { [weak self] in
      SheetPlacement.placeAgain(on: self?.window)                                                // #950
      self?.fullScreen.place()
    }
    return presenter
  }

  private func makeMessagePresenter() -> MessagePresenter {
    let presenter = MessagePresenter(engine: engine) { [weak self] tab in self?.pageAnchor(tab) }
    presenter.stand(below: infobarStrips)
    presenter.isSiteHintUp = { [weak self] in self?.fullScreen.namesSite ?? false }
    presenter.dialogAbove = { [weak self] tab in self?.dialogWindow(over: tab) }
    presenter.onPromptAnswer = { [weak self] id, tab, answer in self?.pagePrompts.answerCard(id, of: tab, answer) }
    presenter.onPromptAction = { [weak self] id, action in self?.pagePrompts.perform(action, for: id) }
    presenter.onPromptShown = { [weak self] prompt in self?.pagePrompts.cardIsUp(prompt) }
    presenter.focusPage = { [weak self] tab in self?.engine.focusPage(of: tab) }
    presenter.showSiteControls = { [weak self] tab in self?.engine.openSiteSettings(of: tab) }
    return presenter
  }

  /// An F6 the page did not use (`MessagePresenter.focus(with:in:holding:)`).
  func focusInfobarStrip(_ event: NSEvent, in tab: TabID?) -> Bool {
    (InfobarPanel.isStripShortcut(event) && (tab ?? shownTab).map(pagePrompts.focusSheet) == true)
      || messageCards.focus(with: event, in: tab, holding: window.firstResponder)
  }

  func pageAnchor(_ tab: TabID) -> NSView? {
    guard isOpen, tab == shownTab, let view = engine.contentView(for: tab), view.window === window,
          !view.isHiddenOrHasHiddenAncestor else { return nil }
    return view
  }

  /// A tab the window set moved in (Opt-Cmd-click on a sidebar tab, #356): shown, unless the engine's activation of
  /// it mounted it already.
  func showMovedTab(_ tab: TabID) {
    guard isOpen, shownTab != tab, engine.snapshot(of: tab)?.window == engineWindow else { return }
    mount(tab)
  }

  /// Puts the page on the card. Developer Tools never dock here (#996): a tab that comes with docked ones gets them in
  /// a window of their own.
  private func place(_ page: NSView, of tab: TabID) {
    engine.dockedTools?.setDockingAllowed(false, in: tab)
    card.setContent(page)
    pageLoading.refresh()                                     // #1173
  }

  private func mount(_ tab: TabID) {
    guard let view = engine.contentView(for: tab) else { return }
    shownTab = tab
    place(view, of: tab)
    window.title = engine.snapshot(of: tab)?.title ?? ""
    refreshTopBar()
    refreshCrashedTab()
    if window.isKeyWindow { engine.focusPage(of: tab) }
    onRecoveryPageChanged?()
    SheetPlacement.placeAgain(on: window)                           // #1046
  }

  /// Its tabs closed already (contract rule 11). A window the user closed or handed off is already moving out; a
  /// popup the page closed fades out now (0.12 s). Only the close that was asked for archives: a quit or an extension
  /// ending the window while a leave-site prompt is up does not.
  private func engineClosedWindow(_ reason: WindowCloseReason) {
    tabObservation = nil
    windowObservation = nil
    engineHost.onCloseRequested = nil
    engineHost.forward = nil
    let archives = reason == .userClose
    switch phase {
    case .closing(_, let archive):
      phase = .closing(nil, archive: archives ? archive : nil)
      if !animator.isRunning { finishClose() }               // the close motion ended before the engine answered
    case .handingOff(_, let dialog, let held):
      phase = .handingOff(nil, dialog: dialog, heldClose: archives ? held : nil)
    case .flying(_, let dialog, let landing):
      phase = .flying(nil, dialog: dialog, landing: landing)
    case .handedOff(_, let archive):
      phase = .handedOff(nil, archive: archives ? archive : nil)
      if flight == nil {
        finishClose()
      } else {
        window.tellClicksEnd()
        window.orderOut(nil)                                  // closes when the flight's crossfade ends
      }
    case .pending:
      finishClose()
    case .open(_, let held):
      phase = .closing(nil, archive: archives ? held : nil)
      run(.fadeOut) { [weak self] _ in self?.send(.closeMotionEnded) }
    case .closed:
      phase = .closed(nil)
    }
  }

  /// The engine has closed its window by now: every path here waits for `.windowClosed`.
  private func finishClose() {
    if case .closed = phase { return }
    let archive: LittleArktClosedWindow? = switch phase {
    case .closing(_, let archive), .handedOff(_, let archive): archive
    default: nil
    }
    phase = .closed(nil)
    rootView.removeToolTipsInSubtree()                      // a tool tip shown at the close goes with it (#301)
    window.orderOut(nil)
    window.close()
    if let archive { onArchiveClose(archive) }
    onClosed(self)
  }

  // MARK: Close (Cmd-W, close button, Close Window)

  public func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard engineWindow != nil else { return phaseName == .pending || phaseName == .closed }
    requestClose()
    return false
  }

  public func windowWillClose(_ notification: Notification) {
    rootView.removeToolTipsInSubtree()
    flight?.abort(.smallWindowClosing)                        // the page lands in the main window first
    capture.cancel(returnsFocus: false)
    javaScriptDialogs.closeAll()                              // the engine ends the dialog; nothing answers it
    pagePrompts.closeAll()
    infobarStrips.closeAll()
    messageCards.closeAll()
    pageLoading.closeAll()
    fullScreen.close()                                        // after the cards: its end would bring a waiting one
    send(.windowWillClose)
  }

  /// The main menu's Archive Tab (Cmd-W) closes the window and archives its page (KB-080, BH-138).
  @objc public func closeTab(_ sender: Any?) {
    window.performClose(sender)
  }

  /// File > Reopen Closed Tab (Cmd-Shift-T) while a Little Arkt window is key: the last closed Little Arkt window
  /// comes back (#355).
  @objc public func reopenClosedTab(_ sender: Any?) {
    onReopenClosed()
  }

  /// The idle timer closes the window (BH-137): the same close as the user's, archived as idle.
  func closeForIdle() {
    requestClose(idle: true)
  }

  /// Scale 0.97 and fade (`firmFast`), then the engine closes the window. A page that would ask before leaving
  /// (`beforeunload`) is asked at once, without the motion, so its prompt is never on an invisible window.
  /// `withMotion` false asks the engine at once (a hidden window, Close Little Arkt Windows); the page is recorded for
  /// the Archive and Cmd-Shift-T either way.
  func requestClose(idle: Bool = false, withMotion: Bool = true) {
    send(.closeRequested(idle: idle, withMotion: withMotion))
  }

  /// The page and frame of a close the user (or the idle timer) asked for, captured now because the engine has
  /// closed the tab by the time it reports the window closed. Archived (`onArchiveClose`) when the window closes with
  /// `.userClose`; forgotten when a leave-site prompt cancels the close, when Open in moves the page, and when the
  /// window closes for any other reason (a quit, an extension).
  private func beginClose(_ id: EngineWindowID, idle: Bool, withMotion: Bool) {
    let archive = capturedPage(idle: idle)
    if let shownTab, engine.snapshot(of: shownTab)?.wouldHoldClose == true {
      phase = .open(id, heldClose: archive)
      engineHost.onCloseRequested?()
      return
    }
    phase = .closing(id, archive: archive)
    guard withMotion else {
      engineHost.onCloseRequested?()                          // an in-process engine may close at once
      if engineWindow == nil { finishClose() }
      return
    }
    run(.close) { [weak self] _ in self?.send(.closeMotionEnded) }
  }

  private func capturedPage(idle: Bool) -> LittleArktClosedWindow? {
    guard !isPrivate else { return nil }
    return shownTab.flatMap { engine.snapshot(of: $0) }.flatMap { page in
      page.url.map {
        LittleArktClosedWindow(url: $0, title: page.title, frame: window.frame, isIdle: idle, profile: profile)
      }
    }
  }

  /// The idle timer asked for the close that is waiting for the page.
  private var heldCloseIsIdle: Bool {
    if case .open(_, let held?) = phase { held.isIdle } else { false }
  }

  /// The page that is gone if the app quits now (#1070): the one this window still has, or one whose close was asked
  /// for and is not in the Archive yet. Nil for a page that closed itself, that moved to a main window, or that flies
  /// there: it has its Today row already. If the quit closes the page in the air, the flight ends with `.pageClosed`
  /// and the main window archives that row (`cancelReceiving`).
  var pageLostByQuit: LittleArktClosedWindow? {
    let asked: LittleArktClosedWindow?
    switch phase {
    case .open(_, let held), .handingOff(_, _, let held): asked = held
    case .closing(_, let archive), .handedOff(_, let archive): asked = archive
    case .pending, .flying, .closed: return nil
    }
    guard let engineWindow, let shownTab, engine.snapshot(of: shownTab)?.window == engineWindow else { return asked }
    return capturedPage(idle: asked?.isIdle ?? false)
  }

  // MARK: Dock and Window menus (#356)

  /// The window's row in the Dock and Window menus: its page title, else its host.
  var menuTitle: String {
    let url = shownTab.flatMap { engine.snapshot(of: $0)?.url }
    return LittleArktCopy.menuTitle(pageTitle: window.title, host: LittleArktCopy.host(of: url))
  }

  /// A Dock or Window menu row: the window comes forward as key, also from Hide All.
  func bringForward() {
    guard isOpen else { return }
    window.makeKeyAndOrderFront(nil)
    activateApp()
    window.orderFrontRegardless()    // as in `ShellWindowSet.openNewWindow`
  }

  /// Close Little Arkt Windows: the same close as Cmd-W, so the page goes to the Archive and Cmd-Shift-T brings it
  /// back (#355). A hidden window closes without the motion (it would run where nobody sees it), unless its page asks
  /// before leaving: then the window and Arkt come forward first, so the prompt is never hidden or behind another app.
  /// `send` decides what a window that is not open does, as for Cmd-W: one stuck handed off closes too (#902).
  func closeFromMenu() {
    if let shownTab, engine.snapshot(of: shownTab)?.mayAskBeforeClosing == true { bringForward() }
    requestClose(withMotion: window.isVisible)
  }

  // MARK: Open in (Cmd-O, KB-076)

  @objc private func openInAction(_ sender: Any?) { openIn() }

  /// The page moves into the target Space of the main window, as the first Today tab, selected, with its history
  /// and state (BH-136). With an open main window the user can see, the page flies there (`beginFlight`); otherwise
  /// this window fades out (0.12 s), then the tab moves. A close held at a leave-site prompt is forgotten: the page
  /// moves on.
  func openIn(space: SpaceID? = nil) {
    prepareOpenIn(space) { [weak self] in self?.send(.openIn($0, newWindow: false)) }
  }

  /// The chooser's Open in New Window (#356): this window fades out (0.12 s), then the tab moves into a new main
  /// window as its first Today tab, selected. No flight: the window it lands in is not on screen yet.
  func openInNewWindow() {
    prepareOpenIn(nil) { [weak self] in self?.send(.openIn($0, newWindow: true)) }
  }

  /// The fade ended: the page moves, unless the engine closed the window meanwhile (the page closed itself, #881),
  /// then there is nothing to move and the window closes.
  private func commitOpenIn(_ tab: TabID, space: SpaceID?, newWindow: Bool, window: EngineWindowID?,
                            dialog: JavaScriptDialog?, heldClose: LittleArktClosedWindow?) {
    guard window != nil else {
      phase = .handedOff(nil)
      finishClose()
      return
    }
    let spaceName = self.spaceName(space)
    card.releaseContent()                                   // the main window's card takes the page's view
    let moved = newWindow ? onOpenInNewWindow(tab, space, dialog) : onOpenIn(tab, space, dialog)
    if moved {
      // The dialog was adopted by the main window. The engine may have closed the emptied window already.
      handedOff(engineWindow, spaceName: spaceName)
      return
    }
    guard let id = engineWindow else {                      // nothing left to come back to
      phase = .handedOff(nil)
      finishClose()
      return
    }
    phase = .open(id, heldClose: heldClose)                 // a close held at a leave-site prompt still holds
    if let view = engine.contentView(for: tab) { place(view, of: tab) }
    refreshCrashedTab()                                     // #683: a crash during the handoff
    if let dialog { javaScriptDialogs.adopt(dialog) }       // the page stays, so its dialog comes back here
    run(.appear) { _ in }
  }

  private func spaceName(_ space: SpaceID?) -> String? {
    (space.flatMap { id in spaces().first { $0.id == id } } ?? targetSpace())?.title
  }

  private func handedOff(_ id: EngineWindowID?, spaceName: String?) {
    if let shownTab {                                        // the window that has the page took what it asks
      messageCards.release(shownTab)
      pagePrompts.release(shownTab)
    }
    phase = .handedOff(id)
    onRecoveryPageChanged?()
    onHandedOff()
    NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
      .announcement: LittleArktCopy.announcement(spaceName: isPopup ? nil : spaceName),
      .priority: NSAccessibilityPriorityLevel.high.rawValue,
    ])
    if flight == nil, engineWindow == nil { finishClose() }
  }

  // MARK: Open in flight (#352)

  /// Flies the page's snapshot from this card into the open main window's content card, from wherever this window's
  /// motion has the card now (an Open in during the appear picks up its scale and opacity). The row appears in the
  /// main window's sidebar at once (drawn by the flight); the page moves at rest. False when the flight does not
  /// apply: no open main window, one the user cannot see, Reduce Motion, or a row the sidebar refuses.
  private func beginFlight(_ tab: TabID, space: SpaceID?, in id: EngineWindowID) -> Bool {
    guard let destination = flightDestination(), let mainWindow = destination.flightWindow else { return false }
    var conditions = mainWindowConditions(mainWindow)
    conditions.reduceMotion = conditions.reduceMotion || reduceMotion()
    guard conditions.allowsFlight, let target = destination.flightCardFrame else { return false }
    rootView.layoutSubtreeIfNeeded()
    let scene = animator.currentScene
    let source = LittleArktFlightGeometry.visibleCard(card.frame, in: rootView.bounds, scene: scene,
                                                      windowOrigin: window.frame.origin)
    guard let node = destination.beginReceiving(tab, in: space) else { return false }
    let level = NSWindow.Level(rawValue: max(NSWindow.Level.floating.rawValue,
                                             max(window.level.rawValue, mainWindow.level.rawValue) + 1))
    let flight = LittleArktFlight(source: source, scale: scene[.scale], opacity: scene[.opacity], target: target,
                                  span: window.frame.union(mainWindow.frame), level: level,
                                  flavor: ThemeFlavor(appearance: mainWindow.effectiveAppearance))
    flight.drivesDisplayLink = drivesDisplayLink
    let landing = FlightLanding(tab: tab, node: node, destination: destination, spaceName: spaceName(space))
    flight.onStart = { [weak self, weak mainWindow] in
      guard let self else { return }
      self.window.tellClicksEnd()
      self.window.ignoresMouseEvents = true                   // the page underneath is hidden from here on
      self.run(.fadeOut) { _ in }                             // the small frame fades at once (0.12 s)
      mainWindow?.orderFront(nil)                             // the main window comes forward at the start
    }
    flight.onRoom = { [weak destination] room, row in destination?.presentArrival(of: node, room: room, appear: row) }
    flight.onLand = { [weak self] in self?.send(.flightLanded) }
    flight.onAbort = { [weak self] reason in self?.send(.flightAborted(reason)) }
    flight.onFinish = { [weak self] in self?.flightFinished() }
    flight.watchdog = flightWatchdog
    self.flight = flight
    // The panel goes at once; the main window shows it.
    phase = .flying(id, dialog: javaScriptDialogs.release(tab), landing: landing)
    // The task holds the controller only once the snapshot is back: a window closed while the engine is still
    // drawing goes away at once (#817).
    let snapshotSource = snapshotSource
    let engine = engine
    snapshotTask = Task { [weak self] in
      let snapshot: LittleArktSnapshot? = if let snapshotSource {
        await snapshotSource(tab)
      } else {
        await Self.snapshot(of: tab, in: engine)
      }
      self?.flight?.snapshotArrived(snapshot)
    }
    flight.start(on: mainWindow.contentView)
    return true
  }

  /// The page's current frame from the engine, uncapped (`.fullFrame`), decoded off the main actor.
  private static func snapshot(of tab: TabID, in engine: any EngineClient) async -> LittleArktSnapshot? {
    guard let page = await engine.pageImage(of: tab, .fullFrame) else { return nil }
    return await LittleArktSnapshot.decode(page)
  }

  /// At rest: the page moves once, into the main card at its final size; the snapshot stays over it until its
  /// first frame there.
  private func landFlight(_ landing: FlightLanding, dialog: JavaScriptDialog?) {
    snapshotTask?.cancel()
    snapshotTask = nil
    card.releaseContent()                                   // the main window's card takes the page's view
    let destination = landing.destination
    if destination?.finishReceiving(landing.tab, node: landing.node, clearingPrevious: true, dialog: dialog,
                                    question: messageCards.pending[landing.tab],
                                    prompts: pagePrompts.pending(landing.tab)) == true {
      handedOff(engineWindow, spaceName: landing.spaceName)   // the dialog was adopted by the main window
      return
    }
    // The main window went away mid-flight: the page stays here (another window would add a second row for it).
    keepPage(landing, dialog: dialog)
  }

  /// The flight ended early (`LittleArktFlight.abort`). The page lands in the main window without the flight, stays
  /// here when that window is going away, or, when the page closed itself, there is nothing to land.
  private func flightAborted(_ reason: LittleArktFlightAbort, _ landing: FlightLanding, window id: EngineWindowID?,
                             dialog: JavaScriptDialog?) {
    switch reason {
    case .mainWindowClosed:
      snapshotTask?.cancel()
      snapshotTask = nil
      keepPage(landing, dialog: dialog)
    case .pageClosed:
      snapshotTask?.cancel()
      snapshotTask = nil
      landing.destination?.cancelReceiving(landing.tab, node: landing.node)
      phase = .handedOff(id)                                  // the page and its dialog are gone; no appear on it
      if id == nil { finishClose() }
    case .mainWindowMiniaturized, .framesStopped, .appTerminating, .smallWindowClosing, .closeRequested:
      landFlight(landing, dialog: dialog)
    }
  }

  /// The page stays in this window: the row made for it goes, and the window comes back. A window the engine closed
  /// meanwhile has no page to keep; it closes.
  private func keepPage(_ landing: FlightLanding, dialog: JavaScriptDialog?) {
    landing.destination?.cancelReceiving(landing.tab, node: landing.node)
    guard let id = engineWindow else {
      phase = .handedOff(nil)
      if flight == nil { finishClose() }
      return
    }
    phase = .open(id, heldClose: nil)
    window.ignoresMouseEvents = false
    if let view = engine.contentView(for: landing.tab) { place(view, of: landing.tab) }
    refreshCrashedTab()                                     // #683: a crash during the flight
    if let dialog { javaScriptDialogs.adopt(dialog) }       // the page stays, so its dialog comes back here
    run(.appear) { _ in }
  }

  private func flightFinished() {
    flight = nil
    guard case .handedOff(nil, _) = phase else { return }
    finishClose()
  }

  // MARK: Space chooser (Cmd-Opt-O, KB-077)

  @objc func showChooser(_ sender: Any?) {
    guard isOpen else { return }
    let menu = chooserMenu()
    let anchor = topBar.chooserButton
    menu.popUp(positioning: nil, at: Self.menuOrigin(below: anchor), in: anchor)
  }

  /// "Open in", every Space with its swatch (the target one with Cmd-O), "Open in New Window", "Copy Link"
  /// (docs/design/little-arkt.md, Copy).
  func chooserMenu() -> NSMenu {
    let menu = NSMenu(title: LittleArktCopy.chooseSpace)
    menu.delegate = self
    let heading = NSMenuItem(title: LittleArktCopy.chooserHeading, action: nil, keyEquivalent: "")
    heading.isEnabled = false
    menu.addItem(heading)
    let target = targetSpace()?.id
    for space in spaces() {
      let item = NSMenuItem(title: space.title, action: #selector(chooseSpace(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = space.id
      item.image = LittleArktTopBar.swatchImage(space.theme.baseColors)
      if space.id == target {
        item.keyEquivalent = "o"
        item.keyEquivalentModifierMask = .command
      }
      menu.addItem(item)
    }
    menu.addItem(.separator())
    let newWindow = NSMenuItem(title: LittleArktCopy.openInNewWindow, action: #selector(openInNewWindowAction(_:)),
                               keyEquivalent: "")
    newWindow.target = self
    menu.addItem(newWindow)
    menu.addItem(.separator())
    let copy = NSMenuItem(title: LittleArktCopy.copyLink, action: #selector(copyLink(_:)), keyEquivalent: "")
    copy.target = self
    menu.addItem(copy)
    return menu
  }

  @objc private func openInNewWindowAction(_ sender: Any?) { openInNewWindow() }

  /// 4 pt below `view`'s bottom edge, in its own coordinates (a button is flipped).
  static func menuOrigin(below view: NSView) -> NSPoint {
    NSPoint(x: view.bounds.minX, y: view.isFlipped ? view.bounds.maxY + 4 : view.bounds.minY - 4)
  }

  @objc private func chooseSpace(_ sender: NSMenuItem) {
    openIn(space: sender.representedObject as? SpaceID)
  }

  @objc func copyLink(_ sender: Any?) {
    guard let tab = shownTab, let url = engine.snapshot(of: tab)?.url else { return }
    pasteboard.clearContents()
    pasteboard.setString(url.withoutLogin.absoluteString, forType: .string)
  }

  private func handleKeyEquivalent(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
    guard event.charactersIgnoringModifiers?.lowercased() == "o" else { return false }
    switch flags {
    case [.command]:
      openIn()
      return true
    case [.command, .option]:
      showChooser(nil)
      return true
    default:
      return false
    }
  }

  // MARK: Top bar

  /// The host, the lock and the primary action. Called on every URL or page info change and when the main window's
  /// Space may have changed. The lock shows only when the engine says that the connection is secure, as in the address
  /// bars, never for the scheme alone: a page behind a certificate warning is `https` too (#1115).
  func refreshTopBar() {
    let url = shownTab.flatMap { engine.snapshot(of: $0)?.url }
    let info = shownTab.flatMap { engine.siteSettings?.pageInfo(of: $0) }
    let target = targetSpace()
    topBar.configure(host: LittleArktCopy.host(of: url), fullURL: LittleArktCopy.fullAddress(of: url),
                     secure: info?.connection == .secure,
                     securityNote: PageInfoModel.pill(for: info)?.description,
                     mediaUse: shownTab.flatMap { engine.snapshot(of: $0)?.mediaUse } ?? [],
                     openLabel: LittleArktCopy.openLabel(isPopup: isPopup, spaceName: target?.title),
                     openHelp: LittleArktCopy.openHelp(isPopup: isPopup, spaceName: target?.title),
                     accent: !isPopup && !capture.isCapturing, swatch: target?.theme.baseColors ?? [])
  }

  public func windowDidBecomeKey(_ notification: Notification) {
    lastActiveAt = now()
    refreshTopBar()
  }

  public func windowDidResignKey(_ notification: Notification) {
    lastActiveAt = now()
  }

  /// Marks the window in use now (the idle timer's pass while the user is in it).
  func touch() {
    lastActiveAt = now()
  }

  /// Open and showing its page: the idle timer may consider it.
  var isOpenForIdle: Bool { isOpen }

  /// The page plays sound (BH-076), uses a camera, a microphone or a shared screen (#117), would ask before it leaves,
  /// or has open Developer Tools, whose console would go with it (#996): the idle timer leaves the window open.
  var pageKeepsWindowOpen: Bool {
    guard let shownTab, let page = engine.snapshot(of: shownTab) else { return false }
    return page.isPlayingOrRecording || page.mayAskBeforeClosing || engine.dockedTools?.hasOpenTools(shownTab) == true
  }

  public func windowDidEndLiveResize(_ notification: Notification) {
    onResize(window.frame.size)
  }

  // MARK: Motion

  private func run(_ transition: LittleArktTransition, completion: @escaping (Bool) -> Void) {
    lastTransition = transition
    animator.run(LittleArktMotion.targets(for: transition, reduceMotion: reduceMotion()),
                 label: "transition", in: rootView, completion: completion)
  }

  /// Opacity on the window, so the system shadow fades with the content; lift and scale on the content layer. The
  /// window's frame never moves.
  private func present(_ scene: LittleArktScene) {
    guard let layer = rootView.layer else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.transform = LittleArktMotion.transform(for: scene, in: rootView.bounds)
    CATransaction.commit()
    window.alphaValue = CGFloat(min(max(scene[.opacity], 0), 1))
    if scene == .rest { window.invalidateShadow() }
  }

  /// Settles the running transition at once (tests).
  func finishMotion() {
    animator.settleNow()
  }
}

extension LittleArktWindowController: NSMenuItemValidation {
  public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if let enabled = developerCommands.validate(menuItem) { return enabled && window.attachedSheet == nil }    // #630
    switch menuItem.action {
    case #selector(reopenClosedTab(_:)): return canReopenClosed()
    case #selector(capturePage(_:)): return capture.canStart
    case #selector(captureFullPage(_:)): return capture.canCaptureFullPage
    default: return true
    }
  }
}

/// A Little Arkt window closed by the user or the idle timer (#355): its page for the Archive, and its frame for
/// Reopen Closed Tab.
public struct LittleArktClosedWindow: Equatable, Sendable {
  public let url: URL
  public let title: String
  public let frame: CGRect
  /// Closed by the idle timer (BH-137) rather than by the user.
  public let isIdle: Bool
  /// The profile of the page (#610).
  public let profile: EngineProfileID

  public init(url: URL, title: String, frame: CGRect, isIdle: Bool, profile: EngineProfileID = .default) {
    self.url = url
    self.title = title
    self.frame = frame
    self.isIdle = isIdle
    self.profile = profile
  }
}
