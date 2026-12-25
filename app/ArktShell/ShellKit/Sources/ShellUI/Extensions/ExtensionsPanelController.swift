import AppKit
import Carbon.HIToolbox
import EngineAPI

/// One window's Extensions panel (#595, design/extensions direction C): a 316 pt panel over the page, its left edge
/// 12 pt in from the sidebar's and 8 pt above the bottom bar, opened and closed by the Extensions button. Height
/// follows the content, capped by the window (the list then scrolls with a faded edge). Esc closes it and gives the
/// keyboard back to the button; a mouse down in the browser window outside the panel and the button closes it.
/// Clicks in other windows leave it up: clicking a row runs the extension's action anchored to that row, and the
/// engine draws the popup in a window of its own, which must not take its anchor away.
///
/// Every change goes to the engine (`EngineExtensions`); the panel shows what the engine reports back through
/// `.extensionActionsChanged`, so pin state and order are the profile's.
@MainActor
public final class ExtensionsPanelController: NSObject {
  private weak var extensions: (any EngineExtensions)?
  private weak var button: ExtensionsButton?
  private let engineWindow: @MainActor () -> EngineWindowID?
  private(set) var panel: DialogWindow?
  private(set) var contentView: ExtensionsPanelView?
  private let container = ExtensionsPanelContainer(frame: .zero)
  private var monitor: Any?
  /// Reduce Motion, read when the panel opens and for each drag (tests set it).
  var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  /// Manage Extensions... (nil) and the context menu's Manage Extension... (the extension's id): Settings,
  /// Extensions, on that extension's row when one is named (#600).
  public var onManage: (@MainActor (_ extensionID: String?) -> Void)?
  /// Browse the Web Store, the empty state's one action.
  public var onBrowseWebStore: (@MainActor () -> Void)?
  /// The context menu's Remove from Arkt...: the window sets it to `presentRemoveSheet(for:)` (#720). While it is nil
  /// the item is disabled.
  public var onRemove: (@MainActor (ExtensionAction) -> Void)?
  /// The remove sheet while it is up.
  public private(set) var removeSheet: ExtensionRemoveSheet?
  /// The last context menu a row showed, and the extension it is about.
  private weak var contextMenu: NSMenu?
  private var contextMenuExtensionID: String?
  /// Cmd-E (KB-047): the running hold, and the app's event monitor and resign-active observer, live from
  /// `startCycleRouting()` until the window closes.
  private var cycle = PinnedExtensionCycle()
  private var cycleMonitor: Any?
  private var cycleResignObserver: (any NSObjectProtocol)?
  /// The view a Cmd-E popup anchors to. The window sets it: the Extensions button while the sidebar shows.
  var cycleAnchor: @MainActor () -> NSView? = { nil }
  /// Whether the window lets Cmd-E through at all; the window sets it (not while the first run covers it).
  var cycleAllowed: @MainActor () -> Bool = { true }

  /// Whether the browser window is incognito, where no pin can change (#917); the window sets it.
  var isPrivateWindow: @MainActor () -> Bool = { false }

  public var isShown: Bool { panel?.isVisible == true }

  init(extensions: any EngineExtensions, button: ExtensionsButton,
       engineWindow: @escaping @MainActor () -> EngineWindowID?) {
    self.extensions = extensions
    self.button = button
    self.engineWindow = engineWindow
    super.init()
    container.onAppearanceChange = { [weak self] in self?.restyleContainer() }
    button.target = self
    button.action = #selector(buttonPressed(_:))
  }

  isolated deinit {
    if let monitor { NSEvent.removeMonitor(monitor) }
    if let cycleMonitor { NSEvent.removeMonitor(cycleMonitor) }
    if let cycleResignObserver { NotificationCenter.default.removeObserver(cycleResignObserver) }
  }

  private var actions: [ExtensionAction] {
    guard let extensions, let window = engineWindow() else { return [] }
    return extensions.extensionActions(in: window)
  }

  private var model: ExtensionsPanelModel { ExtensionsPanelModel(actions: actions, isPrivate: isPrivateWindow()) }

  // MARK: Cmd-E (KB-047, #599)

  static let cycleKey = ReservedKeys([.init(keyCode: kVK_ANSI_E, character: "e", modifiers: .command)])

  var isCyclingPinnedExtensions: Bool { cycle.isRunning }

  /// Cmd-E is Arkt's, and active, only while an extension is pinned (maintainer, #599): otherwise the page keeps it.
  /// No popup opens while a sheet is up on the browser window or the first run covers it.
  var canCyclePinnedExtensions: Bool {
    cycleAllowed() && button?.window?.attachedSheet == nil && actions.contains { $0.isPinned }
  }

  /// The app's event monitor, for this window's whole life. The engine makes each popup the key window, so a tap
  /// while the popup is key never reaches the browser window: the later taps of a hold, its Command release, and the
  /// first tap of the next hold while the last popup is still open. The browser window's own first taps come through
  /// `ShellWindow.keyEquivalentHandler`.
  func startCycleRouting() {
    guard cycleMonitor == nil else { return }
    cycleMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
      let consumed = MainActor.assumeIsolated { self?.handleCycleEvent(event) == true }
      return consumed ? nil : event
    }
    // Command released while Arkt is not active (Cmd-Tab away mid-hold) is never seen.
    cycleResignObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.endCycle() } }
  }

  /// The window closes: the hold ends and the monitor goes.
  func stopCycleRouting() {
    endCycle()
    if let cycleMonitor { NSEvent.removeMonitor(cycleMonitor); self.cycleMonitor = nil }
    if let cycleResignObserver {
      NotificationCenter.default.removeObserver(cycleResignObserver)
      self.cycleResignObserver = nil
    }
  }

  /// A Cmd-E tap: opens the next pinned extension's popup, in pin order, wrapping. The engine closes the open popup
  /// when the next one opens; the Command release leaves the last one open.
  func cyclePinnedExtensions() {
    guard canCyclePinnedExtensions, let extensions, let window = engineWindow(), let anchor = cycleAnchor() else {
      return endCycle()
    }
    let pinned = extensions.extensionActions(in: window).filter(\.isPinned).map(\.id)
    guard let id = cycle.next(in: pinned) else { return endCycle() }
    extensions.runExtensionAction(id, in: window, anchor: anchor)
  }

  /// The router: true when the event is this window's Cmd-E and goes no further. A held E repeats nothing.
  /// - During a hold: a tap in the browser window or a window hanging off it (the engine's popup) steps the cycle. A
  ///   key without Command means the release went unseen (menu tracking), and a tap in any other window (Little Arkt,
  ///   Settings, another browser window) belongs there: both end the hold and pass the event on.
  /// - With no hold: a tap in a window hanging off this one (the last popup, still key) starts a hold, while an
  ///   extension is pinned; otherwise the key goes on to that window.
  func handleCycleEvent(_ event: NSEvent) -> Bool {
    guard cycle.isRunning else {
      guard event.type == .keyDown, Self.cycleKey.matches(event), let window = event.window,
            window !== button?.window, isThisWindowOrItsChild(window), canCyclePinnedExtensions else { return false }
      if !event.isARepeat { cyclePinnedExtensions() }
      return true
    }
    guard event.modifierFlags.contains(.command) else {
      endCycle()
      return false
    }
    guard event.type == .keyDown, Self.cycleKey.matches(event) else { return false }
    guard isThisWindowOrItsChild(event.window) else {
      endCycle()
      return false
    }
    if !event.isARepeat { cyclePinnedExtensions() }
    return true
  }

  /// Nil (an event with no window), the browser window, or a window whose parent chain reaches it (the engine's
  /// popup).
  private func isThisWindowOrItsChild(_ window: NSWindow?) -> Bool {
    guard let own = button?.window else { return false }
    var current = window
    while let candidate = current {
      if candidate === own { return true }
      current = candidate.parent
    }
    return window == nil
  }

  /// Command went up, the window closes, or the hold went stale.
  func endCycle() { cycle.end() }

  // MARK: Opening

  @objc private func buttonPressed(_ sender: Any?) {
    // Space or Return on the focused button: the keyboard goes into the first row.
    if isShown { hide(keyboard: false) } else { show(fromKeyboard: NSApp.currentEvent?.type == .keyDown) }
  }

  /// Opens the panel. `fromKeyboard`: the first row (or Browse the Web Store) takes the focus; from a click nothing
  /// does, so no focus ring shows until Tab.
  func show(fromKeyboard: Bool = false) {
    guard !isShown, let button, let parent = button.window else { return }
    let view = ExtensionsPanelView(frame: .zero)
    view.reduceMotion = { [weak self] in self?.reduceMotion() ?? false }
    view.increaseContrast = { [weak self] in self?.increaseContrast() ?? false }
    view.scheduleSettleTimeout = { [weak self] delay, action in
      (self?.schedule ?? ExtensionsPanelController.defaultSchedule)(delay, action)
    }
    wire(view)
    contentView = view
    view.reload(model)
    let window = DialogWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                              defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = true
    window.becomesKeyOnlyIfNeeded = false
    window.autorecalculatesKeyViewLoop = true
    window.appearance = parent.appearance             // a child window does not inherit the browser window's
    window.setAccessibilitySubrole(.dialog)
    window.setAccessibilityLabel("Extensions")
    container.wantsLayer = true
    container.layer?.cornerRadius = ExtensionsPanelMetrics.corner
    container.layer?.cornerCurve = .continuous
    container.layer?.masksToBounds = true
    container.layer?.borderWidth = 0.5
    view.autoresizingMask = [.width, .height]
    container.subviews.forEach { $0.removeFromSuperview() }
    container.addSubview(view)
    window.contentView = container
    window.onEscape = { [weak self] in self?.hide(keyboard: true); return true }
    panel = window
    restyleContainer()
    place(window, view: view, in: parent, anchoredTo: button)
    parent.addChildWindow(window, ordered: .above)
    window.orderFront(nil)
    window.makeKey()                                  // Tab enters the rows; no ring until the keyboard is used
    if fromKeyboard {
      if let first = view.displayedRowIDs.first.flatMap(view.row(for:)) {
        window.makeFirstResponder(first.runButton)
      } else if view.state == .empty {
        window.makeFirstResponder(view.browseButton)
      }
    }
    button.isOpen = true
    installMonitor()
    playAppearance()
  }

  func hide(keyboard: Bool) {
    guard let window = panel else { return }
    if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    panel = nil
    contentView = nil
    button?.isOpen = false
    let leave = { @MainActor in
      window.parent?.removeChildWindow(window)
      window.orderOut(nil)
    }
    if keyboard || reduceMotion() || window.parent == nil {
      leave()
    } else {
      NSAnimationContext.runAnimationGroup({ context in
        context.duration = ExtensionsPanelMotion.exitDuration
        window.animator().alphaValue = 0
      }, completionHandler: { MainActor.assumeIsolated { leave() } })
    }
    if keyboard { button?.window?.makeFirstResponder(button) }
  }

  /// The engine changed the window's actions (a pin, a move, an install, the active tab): the open panel follows.
  /// The engine window went away (the window closes or waits for its next page): the panel closes instead of showing
  /// the empty state.
  func refresh() {
    closeRemoveSheetIfGone()
    closeContextMenuIfGone()
    guard let view = contentView, let window = panel, let button, let parent = button.window else { return }
    guard engineWindow() != nil else { hide(keyboard: false); return }
    view.reload(model)
    place(window, view: view, in: parent, anchoredTo: button)
  }

  // MARK: Remove from Arkt... (#720)

  /// Asks before removing `action`'s extension: the panel closes and the remove sheet hangs from the panel's window,
  /// which it never blocks for other windows. Remove uninstalls through the engine with the Report abuse state, naming
  /// the panel's engine window so a report page opens there (#721); Cancel and Escape do nothing. Nothing happens while
  /// a sheet is already up on the window, for an extension the user may not uninstall, or for one that is gone.
  public func presentRemoveSheet(for action: ExtensionAction) {
    guard action.canUninstall, isListed(action.extensionID), removeSheet == nil, let parent = button?.window,
          parent.attachedSheet == nil else { return }
    hide(keyboard: false)
    let sheet = ExtensionRemoveSheet(action: action)
    let extensionID = sheet.extensionID              // not the sheet: it owns this closure
    sheet.onFinish = { [weak self] reportAbuse in
      guard let self else { return }
      self.removeSheet = nil
      guard let reportAbuse else { return }
      self.extensions?.uninstallExtension(extensionID, reportAbuse: reportAbuse, in: self.engineWindow())
    }
    removeSheet = sheet
    sheet.begin(on: parent)
  }

  /// The extension the sheet asks about went away (removed elsewhere, or the engine window closed): the sheet closes
  /// without a call.
  private func closeRemoveSheetIfGone() {
    guard let sheet = removeSheet, !isListed(sheet.extensionID) else { return }
    closeRemoveSheet()
  }

  /// The same for an open context menu: nothing in it can act any more (#1182).
  private func closeContextMenuIfGone() {
    guard let menu = contextMenu, let id = contextMenuExtensionID, !isListed(id) else { return }
    menu.cancelTracking()
  }

  /// Whether the engine window lists the extension; false without an engine window.
  private func isListed(_ extensionID: String) -> Bool { actions.contains { $0.extensionID == extensionID } }

  /// Closes the remove sheet, if it is up, without a call.
  func closeRemoveSheet() {
    let sheet = removeSheet
    removeSheet = nil
    sheet?.dismiss()
  }

  /// The browser window resized: the panel keeps its place above the bar and its height cap.
  func windowDidResize() {
    guard let view = contentView, let window = panel, let button, let parent = button.window else { return }
    place(window, view: view, in: parent, anchoredTo: button)
  }

  /// The sidebar was hidden or resized. Hidden, the button is gone, so the panel goes too; resized, it moves along.
  func sidebarDidChange(isVisible: Bool) {
    guard isShown else { return }
    if isVisible { windowDidResize() } else { hide(keyboard: false) }
  }

  /// The window enters full screen: its frame and the sidebar move, so the panel closes.
  func windowWillEnterFullScreen() { hide(keyboard: false) }

  /// Increase Contrast, read on each reload (tests set it).
  var increaseContrast: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
  /// Runs an action after a delay: the timeout for a drop the engine never answers. Tests replace it with a clock they
  /// step by hand.
  var schedule: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void = defaultSchedule

  static func defaultSchedule(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) {
    Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in MainActor.assumeIsolated { action() } }
  }

  private func wire(_ view: ExtensionsPanelView) {
    view.onRun = { [weak self] action, anchor in
      guard let self, let window = self.engineWindow() else { return }
      self.extensions?.runExtensionAction(action.id, in: window, anchor: anchor)
    }
    view.onSetPinned = { [weak self] id, pinned in self?.extensions?.setExtensionPinned(id, pinned: pinned) }
    view.onMove = { [weak self] id, index in self?.extensions?.movePinnedExtension(id, to: index) }
    view.onManage = { [weak self] in
      self?.hide(keyboard: true)
      self?.onManage?(nil)
    }
    view.onBrowseWebStore = { [weak self] in
      self?.hide(keyboard: true)
      self?.onBrowseWebStore?()
    }
    view.menuProvider = { [weak self] id in
      guard let self, let extensions = self.extensions, let window = self.engineWindow() else { return nil }
      let menu = ExtensionContextMenu.menu(
        forAction: id, in: window, engine: extensions,
        onManage: { [weak self] action in
          self?.hide(keyboard: true)
          self?.onManage?(action.extensionID)
        },
        onRemove: { [weak self] action in self?.onRemove?(action) })
      // Remove from Arkt... needs the remove sheet; until the app provides it the item stays disabled.
      if self.onRemove == nil {
        for item in menu?.items ?? [] where item.tag == ExtensionContextCommand.remove.rawValue { item.isEnabled = false }
      }
      let extensionID = self.actions.first { $0.id == id }?.extensionID
      let disabled = extensionID.map(self.model.disabledPinCommands(of:)) ?? []
      for item in menu?.items ?? [] where disabled.contains(where: { $0.rawValue == item.tag }) {
        item.isEnabled = false
      }
      self.contextMenu = menu
      self.contextMenuExtensionID = extensionID
      return menu
    }
  }

  /// Sizes the panel to its content within the window and puts it above the button's bar, 12 pt in from the sidebar.
  /// In a blank or incognito window the button sits in the sidebar's footer band, so the bar is the sidebar itself.
  private func place(_ window: NSWindow, view: ExtensionsPanelView, in parent: NSWindow,
                     anchoredTo button: ExtensionsButton) {
    let m = ExtensionsPanelMetrics.self
    parent.contentView?.layoutSubtreeIfNeeded()        // the button's place, after a resize not laid out yet
    let bar = button.superview ?? button
    let barRect = parent.convertToScreen(bar.convert(bar.bounds, to: nil))
    let buttonRect = parent.convertToScreen(button.convert(button.bounds, to: nil))
    let width = ExtensionsPanelModel.panelWidth(windowWidth: parent.frame.width)
    let bottom = buttonRect.maxY + m.gap
    let available = parent.frame.maxY - m.topMargin - bottom
    let height = ExtensionsPanelModel.panelHeight(content: view.preferredHeight(width: width),
                                                  available: available).height
    var x = barRect.minX + m.sidebarInset
    x = min(max(x, parent.frame.minX + m.windowMargin), parent.frame.maxX - m.windowMargin - width)
    let frame = NSRect(x: x, y: bottom, width: width, height: height)
    if window.frame != frame { window.setFrame(frame, display: true) }
    container.frame = NSRect(origin: .zero, size: frame.size)
    view.frame = container.bounds
    view.layoutSubtreeIfNeeded()
  }

  // MARK: Dismissal

  /// A click anywhere outside the panel and the button closes it.
  private func installMonitor() {
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
      MainActor.assumeIsolated { self?.handleMouseDown(in: event.window, at: event.locationInWindow) }
      return event
    }
  }

  /// A mouse down at `point` in `window`: closes the panel when it is in the browser window, off the button. A click
  /// in the panel, or in any other window (an extension's popup, a menu), leaves it up.
  func handleMouseDown(in window: NSWindow?, at point: NSPoint) {
    guard isShown, let button, let window, window === button.window else { return }
    if button.bounds.contains(button.convert(point, from: nil)) { return }
    hide(keyboard: false)
  }

  // MARK: Motion

  private func restyleContainer() {
    let flavor = container.archiveFlavor
    container.layer?.backgroundColor = AlertTokens.dialogSurface.resolve(flavor).cgColor
    container.layer?.borderColor = AlertTokens.overlayEdge.resolve(flavor).cgColor
  }

  /// Opacity 0 to 1, scale 0.97 to 1 from the corner nearest the button and 4 pt down into place, 0.22 s on
  /// `firmFast`; Reduce Motion: the fade alone, 0.15 s.
  private func playAppearance() {
    guard let layer = container.layer else { return }
    layer.removeAnimation(forKey: "appear.opacity")
    layer.removeAnimation(forKey: "appear.transform")
    let reduced = reduceMotion()
    let duration = reduced ? ExtensionsPanelMotion.reducedAppearDuration : ExtensionsPanelMotion.appearDuration
    let curve = reduced ? ExtensionsPanelMotion.easeOut : ExtensionsPanelMotion.firmFast
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 0
    fade.toValue = 1
    fade.duration = duration
    fade.timingFunction = curve
    layer.add(fade, forKey: "appear.opacity")
    guard !reduced else { return }
    let from = DialogMotion.transform(scale: ExtensionsPanelMotion.appearScale, offsetY: ExtensionsPanelMotion.appearOffset,
                                      about: .zero, bounds: layer.bounds, layerAnchor: layer.anchorPoint)
    let grow = CABasicAnimation(keyPath: "transform")
    grow.fromValue = NSValue(caTransform3D: from)
    grow.toValue = NSValue(caTransform3D: CATransform3DIdentity)
    grow.duration = duration
    grow.timingFunction = curve
    layer.add(grow, forKey: "appear.transform")
  }

  /// The entrance animations on the panel's layer, for tests.
  var entranceAnimations: [String: CABasicAnimation] {
    guard let layer = container.layer else { return [:] }
    var found: [String: CABasicAnimation] = [:]
    for key in layer.animationKeys() ?? [] { found[key] = layer.animation(forKey: key) as? CABasicAnimation }
    return found
  }
}

/// The panel's rounded container; it restyles its fill and edge when the appearance changes.
@MainActor
final class ExtensionsPanelContainer: NSView {
  var onAppearanceChange: (@MainActor () -> Void)?
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    onAppearanceChange?()
  }
}
