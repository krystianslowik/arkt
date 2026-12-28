import AppKit
import EngineAPI

/// The Little Arkt window: titled, with a full-size content view, a hidden transparent titlebar and a clear
/// background, so the rounded brand frame is what shows and the system shadow follows it (docs/design/little-arkt.md,
/// Layout). Reserved keys reach the main menu before the page; the window's own keys (Cmd-O, Cmd-Opt-O) before both.
@MainActor
final class LittleArktWindow: NSWindow, PageKeyboardWindow {
  /// Where the engine's command selectors go (Back, Forward, Reload from the main menu).
  weak var commandHost: LittleArktEngineHost?
  /// The window's own key equivalents, asked first; true when taken.
  var onKeyEquivalent: (@MainActor (NSEvent) -> Bool)?
  var reservedKeys = ReservedKeys.arkt
  /// The user's choice per command comes before them (#441).
  private var shortcutRouter = ShortcutRouter()
  /// Set by `LittleArktWindowController`.
  var pageHasKeyboard: @MainActor () -> Bool = { false }
  /// Asked first when the key view loop moves on from `view` (#930): Tab past a page's last element or Shift-Tab before
  /// its first ends here (Chromium's `TakeFocus` on this window, with the page's view as the sender). True when the
  /// handler took the keyboard (into the page's infobar strip); false lets the window's key view loop run as usual.
  var keyViewHandoff: (@MainActor (_ view: NSView, _ reverse: Bool) -> Bool)?

  init(contentRect: NSRect) {
    super.init(contentRect: contentRect,
               styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
               backing: .buffered, defer: false)
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    isOpaque = false
    backgroundColor = .clear
    isMovableByWindowBackground = false              // the top bar and the frame drag the window
    tabbingMode = .disallowed
    isExcludedFromWindowsMenu = true                 // the Window menu lists it under Little Arkt's heading (#356)
    isReleasedWhenClosed = false
    minSize = LittleArktLayout.minimumSize
    animationBehavior = .none                        // the content's own springs are the motion
    setAccessibilityIdentifier(AXID.LittleArkt.window)
    setAccessibilityLabel(LittleArktCopy.windowDescription)
  }

  override func removeChildWindow(_ child: NSWindow) {
    super.removeChildWindow(child)
    child.tellClicksEnd()
  }

  /// Close, minimize and zoom at x 12, 35 and 58, centered in the 40 pt top bar. Only the buttons' host is narrowed to
  /// the buttons, so it never takes clicks from the host label or the controls; the window's top rim spans the window.
  ///
  /// The window takes its page's title, which makes AppKit lay the titlebar out again: the title places them again at
  /// once, and any other relayout of AppKit's own asks for a layout pass, which places them before the next draw (#989).
  func layoutTrafficLights() {
    let metrics = ShellMetrics.standard
    titlebarRelayout.placing(in: self) {
      placeTrafficLights(barHeight: LittleArktLayout.topBarHeight, firstX: metrics.trafficLightOrigin.x,
                         spacing: metrics.trafficLightSpacing)
    }
  }

  override var title: String {
    didSet { layoutTrafficLights() }
  }

  private lazy var titlebarRelayout = TitlebarRelayoutObserver { [weak self] in
    guard let self, !self.styleMask.contains(.fullScreen) else { return }
    self.contentView?.needsLayout = true   // LittleArktRootView.layout() places them
  }

  override func selectNextKeyView(_ sender: Any?) {
    if let view = sender as? NSView, keyViewHandoff?(view, false) == true { return }
    super.selectNextKeyView(sender)
  }

  override func selectPreviousKeyView(_ sender: Any?) {
    if let view = sender as? NSView, keyViewHandoff?(view, true) == true { return }
    super.selectPreviousKeyView(sender)
  }

  /// True while one Esc must not leave full screen (#613): AppKit leaves on the first one that no view took.
  var keepsFullScreenOnEscape: (@MainActor () -> Bool)?

  override func cancelOperation(_ sender: Any?) {
    if keepsFullScreenOnEscape?() == true { return }
    super.cancelOperation(sender)
  }

  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53, keepsFullScreenOnEscape?() == true { return }
    super.keyDown(with: event)
  }

  /// Test seam: real full screen takes over the display.
  var toggleFullScreenByKey: @MainActor (NSWindow) -> Void = { $0.toggleFullScreen(nil) }

  private func takesFullScreenKey(_ event: NSEvent) -> Bool {
    guard FullScreenKey.matches(event) else { return false }
    if !event.isARepeat { toggleFullScreenByKey(self) }
    return true
  }

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, takesFullScreenKey(event) { return }
    super.sendEvent(event)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if onKeyEquivalent?(event) == true || takesFullScreenKey(event) { return true }
    let turn = shortcutRouter.turn(for: event, in: NSApp.mainMenu, reserved: reservedKeys,
                                   pageHasKeyboard: pageHasKeyboard)
    if turn.takes(event, in: NSApp.mainMenu) { return true }
    return super.performKeyEquivalent(with: event)
  }

  // MARK: Engine commands

  @objc func commandDispatch(_ sender: Any?) {
    guard let command = Self.command(of: sender) else { return }
    commandHost?.dispatch(command, disposition: .currentTab)
  }

  @objc func commandDispatchUsingKeyModifiers(_ sender: Any?) {
    guard let command = Self.command(of: sender) else { return }
    commandHost?.dispatch(command, disposition: ShellWindow.disposition(for: NSApp.currentEvent?.modifierFlags ?? []))
  }

  override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    switch item.action {
    case #selector(commandDispatch(_:)), #selector(commandDispatchUsingKeyModifiers(_:)):
      return commandHost?.validate(EngineCommand(rawValue: item.tag)) ?? false
    default:
      return super.validateUserInterfaceItem(item)
    }
  }

  private static func command(of sender: Any?) -> EngineCommand? {
    guard let tag = (sender as? NSValidatedUserInterfaceItem)?.tag else { return nil }
    return EngineCommand(rawValue: tag)
  }
}

/// The window's content view: the rounded brand frame (`surfaceBrand`, 12 pt corners) with the top bar and the page
/// card. Its layer is what the motion moves: lift and scale as a transform about the top center.
@MainActor
final class LittleArktRootView: NSView {
  let frameView = NSView()
  let topBar = LittleArktTopBar(frame: .zero)
  let card = ContentCardView()

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    frameView.wantsLayer = true
    frameView.layer?.cornerRadius = LittleArktLayout.cornerRadius
    frameView.layer?.cornerCurve = .continuous
    frameView.layer?.masksToBounds = true
    card.setAccessibilityIdentifier(AXID.LittleArkt.card)
    addSubview(frameView)
    frameView.addSubview(LittleArktFrameDragView())
    frameView.addSubview(topBar)
    frameView.addSubview(card)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var wantsUpdateLayer: Bool { true }

  /// Called after each layout pass (the JavaScript dialog panel retries a page view that arrived with it).
  var onLayout: (@MainActor () -> Void)?

  override func layout() {
    super.layout()
    defer { onLayout?() }
    frameView.frame = bounds
    frameView.subviews.first { $0 is LittleArktFrameDragView }?.frame = bounds
    topBar.frame = LittleArktLayout.topBarFrame(in: bounds)
    card.frame = LittleArktLayout.cardFrame(in: bounds)
    (window as? LittleArktWindow)?.layoutTrafficLights()
  }

  override func updateLayer() {
    let flavor = ThemeFlavor(appearance: effectiveAppearance)
    frameView.layer?.backgroundColor = BrandTokens.surfaceBrand.resolve(flavor).cgColor
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}

/// The frame around the card drags the window, like the top bar.
@MainActor
private final class LittleArktFrameDragView: WindowDragView {}

/// The engine's view of a Little Arkt window (`EngineWindowHosting`), separate from the controller because the
/// protocol's `window` is not optional. Holds the controller weakly.
@MainActor
public final class LittleArktEngineHost: EngineWindowHosting {
  public let window: NSWindow
  public let cardView: NSView
  public var forward: EngineCommandForwarding?
  public var onCloseRequested: (@MainActor () -> Void)?
  weak var controller: LittleArktWindowController?
  /// As in `ShellEngineHost`.
  private var hasPageInFront: Bool { controller?.commandPage != nil }

  init(window: NSWindow, cardView: NSView) {
    self.window = window
    self.cardView = cardView
  }

  /// As in `ShellEngineHost`: private too once the controller is gone.
  public var isPrivate: Bool { controller?.isPrivate ?? true }

  /// Close Tab and Close Window close the Little Arkt window; New Tab is the main window's.
  public func claim(_ command: EngineCommand) -> CommandClaim? {
    switch command {
    case .closeTab, .closeWindow: CommandClaim(isEnabled: true)
    default: nil
    }
  }

  public func perform(_ command: EngineCommand, disposition: EngineDisposition) -> Bool {
    switch command {
    case .closeTab, .closeWindow:
      window.performClose(nil)
      return true
    default:
      return false
    }
  }

  /// An Esc the page did not use stops the page while it loads, unless another Esc owner of the window is open
  /// (KB-055, #757). An F6 the page did not use puts the keyboard in its question, else its infobar strip (#478).
  public func handleUnhandledKeyDown(_ event: NSEvent, in tab: TabID?) -> Bool {
    guard let controller else { return false }
    return controller.focusInfobarStrip(event, in: tab) || controller.stopLoadingOnEscape(event, in: tab)
      || ShortcutCatalog.runUnused(event, in: NSApp.mainMenu)
  }

  func dispatch(_ command: EngineCommand, disposition: EngineDisposition) {
    if claim(command) != nil {
      _ = perform(command, disposition: disposition)
    } else if !PageCommands.needsPage(command) || hasPageInFront {
      forward?.execute(command, disposition)
    }
  }

  func validate(_ command: EngineCommand) -> Bool {
    if let claim = claim(command) { return claim.isEnabled }
    guard !PageCommands.needsPage(command) || hasPageInFront else { return false }
    return forward?.validate(command) ?? false
  }
}
