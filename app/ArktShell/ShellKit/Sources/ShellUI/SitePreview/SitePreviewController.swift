import AppKit
import EngineAPI

/// One window's previews of pinned sites and Favorites (#650, BH-030, GS-020; design/previews/README.md): resting on
/// the row or tile of a supported site whose page is open shows a card beside the sidebar. The card is made from that
/// open page only: its reader's items, else a picture of the page. Nothing is loaded, woken or sent for it; without
/// either there is no card.
@MainActor
final class SitePreviewController {
  /// The menu item and VoiceOver's action on a row or tile.
  static let actionTitle = "Show Preview"
  static let hoverDelay: TimeInterval = 0.5
  /// How long the card waits after the pointer left the row and the card.
  static let leaveGrace: TimeInterval = 0.15
  /// The next row reached this soon after the last one shows its card without the delay.
  static let moveWindow: TimeInterval = 0.3

  /// A node that can show a card now: its site and its open page.
  struct Subject: Equatable {
    var site: SitePreviewSite
    var tab: TabID
  }

  enum Content {
    case items(SitePreviewItems)
    /// `isLive`: the tab was on screen, so the picture is what it shows now. A hidden tab's is its last drawn frame.
    case picture(LittleArktSnapshot, isLive: Bool)
  }

  private(set) lazy var view: SitePreviewView = {
    let view = SitePreviewView(frame: .zero)
    view.onPointerInside = { [weak self] inside in self?.pointerInCardChanged(inside) }
    view.onChoose = { [weak self] item in self?.choose(item) }
    view.onEscape = { [weak self] in self?.hide(animated: true, returningFocus: true) }
    view.onFocusLost = { [weak self] in self?.focusLost() }
    return view
  }()

  /// Nil for a node without a card: another site, a page that is not open, a private window, or switched off.
  var subject: @MainActor (NodeID) -> Subject? = { _ in nil }
  /// Runs the site's reader in its open page; nil when the engine cannot or the page has no answer.
  var read: @MainActor (Subject) async -> String? = { _ in nil }
  var picture: @MainActor (Subject) async -> LittleArktSnapshot? = { _ in nil }
  var isOnScreen: @MainActor (Subject) -> Bool = { _ in false }
  /// A pointer opens cards in the key window only, so mail does not appear while the user works in another app.
  lazy var isKeyWindow: @MainActor () -> Bool = { [weak self] in self?.host()?.window?.isKeyWindow == true }
  /// The view the card joins (the window's root view) and the frame of the row or tile in it, reaching to the
  /// sidebar's trailing edge.
  var host: @MainActor () -> NSView? = { nil }
  var anchor: @MainActor (NodeID) -> NSRect? = { _ in nil }
  var icon: @MainActor (NodeID) -> NSImage? = { _ in nil }
  var flavor: @MainActor () -> ThemeFlavor = { .light }
  var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  var now: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  /// The tab opens, on the item's own address when there is one.
  var onOpen: (@MainActor (NodeID, URL?) -> Void)?
  /// The card came or went: a sidebar shown by the pointer stays out while it is there.
  var onChange: (@MainActor (Bool) -> Void)?
  /// The keyboard goes back to the row or tile the card was opened from.
  var returnFocus: (@MainActor (NodeID) -> Void)?

  private(set) var shownNode: NodeID?
  private var shownItems: [SitePreviewItems.Item] = []
  private var hoveredNode: NodeID?
  private var pointerInCard = false
  /// Opened with the keyboard or VoiceOver: the card has the keyboard, and the pointer does not close it.
  private(set) var hasKeyboard = false
  /// When the pointer left the row or card of a shown preview.
  private var leftAt: TimeInterval?
  private var timer: Timer?
  private var pendingAction: (@MainActor () -> Void)?
  private var pendingNode: NodeID?
  private(set) var loading: Task<Void, Never>?
  private var loadingNode: NodeID?
  private var escapeMonitor: Any?

  // MARK: Hover

  /// The pointer entered or left a tab's row or tile.
  func hoverChanged(_ node: NodeID, hovered: Bool) {
    guard !hasKeyboard else { return }
    if hovered {
      hoveredNode = node
      cancelPending()
      guard shownNode != node else { return }                     // back on the row before the grace ran out
      guard subject(node) != nil else {
        if shownNode != nil { scheduleLeave() }
        return
      }
      let isMoving = shownNode != nil || leftAt.map { now() - $0 <= Self.moveWindow } ?? false
      if isMoving { return load(node, withKeyboard: false) }
      pendingNode = node
      schedule(after: Self.hoverDelay) { [weak self] in
        guard let self, self.hoveredNode == node else { return }
        self.load(node, withKeyboard: false)
      }
    } else {
      if hoveredNode == node { hoveredNode = nil }
      if pendingNode == node || loadingNode == node { cancelPending() }
      if shownNode == node { leftAt = now() }
      if shownNode != nil, hoveredNode == nil, !pointerInCard { scheduleLeave() }
    }
  }

  func pointerInCardChanged(_ inside: Bool) {
    guard !inside || shownNode != nil else { return }             // entered while the card fades away
    pointerInCard = inside
    guard shownNode != nil, !hasKeyboard else { return }
    if inside {
      cancelPending()
    } else if hoveredNode != shownNode {
      leftAt = now()
      if loadingNode == nil { scheduleLeave() }
    }
  }

  /// Runs the pending show or close now (tests; the timer calls it too).
  func firePendingTimer() {
    timer?.invalidate()
    timer = nil
    pendingNode = nil
    let action = pendingAction
    pendingAction = nil
    action?()
  }

  private func scheduleLeave() {
    schedule(after: Self.leaveGrace) { [weak self] in
      guard let self, !self.pointerInCard, self.hoveredNode != self.shownNode else { return }
      self.hide(animated: true)
    }
  }

  private func schedule(after delay: TimeInterval, _ action: @escaping @MainActor () -> Void) {
    timer?.invalidate()
    pendingAction = action
    timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.firePendingTimer() }
    }
  }

  private func cancelPending() {
    timer?.invalidate()
    timer = nil
    pendingAction = nil
    pendingNode = nil
    loading?.cancel()
    loading = nil
    loadingNode = nil
  }

  // MARK: Show and hide

  /// Show Preview from the menu, its key or VoiceOver: the card opens with the keyboard in it. False when `node` can
  /// show none.
  @discardableResult
  func showWithKeyboard(_ node: NodeID) -> Bool {
    guard subject(node) != nil else { return false }
    cancelPending()
    load(node, withKeyboard: true)
    return true
  }

  private func load(_ node: NodeID, withKeyboard: Bool) {
    guard let subject = subject(node), withKeyboard || isKeyWindow() else { return }
    loading?.cancel()
    loadingNode = node
    loading = Task { [weak self] in
      let content = await self?.content(for: subject)
      guard let self, !Task.isCancelled else { return }
      self.loading = nil
      self.loadingNode = nil
      // The page can have closed, moved to another site or been switched off meanwhile.
      guard self.subject(node) == subject,
            withKeyboard || (self.hoveredNode == node && self.isKeyWindow()) else { return }
      guard let content else { return self.hide(animated: true) }
      self.show(content, of: node, site: subject.site, withKeyboard: withKeyboard)
    }
  }

  /// The picture is asked for together with the reader, so a reader without an answer costs no second wait. The rows
  /// win; the picture is dropped then. A pointer that moved on cancels the load: the engine is asked for nothing more.
  private func content(for subject: Subject) async -> Content? {
    guard !Task.isCancelled else { return nil }                       // the next row took over before this one began
    let wasOnScreen = isOnScreen(subject)
    let shot = Task { [picture] () -> LittleArktSnapshot? in          // not `async let`, which the rows would wait for
      guard !Task.isCancelled else { return nil }
      return await picture(subject)
    }
    defer { shot.cancel() }
    return await withTaskCancellationHandler {
      if subject.site.script != nil, let reply = await read(subject),
         let items = SitePreviewItems(json: reply, site: subject.site) { return .items(items) }
      guard !Task.isCancelled, let image = await shot.value else { return nil }
      return .picture(image, isLive: wasOnScreen && isOnScreen(subject))
    } onCancel: {
      shot.cancel()
    }
  }

  private func show(_ content: Content, of node: NodeID, site: SitePreviewSite, withKeyboard: Bool) {
    guard let host = host(), let window = host.window, let anchor = anchor(node) else { return hide(animated: false) }
    let wasShown = shownNode != nil
    if !wasShown {
      pointerInCard = false
      // A popover the user opened is not closed by a pointer that rests on a row.
      guard withKeyboard || !OpenPopover.isOpen(in: window) else { return }
      OpenPopover.willOpen(self, in: window) { [weak self] in self?.hide(animated: true) }
    }
    let old = view.frame
    shownNode = node
    leftAt = nil
    if case .items(let items) = content { shownItems = items.items } else { shownItems = [] }
    if view.superview !== host { host.addSubview(view, positioned: .above, relativeTo: nil) }
    let height = SitePreviewView.height(of: content, kind: site.kind)
    let frame = Self.frame(height: height, anchor: anchor, in: host.bounds)
    view.show(content, kind: site.kind, icon: icon(node), flavor: flavor(), frame: frame)
    if wasShown {
      view.animateMove(from: old, reduceMotion: reduceMotion())
    } else {
      view.animateIn(reduceMotion: reduceMotion())
      watchEscape(in: window)
      OpenPopover.didOpen(self, view: view)                       // above the page's questions and messages (#1197)
      onChange?(true)
    }
    if withKeyboard {
      hasKeyboard = true
      window.makeFirstResponder(view)
      NSAccessibility.post(element: view, notification: .layoutChanged, userInfo: [.uiElements: [view]])
    }
  }

  /// 8 beside the sidebar, its top level with the row; kept inside the window, over the page's leading edge or even
  /// the sidebar when the window is narrow.
  static func frame(height: CGFloat, anchor: NSRect, in bounds: NSRect) -> NSRect {
    let gap: CGFloat = 8, width = SitePreviewView.width
    let x = max(min(anchor.maxX + gap, bounds.maxX - width - gap), bounds.minX)
    let y = max(min(anchor.minY, bounds.maxY - height - gap), bounds.minY)
    return NSRect(x: x, y: y, width: width, height: height)
  }

  /// The keyboard went elsewhere: a click, or another window's sheet.
  private func focusLost() {
    guard hasKeyboard else { return }
    hasKeyboard = false                                           // it is gone already, nothing to give back
    hide(animated: true)
  }

  /// Closes the card and forgets what was about to open.
  func hide(animated: Bool, returningFocus: Bool = false) {
    cancelPending()
    guard let node = shownNode else { return }
    let hadKeyboard = hasKeyboard
    shownNode = nil                                               // first: giving up the keyboard comes back here
    shownItems = []
    hasKeyboard = false
    pointerInCard = false
    if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
    escapeMonitor = nil
    let view = self.view
    if hadKeyboard {
      if returningFocus { returnFocus?(node) }
      if let window = view.window, window.firstResponder === view { window.makeFirstResponder(nil) }
    }
    OpenPopover.didClose(self)
    view.animateOut(animated: animated && view.window != nil) { [weak self] in
      guard self?.shownNode == nil else { return }                // shown again meanwhile
      view.removeFromSuperview()
      view.clear()                                                // no mail stays in memory
    }
    onChange?(false)
  }

  /// A card opened by the pointer does not take the keyboard, so its Esc is caught on the way to the page.
  private func watchEscape(in window: NSWindow) {
    escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
      guard event.window === window, self?.takesKey(event) == true else { return event }
      return nil
    }
  }

  /// Esc closes a card opened by the pointer; every other key is the page's.
  func takesKey(_ event: NSEvent) -> Bool {
    guard shownNode != nil, !hasKeyboard, event.keyCode == 53,
          event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]) else { return false }
    hide(animated: true)
    return true
  }

  /// Closes the card of a page that closed, left its site or was switched off.
  func recheck() {
    guard let shownNode, subject(shownNode) == nil else { return }
    hide(animated: true)
  }

  // MARK: Choosing

  /// A row, or with nil the header or the picture.
  private func choose(_ index: Int?) {
    guard let node = shownNode else { return }
    let url = index.flatMap { shownItems.indices.contains($0) ? shownItems[$0].url : nil }
    leftAt = nil
    hide(animated: true)
    guard subject(node) != nil else { return }                    // its page closed while the card was open
    onOpen?(node, url)
  }
}
