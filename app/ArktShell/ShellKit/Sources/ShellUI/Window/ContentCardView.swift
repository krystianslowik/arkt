import AppKit
import EngineAPI

/// The inset, rounded card that hosts the page. The outer view carries the shadow; `clipView` clips the
/// page to the continuous-corner radius and draws the hairline border. A CALayer border is composited
/// above sublayers, so page content never covers the hairline.
@MainActor
public final class ContentCardView: NSView, PageControlsHost {
  public let clipView = NSView()
  public private(set) var contentView: NSView?
  /// Covers the page inside `clipView` (rounded corners, hairline above it) while set; the first-run empty state.
  public private(set) var emptyStateView: NSView?
  /// Covers the page area (below the Toolbar) while set: the crashed tab view (#578). Above the page, below the
  /// Toolbar and the empty state.
  public private(set) var pageOverlayView: NSView?
  /// The docked Developer Tools of the page (#996), behind it: they draw their divider, and the page goes to
  /// the place they leave free. They share the card's corners and shadow with the page.
  private(set) var dockedTools: DockedToolsView?
  /// The page area while tools are docked in it: what lies above both the page and the tools (the infobar strip) points
  /// at it.
  private let areaAnchor = PageAreaAnchor()
  var pageAreaAnchor: NSView? { areaAnchor.superview == nil ? nil : areaAnchor }
  /// Stands for the page while its tools leave it too little room (`DockedToolsGeometry.minimumForMessages`).
  var pageMessageAnchor: NSView? { messagesUseArea ? pageAreaAnchor : nil }
  private var messagesUseArea = false
  /// `pageFrames()` while a layout pass runs, so the engine is asked once in it.
  private var framesOfThisLayout: DockedToolsGeometry.Frames?
  /// Back / Forward / Reload and the full URL at the top of the page while `showsToolbar` (KB-018, BH-032).
  /// Inside `clipView`, so the card's corners clip it; the page and the empty state sit below it.
  public let toolbar = ContentToolbarView(frame: .zero)
  public var showsToolbar = false {
    didSet {
      guard showsToolbar != oldValue else { return }
      toolbar.isHidden = !showsToolbar
      needsLayout = true
    }
  }
  /// The height of the infobar strip over the top of this card's page (#1193); the window keeps it current. What the
  /// card draws at the top of the page starts below it.
  var infobarHeight: CGFloat = 0 {
    didSet { if infobarHeight != oldValue { needsLayout = true } }
  }
  /// Drawn above the page (a sibling of `clipView`, added after it), centered near the bottom edge.
  var toastView: ToastView? {
    didSet {
      guard toastView !== oldValue else { return }
      oldValue?.removeFromSuperview()
      if let toastView { addSubview(toastView, positioned: .above, relativeTo: nil) }
      needsLayout = true
    }
  }
  /// The find bar (#134), above the page at the top trailing corner of the page area. One bar for the window: the
  /// single card hosts it, or the focused pane's card while a split shows (#493). A pane's close button stays under it.
  var findBarView: FindBarView? {
    didSet { hostPageControl(findBarView, instead: oldValue, above: closeButton ?? clipView) }
  }
  /// The zoom pill (#579), above the page at the top trailing corner, below the find bar while that shows. Hosted like
  /// the find bar: the single card, or the focused pane's card while a split shows.
  var zoomPillView: ZoomPillView? {
    didSet { hostPageControl(zoomPillView, instead: oldValue, above: findBarView ?? closeButton ?? clipView) }
  }
  /// A pane beside the page, inside the card's corners, that takes its width from the page area: the Boost code pane
  /// (#645). Below the Toolbar, at the trailing edge.
  var sidePaneView: NSView? { didSet { hostInClip(sidePaneView, instead: oldValue) } }
  /// Covers the page area while the user works on the page itself: the Boost picker (#645).
  var pageToolView: NSView? { didSet { hostInClip(pageToolView, instead: oldValue) } }
  /// Docked tools are about to hide the page under `pageToolView`, which may still have the keyboard: take it off.
  var onPageToolLosesPage: (@MainActor () -> Void)?
  /// The link status pill (#114), above the page at a bottom corner; created on first use.
  private(set) var statusPillView: StatusPillView?
  /// The loading line on the card's top edge (#649); created on first use.
  private(set) var loadingEdge: LoadingEdgeView?
  /// The pointer moved over the card, in the card's coordinates; set with the pill, which it keeps out of the way.
  var onPointerMoved: (@MainActor (CGPoint) -> Void)?
  /// The Peek draws this card on its way into its pane (#563): a layout pass leaves its transform and mask alone.
  var makesRoomForPeek = false
  /// Multiplies the hairline border's opacity. A split draws its focused pane at 1 and the others at 0.5 [I]
  /// PARITY(NEEDS-RUNTIME-CHECK RT-37).
  public var borderEmphasis: CGFloat = 1 {
    didSet { if borderEmphasis != oldValue { needsDisplay = true } }
  }
  /// The focused pane of a shown split; a single card never is. Under Increase Contrast it draws `paneFocusRing`.
  public var isFocusedSplitPane = false {
    didSet { if isFocusedSplitPane != oldValue { needsDisplay = true } }
  }
  /// Increase Contrast (#640): the focused split pane draws a 2 pt ink ring outside the card, where a 1 pt edge is too
  /// weak to tell which pane has focus. Drawn as a layer border around the card, so the page never moves or shrinks.
  public let paneFocusRing = CALayer()
  /// Tests replace it.
  var increaseContrast: @MainActor () -> Bool = { IncreasedContrast.systemSetting }
  /// The pane close (X) of a split pane (#388), above the page at the top trailing corner; nil on the single card.
  public private(set) var closeButton: SplitPaneCloseButton?
  /// A click (or VoiceOver press) on `closeButton`.
  var onClose: (@MainActor () -> Void)?
  /// False while the pane shows no page (a closed pane's placeholder): the X is hidden, out of the key loop and the
  /// accessibility tree.
  var allowsClose = true {
    didSet {
      guard allowsClose != oldValue else { return }
      if !allowsClose {
        // A hidden card gets no exit event: a reused card must not come back with a stale hover or focus.
        isHovered = false
        closeHasFocus = false
      }
      closeButton?.isHidden = !allowsClose
      refreshCloseReveal(animated: false)
    }
  }
  private var isHovered = false
  /// False while docked tools leave the page no room for the close button: the pointer does not show it then, so that a
  /// click meant for the tools never closes the pane. The keyboard and VoiceOver still reach it.
  private var closeFits = true
  private var closeHasFocus = false
  private let metrics: ShellMetrics

  public init(metrics: ShellMetrics = .standard) {
    self.metrics = metrics
    super.init(frame: .zero)
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
    clipView.wantsLayer = true
    clipView.autoresizingMask = [.width, .height]
    if let clip = clipView.layer {
      clip.cornerRadius = metrics.cardCornerRadius
      clip.cornerCurve = .continuous
      clip.masksToBounds = true
    }
    addSubview(clipView)
    toolbar.isHidden = true
    toolbar.autoresizingMask = []
    clipView.addSubview(toolbar)
    applyBorderWidth()
    paneFocusRing.cornerRadius = metrics.cardCornerRadius + ShellTokens.splitPaneFocusRingWidth
    paneFocusRing.cornerCurve = .continuous
    paneFocusRing.borderWidth = ShellTokens.splitPaneFocusRingWidth
    paneFocusRing.isHidden = true
    layer?.addSublayer(paneFocusRing)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier(AXID.Content.card)
    IncreasedContrast.observe(self, selector: #selector(displayOptionsChanged(_:)))
  }

  @objc private func displayOptionsChanged(_ note: Notification) { needsDisplay = true }

  /// Where the page goes in `clipView`, with its docked tools: everything below the Toolbar when it shows, without a
  /// side pane.
  private var contentFrame: CGRect { split.contentFrame }

  private var split: CardToolbarLayout {
    var split = CardToolbarLayout.compute(bounds: clipView.bounds, toolbarVisible: showsToolbar,
                                          toolbarHeight: ContentToolbarView.height)
    if sidePaneView != nil {
      let width = BoostCodePane.width(in: split.contentFrame.width)
      split.contentFrame.size.width -= width
      if userInterfaceLayoutDirection == .rightToLeft { split.contentFrame.origin.x += width }
    }
    return split
  }

  /// The card without a side pane, for what lies over the page and keeps its place as the Toolbar comes and goes.
  private var pageBounds: CGRect {
    guard sidePaneView != nil else { return bounds }
    let page = split.contentFrame
    return CGRect(x: page.minX, y: bounds.minY, width: page.width, height: bounds.height)
  }

  /// The side pane's place: what the page left of the area below the Toolbar.
  private var sidePaneFrame: CGRect {
    let page = split.contentFrame
    return CGRect(x: page.minX > 0 ? 0 : page.maxX, y: page.minY, width: clipView.bounds.width - page.width,
                  height: page.height)
  }

  private func hostInClip(_ view: NSView?, instead old: NSView?) {
    guard view !== old else { return }
    old?.removeFromSuperview()
    if let view {
      view.autoresizingMask = []
      clipView.addSubview(view, positioned: .below, relativeTo: toolbar)
    }
    needsLayout = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  public override var wantsUpdateLayer: Bool { true }
  public override var mouseDownCanMoveWindow: Bool { false }

  /// A Peek covers this card (#348): it leaves the accessibility tree with its page and chrome, and comes back with
  /// the same flag. A live flag read by the overrides, unlike `setAccessibilityHidden`/`setAccessibilityChildren`:
  /// WebKit's remote tree ignores the hidden flag, and a set children array cannot be cleared again.
  var isAccessibilitySuppressed = false {
    didSet {
      guard isAccessibilitySuppressed != oldValue else { return }
      NSAccessibility.post(element: self, notification: .layoutChanged)
    }
  }

  public override func isAccessibilityElement() -> Bool {
    isAccessibilitySuppressed ? false : super.isAccessibilityElement()
  }

  public override func accessibilityChildren() -> [Any]? {
    isAccessibilitySuppressed ? [] : super.accessibilityChildren()
  }

  public override func isAccessibilityHidden() -> Bool {
    isAccessibilitySuppressed || super.isAccessibilityHidden()
  }

  /// Where the page, its tools and what lies over the page go in `clipView`. Without docked tools all of it is the page
  /// area: the engine leaves the infobar strip's height free at the top of it. With them it does not, and all of this
  /// lies below the strip.
  private func pageFrames() -> DockedToolsGeometry.Frames {
    if let framesOfThisLayout { return framesOfThisLayout }
    var area = contentFrame
    guard let tools = openTools else { return DockedToolsGeometry.Frames(tools: area, page: area, messages: area) }
    area.size.height = max(0, area.height - infobarHeight)
    return DockedToolsGeometry.frames(in: area, side: tools.side, layout: tools.layout(in:))
  }

  /// The docked tools, unless the engine closed them: it takes their view out first and says so later, or never when
  /// their tab closed.
  private var openTools: (any DockedTools)? { dockedTools.flatMap { $0.hasTools ? $0.tools : nil } }

  /// The tools want all the room: the page is not shown and must not have the keyboard.
  var toolsHidePage: Bool { openTools != nil && pageFrames().page == nil }

  /// The same without the side pane, to ask before it closes.
  var toolsHidePageWithoutSidePane: Bool {
    guard let tools = openTools else { return false }
    var area = CardToolbarLayout.compute(bounds: clipView.bounds, toolbarVisible: showsToolbar,
                                         toolbarHeight: ContentToolbarView.height).contentFrame
    area.size.height = max(0, area.height - infobarHeight)
    return DockedToolsGeometry.frames(in: area, side: tools.side, layout: tools.layout(in:)).page == nil
  }

  /// The page covers all of what is docked: the bar of device mode while device mode is off. Neither the keyboard nor
  /// VoiceOver may go there.
  var pageCoversTools: Bool {
    guard dockedTools?.isMainPart == false else { return false }
    let frames = pageFrames()
    return frames.page == frames.tools
  }

  /// What decides where things over the page go, besides the width of its part: they are placed again when it changes.
  struct PagePlace: Equatable {
    var tools: ObjectIdentifier?
    var side: DockedToolsSide?
    var top: CGFloat?
    var messagesUseArea: Bool
  }

  var pagePlace: PagePlace {
    PagePlace(tools: dockedTools.map { ObjectIdentifier($0.toolsView) }, side: dockedTools?.side,
              top: contentView.flatMap { $0.isHidden ? nil : $0.frame.maxY }, messagesUseArea: messagesUseArea)
  }

  /// Lets go of tools that the engine closed.
  func dropClosedTools() {
    if dockedTools != nil, openTools == nil { setDockedTools(nil) }
  }

  /// The part of the card that what lies over the page keeps to: the page's part beside docked tools, else the card
  /// without a side pane (the Toolbar's strip included, as before).
  var messageBounds: CGRect { dockedTools == nil ? pageBounds : pageFrames().messages }

  /// The shortest this card may be dragged as a pane of a side-by-side split.
  var minimumPaneWidth: CGFloat {
    openTools?.side.isBeside == true ? DockedToolsGeometry.minimumPaneBeside : SplitLayout.minimumPaneLength
  }

  /// Shows `tools` behind the page, or gives the page the whole card back with nil. The page keeps its view and its
  /// place in the views; only its frame changes, at once.
  func setDockedTools(_ tools: (any DockedTools)?) {
    if let tools, let shown = dockedTools, shown.toolsView === tools.view, shown.hasTools {
      shown.tools = tools                                   // an engine may hand out a new object for the same view
      needsLayout = true
      return
    }
    if tools == nil, dockedTools == nil { return }
    dockedTools?.release()
    dockedTools = nil
    areaAnchor.removeFromSuperview()
    messagesUseArea = false
    if let tools, contentView != nil {
      let view = DockedToolsView(tools: tools)
      clipView.addSubview(view, positioned: .below, relativeTo: nil)
      areaAnchor.frame = contentFrame
      clipView.addSubview(areaAnchor, positioned: .below, relativeTo: toolbar)
      dockedTools = view
    }
    if let contentView, contentView.superview === clipView {        // a moved page may be on another card already
      contentView.isHidden = false
      // Beside tools the page's frame comes from them alone, never from resizing with the card.
      contentView.autoresizingMask = dockedTools == nil ? [.width, .height] : []
    }
    if dockedTools != nil { layoutPage() }                  // what lies over the page is placed before the next layout
    needsLayout = true
    NSAccessibility.post(element: self, notification: .layoutChanged)
  }

  private func layoutPage() {
    let frames = pageFrames()
    if frames.page == nil, pageToolView != nil { onPageToolLosesPage?() }
    if let dockedTools, dockedTools.frame != frames.tools { dockedTools.frame = frames.tools }
    if let contentView {
      if let dockedTools, contentView.isHidden != (frames.page == nil) {
        // A smaller card can hide the page without a word from the engine: its keyboard goes to the tools first, or
        // AppKit would choose who gets it.
        if frames.page == nil, dockedTools.isMainPart,
           (window?.firstResponder as? NSView)?.isDescendant(of: contentView) == true {
          dockedTools.tools.focus()
        }
        contentView.isHidden = frames.page == nil
      }
      if let page = frames.page { contentView.frame = page }
    }
    pageOverlayView?.isHidden = frames.page == nil
    if let page = frames.page {
      pageOverlayView?.frame = page
      pageToolView?.frame = page
    }
    guard let dockedTools else { return }
    let covered = pageCoversTools
    if dockedTools.isAccessibilityHidden() != covered { dockedTools.setAccessibilityHidden(covered) }
    messagesUseArea = frames.messages != frames.page
    if areaAnchor.frame != contentFrame { areaAnchor.frame = contentFrame }
  }

  /// Removes the previous content and installs `view` below the Toolbar, filling the rest of `clipView`
  /// (autoresizing, no constraints).
  public func setContent(_ view: NSView?) {
    if contentView === view { return }
    setPageOverlay(nil)                                     // it covered the page that leaves
    setDockedTools(nil)                                     // and its tools stood behind it
    contentView?.removeFromSuperview()
    contentView = view
    guard let view else { return }
    view.isHidden = false                                   // tools on another card may have hidden it
    view.translatesAutoresizingMaskIntoConstraints = true
    view.autoresizingMask = [.width, .height]
    view.frame = contentFrame
    clipView.addSubview(view, positioned: .below, relativeTo: nil)
  }

  /// Forgets the content without removing it: another card mounts the same view next (Little Arkt's Open in moves
  /// the page's view to the main window), and removing it here could take it out of that card.
  public func releaseContent() {
    setPageOverlay(nil)
    setDockedTools(nil)
    contentView = nil
  }

  /// Installs `view` above the page and the Toolbar, filling `clipView`, or removes the current one when nil.
  public func setEmptyState(_ view: NSView?) {
    if emptyStateView === view { return }
    emptyStateView?.removeFromSuperview()
    emptyStateView = view
    guard let view else { return }
    view.translatesAutoresizingMaskIntoConstraints = true
    view.autoresizingMask = [.width, .height]
    view.frame = clipView.bounds
    clipView.addSubview(view, positioned: .above, relativeTo: nil)
  }

  /// Installs `view` over the page area, below the Toolbar, or removes the current one when nil.
  public func setPageOverlay(_ view: NSView?) {
    if pageOverlayView === view { return }
    pageOverlayView?.removeFromSuperview()
    pageOverlayView = view
    guard let view else { return }
    view.translatesAutoresizingMaskIntoConstraints = true
    view.autoresizingMask = [.width, .height]
    view.frame = pageFrames().page ?? contentFrame
    clipView.addSubview(view, positioned: .below, relativeTo: toolbar)
    needsLayout = true
  }

  public override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    needsLayout = true
  }

  public override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    clipView.frame = bounds
    let split = split
    toolbar.frame = split.toolbarFrame
    if let sidePaneView { sidePaneView.frame = sidePaneFrame }
    framesOfThisLayout = pageFrames()
    defer { framesOfThisLayout = nil }
    layoutPage()
    emptyStateView?.frame = clipView.bounds
    layoutCloseButton()
    layoutFindBar()
    layoutZoomPill()
    layoutStatusPill()
    layoutToast()
    loadingEdge?.place(in: clipView.bounds)
    let ring = ShellTokens.splitPaneFocusRingWidth
    paneFocusRing.frame = bounds.insetBy(dx: -ring, dy: -ring)
    // An explicit shadow path avoids an offscreen pass to derive the shadow shape from content alpha.
    layer?.shadowPath = ControlStyle.path(in: bounds, corner: metrics.cardCornerRadius)
    CATransaction.commit()
  }

  public override func updateLayer() {
    let flavor = ThemeFlavor(appearance: effectiveAppearance)
    guard let layer, let clip = clipView.layer else { return }
    layer.shadowOpacity = flavor == .dark ? 0 : 1   // Shadow token is clear in dark; skip the shadow pass
    layer.shadowColor = ShellTokens.cardLiftShadow.color.resolve(flavor).cgColor
    layer.shadowRadius = ShellTokens.cardLiftShadow.radius
    layer.shadowOffset = ShellTokens.cardLiftShadow.unflippedOffset
    var border = ShellTokens.cardBorder.resolve(flavor)
    border.alpha *= Double(borderEmphasis)
    clip.borderColor = border.cgColor
    applyBorderWidth()
    applyLoadingEdgeColor()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    paneFocusRing.borderColor = ShellTokens.splitPaneFocusRing.resolve(flavor).cgColor
    paneFocusRing.isHidden = !(isFocusedSplitPane && increaseContrast())
    CATransaction.commit()
  }

  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    applyBorderWidth()
  }

  public override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    applyBorderWidth()
  }

  // MARK: Pane close (#388)

  /// Adds the pane close button and the hover that shows it. Split panes only; once per card.
  func installCloseButton() {
    guard closeButton == nil else { return }
    let button = SplitPaneCloseButton(frame: .zero)
    button.target = self
    button.action = #selector(closeButtonPressed(_:))
    button.isHidden = !allowsClose
    button.onFocusChange = { [weak self] focused in
      self?.closeHasFocus = focused
      self?.refreshCloseReveal(animated: true)
    }
    addSubview(button, positioned: .above, relativeTo: clipView)          // above the page, below a toast
    closeButton = button
    // `.inVisibleRect` follows the card's frame, so a reflow moving the card every frame rebuilds nothing.
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                   owner: self, userInfo: nil))
    needsLayout = true
  }

  @objc private func closeButtonPressed(_ sender: Any?) { onClose?() }

  public override func mouseEntered(with event: NSEvent) {
    guard closeButton != nil else { return super.mouseEntered(with: event) }
    isHovered = true
    refreshCloseReveal(animated: true)
  }

  public override func mouseExited(with event: NSEvent) {
    guard closeButton != nil else { return super.mouseExited(with: event) }
    isHovered = false
    refreshCloseReveal(animated: true)
  }

  private func refreshCloseReveal(animated: Bool) {
    closeButton?.setRevealed(allowsClose && (isHovered && closeFits || closeHasFocus), animated: animated)
  }

  /// Top trailing: centered in the Toolbar strip at the Toolbar's padding when it shows, else inset from the corner of
  /// the page, below its infobar strip and clear of docked tools and their menu. In the card's corner, not shown by the
  /// pointer, when they leave the page no room for it.
  private func layoutCloseButton() {
    guard let closeButton else { return }
    let size = SplitPaneCloseButton.side
    let top = showsToolbar ? ((ContentToolbarView.stripHeight - size) / 2).rounded()
      : infobarHeight + SplitPaneCloseButton.inset
    let trailing = showsToolbar ? ContentToolbarView.horizontalPadding : SplitPaneCloseButton.inset
    var edges = bounds
    var fits = true
    if !showsToolbar, dockedTools != nil {
      let page = pageFrames().page ?? .zero
      let room = size + 2 * SplitPaneCloseButton.inset
      fits = page.width >= room && page.height >= room
      if fits {                                             // the page starts below the strip already
        edges = page
        edges.size.height += infobarHeight
      }
    }
    if fits != closeFits {
      closeFits = fits
      refreshCloseReveal(animated: false)
    }
    let frame = CGRect(x: edges.maxX - trailing - size, y: edges.maxY - top - size, width: size, height: size)
    if closeButton.frame != frame { closeButton.frame = frame }
  }

  /// The page area without the infobar strip over its top.
  private var openContentFrame: CGRect {
    var frame = pageFrames().messages
    if openTools == nil { frame.size.height = max(0, frame.height - infobarHeight) }
    return frame
  }

  /// 12 points from the top and trailing edges of this card's page area, below the Toolbar and the infobars. On a split
  /// pane that page area is the pane, so the bar anchors there rather than to the whole content card.
  func layoutFindBar() {
    guard let findBarView, !findBarView.isHidden, findBarView.superview === self else { return }
    let frame = FindBarLayout.frame(in: openContentFrame)
    if findBarView.frame != frame { findBarView.frame = frame }
  }

  /// At the top trailing corner of this card's page area like the find bar, and 8 points below the find bar while it
  /// shows on this card.
  func layoutZoomPill() {
    guard let zoomPillView, !zoomPillView.isHidden, zoomPillView.superview === self else { return }
    let findBar = findBarView.flatMap { $0.isHidden || $0.superview !== self ? nil : $0.frame }
    let frame = ZoomPillLayout.frame(in: openContentFrame, resetWidth: zoomPillView.resetWidth, below: findBar)
    if zoomPillView.frame != frame { zoomPillView.frame = frame }
  }

  /// Centered, `ToastView.bottomInset` above the bottom edge, at most `ToastView.maxWidth` wide.
  private func layoutToast() {
    guard let toastView, !toastView.isHidden else { return }       // laid out again when it shows
    toastView.frame = toastView.frame(centeredIn: messageBounds)
  }

  // MARK: Status pill (#114)

  /// The card's status pill, made (with the tracking area that follows the pointer for it) the first time it is needed.
  func ensureStatusPill() -> StatusPillView {
    if let statusPillView { return statusPillView }
    let pill = StatusPillView(frame: .zero)
    addSubview(pill, positioned: .above, relativeTo: clipView)            // above the page, below a toast
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                   owner: self, userInfo: nil))
    statusPillView = pill
    return pill
  }

  /// Bottom corner of its side, `StatusPillGeometry.inset` in; the width follows the text and the card.
  private func layoutStatusPill() {
    guard let pill = statusPillView, !pill.isHidden else { return }
    let width = pill.preferredWidth(maxWidth: StatusPillGeometry.maxWidth(cardWidth: messageBounds.width))
    let frame = StatusPillGeometry.frame(corner: pill.corner, width: width, in: messageBounds)
    if pill.frame != frame { pill.frame = frame }
  }

  // MARK: Loading line (#649)

  /// What VoiceOver says when the line appears, and the card's value while it shows.
  static let loadingLabel = "Loading"

  /// Shows the line on the top edge, inside the card's corners, above the page and the Toolbar.
  func showLoadingEdge(reduceMotion: Bool) {
    let edge = loadingEdge ?? LoadingEdgeView()
    if loadingEdge == nil {
      clipView.addSubview(edge, positioned: .above, relativeTo: nil)
      loadingEdge = edge
      applyLoadingEdgeColor()
    }
    edge.place(in: clipView.bounds)
    edge.show(reduceMotion: reduceMotion)
  }

  /// Takes the line off at once.
  func removeLoadingEdge() { loadingEdge?.takeDown() }

  private func applyLoadingEdgeColor() {
    guard let loadingEdge else { return }
    let token = increaseContrast() ? ShellTokens.loadingEdgeIncreasedContrast : ShellTokens.loadingEdge
    loadingEdge.setColor(token.resolve(ThemeFlavor(appearance: effectiveAppearance)).cgColor)
  }

  public override func accessibilityValue() -> Any? {
    loadingEdge?.isShown == true ? Self.loadingLabel : super.accessibilityValue()
  }

  public override func mouseMoved(with event: NSEvent) {
    guard let onPointerMoved else { return super.mouseMoved(with: event) }
    onPointerMoved(convert(event.locationInWindow, from: nil))
  }

  /// One physical pixel at the current backing scale.
  private func applyBorderWidth() {
    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    clipView.layer?.borderWidth = 1 / scale
  }
}
