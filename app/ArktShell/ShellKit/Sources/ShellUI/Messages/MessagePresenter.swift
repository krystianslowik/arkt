import AppKit
import EngineAPI

/// Shows what each page's site or the browser asks and says (#1197): permission questions, and the infobars once the
/// engine reserves no height for them (`showsInfobars`). One panel per page, in the pane that asked, while the page is
/// on screen in this window. The engine ends a question on its own (a navigation, the tab hidden or closing, the site
/// withdrawing it) and asks again for a tab that comes back; an end answers nothing. Nothing shows while the page is in
/// HTML fullscreen, or while a full screen hint names a site; it waits.
@MainActor
public final class MessagePresenter {
  /// Until its next build (not before 2027-01-06) the engine reserves a strip's height per infobar; then infobars are
  /// cards.
  static let engineReservesNoHeight = InfobarMetrics.rowHeight == 0

  private let engine: any EngineClient
  let host: AnchoredPanelHost
  private let anchor: @MainActor (TabID) -> NSView?
  private let showsInfobars: Bool
  private var retryScheduled = false
  private var popoverObserver: (any NSObjectProtocol)?
  private(set) var queues: [TabID: MessageQueue] = [:]
  /// What was announced; a panel made again for the same things says nothing.
  private var seen: [TabID: Set<MessageQueue.Card.ID>] = [:]

  /// The last thing said about a card that nothing can be chosen in.
  private var saidStop: [TabID: String] = [:]
  /// What the user did in cards that went away without an answer, until their prompts are over.
  private var setAside: [PagePromptID: PagePromptDraft] = [:]

  /// The page's infobar strip, which the card stands below (`stand(below:)`).
  private weak var strips: InfobarPresenter?
  /// The height of the infobar strip over a page.
  var stripHeight: @MainActor (TabID) -> CGFloat = { _ in 0 }
  /// Whether the find bar is over this page now.
  var findBarShows: @MainActor (TabID) -> Bool = { _ in false }
  /// The page's dialog that is up: it lies above the cards.
  var dialogAbove: @MainActor (TabID) -> NSWindow? = { _ in nil }
  /// The page's view where that is not what the panel points at (beside docked Developer Tools, #996).
  var page: (@MainActor (TabID) -> NSView?)?
  /// A hint names the site that took the screen or the pointer (#613). A card could lie over that name, and the page
  /// picks the moment it asks: every card of the window waits, and `refresh()` brings it once the hint is gone.
  var isSiteHintUp: @MainActor () -> Bool = { false }
  /// The answer to a card of `show(_:of:)`, and what else its buttons do.
  var onPromptAnswer: @MainActor (PagePromptID, TabID, PagePromptAnswer) -> Void = { _, _, _ in }
  var onPromptAction: @MainActor (PagePromptID, PagePromptView.Action) -> Void = { _, _ in }
  /// A card of `show(_:of:)` is the one on screen, for the first time.
  var onPromptShown: @MainActor (PagePrompt) -> Void = { _ in }
  /// What each page was told macOS blocks, in any window: once, after that its page info says it.
  var systemBlocks = SystemBlockNotices.shared
  public var focusPage: (@MainActor (TabID) -> Void)?
  /// As `InfobarPresenter.showSiteControls`.
  var showSiteControls: (@MainActor (TabID) -> Void)?
  /// Tab went past an end of the panel.
  public var focusPageAtEdge: (@MainActor (TabID, PageFocusEdge) -> Void)?
  /// Handed to each panel. Tests set them.
  var reduceMotion: (@MainActor () -> Bool)?
  var clock: (@MainActor () -> TimeInterval)?
  var isOnScreen: (@MainActor () -> Bool)?
  var announce: @MainActor (NSPanel, String, NSAccessibilityPriorityLevel) -> Void = { panel, message, priority in
    NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [
      .announcement: message, .priority: priority.rawValue,
    ])
  }

  /// `anchor` returns the view of a tab that is on screen in this window, nil for one that is not.
  init(engine: any EngineClient, showsInfobars: Bool = MessagePresenter.engineReservesNoHeight,
       anchor: @escaping @MainActor (TabID) -> NSView?,
       windowIsVisible: @escaping @MainActor (NSWindow) -> Bool = { $0.isVisible }) {
    self.engine = engine
    self.anchor = anchor
    self.showsInfobars = showsInfobars
    host = AnchoredPanelHost(anchor: anchor, windowIsVisible: windowIsVisible)
    host.refresh = { [weak self] in self?.refresh() }
    host.topInset = { [weak self] tab in
      guard let self else { return 0 }
      let width = self.anchor(tab)?.bounds.width ?? 0
      return stripHeight(tab) + (findBarShows(tab) ? MessageMetrics.findBarInset(pageWidth: width) : 0)
    }
    popoverObserver = NotificationCenter.default.addObserver(forName: OpenPopover.didChange, object: nil, queue: nil) {
      [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        for tab in self.queues.keys { self.panel(for: tab)?.updateVisibility() }
      }
    }
  }

  isolated deinit {
    if let popoverObserver { NotificationCenter.default.removeObserver(popoverObserver) }
  }

  func panel(for tab: TabID) -> MessagePanel? { host.anyPanel(for: tab) as? MessagePanel }

  /// The unanswered question of each tab.
  public var pending: [TabID: PermissionRequest] { queues.compactMapValues(\.question) }

  /// Takes the question of a page that moves here, before it moves. The engine ends it with the move and asks again
  /// here; one it keeps is answered from here.
  func adopt(_ question: PermissionRequest) { change(question.tab) { $0.question = question } }

  /// Lets go of everything of a page that moves to another window. The panel goes; nothing here answers the question.
  @discardableResult
  func release(_ tab: TabID) -> PermissionRequest? {
    let queue = queues.removeValue(forKey: tab)
    // A card that is still up does not go along; the other window may say it again.
    systemBlocks.told[tab]?.subtract(queue?.systemBlocks.map(\.kind) ?? [])
    seen[tab] = nil
    host.dismiss(tab)
    forgetEnded()
    return queue?.question
  }

  public func handle(_ event: EngineEvent) {
    switch event {
    case .permissionRequested(let request):
      change(request.tab) { $0.question = request }
    case .permissionEnded(let tab, let id):
      guard queues[tab]?.question?.id == id else { return }
      change(tab) { $0.question = nil }
    case .infobarsChanged(let tab, let list) where showsInfobars:
      change(tab) { $0.setInfobars(list) }
    case .tabFullscreenChanged(let tab, _):
      guard queues[tab] != nil else { return }
      present(tab)
      scheduleRetryIfNeeded()
    case .tabClosed(let tab, _):
      systemBlocks.told[tab] = nil
    case .urlChanged(let tab, let url):
      guard let blocks = queues[tab]?.systemBlocks, blocks.contains(where: { $0.page?.host() != url?.host() }) else {
        return
      }
      change(tab) { $0.systemBlocks = [] }
    default:
      break
    }
  }

  /// What the page asks for as cards, all of them (`PagePromptPresenter` keeps them).
  func show(_ prompts: [PagePrompt], of tab: TabID) {
    if queues[tab]?.prompts ?? [] != prompts { change(tab) { $0.prompts = prompts } }
  }

  private func change(_ tab: TabID, keyboard: Bool = true, _ body: (inout MessageQueue) -> Void) {
    var queue = queues[tab] ?? MessageQueue()
    body(&queue)
    queues[tab] = queue.isEmpty ? nil : queue
    let there = Set((queue.cards + queue.statusLines.map(MessageQueue.Card.message)).map(\.id))
    seen[tab] = seen[tab]?.intersection(there)
    if queue.isEmpty {
      seen[tab] = nil
      host.dismiss(tab, keyboard: keyboard)
    } else {
      present(tab)
      scheduleRetryIfNeeded()
    }
    forgetEnded()
  }

  private func forgetEnded() {
    let open = Set(queues.values.flatMap { $0.prompts.map(\.id) })
    setAside = setAside.filter { open.contains($0.key) }
    saidStop = saidStop.filter { queues[$0.key] != nil }
  }

  /// Shows the panels of pages that came on screen and moves those whose page moved.
  public func refresh() {
    host.beginRefresh()
    for tab in queues.keys { present(tab) }
  }

  /// The window finished a layout pass: a question that found no page view to point at tries again.
  public func layoutDidFinish() { host.layoutDidFinish() }

  /// A question that comes before its tab has a page view tries once more on the next turn (a new tab's view is placed
  /// within the same turn), then falls back to the layout and frame callbacks.
  private func scheduleRetryIfNeeded() {
    guard host.retryOnLayout, !retryScheduled else { return }
    retryScheduled = true
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.retryScheduled = false
        if self.host.retryOnLayout { self.refresh() }
      }
    }
  }

  /// Takes every panel down without answering, as the window goes away. Nothing shows here again.
  public func closeAll() {
    queues = [:]
    seen = [:]
    host.dismissAll()
    forgetEnded()
  }

  // MARK: Keyboard

  /// The card stands below the page's infobar strip, so Tab goes strip, card, page and Shift-Tab the other way (#930).
  func stand(below strips: InfobarPresenter) {
    self.strips = strips
    stripHeight = { [weak strips] tab in strips?.height(of: tab) ?? 0 }
    focusPageAtEdge = { [weak self] tab, edge in
      if edge == .last, self?.strips?.strip(for: tab)?.focusKeyboard(at: .last) == true { return }
      self?.engine.focusPage(of: tab, at: edge)
    }
    strips.focusPageAtEdge = { [weak self] tab, edge in
      if edge == .first, self?.focusCard(of: tab, at: .first) == true { return }
      self?.engine.focusPage(of: tab, at: edge)
    }
  }

  /// Tab out of a page goes to what stands over it.
  func focus(leaving view: NSView, reverse: Bool) -> Bool {
    let strip = { [strips] in strips?.focusStrip(leaving: view, reverse: reverse) == true }
    return reverse ? focusCard(leaving: view, reverse: true) || strip()
      : strip() || focusCard(leaving: view, reverse: false)
  }

  /// An F6 the page did not use puts the keyboard in what waits over that page: the card, else the infobar strip
  /// (#478); false when it shows neither.
  func focus(with event: NSEvent, in tab: TabID?, holding responder: NSResponder?) -> Bool {
    guard InfobarPanel.isStripShortcut(event) else { return false }
    return focusCard(of: tab, holding: responder) || strips?.focusStrip(of: tab, holding: responder) == true
  }

  /// F6 from the page `tab`, or, when the engine did not name it, from the page that holds `responder`.
  func focusCard(of tab: TabID?, holding responder: NSResponder?) -> Bool {
    guard let target = tab ?? (responder as? NSView).flatMap(tabOfPage) else { return false }
    return panel(for: target)?.focusKeyboard() ?? false
  }

  /// Tab past the last element of the page `view` is in, or Shift-Tab before its first.
  func focusCard(leaving view: NSView, reverse: Bool) -> Bool {
    guard let target = tabOfPage(view) else { return false }
    return focusCard(of: target, at: reverse ? .last : .first)
  }

  func focusCard(of tab: TabID, at edge: PageFocusEdge) -> Bool { panel(for: tab)?.focusKeyboard(at: edge) ?? false }

  private func tabOfPage(_ view: NSView) -> TabID? {
    queues.keys.first { tab in (page?(tab) ?? anchor(tab)).map(view.isDescendant(of:)) ?? false }
  }

  // MARK: Showing

  private func isFullscreen(_ tab: TabID) -> Bool { engine.snapshot(of: tab)?.isTabFullscreen == true }

  private func present(_ tab: TabID) {
    guard let queue = queues[tab] else { return }
    guard !isFullscreen(tab), !isSiteHintUp() else { return host.dismiss(tab) }
    let pageWidth = anchor(tab)?.bounds.width ?? 0
    let statusWidth = MessageMetrics.statusWidth(pageWidth: pageWidth, findBar: findBarShows(tab))
    if let panel = panel(for: tab) {
      if pageWidth > 0 { panel.statusWidth = statusWidth }
      panel.update(queue)
    }
    host.place(tab, maxWidth: MessageMetrics.cardWidth) { width in
      let panel = MessagePanel(queue: queue, width: width, statusWidth: statusWidth, setAside: setAside)
      panel.onSetAside = { [weak self] draft in self?.setAside[draft.prompt.id] = draft }
      if let reduceMotion { panel.reduceMotion = reduceMotion }
      if let clock { panel.clock = clock }
      if let isOnScreen { panel.isOnScreen = isOnScreen }
      panel.onChoice = { [weak self] request, choice in self?.answered(tab, request, choice) }
      panel.onAction = { [weak self] infobar, action in self?.engine.act(on: infobar.id, action: action) }
      panel.onPromptAnswer = { [weak self] card, answer in self?.answered(tab, card, answer) }
      panel.onPromptAction = { [weak self] card, action in self?.perform(tab, card, action) }
      panel.onSiteControls = { [weak self] infobar in self?.showSiteControls?(infobar.tab) }
      panel.onKeyboardExit = { [weak self] edge in
        guard let self, anchor(tab) != nil else { return }
        if let edge, let focusPageAtEdge { focusPageAtEdge(tab, edge) } else { focusPage?(tab) }
      }
      return panel
    } show: { [weak self] panel, window, _, frame in
      panel.show(over: window, anchoredTo: frame, below: self?.dialogAbove(tab))
    }
    announceNew(tab)
  }

  /// Status lines and the card on screen, each once; a waiting one when its turn comes.
  private func announceNew(_ tab: TabID) {
    guard let panel = panel(for: tab) else { return }
    let up = panel.queue.statusLines.map(MessageQueue.Card.message) + panel.queue.cards.prefix(1)
    let stop = MessagePanel.spokenStop(panel.queue.cards.first)
    defer { saidStop[tab] = stop }
    if let stop, stop != saidStop[tab], let card = panel.queue.cards.first, seen[tab]?.contains(card.id) == true {
      announce(panel.panel, stop, .high)
    }
    for card in up where seen[tab]?.contains(card.id) != true {
      seen[tab, default: []].insert(card.id)
      if case .prompt(let prompt) = card { onPromptShown(prompt) }
      let priority: NSAccessibilityPriorityLevel = if case .message = card { .medium } else { .high }
      let text = [MessagePanel.spoken(card), MessagePanel.spokenStop(card)].compactMap { $0 }.joined(separator: ". ")
      announce(panel.panel, text, priority)
    }
  }

  private func answered(_ tab: TabID, _ request: PermissionRequest, _ choice: PermissionChoice) {
    guard queues[tab]?.question?.id == request.id else { return }
    let keyboard = choice == .dismiss || NSApp.currentEvent?.type == .keyDown
    let blocks = choice == .allow || choice == .allowThisTime ? newBlocks(tab, request) : []
    change(tab, keyboard: keyboard) {
      $0.question = nil
      $0.systemBlocks += blocks
    }
    engine.respond(toPermission: request.id, choice: choice)
  }

  // MARK: What macOS blocks (#133)

  private func newBlocks(_ tab: TabID, _ request: PermissionRequest) -> [MessageQueue.SystemBlock] {
    let told = systemBlocks.told[tab] ?? []
    let kinds = request.kinds.filter { kind in
      !told.contains(kind) && PagePromptContent(systemBlocks: kind, for: request.origin) != nil
        && engine.pagePrompts?.systemPermission(for: kind) == .blocked
    }
    if !kinds.isEmpty { systemBlocks.told[tab, default: []].formUnion(kinds) }
    let page = engine.snapshot(of: tab)?.url
    return kinds.map { MessageQueue.SystemBlock(kind: $0, origin: request.origin, page: page) }
  }

  private func end(_ tab: TabID, block kind: PermissionKind) {
    change(tab, keyboard: NSApp.currentEvent?.type == .keyDown) { $0.systemBlocks.removeAll { $0.kind == kind } }
  }

  private func answered(_ tab: TabID, _ card: MessageQueue.Card.ID, _ answer: PagePromptAnswer) {
    switch card {
    case .prompt(let id): onPromptAnswer(id, tab, answer)
    case .systemBlock(let kind): end(tab, block: kind)
    case .question, .message: break
    }
  }

  private func perform(_ tab: TabID, _ card: MessageQueue.Card.ID, _ action: PagePromptView.Action) {
    switch card {
    case .prompt(let id): onPromptAction(id, action)
    case .systemBlock(let kind):
      end(tab, block: kind)
      engine.pagePrompts?.openSystemSettings(for: kind)
    case .question, .message: break
    }
  }
}

/// What each page was told macOS blocks since Arkt started; a page keeps it when it moves to another window.
@MainActor
final class SystemBlockNotices {
  static let shared = SystemBlockNotices()
  var told: [TabID: Set<PermissionKind>] = [:]
}
