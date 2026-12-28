import AppKit

/// Space indicator dots in the bottom bar. The fill follows the pager's continuous position, so the
/// active dot hands over during a swipe (BH-040). Each dot is an accessibility button named after its
/// Space; pressing it (or clicking) selects that Space.
///
/// When the dots do not fit between the archive and new-tab buttons (#193), they sit on a clipped strip that
/// scrolls with the trackpad or scroll wheel (no visible scroller), fades at the edges with hidden dots, and
/// follows the current Space (and the Space nearest the fingers during a swipe). Scrolling moves one layer and
/// re-sets the accessibility frames; it never relayouts or redraws the dock.
@MainActor
public final class SpaceDotsView: NSView {
  /// Space titles, in order; one dot each.
  public var titles: [String] = [] {
    didSet {
      if titles.count != oldValue.count { rebuild() }
      for (element, title) in zip(elements, titles) { element.setAccessibilityLabel(title) }
    }
  }
  /// Icon per Space, parallel to `titles` (BH-034). Nil, or a symbol name AppKit does not know, keeps the dot.
  public var icons: [SpaceIconInfo?] = [] {
    didSet {
      guard icons != oldValue else { return }
      resolveMarks()
      applyColors()
    }
  }
  public var count: Int { titles.count }
  /// The committed Space. Setting it also moves `position` there.
  public var selectedIndex = 0 {
    didSet {
      position = CGFloat(selectedIndex)
      for (i, element) in elements.enumerated() { element.setAccessibilitySelected(i == selectedIndex) }
      if selectedIndex != oldValue { NSAccessibility.post(element: self, notification: .selectedChildrenChanged) }
      reveal(selectedIndex)
    }
  }
  /// Continuous pager position (1.5 = halfway between dots 1 and 2).
  public var position: CGFloat = 0 {
    didSet {
      guard position != oldValue else { return }
      applyColors()
      reveal(Int(position.rounded()))
    }
  }
  public var flavor: ThemeFlavor = .light { didSet { if flavor != oldValue { applyColors(force: true) } } }
  public var onSelect: (@MainActor (Int) -> Void)?
  /// The menu of the Space at an index (#1271): a right-click or Ctrl-click on its dot, and VoiceOver's Show Menu.
  var menuProvider: (@MainActor (Int) -> NSMenu?)?
  /// Shows a menu that VoiceOver asked for under its dot; tests replace it to record the request.
  var presentMenu: @MainActor (NSMenu, NSPoint, NSView) -> Void = { menu, point, view in
    menu.popUp(positioning: nil, at: point, in: view)
  }
  /// How far the dot strip is scrolled (0 when the dots fit).
  public private(set) var scrollOffset: CGFloat = 0
  private var dots: [CALayer] = []
  private var elements: [SpaceDotElement] = []
  /// Fill weight each dot was last painted with (a swipe repaints only the dots whose weight changes).
  private var paintedWeights: [Double] = []
  /// What each slot shows, resolved once per `icons` change (an unknown symbol is a dot), never per frame.
  private var marks: [DockMark] = []
  /// Mark each layer was last given an image for; nil before the first paint. A swipe frame never re-sets an image.
  private var paintedMarks: [DockMark?] = []
  /// Backing scale the images were made for; a change re-sets them.
  private var paintedScale: CGFloat = 0
  /// Icon bitmaps per (mark, scale). Symbols are alpha masks, so one bitmap serves both flavors.
  private var iconImages: [IconImageKey: CGImage] = [:]
  /// Clips the strip to the dock; its mask fades the edges past which dots are hidden.
  private let clipLayer = CALayer()
  private let fadeMask = CAGradientLayer()
  /// Holds the dots; scrolling moves only this layer.
  private let stripLayer = CALayer()
  /// Layout the strip was last placed for; a change re-reveals the current dot.
  private var placedLayout: SpaceDockLayout?

  public override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("Spaces")
    setAccessibilityIdentifier(AXID.Sidebar.spaceDots)
    clipLayer.masksToBounds = true
    clipLayer.addSublayer(stripLayer)
    fadeMask.startPoint = CGPoint(x: 0, y: 0.5)
    fadeMask.endPoint = CGPoint(x: 1, y: 0.5)
    clipLayer.mask = fadeMask
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  public override var isFlipped: Bool { true }
  public override var wantsUpdateLayer: Bool { true }
  public override var mouseDownCanMoveWindow: Bool { false }

  private var dockLayout: SpaceDockLayout {
    SpaceDockLayout(count: count, width: bounds.width, scale: shellBackingScale)
  }
  public var contentWidth: CGFloat { dockLayout.contentWidth }

  private func rebuild() {
    dots.forEach { $0.removeFromSuperlayer() }
    dots = (0..<count).map { _ in CALayer() }
    dots.forEach { stripLayer.addSublayer($0) }
    paintedWeights = []
    paintedMarks = []
    resolveMarks()
    elements = (0..<count).map { index in
      let element = SpaceDotElement(onPress: { [weak self] in self?.onSelect?(index) },
                                    onShowMenu: { [weak self] in self?.showMenu(at: index) })
      element.setAccessibilityParent(self)
      element.setAccessibilityRole(.button)
      element.setAccessibilityIdentifier(AXID.Sidebar.spaceDot)
      element.setAccessibilitySelected(index == selectedIndex)
      return element
    }
    needsDisplay = true
  }

  /// Frame of dot `index` in this view (the full pitch, so the hit target is wider than the dot). Dots scrolled
  /// out of the dock have frames outside `bounds`.
  func dotFrame(_ index: Int) -> NSRect {
    NSRect(x: dockLayout.hitMinX(index, offset: scrollOffset), y: 0, width: dockLayout.pitch, height: bounds.height)
  }

  public override func updateLayer() {
    guard let layer else { return }
    if clipLayer.superlayer !== layer { layer.addSublayer(clipLayer) }
    let layout = dockLayout
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    clipLayer.frame = layer.bounds
    fadeMask.frame = clipLayer.bounds
    if layout != placedLayout {
      placedLayout = layout
      scrollOffset = layout.offsetRevealing(Int(position.rounded()), from: scrollOffset)
    }
    placeStrip(layout)
    CATransaction.commit()
    applyColors(force: true)
  }

  /// Scrolls just enough to show dot `index`. Cheap enough for every swipe frame: no layout, no redraw.
  private func reveal(_ index: Int) {
    let layout = dockLayout
    guard layout.width > 0, layout == placedLayout else { return }
    setScrollOffset(layout.offsetRevealing(index, from: scrollOffset))
  }

  private func setScrollOffset(_ offset: CGFloat) {
    let layout = dockLayout
    let clamped = layout.clamp(offset)
    guard clamped != scrollOffset else { return }
    scrollOffset = clamped
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    placeStrip(layout)
    CATransaction.commit()
  }

  /// Moves the strip to `scrollOffset`, updates the fades and clips each dot's accessibility frame to the dock.
  private func placeStrip(_ layout: SpaceDockLayout) {
    scrollOffset = layout.clamp(scrollOffset)
    stripLayer.frame = CGRect(x: layout.stripMinX(offset: scrollOffset), y: 0,
                              width: layout.stripWidth, height: bounds.height)
    let fades = layout.fades(offset: scrollOffset)
    let edge = layout.width > 0 ? Double(min(layout.fadeWidth / layout.width, 0.5)) : 0
    let opaque = CGColor(gray: 0, alpha: 1)
    let clear = CGColor(gray: 0, alpha: 0)
    fadeMask.colors = [fades.leading ? clear : opaque, opaque, opaque, fades.trailing ? clear : opaque]
    fadeMask.locations = [0, NSNumber(value: edge), NSNumber(value: 1 - edge), 1]
    for (index, element) in elements.enumerated() {
      element.setAccessibilityFrameInParentSpace(visibleFrame(index))
    }
  }

  /// `dotFrame(index)` clipped to the dock. A dot scrolled out gets a 1 pt sliver at the edge it left by: it stays
  /// in the accessibility tree (pressing it selects its Space, which scrolls it into view), and an empty frame
  /// would be reported as the screen origin.
  private func visibleFrame(_ index: Int) -> NSRect {
    let frame = dotFrame(index)
    let visible = frame.intersection(bounds)
    if !visible.isNull, visible.width >= 1 { return visible }
    let sliver = min(1, bounds.width)
    let x = frame.midX <= bounds.midX ? bounds.minX : bounds.maxX - sliver
    return NSRect(x: x, y: 0, width: sliver, height: bounds.height)
  }

  /// Weight 1 at the dot under `position`, falling to 0 one dot away.
  func fillWeight(_ index: Int) -> Double { Double(max(0, 1 - abs(position - CGFloat(index)))) }

  /// Paints the dots for the current `position`. A swipe frame (not `force`, marks unchanged) only sets each changed
  /// dot's fill or opacity: no frame, no image, no rasterization. `force` (layout, flavor, scale) also re-places
  /// every layer; images are re-set only when a mark or the backing scale changed.
  private func applyColors(force: Bool = false) {
    let scale = shellBackingScale
    if paintedWeights.count != dots.count || paintedScale != scale {
      paintedWeights = Array(repeating: -1, count: dots.count)
      paintedMarks = Array(repeating: nil, count: dots.count)
      paintedScale = scale
    } else if force {
      paintedWeights = Array(repeating: -1, count: dots.count)
    }
    if marks.count != dots.count { resolveMarks() }
    let idle = ShellTokens.sidebarForeground.resolve(flavor)
    let active = ShellTokens.primaryText.resolve(flavor)
    let layout = dockLayout
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for (index, dot) in dots.enumerated() {
      let mark = marks[index]
      let markChanged = paintedMarks[index] != mark
      if force || markChanged { place(dot, index: index, mark: mark, layout: layout) }
      if markChanged {
        paint(dot, mark: mark, scale: scale)
        paintedMarks[index] = mark
      }
      let weight = fillWeight(index)
      guard markChanged || weight != paintedWeights[index] else { continue }
      paintedWeights[index] = weight
      repaintCountForTesting += 1
      switch mark {
      case .dot, .symbol:
        // A symbol is the dot's fill seen through the symbol's mask: the same contrast-tuned tokens (#72).
        dot.backgroundColor = RGBA.mix(idle, active, weight).cgColor
      case .emoji:
        dot.opacity = SpaceDockIconPaint.emojiOpacity(weight, flavor: flavor)
      }
    }
    CATransaction.commit()
  }

  /// What slot `index` shows. `NSImage(systemSymbolName:)` runs here, once per `icons` change.
  private func resolveMarks() {
    marks = (0..<count).map { (index: Int) -> DockMark in
      switch index < icons.count ? icons[index] : nil {
      case nil: .dot
      case .symbol(let name)?:
        NSImage(systemSymbolName: name, accessibilityDescription: nil) == nil ? .dot : .symbol(name)
      case .emoji(let emoji)?: .emoji(emoji)
      }
    }
  }

  /// The dot is `spaceDotSize` round; an icon is a `spaceIconSize` square on the same center, so the pitch holds.
  private func place(_ dot: CALayer, index: Int, mark: DockMark, layout: SpaceDockLayout) {
    let dotSize = SidebarMetrics.spaceDotSize
    let side = mark == .dot ? dotSize : SidebarMetrics.spaceIconSize
    let center = layout.stripDotMinX(index) + dotSize / 2
    let frame = CGRect(x: center - side / 2, y: ((bounds.height - side) / 2).rounded(), width: side, height: side)
    if dot.frame != frame { dot.frame = frame }
    dot.mask?.frame = dot.bounds
  }

  /// Gives the layer its image for `mark`, from `iconImages`. Runs only when the mark or the scale changes.
  private func paint(_ dot: CALayer, mark: DockMark, scale: CGFloat) {
    switch mark {
    case .dot:
      dot.contents = nil
      dot.mask = nil
      dot.opacity = 1
      dot.cornerRadius = SidebarMetrics.spaceDotSize / 2
    case .symbol:
      let mask = CALayer()
      mask.frame = dot.bounds
      mask.contents = iconImage(mark, scale: scale)
      mask.contentsScale = scale
      mask.contentsGravity = .resizeAspect
      dot.contents = nil
      dot.mask = mask
      dot.opacity = 1
      dot.cornerRadius = 0
      iconPaintCountForTesting += 1
    case .emoji:
      dot.contents = iconImage(mark, scale: scale)
      dot.contentsScale = scale
      dot.contentsGravity = .resizeAspect
      dot.mask = nil
      dot.backgroundColor = nil
      dot.cornerRadius = 0
      iconPaintCountForTesting += 1
    }
  }

  /// One bitmap per (mark, scale), rasterized on first use and then reused by every paint, swipe and window.
  private func iconImage(_ mark: DockMark, scale: CGFloat) -> CGImage? {
    let key = IconImageKey(mark: mark, scale: scale)
    if let image = iconImages[key] { return image }
    let box = SidebarMetrics.spaceIconSize
    let image: NSImage
    switch mark {
    case .dot: return nil
    case .symbol(let name):
      // Opaque black: only the alpha matters to a mask.
      image = SymbolImageCache.shared.symbol(name, box: box, weight: .medium, color: .black(1), scale: scale)
    case .emoji(let emoji):
      image = SymbolImageCache.shared.bitmap(key: "space-emoji:\(emoji)", size: box, scale: scale) { rect in
        let text = NSAttributedString(
          string: emoji, attributes: [.font: NSFont.systemFont(ofSize: SidebarMetrics.spaceEmojiFontSize)])
        let size = text.size()
        text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
      }
    }
    var rect = NSRect(origin: .zero, size: image.size)
    guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
    iconRasterCountForTesting += 1
    iconImages[key] = cgImage
    return cgImage
  }

  enum DockMark: Hashable {
    case dot
    /// Drawn as the layer's mask over the dot's fill.
    case symbol(String)
    /// Drawn as the layer's contents, in its own colors.
    case emoji(String)
  }

  private struct IconImageKey: Hashable {
    var mark: DockMark
    var scale: CGFloat
  }

  struct SpaceDotMark {
    var mark: DockMark
    var width: CGFloat
    var opacity: Float
    /// The bitmap shown: the contents for an emoji, the mask for a symbol.
    var showsImage: Bool
    var fill: CGColor?
  }

  func markForTesting(_ index: Int) -> SpaceDotMark? {
    guard dots.indices.contains(index), marks.indices.contains(index) else { return nil }
    let dot = dots[index]
    return SpaceDotMark(mark: marks[index], width: dot.bounds.width, opacity: dot.opacity,
                        showsImage: dot.contents != nil || dot.mask?.contents != nil, fill: dot.backgroundColor)
  }

  /// Icon images set on a layer so far (for tests: a swipe frame sets none).
  private(set) var iconPaintCountForTesting = 0
  /// Icon bitmaps this view made (cache misses) so far (for tests: a swipe frame makes none).
  private(set) var iconRasterCountForTesting = 0

  /// Number of dot fills set so far (for tests).
  private(set) var repaintCountForTesting = 0

  public override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsDisplay = true
  }

  public override func layout() {
    super.layout()
    needsDisplay = true
  }

  public override func accessibilityChildren() -> [Any]? { elements }

  public override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    guard bounds.contains(point) else { return }
    guard let index = dotIndex(at: point) else { return }
    if event.modifierFlags.contains(.control) {
      if let menu = menuProvider?(index) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    } else {
      onSelect?(index)
    }
  }

  /// A right-click opens the menu of the Space under the pointer and leaves the current one as it is.
  public override func menu(for event: NSEvent) -> NSMenu? {
    let point = convert(event.locationInWindow, from: nil)
    guard bounds.contains(point), let index = dotIndex(at: point) else { return super.menu(for: event) }
    return menuProvider?(index)
  }

  private func dotIndex(at point: NSPoint) -> Int? { (0..<count).first { dotFrame($0).contains(point) } }

  private func showMenu(at index: Int) {
    guard index < count, let menu = menuProvider?(index) else { return }
    presentMenu(menu, NSPoint(x: visibleFrame(index).minX, y: bounds.maxY), self)
  }

  /// Scrolls the strip when the dots overflow: trackpad deltas as they come, wheel lines one dot each. A vertical
  /// wheel scrolls sideways. When the dots fit, the event goes up the responder chain as before.
  public override func scrollWheel(with event: NSEvent) {
    let layout = dockLayout
    guard layout.maxOffset > 0 else { super.scrollWheel(with: event); return }
    let dx = event.scrollingDeltaX
    let dy = event.scrollingDeltaY
    var delta = abs(dx) >= abs(dy) ? dx : dy
    if !event.hasPreciseScrollingDeltas { delta *= layout.pitch }
    let next = scrollOffset - delta
    let ends = event.phase.contains(.ended) || event.phase.contains(.cancelled)
      || event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled)
      || (event.phase == [] && event.momentumPhase == [])
    setScrollOffset(ends ? layout.align(next) : next)
  }
}

/// How an emoji icon follows the dock's fill weight. An emoji keeps its own colors, so the idle-to-active step is
/// opacity: idle draws at the idle dot's alpha relative to the active dot's (`sidebarForeground` over `primaryText`,
/// the contrast-tuned pair of #72), the same step a dot or a symbol takes. TODO(measure): Arc's idle emoji.
enum SpaceDockIconPaint {
  static func emojiOpacity(_ weight: Double, flavor: ThemeFlavor) -> Float {
    let idle = ShellTokens.sidebarForeground.resolve(flavor).alpha
    let active = ShellTokens.primaryText.resolve(flavor).alpha
    let rest = active > 0 ? min(idle / active, 1) : 1
    return Float(rest + (1 - rest) * min(max(weight, 0), 1))
  }
}

/// One dot as an accessibility button.
final class SpaceDotElement: NSAccessibilityElement {
  /// Immutable and `Sendable`, so a press arriving off the main thread can read it safely.
  private let onPress: @MainActor @Sendable () -> Void
  private let onShowMenu: @MainActor @Sendable () -> Void

  init(onPress: @escaping @MainActor @Sendable () -> Void, onShowMenu: @escaping @MainActor @Sendable () -> Void) {
    self.onPress = onPress
    self.onShowMenu = onShowMenu
    super.init()
  }

  /// Runs the press on the main queue (accessibility clients may call from elsewhere).
  override func accessibilityPerformPress() -> Bool {
    let press = onPress
    DispatchQueue.main.async { press() }
    return true
  }

  override func accessibilityPerformShowMenu() -> Bool {
    let show = onShowMenu
    DispatchQueue.main.async { show() }
    return true
  }
}

/// The sidebar column (flipped): traffic-light strip, URL bar, favorites grid, one Space page, bottom bar.
/// All frames are set in `layout()`. Empty areas drag the window: a `WindowDragView` fills the back.
@MainActor
public final class SidebarContainerView: NSView {
  private let dragSurface = WindowDragView(frame: .zero)
  /// Reserved for the traffic lights. Back / forward / reload next to the traffic lights when the Toolbar is off could
  /// not be measured in the passive Toolbar-on pass (`docs/plans/2026-10-23-arc-measurements.md`, interaction checklist
  /// item 4) and are recorded as a parity gap (#81).
  public let topBar: NSView = WindowDragView(frame: .zero)
  /// The active tab's host under the traffic lights (BH-031, GS-042); the window controller binds it.
  public let urlBar = URLBarView(style: .host)
  /// False hides the URL bar and moves the favorites up under the traffic-light strip. Arc hides it while the
  /// Toolbar is on (Arc 1.168, see `docs/plans/2026-10-23-arc-measurements.md`); the window controller sets it.
  public var showsURLBar = true {
    didSet {
      guard showsURLBar != oldValue else { return }
      urlBar.isHidden = !showsURLBar
      needsLayout = true
    }
  }
  public let favorites: FavoritesGridView
  /// The window's kind, "Incognito" (BH-174) or "Blank", centered in the footer band of a blank or incognito window's
  /// sidebar (#668). Hidden in a normal window.
  public let windowKindLabel: NSTextField = {
    let label = NSTextField(labelWithString: "Incognito")
    label.font = ShellType.sectionHeader.font
    label.alignment = .center
    label.lineBreakMode = .byTruncatingTail
    label.usesSingleLineMode = true
    label.cell?.isScrollable = false
    label.setAccessibilityIdentifier(AXID.Incognito.label)
    label.isHidden = true
    return label
  }()
  /// The Pages list of a blank or incognito window (#668): its own pages, never the shared sidebar. Hidden in a
  /// normal window.
  let privatePages: PrivatePagesView = {
    let view = PrivatePagesView(frame: .zero)
    view.isHidden = true
    return view
  }()
  /// The footer band holding `windowKindLabel` in a blank or incognito window, in place of the bottom bar.
  static let privateFooterHeight: CGFloat = 40
  /// Every Space page side by side; swipes and Space switches move it.
  public let pager = SpacePagerView(frame: .zero)
  /// The pager (C3 name).
  public var pagesHost: NSView { pager }
  public let bottomBar: NSView = WindowDragView(frame: .zero)
  public let archiveButton = SidebarBarButton(frame: .zero)
  public let newTabButton = SidebarBarButton(frame: .zero)
  public let spaceDots = SpaceDotsView(frame: .zero)
  /// The Extensions control, left of New Tab; nil for an engine without extensions (week-3 Decision 10). In a blank
  /// or incognito window, whose bottom bar is hidden, it sits at the trailing end of the footer band instead (#668).
  public var extensionsButton: ExtensionsButton? {
    didSet {
      guard extensionsButton !== oldValue else { return }
      oldValue?.removeFromSuperview()
      updateExtensionsButtonHost()
      applyButtonImages()
      needsLayout = true
    }
  }
  /// The Library button, right of Archive; nil for an engine with no downloads (#132, design/downloads, direction B).
  public var libraryButton: LibraryButton? {
    didSet {
      guard libraryButton !== oldValue else { return }
      oldValue?.removeFromSuperview()
      libraryButton?.flavor = flavor
      if let libraryButton { bottomBar.addSubview(libraryButton) }
      needsLayout = true
    }
  }
  public let topBarHeight: CGFloat
  /// The notice row above the bottom bar (#648) and the row list's fade while it shows; see
  /// `SidebarContainerView+Banner.swift`.
  let bannerSlot = SidebarBannerSlot()
  public var banner: SidebarBannerView { bannerSlot.view }
  /// Pages out of sight that play or record (#117); see `SidebarContainerView+MediaTray.swift`.
  let mediaTray = MediaTrayView(frame: .zero)

  public private(set) var currentPage: SpacePageView?
  public var currentOutline: SidebarOutlineView? { currentPage?.outlineView }

  public init(source: any SidebarSource, profile: String = "default",
              topBarHeight: CGFloat = ShellMetrics.standard.sidebarTopBarHeight) {
    self.favorites = FavoritesGridView(source: source, profile: profile)
    self.topBarHeight = topBarHeight
    super.init(frame: NSRect(x: 0, y: 0, width: ShellMetrics.standard.sidebarDefaultWidth, height: 800))
    for (button, symbol, label) in bottomButtons(archiveButton, newTabButton) {
      button.iconFlavor = flavor
      button.symbolName = symbol
      button.setAccessibilityLabelWithCell(label)
      bottomBar.addSubview(button)
    }
    spaceDots.autoresizingMask = []
    bottomBar.addSubview(spaceDots)
    urlBar.setAccessibilityIdentifier(AXID.Sidebar.urlBar)
    newTabButton.setAccessibilityIdentifierWithCell(AXID.Sidebar.newTab)
    // GS-035: hovering "+ New Tab" (with Cmd held and a URL on the clipboard) offers "Paste and Go".
    newTabButton.addTrackingArea(NSTrackingArea(rect: .zero,
                                                options: [.mouseEnteredAndExited, .activeInKeyWindow,
                                                          .inVisibleRect],
                                                owner: self, userInfo: nil))
    addTrackingArea(sidebarHoverArea)
    for view in [dragSurface, topBar, urlBar, favorites, pager, bottomBar] {
      view.autoresizingMask = []
      addSubview(view)
    }
    windowKindLabel.autoresizingMask = []
    windowKindLabel.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    addSubview(windowKindLabel)
    privatePages.autoresizingMask = []
    addSubview(privatePages)
    banner.autoresizingMask = []
    addSubview(mediaTray)
    mediaTray.onHeightChanged = { [weak self] in self?.mediaTrayHeightChanged() }
    addSubview(banner)
    pager.onRest = { [weak self] in self?.applyAppearanceAfterRest() }
  }

  /// A blank or incognito window's sidebar (#668): the Pages list, and the window's kind in the footer band where the
  /// bottom bar would be. Nowhere else in the window carries the kind (BH-174). A normal window shows neither.
  public func setPrivateKind(_ presentation: SidebarPresentation) {
    let isPrivate = presentation != .standard
    let kind = presentation == .incognito ? "Incognito" : "Blank"
    windowKindLabel.stringValue = kind
    windowKindLabel.isHidden = !isPrivate
    privatePages.isHidden = !isPrivate
    recolorShownNotices()
    bottomBar.isHidden = isPrivate
    updateExtensionsButtonHost()
    needsLayout = true
  }

  var isPrivate: Bool { !privatePages.isHidden }

  /// Puts the Extensions button in the bottom bar, or in the footer band of a private window. In the band it carries
  /// the non-key dimming itself; in the bottom bar the bar does.
  private func updateExtensionsButtonHost() {
    guard let extensionsButton else { return }
    let host: NSView = isPrivate ? self : bottomBar
    if extensionsButton.superview !== host {
      extensionsButton.removeFromSuperview()
      host.addSubview(extensionsButton)
    }
    extensionsButton.alphaValue = isPrivate && isDimmed ? Self.dimmedAlpha : 1
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  public override var isFlipped: Bool { true }
  public override var mouseDownCanMoveWindow: Bool { true }

  /// Puts `pages` into the pager (showing `index` without animating) and routes their horizontal swipes to it.
  public func setPages(_ pages: [SpacePageView], index: Int) {
    for (pageIndex, page) in pages.enumerated() {
      page.scrollView.horizontalGestureTarget = pager
      page.outlineView.onRowsChanged = { [weak self, weak page] in
        self?.bannerRowsChanged()
        if let page { self?.pager.pageRowsChanged(page) }
      }
      page.isPointerOverSidebar = { [weak self] in self?.isPointerInside ?? false }
      page.onFlavorChanged = { [weak self] in self?.pager.drawAhead.request() }
      page.setAccessibilitySelected(pageIndex == index)
    }
    pager.setPages(pages, index: index)
    for page in pages { page.syncSidebarHover() }          // a new Space's page may start under the pointer
  }

  /// Marks the committed Space's page (what `currentOutline` reads).
  public func setCurrent(page: SpacePageView?) {
    currentPage?.setAccessibilitySelected(false)
    currentPage = page
    page?.setAccessibilitySelected(true)
  }

  // MARK: Non-key dimming (BH-025)

  /// The sidebar's content opacity while the window is not key (design 5, OQ8). The traffic lights are the
  /// system's and keep their look; the content card is not part of this view.
  public static let dimmedAlpha: CGFloat = 0.6

  /// Dims the URL bar, Favorites, the Space pages and the bottom bar at once, without animation (design 5 and 8).
  /// Purely visual: hit-testing and accessibility do not change.
  public var isDimmed = false {
    didSet {
      guard isDimmed != oldValue else { return }
      let alpha = isDimmed ? Self.dimmedAlpha : 1
      for view in [urlBar, favorites, pager, bottomBar, windowKindLabel, privatePages, mediaTray,
                   banner.row] as [NSView] {
        view.alphaValue = alpha
      }
      updateExtensionsButtonHost()
    }
  }

  /// Flavor of the chrome around the pages (favorites, dots, buttons). Each page keeps its own Space's flavor.
  public private(set) var flavor: ThemeFlavor = .light

  private var appliedFlavor: ThemeFlavor?

  /// Recolors the chrome in this pass. No-op when `flavor` is already applied.
  ///
  /// A swipe or a keyboard switch flips the chrome inside one of its frames (#275), so only what shows is recolored
  /// there: hidden views take the flavor when they are shown (`recolorShownNotices`), and the inherited `appearance`,
  /// which invalidates every descendant, waits until the pager rests. So chrome that shows takes its color from
  /// `flavor`, never from its appearance, and what opens from the chrome applies the appearance first
  /// (`applyPendingSidebarAppearance()`).
  public func setFlavor(_ flavor: ThemeFlavor) {
    guard flavor != appliedFlavor else { return }
    appliedFlavor = flavor
    self.flavor = flavor
    favorites.flavor = flavor
    spaceDots.flavor = flavor
    urlBar.flavor = flavor
    recolorShownNotices()
    applyButtonImages()
    if !pager.isInteracting { applyAppearance() }
  }

  /// Runs work a moment after the pager came to rest, apart from the settle's own work. Tests run it by hand.
  var afterRest: @MainActor (@escaping @MainActor () -> Void) -> Void = { work in
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { MainActor.assumeIsolated(work) }
  }

  /// A mouse button is down: something is being dragged, such as a Split View divider.
  var mouseButtonsDown: @MainActor () -> Bool = { NSEvent.pressedMouseButtons != 0 }

  /// The step is waiting to run: every rest asks for it, one is enough.
  private var isAppearanceScheduled = false

  /// A swipe that begins before then keeps the appearance waiting for its own rest; a drag, until the button is up.
  private func applyAppearanceAfterRest() {
    guard !isAppearanceScheduled, let appliedFlavor,
          appearance?.name != Self.appearanceName(appliedFlavor) else { return }
    isAppearanceScheduled = true
    afterRest { [weak self] in
      guard let self else { return }
      self.isAppearanceScheduled = false
      guard !self.pager.isInteracting else { return }
      if self.mouseButtonsDown() { self.applyAppearanceAfterRest() } else { self.applyAppearance() }
    }
  }

  private static func appearanceName(_ flavor: ThemeFlavor) -> NSAppearance.Name { flavor == .dark ? .darkAqua : .aqua }

  /// The appearance menus, tooltips and drop previews opened from the chrome inherit.
  func applyAppearance() {
    guard appliedFlavor != nil else { return }
    let name = Self.appearanceName(flavor)
    if appearance?.name != name { appearance = NSAppearance(named: name) }
  }

  /// The flavor of the views most windows keep hidden: the banner, a private window's kind and its Pages list. Called
  /// on a flip and before any of them is shown; a hidden one costs nothing.
  func recolorShownNotices() {
    if !banner.isHidden { banner.flavor = flavor }
    if !mediaTray.isHidden { mediaTray.flavor = flavor }
    if !windowKindLabel.isHidden { windowKindLabel.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor() }
    if !privatePages.isHidden { privatePages.flavor = flavor }
  }

  private func bottomButtons(_ archive: SidebarBarButton, _ newTab: SidebarBarButton)
    -> [(SidebarBarButton, String, String)] {
    [(archive, "archivebox", "Archive"),
     (newTab, newTabOffersPasteAndGo ? "doc.on.clipboard" : "plus",
      newTabOffersPasteAndGo ? "Paste and Go" : "New Tab")]
  }

  /// GS-035 (BH-108): the bottom bar's + button offers "Paste and Go" while hovered with Cmd held and a URL on
  /// the clipboard. Set by the controller; swaps the symbol, tooltip and accessibility label.
  public var newTabOffersPasteAndGo = false {
    didSet {
      guard newTabOffersPasteAndGo != oldValue else { return }
      let label = newTabOffersPasteAndGo ? "Paste and Go" : "New Tab"
      newTabButton.setNameAndToolTip(label)
      if !newTabOffersPasteAndGo { newTabButton.toolTip = nil }
      applyButtonImages()
    }
  }

  /// Hover on the + button (the tracking area installed in `init`); the controller decides the GS-035 state.
  public var onNewTabHover: ((Bool) -> Void)?

  public override func mouseEntered(with event: NSEvent) {
    if event.trackingArea === sidebarHoverArea { setPointerInside(true) } else { onNewTabHover?(true) }
  }

  public override func mouseExited(with event: NSEvent) {
    if event.trackingArea === sidebarHoverArea { setPointerInside(false) } else { onNewTabHover?(false) }
  }

  // MARK: Sidebar hover (#689)

  /// The whole sidebar, Favorites and the bottom bar too: the pointer over it shows the Clear control above Today.
  private lazy var sidebarHoverArea = NSTrackingArea(
    rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
  /// The pointer is over the sidebar.
  private(set) var isPointerInside = false
  /// Where the pointer is now, for a sidebar that comes back on screen. Tests replace it.
  lazy var pointerIsInside: @MainActor () -> Bool = { [weak self] in
    guard let self, let window = self.window else { return false }
    return self.visibleRect.contains(self.convert(window.mouseLocationOutsideOfEventStream, from: nil))
  }

  func setPointerInside(_ inside: Bool) {
    isPointerInside = inside
    for case let page as SpacePageView in pager.pages { page.syncSidebarHover() }
  }

  /// A hidden sidebar gets no exit event.
  public override func viewDidHide() {
    super.viewDidHide()
    setPointerInside(false)
  }

  public override func viewDidUnhide() {
    super.viewDidUnhide()
    setPointerInside(pointerIsInside())
  }

  /// Bottom-bar symbols in the chrome flavor's colors, as cached bitmaps (no template tinting).
  private func applyButtonImages() {
    libraryButton?.flavor = flavor
    extensionsButton?.flavor = flavor
    for (button, symbol, _) in bottomButtons(archiveButton, newTabButton) {
      button.iconFlavor = flavor
      button.symbolName = symbol
    }
  }

  public override func layout() {
    super.layout()
    let width = bounds.width
    let padding = SidebarMetrics.horizontalPadding
    let bottomHeight = SidebarMetrics.bottomBarHeight
    dragSurface.frame = bounds
    topBar.frame = NSRect(x: 0, y: 0, width: width, height: topBarHeight)
    urlBar.frame = NSRect(x: padding, y: topBarHeight + SidebarMetrics.urlBarTopGap,
                          width: max(0, width - 2 * padding), height: SidebarMetrics.urlBarHeight)
    let favoritesWidth = FavoritesLayout.contentWidth(sidebarWidth: width)
    favorites.updateColumns(contentWidth: favoritesWidth)     // before its height: the columns set the rows
    let showsFavorites = !favorites.isHidden
    let favoritesHeight = showsFavorites ? favorites.preferredHeight : 0
    let favoritesY = (showsURLBar ? urlBar.frame.maxY : topBarHeight) + (showsFavorites ? SidebarMetrics.favoritesTopGap : 0)
    favorites.frame = NSRect(x: padding, y: favoritesY, width: favoritesWidth, height: favoritesHeight)
    layoutPrivatePages()
    let pagesY = favoritesY + favoritesHeight + (favoritesHeight > 0 ? SidebarMetrics.favoritesBottomGap : 0)
    fitMediaTray(room: bounds.height - pagesY - bottomHeight - bannerSlot.reservedHeight)
    let pagerFrame = NSRect(x: 0, y: pagesY, width: width,
                            height: max(0, bounds.height - pagesY - bottomHeight - bannerSlot.reservedHeight
                                            - mediaTrayReservedHeight))
    if pager.frame != pagerFrame { pager.frame = pagerFrame }
    bottomBar.frame = NSRect(x: 0, y: max(pagesY, bounds.height - bottomHeight), width: width, height: bottomHeight)
    layoutBanner()
    let buttonSize = SidebarMetrics.bottomBarButtonSize
    let buttonY = ((bottomHeight - buttonSize) / 2).rounded()
    archiveButton.frame = NSRect(x: padding, y: buttonY, width: buttonSize, height: buttonSize)
    newTabButton.frame = NSRect(x: width - padding - buttonSize, y: buttonY, width: buttonSize, height: buttonSize)
    let gap = ControlStyle.iconGap
    var trailing = newTabButton.frame.minX
    if let extensionsButton, !isPrivate {
      extensionsButton.frame = NSRect(x: trailing - gap - buttonSize, y: buttonY, width: buttonSize, height: buttonSize)
      trailing = extensionsButton.frame.minX
    }
    var dotsX = archiveButton.frame.maxX
    if let libraryButton {
      libraryButton.frame = NSRect(x: dotsX + gap, y: buttonY, width: buttonSize, height: buttonSize)
      dotsX = libraryButton.frame.maxX
    }
    spaceDots.frame = NSRect(x: dotsX, y: 0, width: max(0, trailing - dotsX), height: bottomHeight)
  }

  /// The Pages list from under the address bar down to the footer band, the window's kind centered in that band and
  /// the Extensions button at its trailing end, where the bottom bar has it. The label keeps a button's width clear on
  /// both sides, so it stays centered and never runs under the button. The band never scrolls with the list. A banner
  /// (#648) keeps its place above the bottom bar's band, which is taller than the footer: while it reserves space, the
  /// list ends above it, as the row list of a normal window does.
  private func layoutPrivatePages() {
    guard isPrivate else { return }
    let padding = SidebarMetrics.horizontalPadding
    let footer = Self.privateFooterHeight
    let top = showsURLBar ? urlBar.frame.maxY : topBarHeight
    let reserved = bannerSlot.reservedHeight
    let bottomInset = reserved > 0 ? SidebarMetrics.bottomBarHeight + reserved : footer
    privatePages.frame = NSRect(x: padding, y: top, width: max(0, bounds.width - 2 * padding),
                                height: max(0, bounds.height - bottomInset - top))
    let buttonSize = SidebarMetrics.bottomBarButtonSize
    let labelInset = padding + (extensionsButton == nil ? 0 : buttonSize)
    let labelHeight = ceil(windowKindLabel.intrinsicContentSize.height)
    windowKindLabel.frame = NSRect(x: labelInset, y: (bounds.height - footer + (footer - labelHeight) / 2).rounded(),
                                   width: max(0, bounds.width - 2 * labelInset), height: labelHeight)
    extensionsButton?.frame = NSRect(x: bounds.width - padding - buttonSize,
                                     y: (bounds.height - footer + (footer - buttonSize) / 2).rounded(),
                                     width: buttonSize, height: buttonSize)
  }

  /// Trackpad swipes starting over the Favorites grid, bottom bar, or other sidebar chrome outside the outline page
  /// the Spaces (#98, M1, GS-001).
  public override func scrollWheel(with event: NSEvent) {
    guard event.phase != [] || event.momentumPhase != [] else {
      super.scrollWheel(with: event)
      return
    }
    pager.scrollWheel(with: event)
  }
}
