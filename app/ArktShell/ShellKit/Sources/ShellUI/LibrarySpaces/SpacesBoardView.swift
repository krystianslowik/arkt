import AppKit

/// The views of the Library's board: columns side by side in a view that scrolls sideways, a fade at the trailing edge
/// while more follow, and the toast. Undo and Redo reach the board's moves here while the focus is in it.
@MainActor
final class SpacesBoardView: NSView, NSMenuItemValidation {
  let scrollView = NSScrollView(frame: .zero)
  let columnsView = SpacesColumnsView(frame: .zero)
  let fade = SpacesFadeView(frame: .zero)
  let toastView = ToastView(frame: .zero)
  private(set) var columns: [SpacesColumnView] = []
  var onUndo: (@MainActor () -> Void)?
  var onRedo: (@MainActor () -> Void)?
  var canUndo: (@MainActor () -> Bool)?
  var canRedo: (@MainActor () -> Bool)?
  /// The view came into a window, or its window came back on screen.
  var onShown: (@MainActor () -> Void)?
  private var shownObservers: [any NSObjectProtocol] = []

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    scrollView.drawsBackground = false
    scrollView.hasHorizontalScroller = true
    scrollView.hasVerticalScroller = false
    scrollView.scrollerStyle = .overlay
    scrollView.autohidesScrollers = true
    scrollView.verticalScrollElasticity = .none
    scrollView.documentView = columnsView
    scrollView.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(boardScrolled(_:)),
                                           name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    for view in [scrollView, fade, toastView] as [NSView] { addSubview(view) }
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("Spaces")
    setAccessibilityIdentifier(AXID.LibrarySpaces.root)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  /// Shows `next` from left to right; views that stay keep what they show.
  func setColumns(_ next: [SpacesColumnView]) {
    guard next.map(ObjectIdentifier.init) != columns.map(ObjectIdentifier.init) else { return }
    for view in columns where !next.contains(where: { $0 === view }) {
      view.giveUpFocus()
      view.removeFromSuperview()
    }
    columns = next
    for view in next where view.superview == nil { columnsView.addSubview(view) }
    columnsView.setAccessibilityChildrenInNavigationOrder(next)
    needsLayout = true
  }

  override func layout() {
    super.layout()
    scrollView.frame = bounds
    let clip = scrollView.contentView.bounds.size
    columnsView.frame = NSRect(x: 0, y: 0, width: max(clip.width, SpacesMetrics.boardWidth(columns.count)),
                               height: clip.height)
    for (index, view) in columns.enumerated() {
      let top = SpacesMetrics.boardTop
      view.frame = NSRect(x: SpacesMetrics.columnX(index), y: top, width: SpacesMetrics.columnWidth,
                          height: max(0, clip.height - top - SpacesMetrics.boardBottom))
    }
    let width = (bounds.width * SpacesMetrics.fadeShare).rounded()
    fade.frame = NSRect(x: bounds.width - width, y: 0, width: width, height: bounds.height)
    let size = toastView.preferredSize(maxWidth: max(0, bounds.width - 2 * SpacesMetrics.toastBottom))
    toastView.frame = NSRect(x: ((bounds.width - size.width) / 2).rounded(),
                             y: bounds.height - SpacesMetrics.toastBottom - size.height, width: size.width,
                             height: size.height)
    updateFade()
  }

  @objc private func boardScrolled(_ note: Notification) {
    updateFade()
    for column in columns { column.table.hoverUnderPointer() }
  }

  private func updateFade() {
    fade.isHidden = scrollView.contentView.bounds.maxX >= SpacesMetrics.boardWidth(columns.count)
      - SpacesMetrics.boardTrailing
  }

  /// Scrolls so that the whole of `column` shows, clear of the fade.
  func reveal(_ column: SpacesColumnView) {
    let isLast = column === columns.last
    let trailing = isLast ? SpacesMetrics.boardTrailing : fade.frame.width
    columnsView.scrollToVisible(NSRect(x: column.frame.minX - SpacesMetrics.boardLeading, y: 0,
                                       width: SpacesMetrics.boardLeading + column.frame.width + trailing, height: 1))
  }

  /// Where the board scrolls to, `step` further, while a drag rests near its left or right edge; nil: nowhere.
  func scrollTarget(forDragAt windowPoint: NSPoint, step: CGFloat) -> CGFloat? {
    let clip = scrollView.contentView.bounds
    return SpacesMetrics.scrolled(clip.minX, by: step, dragAt: convert(windowPoint, from: nil).x,
                                  edges: 0..<max(0, bounds.width), limit: columnsView.frame.width - clip.width)
  }

  func scroll(toX x: CGFloat) {
    scrollView.contentView.scroll(to: NSPoint(x: x, y: scrollView.contentView.bounds.minY))
    scrollView.reflectScrolledClipView(scrollView.contentView)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    for observer in shownObservers { NotificationCenter.default.removeObserver(observer) }
    shownObservers = []
    guard let window else { return }
    for name in [NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeKeyNotification] {
      shownObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) {
        [weak self] _ in MainActor.assumeIsolated { self?.onShown?() }
      })
    }
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    onShown?()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    toastView.theme = ToastView.plainTheme(archiveFlavor)
  }

  // MARK: Undo

  @objc func undo(_ sender: Any?) { onUndo?() }
  @objc func redo(_ sender: Any?) { onRedo?() }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(undo(_:)): canUndo?() ?? false
    case #selector(redo(_:)): canRedo?() ?? false
    default: true
    }
  }
}

/// The columns' container, for a drag between and beside the columns. Nothing lands there, but the board scrolls, and
/// that can bring a column under the pointer.
@MainActor
final class SpacesColumnsView: NSView {
  weak var owner: (any SpacesColumnOwner)?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    registerForDraggedTypes([.spacesBoardNode])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    isBoardDrag(sender) ? drag(at: sender.draggingLocation) : []
  }

  override func draggingExited(_ sender: (any NSDraggingInfo)?) { owner?.dragLeft(self) }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    guard isBoardDrag(sender) else { return false }
    sender.animatesToDestination = false
    return owner?.performDrop(at: sender.draggingLocation) ?? false
  }

  func drag(at windowPoint: NSPoint) -> NSDragOperation { owner?.dragMoved(to: windowPoint, over: self) ?? [] }
}

extension NSView {
  /// Whether the drag started on the board of this window.
  func isBoardDrag(_ info: any NSDraggingInfo) -> Bool {
    guard let source = info.draggingSource as? SpacesColumnTable else { return false }
    return source.window === window
  }
}

/// The window's own color coming in over the trailing edge. A gradient on top, not a mask: a mask would make the whole
/// board draw off screen first at every frame of a scroll.
@MainActor
final class SpacesFadeView: NSView {
  private let gradient = CAGradientLayer()

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    gradient.startPoint = CGPoint(x: 0, y: 0.5)
    gradient.endPoint = CGPoint(x: 1, y: 0.5)
    layer?.addSublayer(gradient)
    hideFromAccessibility()
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private func restyle() {
    let surface = AlertTokens.dialogSurface.resolve(archiveFlavor).cgColor
    ArchiveMotion.set { gradient.colors = [surface.copy(alpha: 0) ?? surface, surface] }
  }

  override func layout() {
    super.layout()
    ArchiveMotion.set { gradient.frame = bounds }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }
}
