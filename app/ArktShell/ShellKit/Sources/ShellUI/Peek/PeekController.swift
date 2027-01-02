import AppKit
import EngineAPI
import Motion
import os

/// One open Peek: a tab with no sidebar row (BH-152) shown over the tab it came from.
public struct PeekSession: Equatable, Sendable {
  public enum Phase: Equatable, Sendable { case opening, open, dragging, closing, expanding }
  public let tab: TabID
  public let source: TabID
  public var url: URL
  /// The clicked link from the card's center, in points; the open grows from it and a close returns to it.
  public var linkOffset: CGVector
  public var phase: Phase
}

/// A Peek kept, hidden, while its source tab is not shown (#348, docs/design/peek.md, Edge cases): its tab stays
/// live with its page, scroll and state, and comes back when the source is shown again. It is not saved and never
/// gets a row. Its page is muted while hidden (#364).
public struct HiddenPeek: Equatable, Sendable {
  public let tab: TabID
  public var url: URL
  public var linkOffset: CGVector
  /// The source's sidebar row, kept for the reopen stack: when the source closes, its row mapping is gone before the
  /// Peek hears of it.
  public var sourceNode: NodeID?
  /// The page's mute before it was hidden: a restore or a close puts it back.
  public var wasMuted: Bool
}

/// How a Peek is closed (BH-149): each keeps the source tab as it was.
public enum PeekCloseKind: Equatable, Sendable {
  /// The Close control.
  case control
  /// A click on the scrim, or on another pane of a split.
  case scrim
  /// Esc or Cmd-W: in place, almost at once.
  case keyboard
  /// A drag released past the threshold.
  case fling(velocity: Double)
}

/// Peek for one shell window (docs/design/peek.md, #313): decides link activations, opens the Peek over the source
/// tab, closes it each way, opens it as a Today tab or adds it to a Split View. The page's view moves into the
/// content card or a pane only at the end, at rest.
@MainActor
public final class PeekController {
  static let logger = Logger(subsystem: ShellSignposts.subsystem, category: "peek")
  unowned let shell: ShellWindowController
  public private(set) var session: PeekSession? {
    didSet {
      // #1197: the covered page's question waits. The end of a session refreshes once its page left (`removeOverlay`).
      guard let session, session.tab != oldValue?.tab || session.phase != oldValue?.phase else { return }
      shell.messageCards.refresh()
      shell.pageLoading.refresh()                               // #1173: its page's line, on the Peek's card
    }
  }
  public private(set) var overlay: PeekOverlayView?
  /// Peeks kept while their source tab is not shown, by source tab: at most one per source (#348).
  public private(set) var hiddenPeeks: [TabID: HiddenPeek] = [:]
  let animator = PeekAnimator(scene: .rest)
  /// Reduce Motion, read when a transition starts. Tests set it.
  var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  /// Settings > Links. The app reads its defaults suite; the default reads the standard defaults.
  public var linkSettings: @MainActor () -> PeekLinkSettings = { PeekLinkSettings(defaults: .standard) }
  /// Accessibility announcements (tests record them).
  var announce: @MainActor (String, NSView) -> Void = { text, element in
    NSAccessibility.post(element: element, notification: .announcementRequested,
                         userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
  }
  /// Moves the VoiceOver focus (tests record it): to the Peek's page when it opens, back to the source page when it
  /// closes (docs/design/peek.md, VoiceOver).
  var moveAccessibilityFocus: @MainActor (NSView) -> Void = { element in
    NSAccessibility.post(element: element, notification: .focusedUIElementChanged)
  }
  /// Its engine windows, one per profile with an open or hidden Peek (#101).
  private var observations: [EngineWindowID: EngineObservation] = [:]
  private var mouseMonitor: Any?
  /// The last left mouse down in the window: where a clicked link probably was.
  private var lastMouseDown: (point: CGPoint, time: TimeInterval)?
  /// The views that recede under the Peek (the source card, a pane card, or the whole split).
  private var receded: [NSView] = []
  /// The Toolbar addresses under the Peek: they fade out as its grabber, which sits on them, fades in (#347).
  private var coveredAddresses: [URLBarView] = []
  /// The views suppressed from accessibility while the Peek is open (the receding ones, so the sidebar stays
  /// reachable).
  private var accessibilitySuppressedSource: [NSView] = []
  private var dragOrigin = 0.0
  /// Source tabs whose last link the engine opens in a new tab itself, with the time it was answered (#345).
  private var engineOpens: [TabID: TimeInterval] = [:]
  /// The sidebar row of the open Peek's source, kept for the reopen stack: when the source closes, its row mapping is
  /// gone before the Peek hears of it.
  private var sourceNode: NodeID?
  /// Notifies the window set after ownership or page metadata changes.
  var onRecoveryPagesChanged: (@MainActor () -> Void)?

  var recoveryTabs: [(TabID, NodeID?)] {
    var tabs = hiddenPeeks.values.map { ($0.tab, $0.sourceNode) }
    if let session { tabs.append((session.tab, sourceNode)) }
    return tabs
  }
  /// The page the Peek `tab` belongs to, whether that Peek is open or hidden; nil when `tab` is no Peek.
  func source(ofPeek tab: TabID) -> TabID? {
    session?.tab == tab ? session?.source : hiddenPeeks.first { $0.value.tab == tab }?.key
  }

  /// The cards that make room while the Peek moves into its pane (#563), each with its pane in its superview.
  private struct Room {
    var card: ContentCardView
    var pane: CGRect
  }
  private var makingRoom: [Room] = []
  /// The Peek the open command bar was asked to edit the address of (Cmd-L, #347).
  private var addressedTab: TabID?
  /// How long after a close starts the "Peek closed" toast comes in (the motion table: after 140 ms). Tests set 0.
  var closedToastDelay: TimeInterval = 0.14
  /// Runs the "Peek closed" toast after `closedToastDelay`. Tests replace it to run the toast by hand.
  var scheduleClosedToast: @MainActor (TimeInterval, @escaping @MainActor @Sendable () -> Void) -> Void = { delay, show in
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { show() }
  }
  /// Bumped by every close and reopen; a toast scheduled by a close shows only if nothing happened since.
  private var closeGeneration = 0

  /// "Peek closed" with "Reopen" and its key, a polite live region (docs/design/peek.md, Close, VoiceOver and Copy).
  public static let closedToast = Toast(text: "Peek closed", actionTitle: "Reopen", shortcut: "\u{2318}Z",
                                        announcement: "Peek closed. Press Command-Z to reopen.", isPolite: true)

  public var isOpen: Bool { session != nil }
  /// The tab of a Peek that covers its source: nil without one, and from the moment it starts to close.
  var tabInFront: TabID? { isClosing ? nil : session?.tab }
  /// A close is running: Reopen turns it around (`reverseClose()`).
  public var isClosing: Bool { session?.phase == .closing }

  init(shell: ShellWindowController) {
    self.shell = shell
    animator.onFrame = { [weak self] scene in self?.present(scene) }
    mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
      MainActor.assumeIsolated { self?.mouseDown(event) }
      return event
    }
  }

  /// The window closed: no monitor, no observation, and no display link left running.
  func invalidate() {
    if animator.isRunning { animator.jump(to: animator.currentScene) }
    if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
    mouseMonitor = nil
    observations = [:]
    overlay?.restoreKeyLoop()
    showSourceInAccessibility()
    hiddenPeeks.removeAll()                                     // their tabs close with the window
  }

  // MARK: - Link activations

  /// The engine asks before it navigates. Answers without calling the engine; a Peek or a new tab opens after the
  /// call returns.
  public func decide(_ activation: EngineLinkActivation) -> EngineLinkDecision {
    let source = activation.sourceTab
    guard source == session?.tab || shownTabs.contains(source) else { return .navigate }
    let point = linkPoint()
    switch PeekRouting.route(activation, section: section(of: source), settings: linkSettings()) {
    case .navigate:
      // A modified click the engine opens itself (Command-Shift: a foreground tab) must not be taken for a
      // `target=_blank` tab of the same source when that tab arrives (#345).
      if activation.disposition != .currentTab { engineOpens[source] = ProcessInfo.processInfo.systemUptime }
      return .navigate
    case .peek:
      DispatchQueue.main.async { [weak self] in self?.open(activation.url, from: source, at: point) }
      return .cancel
    case .newTab:
      DispatchQueue.main.async { [weak self] in self?.openTodayTab(activation.url, from: source) }
      return .cancel
    }
  }

  private var shownTabs: Set<TabID> {
    Set(shell.visibleNodes.compactMap { shell.engineTab(of: $0) } + (shell.currentTab.map { [$0] } ?? []))
  }

  func section(of tab: TabID) -> PeekSourceSection {
    if tab == session?.tab { return .peek }
    guard let node = shell.nodeByTab[tab] else { return .other }
    switch shell.sidebar.section(containing: node) {
    case .pinned?: return .pinned
    case .favorites?: return .favorites
    case .today?: return .today
    default: return .other
    }
  }

  private func mouseDown(_ event: NSEvent) {
    guard event.window === shell.window else { return }
    lastMouseDown = (event.locationInWindow, event.timestamp)
    // A click on another pane of a split closes a Peek that covers only the source pane.
    let root = shell.rootView
    guard let overlay, let geometry = overlay.geometry, session?.phase != .closing, !root.split.isHidden else { return }
    let point = root.convert(event.locationInWindow, from: nil)
    if root.split.frame.contains(point), overlay.hitTest(point) == nil, !geometry.coverage.contains(point) {
      close(.scrim)
    }
  }

  /// The clicked link in root view coordinates, when a click came just before the activation.
  private func linkPoint() -> CGPoint? {
    guard let last = lastMouseDown, ProcessInfo.processInfo.systemUptime - last.time < 2 else { return nil }
    return shell.rootView.convert(last.point, from: nil)
  }

  // MARK: - Open

  /// Opens `url` in a Peek over `source`. A second request for the same source while one is open replaces its URL
  /// without restarting the open.
  public func open(_ url: URL, from source: TabID, at point: CGPoint? = nil) {
    guard shell.window != nil else { return }
    shell.beginPageChange()
    defer { shell.endPageChange() }
    if let session {
      if session.source == source, session.phase == .opening || session.phase == .open {
        shell.engine.navigate(session.tab, to: url)
        self.session?.url = url
        return
      }
      teardown(closingTab: true, remember: true)
    }
    guard let window = shell.ensureEngineWindow(in: shell.slot(ofTab: source)) else { return }
    let tab = shell.engine.createTab(url: url, in: window)
    if !present(tab, url: url, from: source, motion: .open(at: point)) {
      shell.engine.closeTab(tab, mode: .skipUnloadHandlers)
    }
  }

  /// A tab the engine opened on its own from `snapshot.opener` (#345: a `target=_blank` link, `window.open` without
  /// window features) becomes the Peek when the link rules say so: the engine's tab itself, with its page, history and
  /// opener, never a second load. True when it did; the window then adds no row for it.
  func adoptOpenedTab(_ snapshot: TabSnapshot) -> Bool {
    guard shell.window != nil, let source = snapshot.opener, shownTabs.contains(source), source != session?.tab else {
      return false
    }
    if let answered = engineOpens.removeValue(forKey: source),
       ProcessInfo.processInfo.systemUptime - answered < Self.engineOpenWindow { return false }
    let route = PeekRouting.routeOpenedTab(url: snapshot.url, openerURL: shell.engine.snapshot(of: source)?.url,
                                           section: section(of: source), isActive: snapshot.isActive,
                                           settings: linkSettings())
    guard route == .peek, let url = snapshot.url else { return false }
    let point = linkPoint()
    shell.beginPageChange()
    defer { shell.endPageChange() }
    if session != nil { teardown(closingTab: true, remember: true) }
    guard present(snapshot.id, url: url, from: source, motion: .open(at: point)) else { return false }
    Self.logger.notice("peek adopted an engine tab")
    return true
  }

  /// How long a link the engine opens itself is remembered for its source. [I]
  static let engineOpenWindow: TimeInterval = 2

  /// How a Peek comes in.
  private enum Entrance {
    /// A new Peek, travelling from the clicked link (or the card's center).
    case open(at: CGPoint?)
    /// A hidden Peek coming back with its source (#348): the open motion, from the link it was opened from.
    case restore(linkOffset: CGVector)
    /// A closed Peek reopened: at its frame, without the travel, keeping the old link for a later close.
    case reopen(linkOffset: CGVector)
  }

  /// Shows `tab` in a new Peek over `source`. False when the tab has no page to show.
  private func present(_ tab: TabID, url: URL, from source: TabID, motion: Entrance,
                       preservedSourceNode: NodeID? = nil) -> Bool {
    guard let page = shell.engine.contentView(for: tab) else { return false }
    shell.beginPageChange()
    defer { shell.endPageChange() }
    if hiddenPeeks[source] != nil { closeHidden(of: source, withSource: false) }   // one Peek per source
    shell.engine.dockedTools?.setDockingAllowed(false, in: tab)    // #996: a Peek's tools have their own window
    let overlay = makeOverlay()
    overlay.card.mount(page)
    let geometry = overlay.geometry ?? PeekLayout.compute(content: shell.rootView.card.frame)
    let offset: CGVector = switch motion {
    case .open(let point):
      point.map { CGVector(dx: $0.x - geometry.card.midX, dy: $0.y - geometry.card.midY) } ?? .zero
    case .restore(let offset), .reopen(let offset): offset
    }
    session = PeekSession(tab: tab, source: source, url: url, linkOffset: offset, phase: .opening)
    sourceNode = preservedSourceNode ?? shell.nodeByTab[source]
    closeGeneration += 1
    hideSourceFromAccessibility()
    refreshCoveredAddresses()
    refreshSplitControl()
    refreshToolbar()
    shell.refreshPageControls()                                 // Find and zoom act on the Peek's page
    observe()
    let reduce = reduceMotion()
    let transition: PeekTransition
    switch motion {
    case .open, .restore:
      transition = .open
      animator.jump(to: PeekMotion.openStart(linkOffset: offset, reduceMotion: reduce))
    case .reopen:
      transition = .reopen
      animator.jump(to: PeekMotion.reopenStart(reduceMotion: reduce))
    }
    animator.run(PeekMotion.targets(for: transition, reduceMotion: reduce), label: "open", in: overlay) {
      [weak self] done in
      guard done, self?.session?.phase == .opening else { return }
      self?.session?.phase = .open
    }
    shell.activateEngineTab(tab)
    shell.engine.focusPage(of: tab)
    overlay.installKeyLoop(page: page)
    moveAccessibilityFocus(page)
    refreshAccessibility()
    shell.refreshAddress()
    shell.refreshCrashedTabs()                                  // #683: a page that crashed while hidden
    let title = shell.engine.snapshot(of: tab)?.title ?? ""
    announce(title.isEmpty ? "Peek opened" : "Peek opened, \(title)", overlay.card)
    onRecoveryPagesChanged?()
    return true
  }

  private func makeOverlay() -> PeekOverlayView {
    let root = shell.rootView
    let overlay = PeekOverlayView(frame: root.bounds)
    overlay.autoresizingMask = [.width, .height]
    overlay.flavor = shell.toasts.view?.flavor ?? .light
    overlay.geometryProvider = { [weak self] _ in
      self?.refreshCoveredAddresses()                           // a resize can take the Peek from a pane to the split
      return self?.currentGeometry() ?? PeekLayout.compute(content: .zero)
    }
    overlay.onScrimClick = { [weak self] in self?.close(.scrim) }
    overlay.onOpenAsTab = { [weak self] in self?.openAsTab() }
    overlay.onEscape = { [weak self] in _ = self?.handleEscape(in: nil) }
    overlay.card.onCancel = { [weak self] in
      guard let self, self.session != nil else { return false }
      self.close(.keyboard)
      return true
    }
    overlay.closeButton.target = self
    overlay.closeButton.action = #selector(closeControl(_:))
    overlay.expandButton.target = self
    overlay.expandButton.action = #selector(expandControl(_:))
    overlay.splitButton.target = self
    overlay.splitButton.action = #selector(splitControl(_:))
    overlay.dragHandle.onBegan = { [weak self] in self?.dragBegan() }
    overlay.dragHandle.onChanged = { [weak self] offset in self?.dragChanged(offset) }
    overlay.dragHandle.onEnded = { [weak self] offset, velocity in self?.dragEnded(offset, velocity: velocity) }
    let toolbar = overlay.card.toolbar
    shell.wireToolbarActions(toolbar) { [weak self] in self?.session?.tab }
    toolbar.urlBar.onPress = { [weak self] in self?.shell.openLocation(nil) }
    toolbar.urlBar.onToggleToolbar = { [weak self] in self?.shell.toggleToolbar(nil) }
    root.addSubview(overlay, positioned: .below, relativeTo: root.sidebarOverlay)
    self.overlay = overlay
    applyToolbarSetting()
    receded = recedingViews()
    overlay.setGeometry(currentGeometry())
    return overlay
  }

  /// The Peek's geometry now: over the source pane when it is a pane of the shown split at least 600 pt wide.
  func currentGeometry() -> PeekGeometry {
    let root = shell.rootView
    let content = root.card.frame
    let strip = shell.isToolbarVisible ? ContentToolbarView.height : 0
    let pane = root.split.isHidden ? nil : sourcePaneCard().map { root.convert($0.frame, from: root.split) }
    return PeekLayout.compute(content: content, sourcePane: pane, toolbarHeight: strip)
  }

  private func sourcePaneCard() -> ContentCardView? {
    guard let session, let node = shell.nodeByTab[session.source],
          let index = shell.splitState.panes.firstIndex(of: node) else { return nil }
    let cards = shell.rootView.split.paneCards
    return cards.indices.contains(index) ? cards[index] : nil
  }

  private func recedingViews() -> [NSView] {
    let root = shell.rootView
    guard !root.split.isHidden else { return [root.card] }
    let geometry = currentGeometry()
    if let pane = sourcePaneCard(), geometry.coverage != root.card.frame { return [pane] }
    return [root.split]
  }

  /// The source leaves the accessibility tree while the Peek is open (docs/design/peek.md, VoiceOver); the sidebar
  /// stays reachable, and a split keeps its other panes. Read after the session is set, so a wide pane is the pane.
  private func hideSourceFromAccessibility() {
    guard accessibilitySuppressedSource.isEmpty else { return }
    accessibilitySuppressedSource = recedingViews()
    for view in accessibilitySuppressedSource { suppressAccessibility(of: view, true) }
  }

  private func showSourceInAccessibility() {
    for view in accessibilitySuppressedSource { suppressAccessibility(of: view, false) }
    accessibilitySuppressedSource = []
  }

  /// A card, or the split, leaves the accessibility tree while the Peek covers it.
  private func suppressAccessibility(of view: NSView, _ suppressed: Bool) {
    (view as? ContentCardView)?.isAccessibilitySuppressed = suppressed
    (view as? SplitContainerView)?.isAccessibilitySuppressed = suppressed
  }

  // MARK: - Frames

  /// One transaction for the whole frame: each part's own would commit the window's layers again.
  private func present(_ scene: PeekScene) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    overlay?.apply(scene)
    let scale = CGFloat(scene[.recede])
    for view in receded where !makingRoom.contains(where: { $0.card === view }) { setScale(view, scale) }
    presentRoom(progress: CGFloat(scene[.expand]), scale: scale)
    fadeCoveredAddresses(scene)
    CATransaction.commit()
  }

  private func setScale(_ view: NSView, _ scale: CGFloat) {
    guard let layer = view.layer else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.transform = Self.scaling(layer, by: scale)
    CATransaction.commit()
  }

  /// Scale about the layer's center, whatever its anchor point (AppKit uses the origin).
  private static func scaling(_ layer: CALayer, by scale: CGFloat) -> CATransform3D {
    guard scale != 1 else { return CATransform3DIdentity }
    let size = layer.bounds.size
    let dx = size.width / 2 - layer.anchorPoint.x * size.width
    let dy = size.height / 2 - layer.anchorPoint.y * size.height
    var t = CATransform3DMakeTranslation(dx, dy, 0)
    t = CATransform3DScale(t, scale, scale, 1)
    return CATransform3DTranslate(t, -dx, -dy, 0)
  }

  // MARK: Making room (#563)

  /// Draws each card that makes room between its frame and its pane, as far along as the Peek's own mask: a layer
  /// translation and mask, so no page is resized before the split shows.
  private func presentRoom(progress: CGFloat, scale: CGFloat) {
    for room in makingRoom {
      let from = room.card.frame, to = room.pane
      func between(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progress }
      let onItsWay = CGRect(x: between(from.minX, to.minX), y: between(from.minY, to.minY),
                            width: between(from.width, to.width), height: between(from.height, to.height))
      let flipped = room.card.superview?.isFlipped ?? false
      let drawn = SplitReflow.drawnFrame(presenting: onItsWay, in: from, flipped: flipped)
      SplitReflow.present(room.card, in: drawn, cornerRadius: ShellMetrics.standard.cardCornerRadius)
      SplitReflow.presentCloseButton(of: room.card, drawnIn: drawn)
      guard scale != 1, receded.contains(room.card), let layer = room.card.layer else { continue }
      layer.transform = CATransform3DConcat(Self.scaling(layer, by: scale), layer.transform)
    }
  }

  private func beginMakingRoom(_ rooms: [Room]) {
    endMakingRoom()
    makingRoom = rooms
    for room in rooms { room.card.makesRoomForPeek = true }
    let scene = animator.currentScene                           // drawn as it is now, not one frame at rest
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    presentRoom(progress: CGFloat(scene[.expand]), scale: CGFloat(scene[.recede]))
    CATransaction.commit()
  }

  private func endMakingRoom() {
    for room in makingRoom {
      room.card.makesRoomForPeek = false
      SplitReflow.present(room.card, in: nil, cornerRadius: 0)
      SplitReflow.presentCloseButton(of: room.card, drawnIn: nil)
    }
    makingRoom = []
  }

  // MARK: - Toolbar and Cmd-L (#347, BH-151)

  /// The addresses under the Peek now: the source pane's, or every one the Peek covers. Opacity only, so a bar keeps
  /// its accessibility value and its press.
  private func refreshCoveredAddresses() {
    guard session != nil, overlay != nil else { return }
    let covered = recedingViews().flatMap { view in
      ((view as? SplitContainerView)?.paneCards ?? [view as? ContentCardView].compactMap { $0 }).map(\.toolbar.urlBar)
    }
    guard covered != coveredAddresses else { return }
    for bar in coveredAddresses { bar.alphaValue = 1 }
    coveredAddresses = covered
    fadeCoveredAddresses(animator.currentScene)
  }

  private func fadeCoveredAddresses(_ scene: PeekScene) {
    let alpha = 1 - min(max(CGFloat(scene[.grabber]), 0), 1)    // the spring overshoots
    for bar in coveredAddresses { bar.alphaValue = alpha }
  }

  /// Show Toolbar or Show Full URL changed, or the overlay is new: the strip comes or goes at once, as the content
  /// card's does.
  func toolbarSettingDidChange() {
    guard let overlay else { return }
    applyToolbarSetting()
    overlay.setGeometry(currentGeometry())                      // controls inside the card sit below the strip
    overlay.refreshKeyLoop()
  }

  private func applyToolbarSetting() {
    guard let card = overlay?.card else { return }
    card.showsToolbar = shell.isToolbarVisible
    card.toolbar.urlBar.isToolbarVisible = shell.isToolbarVisible
    card.toolbar.urlBar.style = shell.toolbarSetting.showsFullURL ? .full : .host
  }

  /// The strip shows the Peek's address and history. Its site glyph stays off: the page info panel follows the
  /// window's current tab.
  private func refreshToolbar() {
    guard let session, let toolbar = overlay?.card.toolbar else { return }
    let snapshot = shell.engine.snapshot(of: session.tab)
    toolbar.urlBar.url = snapshot?.url ?? session.url
    toolbar.urlBar.mediaUse = snapshot?.mediaUse ?? []
    toolbar.setHistory(canGoBack: snapshot?.canGoBack ?? false, canGoForward: snapshot?.canGoForward ?? false)
  }

  /// Cmd-L: the address to edit while a Peek is open; nil when it is the current tab's.
  func beginAddressEdit() -> URL? {
    addressedTab = addressOverride == nil ? nil : session?.tab
    return addressOverride
  }

  /// Return on an address after Cmd-L: navigates the Peek Cmd-L was pressed for. If that Peek is no longer the open one
  /// (closed, replaced, or hidden with its source), the address opens in a new tab, so no other page takes it. False:
  /// Cmd-L was pressed for the current tab, or the Peek has become it.
  func openFromAddressBar(_ url: URL, isSearch: Bool = false) -> Bool {
    guard let tab = takeAddressedPeek() else { return false }
    if isOpenPeek(tab) {
      shell.engine.navigateFromAddressBar(tab, to: url, isSearch: isSearch)
    } else {
      shell.open(url, inNewTab: true)
    }
    return true
  }

  /// Return on the untouched address (KB-004): reloads the Peek Cmd-L was pressed for, or nothing when it is no longer
  /// open. False: the current tab reloads.
  func reloadFromAddressBar() -> Bool {
    guard let tab = takeAddressedPeek() else { return false }
    if isOpenPeek(tab) { shell.engine.reload(tab) }
    return true
  }

  private func takeAddressedPeek() -> TabID? {
    defer { addressedTab = nil }
    return addressedTab == shell.currentTab ? nil : addressedTab
  }

  private func isOpenPeek(_ tab: TabID) -> Bool { tabInFront == tab }

  // MARK: - Close

  @objc private func closeControl(_ sender: Any?) { close(.control) }
  @objc private func expandControl(_ sender: Any?) { openAsTab() }
  @objc private func splitControl(_ sender: Any?) { addToSplitView() }

  /// Closes the Peek (BH-149). The source tab is left as it was and gets the focus back at once.
  public func close(_ kind: PeekCloseKind) {
    guard var session, let overlay, session.phase != .closing, session.phase != .expanding else { return }
    Self.logger.notice("peek close \(String(describing: kind), privacy: .public)")
    session.phase = .closing
    self.session = session
    let transition: PeekTransition = switch kind {
    case .control, .scrim: .close(linkOffset: session.linkOffset)
    case .keyboard: .closeInPlace
    case .fling(let velocity): .fling(velocity: velocity)
    }
    // The source is back in the accessibility tree before VoiceOver focus moves to its page.
    showSourceInAccessibility()
    shell.refreshPageControls()
    restoreSourceFocus()
    animator.run(targets(for: transition), label: "close", in: overlay) {
      [weak self] done in
      guard done else { return }
      self?.teardown(closingTab: true, remember: true)
    }
    showClosedToast()
  }

  /// "Peek closed" with Reopen, 140 ms into the close (BH-150). It also says, politely, how to reopen.
  private func showClosedToast() {
    closeGeneration += 1
    let generation = closeGeneration
    scheduleClosedToast(closedToastDelay) { [weak self] in
      guard let self, self.closeGeneration == generation, self.session == nil || self.isClosing else { return }
      self.shell.toasts.show(Self.closedToast) { [weak self] in self?.shell.reopenClosed() }
    }
  }

  /// Reopen while the close still runs: the card turns around from where it is, and the tab never closed. True when
  /// a close was running.
  func reverseClose() -> Bool {
    guard let session, session.phase == .closing, let overlay else { return false }
    shell.beginPageChange()
    defer { shell.endPageChange() }
    closeGeneration += 1
    runToRest(in: overlay)
    shell.activateEngineTab(session.tab)
    shell.engine.focusPage(of: session.tab)
    if let page = shell.engine.contentView(for: session.tab) { moveAccessibilityFocus(page) }
    hideSourceFromAccessibility()
    shell.refreshPageControls()
    shell.refreshAddress()
    shell.refreshCrashedTabs()                                  // #683: a crash or a recovery during the close
    return true
  }

  /// Puts a closed Peek back over `source`: its parked copy, history and all, or a new load of its URL without one.
  /// An open Peek closes first (it goes on the stack).
  @discardableResult
  func reopen(_ closed: ClosedPeek, over source: TabID) -> Bool {
    shell.beginPageChange()
    defer { shell.endPageChange() }
    if session != nil { teardown(closingTab: true, remember: true) }
    let slot = shell.slot(ofTab: source)
    if let copy = closed.parked, shell.engine.snapshot(of: copy) != nil, shell.slot(ofTab: copy) === slot,
       present(copy, url: closed.url, from: source, motion: .reopen(linkOffset: closed.linkOffset)) {
      return true
    }
    if let copy = closed.parked { shell.engine.closeTab(copy, mode: .skipUnloadHandlers) }
    guard let window = shell.ensureEngineWindow(in: slot) else { return false }
    let tab = shell.engine.createTab(url: closed.url, in: window)
    guard present(tab, url: closed.url, from: source, motion: .reopen(linkOffset: closed.linkOffset)) else {
      shell.engine.closeTab(tab, mode: .skipUnloadHandlers)
      return false
    }
    return true
  }

  func hideRecoveryTab(_ tab: TabID) {
    if session?.tab == tab { makeWay() }
  }

  func removeRecoveryTab(_ tab: TabID) {
    if session?.tab == tab { teardown(closingTab: true); return }
    if let source = hiddenPeeks.first(where: { $0.value.tab == tab })?.key {
      hiddenPeeks.removeValue(forKey: source)
      shell.engine.closeTab(tab, mode: .skipUnloadHandlers)
      dropObservationIfIdle()
      onRecoveryPagesChanged?()
    }
  }

  private func restoreSourceFocus() {
    guard let session else { return }
    shell.engine.focusPage(of: session.source)
    if let page = shell.engine.contentView(for: session.source) { moveAccessibilityFocus(page) }
  }

  /// Removes the Peek now: the overlay goes, the source stands back up, and the Peek's tab closes unless it moved
  /// into the sidebar. `remember`: the close goes on the window's reopen stack (#346) with a parked copy of the page;
  /// `withSource`: the source's close closed it, and both reopen together.
  func teardown(closingTab: Bool, remember: Bool = false, withSource: Bool = false) {
    guard let session else { return }
    shell.beginPageChange()
    defer { shell.endPageChange() }
    if closingTab, remember {
      let url = shell.engine.snapshot(of: session.tab)?.url ?? session.url
      let closed = ClosedPeek(parked: shell.park(session.tab), sourceNode: sourceNode, url: url,
                              linkOffset: session.linkOffset)
      shell.rememberClosedPeek(closed, withSource: withSource)
    }
    self.session = nil
    sourceNode = nil
    dropObservationIfIdle()
    removeOverlay()
    // First, or the engine picks a neighbour of the closed active tab, and the window follows it there.
    if let current = shell.currentTab { shell.activateEngineTab(current) }
    if closingTab { shell.engine.closeTab(session.tab, mode: .skipUnloadHandlers) }
    shell.refreshAddress()
    onRecoveryPagesChanged?()
  }

  /// The overlay goes and the source stands back up; the page leaves the card but its tab is untouched.
  private func removeOverlay() {
    shell.refreshPageControls()                                 // the find bar and the zoom pill leave the card first
    animator.jump(to: .rest)
    endMakingRoom()
    for view in receded { setScale(view, 1) }
    receded = []
    for bar in coveredAddresses { bar.alphaValue = 1 }
    coveredAddresses = []
    showSourceInAccessibility()
    overlay?.restoreKeyLoop()
    overlay?.card.unmount()
    overlay?.removeFromSuperview()
    overlay = nil
    shell.messageCards.refresh()
    shell.pageLoading.refresh()
  }

  // MARK: - Across tab and Space switches (#348)

  /// What the content area shows changed. A Peek whose source is no longer shown (another tab, Space or an empty
  /// Space) is hidden with its live page; a hidden Peek whose source is shown again comes back. A source that lost its
  /// row mapping (its close, or Tab Handoff to another window), or a private page that closed, takes its Peek with it,
  /// onto the reopen stack.
  func shownTabsDidChange() {
    if let session, session.phase != .expanding, !shownTabs.contains(session.source) {
      let sourceLeft = shell.nodeByTab[session.source] == nil && !shell.privateTabs.contains(session.source)
      if sourceLeft || session.phase == .closing {
        // The source's own close shows its successor before the Peek hears of the close: then both reopen together.
        // A close the user started finishes now rather than over the next tab.
        teardown(closingTab: true, remember: true, withSource: sourceLeft)
      } else {
        hide()
      }
    }
    restoreShownPeek()
  }

  /// Keeps the open Peek, hidden: its tab stays live (page, scroll, history, state) but muted, so a page that plays
  /// is not heard from nowhere (#364); nothing is parked or announced, and the shown tab takes the engine's
  /// activation back.
  private func hide() {
    guard let session else { return }
    shell.beginPageChange()
    defer { shell.endPageChange() }
    Self.logger.notice("peek hidden")
    let wasMuted = shell.engine.snapshot(of: session.tab)?.isMuted ?? false
    hiddenPeeks[session.source] = HiddenPeek(tab: session.tab, url: session.url, linkOffset: session.linkOffset,
                                             sourceNode: sourceNode, wasMuted: wasMuted)
    if !wasMuted { shell.engine.setMuted(session.tab, muted: true) }
    self.session = nil
    sourceNode = nil
    removeOverlay()
    if let current = shell.currentTab { shell.activateEngineTab(current) }
    shell.refreshAddress()
  }

  /// An open Peek of another source than `source` hides, or finishes its close. One on its way into a tab or a pane
  /// goes on.
  func makeWay(for source: TabID) {
    if session?.source != source { makeWay() }
  }

  private func makeWay() {
    guard let session, session.phase != .expanding else { return }
    if session.phase == .closing { teardown(closingTab: true, remember: true) } else { hide() }
  }

  /// Brings back the hidden Peek of a shown tab, the current tab's first, with the open motion (a fade under Reduce
  /// Motion). One Peek shows at a time; another shown pane's hidden Peek waits for its pane to become the only one.
  private func restoreShownPeek() {
    guard session == nil, !hiddenPeeks.isEmpty else { return }
    let shown = (shell.currentTab.map { [$0] } ?? []) + shell.visibleNodes.compactMap { shell.engineTab(of: $0) }
    guard let source = shown.first(where: { hiddenPeeks[$0] != nil }),
          let hidden = hiddenPeeks.removeValue(forKey: source) else { return }
    if shell.engine.snapshot(of: hidden.tab) != nil,
       present(hidden.tab, url: hidden.url, from: source, motion: .restore(linkOffset: hidden.linkOffset),
               preservedSourceNode: hidden.sourceNode) {
      if !hidden.wasMuted { shell.engine.setMuted(hidden.tab, muted: false) }
      Self.logger.notice("peek restored")
      return
    }
    shell.engine.closeTab(hidden.tab, mode: .skipUnloadHandlers)
    dropObservationIfIdle()
    onRecoveryPagesChanged?()
  }

  /// Tab Handoff (#300) is moving `source`'s page to another window: its hidden Peek does not go with it; it closes
  /// here and goes on this window's reopen stack. (A shown Peek closes the same way, when the content area drops
  /// the source.)
  func sourceWillLeave(_ source: TabID) {
    if hiddenPeeks[source] != nil { closeHidden(of: source, withSource: false) }
  }

  /// Closes `source`'s hidden Peek and puts it on the reopen stack with a parked copy. `withSource`: the source's
  /// close closed it, and both reopen together.
  private func closeHidden(of source: TabID, withSource: Bool) {
    guard let hidden = hiddenPeeks.removeValue(forKey: source) else { return }
    Self.logger.notice("peek hidden closed (withSource \(withSource, privacy: .public))")
    let url = shell.engine.snapshot(of: hidden.tab)?.url ?? hidden.url
    let closed = ClosedPeek(parked: shell.park(hidden.tab), sourceNode: hidden.sourceNode, url: url,
                            linkOffset: hidden.linkOffset)
    shell.rememberClosedPeek(closed, withSource: withSource)
    shell.engine.closeTab(hidden.tab, mode: .skipUnloadHandlers)
    dropObservationIfIdle()
    onRecoveryPagesChanged?()
  }

  /// Engine events about hidden Peeks. True when `event` was about one.
  private func handleHidden(_ event: EngineEvent) -> Bool {
    guard case .tabClosed(let tab, let reason) = event else { return false }
    if let source = hiddenPeeks.first(where: { $0.value.tab == tab })?.key {
      // The hidden page closed itself (or with its window): nothing to bring back.
      hiddenPeeks[source] = nil
      dropObservationIfIdle()
      onRecoveryPagesChanged?()
      return true
    }
    guard hiddenPeeks[tab] != nil else { return false }
    switch reason {
    case .windowClosing, .appTerminating:
      hiddenPeeks[tab] = nil                                    // the Peek's tab closes with the window
      dropObservationIfIdle()
      onRecoveryPagesChanged?()
    case .client, .page, .extension:
      closeHidden(of: tab, withSource: true)                    // the source went: both reopen together (#378)
    }
    return true
  }

  // MARK: - Keys

  /// An Esc the page did not use (the engine's unhandled key path, or the responder chain): closes the Peek when the
  /// focus is in it. True when it did.
  public func handleEscape(in tab: TabID?) -> Bool {
    Self.logger.notice("peek unhandled Esc (\(tab == nil ? "no tab" : "tab", privacy: .public))")
    guard let session, session.phase != .closing, let overlay else { return false }
    if let tab, tab != session.tab { return false }
    if tab == nil {
      guard let responder = shell.window?.firstResponder as? NSView, responder.isDescendant(of: overlay.card) else {
        return false
      }
    }
    if session.phase == .expanding { turnBack() } else { close(.keyboard) }
    return true
  }

  // MARK: - Drag (GS-022)

  private func dragBegan() {
    guard var session, session.phase == .open || session.phase == .opening || session.phase == .dragging,
          overlay?.isExpanded == false else { return }
    dragOrigin = animator.currentScene[.cardY]
    session.phase = .dragging
    self.session = session
    animator.jump(to: animator.currentScene)
  }

  private func dragChanged(_ offset: Double) {
    guard session?.phase == .dragging else { return }
    animator.jump(to: PeekMotion.dragScene(offset: dragOrigin + offset, reduceMotion: reduceMotion()))
  }

  private func dragEnded(_ offset: Double, velocity: Double) {
    guard var session, session.phase == .dragging, let overlay else { return }
    let total = dragOrigin + offset
    if PeekMotion.releaseDismisses(offset: total, velocity: velocity) {
      session.phase = .open
      self.session = session
      close(.fling(velocity: velocity))
      return
    }
    session.phase = .open
    self.session = session
    animator.run(PeekMotion.targets(for: .snapBack(velocity: velocity), reduceMotion: reduceMotion()),
                 label: "snapback", in: overlay)
  }

  // MARK: - Open as Tab (Cmd-O, BH-148, KB-076)

  /// The Peek becomes a Today tab at the top of Today in the source's Space, selected, with its history. In a blank or
  /// incognito window it becomes a private page instead (#1203); past the cap it stays a Peek, and the toast says why.
  public func openAsTab() {
    guard let session, let overlay, session.phase == .open || session.phase == .opening else { return }
    if shell.isPrivateWindow, shell.privatePageOrder.isFull { return shell.showPrivatePageCapToast() }
    let target = shell.rootView.card.frame
    guard canExpand(overlay, into: target) else { return }
    expand(into: target, overlay: overlay) { [weak self] in self?.commitAsTab() }
  }

  /// While an earlier expand turns back, only the same one can take over: another would have to jump to its own mask.
  private func canExpand(_ overlay: PeekOverlayView, into target: CGRect) -> Bool {
    !overlay.isExpanded || overlay.expandTarget == target
  }

  /// Esc while the Peek moves into its tab or pane: it comes back from where it is, and nothing was added.
  private func turnBack() {
    guard let overlay else { return }
    runToRest(in: overlay)
    shownTabsDidChange()                                        // both look away while it expands: another tab may
    shell.refreshCrashedTabs()                                  // show by now, or the page crashed on the way
  }

  /// From wherever the springs are to an open Peek.
  private func runToRest(in overlay: PeekOverlayView) {
    session?.phase = .opening
    animator.run(targets(for: .open), label: "open", in: overlay) { [weak self] done in
      guard done, let self, self.session?.phase == .opening else { return }
      self.overlay?.endExpand()
      self.endMakingRoom()
      self.present(self.animator.currentScene)                  // the source stays set back under the open Peek
      self.session?.phase = .open
    }
  }

  /// The motion table's targets; a card on its way into a tab or a pane also gets its mask back.
  private func targets(for transition: PeekTransition) -> [PeekTarget] {
    let back = overlay?.isExpanded == true ? [PeekTarget(.expand, 0, SpringPreset.firmSlow.parameters)] : []
    return PeekMotion.targets(for: transition, reduceMotion: reduceMotion()) + back
  }

  private func expand(into target: CGRect, overlay: PeekOverlayView, commit: @escaping @MainActor () -> Void) {
    session?.phase = .expanding
    let reduce = reduceMotion()
    if !reduce { overlay.beginExpand(to: target) }
    animator.run(PeekMotion.targets(for: .expand, reduceMotion: reduce), label: "expand", in: overlay) { done in
      guard done else { return }
      commit()
    }
  }

  private func commitAsTab() {
    guard let session else { return }
    shell.beginPageChange()
    defer { shell.endPageChange() }
    if shell.isPrivateWindow {
      let isFull = shell.privatePageOrder.isFull              // a page may have opened during the motion
      teardown(closingTab: isFull)
      if isFull { return shell.showPrivatePageCapToast() }
      shell.showAsPrivatePage(session.tab)
      fadeInContent()
      return
    }
    let (url, title) = pageInfo(session)
    let sourceNode = shell.nodeByTab[session.source]
    // From a Favorite: the user may have gone to a Space with another profile while the card moved (#101).
    let ofItsProfile = shell.engineProfile(ofTab: session.tab).flatMap {
      shell.sidebarController.space(for: $0.rawValue)
    }
    guard let space = sourceNode.flatMap({ shell.sidebar.spaceID(containing: $0) }) ?? ofItsProfile
      ?? shell.currentSpace ?? shell.createSpace() else {
      teardown(closingTab: true)
      return
    }
    do {
      let node = try shell.sidebar.addTab(url: url, title: title, in: .today(space), at: 0)   // BH-079 top
      adopt(session.tab, as: node)
      teardown(closingTab: false)
      shell.activate(node: node)
      fadeInContent()
    } catch {
      shell.onError?(.addTab, error)
      teardown(closingTab: true)
    }
  }

  /// Reduce Motion: the content takes the page while the Peek is faded out, then fades in.
  private func fadeInContent() {
    guard reduceMotion(), let layer = shell.rootView.showsSplit ? shell.rootView.split.layer
      : shell.rootView.card.layer else { return }
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 0
    fade.toValue = 1
    fade.duration = FadeDuration.slow
    fade.timingFunction = MotionCurve.strongEaseOut.timingFunction
    layer.add(fade, forKey: "peekFadeIn")
  }

  private func adopt(_ tab: TabID, as node: NodeID) {
    shell.tabsByNode[node] = tab
    shell.nodeByTab[tab] = node
    shell.sidebarController.markLoaded(node: node)
    if let snapshot = shell.engine.snapshot(of: tab) { shell.showAudio(of: snapshot, in: node) }   // #364
    shell.saveTabHistory(of: node)                                                                   // #612
  }

  private func pageInfo(_ session: PeekSession) -> (URL, String) {
    let snapshot = shell.engine.snapshot(of: session.tab)
    let url = snapshot?.url ?? session.url
    let title = snapshot.map(\.title).flatMap { $0.isEmpty ? nil : $0 } ?? HostDisplay.savedTitle(for: url)
    return (url, title)
  }

  // MARK: - Add to Split View (BH-117, BH-148)

  /// The split the source is a pane of is full (BH-116): the control is disabled with "Split View is full".
  public var isSplitFull: Bool {
    guard let session, let node = shell.nodeByTab[session.source],
          case .split(let split)? = shell.sidebar.parent(of: node) else { return false }
    return shell.sidebar.children(of: .split(split)).count >= SplitLayoutInfo.maximumPanes
  }

  private func refreshSplitControl() {
    guard let overlay else { return }
    let full = isSplitFull
    overlay.splitButton.isEnabled = !full && session.flatMap { shell.nodeByTab[$0.source] } != nil
    overlay.splitButton.toolTip = full ? "Split View is full" : "Add to Split View"
    let sourceTitle = session.flatMap { shell.engine.snapshot(of: $0.source)?.title } ?? ""
    overlay.splitButton.setAccessibilityHelpWithCell(full ? "Split View is full"
      : sourceTitle.isEmpty ? "Adds this page next to the current tab" : "Adds this page next to \(sourceTitle)")
  }

  /// The source and the Peek become a Split View, the Peek on the right with the focus; a source already in a split
  /// with room gets the Peek as the pane after it.
  public func addToSplitView() {
    guard let session, let overlay, session.phase == .open || session.phase == .opening, !isSplitFull,
          let sourceNode = shell.nodeByTab[session.source] else { return }
    let (target, index, rooms) = splitTarget(for: sourceNode)
    guard canExpand(overlay, into: target) else { return }
    if !reduceMotion() { beginMakingRoom(rooms) }
    expand(into: target, overlay: overlay) { [weak self] in self?.commitToSplit(sourceNode: sourceNode, index: index) }
  }

  /// Where the new pane will be (equal shares, as the split edit makes them), its index, and where the cards shown now
  /// go.
  private func splitTarget(for sourceNode: NodeID) -> (CGRect, Int, [Room]) {
    let root = shell.rootView
    let container = root.split
    let scale = shell.window?.backingScaleFactor ?? 2
    if case .split(let split)? = shell.sidebar.parent(of: sourceNode), case .split(_, let layout)? =
      shell.sidebar.node(split), !container.isHidden {
      let panes = shell.sidebar.children(of: .split(split))
      let index = (panes.firstIndex(of: sourceNode) ?? panes.count - 1) + 1
      let frames = SplitLayout.frames(in: container.bounds, axis: SplitLayout.axis(for: layout.orientation),
                                      factors: SplitLayout.equalShares(panes.count + 1), gap: container.gap,
                                      scale: scale)
      let others = frames.panes.enumerated().filter { $0.offset != index }.map(\.element)
      return (root.convert(frames.panes[index], from: container), index,
              zip(container.paneCards, others).map { Room(card: $0, pane: $1) })
    }
    let frames = SplitLayout.frames(in: root.card.bounds, axis: .sideBySide, factors: [0.5, 0.5],
                                    gap: container.gap, scale: scale)
    return (root.convert(frames.panes[1], from: root.card), 1,
            [Room(card: root.card, pane: root.convert(frames.panes[0], from: root.card))])
  }

  private func commitToSplit(sourceNode: NodeID, index: Int) {
    guard let session else { return }
    shell.beginPageChange()
    defer { shell.endPageChange() }
    let (url, title) = pageInfo(session)
    do {
      let added = try shell.sidebar.addToSplit(.new(url: url, title: title), target: sourceNode, at: index,
                                               orientation: .horizontal)
      adopt(session.tab, as: added.pane)
      teardown(closingTab: false)
      shell.activate(node: added.pane)
      fadeInContent()
    } catch {
      shell.onError?(.addPane, error)
      teardown(closingTab: true)
    }
  }

  // MARK: - New Today tab (BH-146, Shift-click inside a Peek)

  /// The Peek gives way to the new tab and closes like any other: Reopen Closed Tab brings it back.
  private func openTodayTab(_ url: URL, from source: TabID) {
    if shell.isPrivateWindow {                                // #1203: a private page; past the cap the Peek stays
      if session != nil, !shell.privatePageOrder.isFull { teardown(closingTab: true, remember: true) }
      return shell.openPrivately(url, inNewPage: true)
    }
    let node = shell.nodeByTab[source] ?? session.flatMap { shell.nodeByTab[$0.source] }
    guard let space = node.flatMap({ shell.sidebar.spaceID(containing: $0) }) ?? shell.currentSpace else { return }
    shell.beginPageChange()
    defer { shell.endPageChange() }
    if session != nil { teardown(closingTab: true, remember: true) }
    do {
      let created = try shell.sidebar.addTab(url: url, title: HostDisplay.savedTitle(for: url), in: .today(space),
                                             at: 0)
      shell.activate(node: created)
    } catch {
      shell.onError?(.addTab, error)
    }
  }

  // MARK: - Engine events

  /// Observes the engine window of the open Peek's source while a Peek is open or hidden. The ones the engine closed
  /// go; the others may still have a hidden Peek.
  private func observe() {
    guard let source = session?.source, let window = shell.slot(ofTab: source).window else { return }
    let open = shell.engineWindows
    observations = observations.filter { open.contains($0.key) }
    guard observations[window] == nil else { return }
    observations[window] = shell.engine.observe(window: window) { [weak self] event in self?.handle(event) }
  }

  private func dropObservationIfIdle() {
    guard session == nil, hiddenPeeks.isEmpty else { return }
    observations = [:]
  }

  private func handle(_ event: EngineEvent) {
    switch event {
    case .urlChanged(let tab, _), .titleChanged(let tab, _):
      if hiddenPeeks.values.contains(where: { $0.tab == tab }) { onRecoveryPagesChanged?() }
    default: break
    }
    if handleHidden(event) { return }
    guard let session else { return }
    switch event {
    case .tabClosed(let tab, _) where tab == session.tab:
      // The page closed itself: the Peek goes at once, with nothing to reopen.
      teardown(closingTab: false)
    case .tabClosed(let tab, let reason) where tab == session.source:
      switch reason {
      case .windowClosing, .appTerminating:
        teardown(closingTab: false)                             // its tab closes with the window: no copy to reopen
      case .client, .page, .extension:
        // The source went: the Peek goes with it, and both reopen together (#346).
        teardown(closingTab: true, remember: true, withSource: true)
      }
    case .urlChanged(let tab, let url) where tab == session.tab:
      if let url { self.session?.url = url }
      refreshToolbar()
      shell.refreshAddress()
      onRecoveryPagesChanged?()
    case .historyChanged(let tab, _, _) where tab == session.tab:
      refreshToolbar()
    case .titleChanged(let tab, _) where tab == session.tab:
      refreshAccessibility()
      onRecoveryPagesChanged?()
    default:
      break
    }
  }

  /// The sidebar's URL bar shows the Peek's URL while it is open (KB-013, KB-014 and Cmd-L act on it).
  var addressOverride: URL? {
    guard let session, let tab = tabInFront else { return nil }
    return shell.engine.snapshot(of: tab)?.url ?? session.url
  }

  private func refreshAccessibility() {
    guard let session, let overlay else { return }
    let title = shell.engine.snapshot(of: session.tab)?.title ?? ""
    overlay.card.setAccessibilityLabel(title.isEmpty ? "Peek" : "Peek, \(title)")
  }
}
