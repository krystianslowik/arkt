import AppKit
import Motion

// The one shell of the popovers (#1197, design/look-2027/README.md, group 2): a solid panel with a tail that points at
// the middle of its control. Geometry, surface, motion and the rule of one popover at a time are here; a popover's
// controller owns what it shows and when it closes.

enum PopoverMetrics {
  static let corner = ShellRadius.popover
  /// Around rows; forms and cards take `formPadding`.
  static let padding: CGFloat = 6
  static let formPadding: CGFloat = 16
  /// From the panel's edge to its text.
  static let textInset: CGFloat = 16
  /// From the panel's edge to a label: its text starts a little further in, on `textInset`.
  static let labelInset = textInset - DialogSheetView.labelTextInset
  /// From the panel's edge to hairlines, pickers and the buttons of rows and footer: one line.
  static let lineInset: CGFloat = 10
  static let rowHeight: CGFloat = 32
  static let tallRowHeight: CGFloat = 44
  /// A title line with its space above and below, under the padding.
  static let headerHeight: CGFloat = 36
  static let titleTop: CGFloat = 8
  static let titleHeight: CGFloat = 20
  /// A hairline with the 6 above and below it.
  static let hairlineBlock: CGFloat = 13
  static let hairlineTop: CGFloat = 6
  /// The footer's small buttons, 10 from the panel's bottom with the padding.
  static let footerHeight: CGFloat = 30
  static let footerTop: CGFloat = 2

  static let tailHeight: CGFloat = 7
  static let tailHalfWidth: CGFloat = 11
  /// From the control to the panel's edge; the tail's tip ends 3 before the control.
  static let distance: CGFloat = 10
  /// From the middle of the tail to the panel's edge beside it, at least.
  static let tailInset: CGFloat = 26
  static let windowMargin: CGFloat = 8
}

/// The parts of a popover with a title, a list and a footer, for a panel of `size`, y down: title and footer stay, the
/// list between them scrolls when the panel is lower than its content.
struct PopoverLayout: Equatable {
  var title: CGRect
  var list: CGRect
  var hairline: CGRect
  /// The line of the footer's buttons: one at each end.
  var footer: CGRect

  init(size: CGSize) {
    typealias M = PopoverMetrics
    title = CGRect(x: M.labelInset, y: M.padding + M.titleTop, width: max(0, size.width - 2 * M.labelInset),
                   height: M.titleHeight)
    let footerTop = size.height - M.padding - M.footerHeight
    let listTop = M.padding + M.headerHeight
    list = CGRect(x: M.padding, y: listTop, width: max(0, size.width - 2 * M.padding),
                  height: max(0, footerTop - M.hairlineBlock - listTop))
    let line = max(0, size.width - 2 * M.lineInset)
    hairline = CGRect(x: M.lineInset, y: footerTop - M.hairlineBlock + M.hairlineTop, width: line, height: 1)
    footer = CGRect(x: M.lineInset, y: footerTop + M.footerTop, width: line, height: ControlStyle.small.height)
  }

  /// The height of a panel whose list is `list` high.
  static func height(list: CGFloat) -> CGFloat {
    typealias M = PopoverMetrics
    return M.padding + M.headerHeight + list + M.hairlineBlock + M.footerHeight + M.padding
  }
}

/// Where the tail stands: on which edge of the panel, and how far its middle is from the panel's left (top and bottom)
/// or top (leading and trailing).
struct PopoverTail: Equatable, Sendable {
  enum Edge: Sendable { case top, bottom, leading, trailing }
  var edge: Edge
  var offset: CGFloat

  /// The tip for a panel of `size`, in the panel's own coordinates with y down.
  func tip(size: CGSize) -> CGPoint {
    let height = PopoverMetrics.tailHeight
    return switch edge {
    case .top: CGPoint(x: offset, y: -height)
    case .bottom: CGPoint(x: offset, y: size.height + height)
    case .leading: CGPoint(x: -height, y: offset)
    case .trailing: CGPoint(x: size.width + height, y: offset)
    }
  }

  /// `body` with the strip the tail stands in. `flipped`: y grows downward.
  func frame(around body: CGRect, flipped: Bool) -> CGRect {
    let height = PopoverMetrics.tailHeight
    var frame = body
    switch edge {
    case .top, .bottom:
      frame.size.height += height
      if (edge == .top) == flipped { frame.origin.y -= height }
    case .leading, .trailing:
      frame.size.width += height
      if edge == .leading { frame.origin.x -= height }
    }
    return frame
  }
}

/// Where a popover goes for its control.
struct PopoverPlacement: Equatable, Sendable {
  /// The side of the control the panel is on.
  enum Side: Sendable { case above, below, leading, trailing }

  /// The panel without its tail. Lower than asked when neither side has the room: the content scrolls.
  var body: CGRect
  var tail: PopoverTail
  var side: Side

  /// The first of `sides` with room for `size`, else the one with the most. All rectangles share one coordinate system;
  /// `flipped` says whether its y grows downward. `lead` is the wished distance from the panel's left (or top) to the
  /// tail; the panel leaves it to stay `windowMargin` inside `bounds`, and the tail stays on the control's middle as
  /// long as it is `tailInset` from the panel's edges.
  static func place(_ size: CGSize, at control: CGRect, in bounds: CGRect, sides: [Side],
                    lead: CGFloat = PopoverMetrics.tailInset, flipped: Bool) -> PopoverPlacement {
    func turned(_ rect: CGRect) -> CGRect {
      flipped ? rect : CGRect(x: rect.minX, y: -rect.maxY, width: rect.width, height: rect.height)
    }
    let control = turned(control)
    let inner = turned(bounds).insetBy(dx: PopoverMetrics.windowMargin, dy: PopoverMetrics.windowMargin)
    let distance = PopoverMetrics.distance
    func room(_ side: Side) -> CGFloat {
      switch side {
      case .above: control.minY - distance - inner.minY
      case .below: inner.maxY - control.maxY - distance
      case .leading: control.minX - distance - inner.minX
      case .trailing: inner.maxX - control.maxX - distance
      }
    }
    func fits(_ side: Side) -> Bool {
      room(side) >= (side == .above || side == .below ? size.height : size.width)
    }
    let vertical = sides.filter { $0 == .above || $0 == .below }
    let side = sides.first(where: fits) ?? vertical.max { room($0) < room($1) } ?? sides.first ?? .below

    /// The panel's start and the tail along the edge.
    func along(_ middle: CGFloat, length: CGFloat, from low: CGFloat, to high: CGFloat) -> (CGFloat, CGFloat) {
      let inset = min(PopoverMetrics.tailInset, length / 2)
      // A lead longer than the panel would leave the tail behind: the panel goes along with the control.
      let lead = min(lead, length - inset)
      let start = max(low, min((middle - lead).rounded(.down), high - length))
      return (start, min(max(middle - start, inset), length - inset))
    }
    var body = CGRect(origin: .zero, size: size)
    let tail: PopoverTail
    switch side {
    case .above, .below:
      body.size.height = max(0, min(size.height, room(side)))
      let (x, offset) = along(control.midX, length: size.width, from: inner.minX, to: inner.maxX)
      body.origin = CGPoint(x: x, y: side == .above ? control.minY - distance - body.height : control.maxY + distance)
      tail = PopoverTail(edge: side == .above ? .bottom : .top, offset: offset)
    case .leading, .trailing:
      body.size.height = max(0, min(size.height, inner.height))
      let (y, offset) = along(control.midY, length: body.height, from: inner.minY, to: inner.maxY)
      body.origin = CGPoint(x: side == .leading ? control.minX - distance - size.width : control.maxX + distance, y: y)
      tail = PopoverTail(edge: side == .leading ? .trailing : .leading, offset: offset)
    }
    return PopoverPlacement(body: turned(body), tail: tail, side: side)
  }
}

extension NSView {
  /// Puts this view, a popover inside its window, beside `control` (`host`'s coordinates) and returns its tail. A form
  /// does not scroll: in a window too low for it, it keeps its height and its top.
  func placeAsPopover(at control: CGRect, in host: NSView, sides: [PopoverPlacement.Side],
                      lead: CGFloat = PopoverMetrics.tailInset) -> PopoverTail {
    let size = frame.size
    let placement = PopoverPlacement.place(size, at: control, in: host.bounds, sides: sides, lead: lead,
                                           flipped: host.isFlipped)
    var frame = placement.body
    if !host.isFlipped { frame.origin.y = frame.maxY - size.height }
    frame.size.height = size.height
    self.frame = frame
    // Stays level with its control when the window resizes: the margin below is the flexible one.
    autoresizingMask = host.isFlipped ? [.maxYMargin] : [.minYMargin]
    return placement.tail
  }
}

// MARK: - Surface

/// The fill, the edge and, for a popover inside its window, the shadow: one path around panel and tail, in the
/// coordinates of a flipped view as large as the panel. The tail is outside that view's bounds.
@MainActor
final class PopoverSurface {
  let fill = CAShapeLayer()
  let edge = CAShapeLayer()
  /// Dims the tail while a question dims the panel's content, which does not reach the tail; nil otherwise.
  private(set) var tailDim: CAShapeLayer?
  private let edgeMask = CAShapeLayer()
  /// Empty for a popover with a window of its own: the system draws that shadow from the window's shape.
  let shadows: [CAShapeLayer]
  private let corner: CGFloat
  /// Draws what was drawn last again: Increase Contrast can change while the popover is open.
  private var redraw: (() -> Void)?
  private var contrastObserver: (any NSObjectProtocol)?

  init(in host: CALayer?, castsShadow: Bool, corner: CGFloat = PopoverMetrics.corner) {
    self.corner = corner
    shadows = castsShadow ? [CAShapeLayer(), CAShapeLayer()] : []
    edge.fillColor = nil
    edge.mask = edgeMask
    for (index, layer) in (shadows + [fill, edge]).enumerated() { host?.insertSublayer(layer, at: UInt32(index)) }
    contrastObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.redraw?() } }
  }

  isolated deinit {
    if let contrastObserver { NSWorkspace.shared.notificationCenter.removeObserver(contrastObserver) }
  }

  var isHidden = false {
    didSet { for layer in shadows + [fill, edge] where layer.isHidden != isHidden { layer.isHidden = isHidden } }
  }

  /// Dims the tail with `fade`, over the fill and the edge; nil takes the dim away.
  func dimTail(_ fade: CABasicAnimation?) {
    tailDim?.removeFromSuperlayer()
    tailDim = nil
    guard let fade else { return }
    let dim = CAShapeLayer()
    edge.superlayer?.insertSublayer(dim, above: edge)
    tailDim = dim
    redraw?()
    dim.add(fade, forKey: "tailDim")
  }

  /// The panel with its tail; nil draws the panel alone. The tail reaches one point into the panel, so no seam shows
  /// where the corner has begun to curve away under its foot.
  static func path(size: CGSize, tail: PopoverTail?, corner: CGFloat = PopoverMetrics.corner) -> CGPath {
    let panel = ControlStyle.path(in: CGRect(origin: .zero, size: size), corner: corner)
    guard let tail else { return panel }
    return panel.union(tailPath(tail, size: size))
  }

  private static func tailPath(_ tail: PopoverTail, size: CGSize) -> CGPath {
    /// `along` the edge from the tail's middle, `out` of the panel.
    func point(_ along: CGFloat, _ out: CGFloat) -> CGPoint {
      switch tail.edge {
      case .top: CGPoint(x: tail.offset + along, y: -out)
      case .bottom: CGPoint(x: tail.offset + along, y: size.height + out)
      case .leading: CGPoint(x: -out, y: tail.offset + along)
      case .trailing: CGPoint(x: size.width + out, y: tail.offset + along)
      }
    }
    let half = PopoverMetrics.tailHalfWidth, height = PopoverMetrics.tailHeight
    let path = CGMutablePath()
    path.move(to: point(-half, -1))
    path.addLine(to: point(-half, 0))
    path.addCurve(to: point(0, height), control1: point(-6, 0), control2: point(-3, height))
    path.addCurve(to: point(half, 0), control1: point(3, height), control2: point(6, 0))
    path.addLine(to: point(half, -1))
    path.closeSubpath()
    return path
  }

  func update(size: CGSize, tail: PopoverTail?, flavor: ThemeFlavor, scale: CGFloat) {
    redraw = { [weak self] in self?.update(size: size, tail: tail, flavor: flavor, scale: scale) }
    let path = Self.path(size: size, tail: tail, corner: corner)
    let contrast = ControlStyle.increaseContrast()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    for layer in shadows + [fill, edge, edgeMask] {
      layer.frame = CGRect(origin: .zero, size: size)
      layer.contentsScale = scale
      layer.path = path
    }
    let color = ShellTokens.panelSurface.resolve(flavor).cgColor
    fill.fillColor = color
    if let tailDim {
      tailDim.frame = CGRect(origin: .zero, size: size)
      tailDim.contentsScale = scale
      tailDim.path = path.subtracting(CGPath(rect: tailDim.bounds, transform: nil))
      tailDim.fillColor = AlertTokens.pageDim.resolve(flavor).cgColor
    }
    // The mask keeps the inner half of the line.
    edge.lineWidth = contrast ? 2 : 1
    edge.strokeColor = (contrast ? ShellTokens.increasedContrastEdge : ShellTokens.overlayEdge).resolve(flavor).cgColor
    let token = ShellTokens.overlayShadow
    for (layer, shadow) in zip(shadows, [(token.color, token.radius, token.offsetY),
                                         (token.contactColor, token.contactRadius, token.contactOffsetY)]) {
      layer.fillColor = color                           // hidden under the fill; only its shadow shows
      layer.shadowPath = path
      layer.shadowColor = shadow.0.resolve(flavor).cgColor
      layer.shadowOpacity = 1
      layer.shadowRadius = shadow.1
      layer.shadowOffset = CGSize(width: 0, height: shadow.2)
    }
  }
}

// MARK: - Motion

enum PopoverMotion {
  static let openDuration: CFTimeInterval = 0.18
  static let closeDuration: CFTimeInterval = 0.10
  static let openScale: CGFloat = 0.97
  static let curve = MotionCurve(0.2, 1, 0.4, 1)
  static let fadeKey = "appear.opacity"
  static let scaleKey = "appear.transform"

  /// Opacity, and scale from `tip` (in `view`'s coordinates) without Reduce Motion.
  @MainActor
  static func open(_ view: NSView, from tip: CGPoint, reduceMotion: Bool,
                   duration: CFTimeInterval = openDuration) {
    guard let layer = view.layer else { return }
    func animation(_ keyPath: String, from: Any, to: Any) -> CABasicAnimation {
      let animation = CABasicAnimation(keyPath: keyPath)
      animation.fromValue = from
      animation.toValue = to
      animation.duration = duration
      animation.timingFunction = curve.timingFunction
      return animation
    }
    layer.removeAnimation(forKey: scaleKey)
    layer.add(animation("opacity", from: 0, to: 1), forKey: fadeKey)
    guard !reduceMotion else { return }
    let start = DialogMotion.transform(scale: openScale, offsetY: 0, about: view.convertToLayer(tip),
                                       bounds: layer.bounds, layerAnchor: layer.anchorPoint)
    layer.add(animation("transform", from: NSValue(caTransform3D: start),
                        to: NSValue(caTransform3D: CATransform3DIdentity)), forKey: scaleKey)
  }

  /// Fades `view` out from what it shows now, then calls `done`.
  @MainActor
  static func close(_ view: NSView, done: @escaping @MainActor () -> Void) {
    guard let layer = view.layer, view.window != nil else { return done() }
    CATransaction.begin()
    CATransaction.setCompletionBlock { MainActor.assumeIsolated { done() } }
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = layer.presentation()?.opacity ?? 1
    fade.toValue = 0
    fade.duration = closeDuration
    fade.timingFunction = MotionCurve.strongEaseOut.timingFunction
    view.alphaValue = 0
    layer.add(fade, forKey: fadeKey)
    CATransaction.commit()
  }
}

// MARK: - One at a time

/// One popover in a window at a time: a popover about to open closes the one that is. The open one lies above the
/// questions and messages of the pages, which ask where it is.
@MainActor
enum OpenPopover {
  /// The panel without its tail, and the tail. The view is in the window, or in a child window of its own.
  struct Shape {
    let view: NSView
    let tail: PopoverTail?
  }

  @MainActor private final class Entry {
    weak var owner: AnyObject?
    weak var window: NSWindow?
    let close: @MainActor () -> Void
    weak var view: NSView?
    var tail: @MainActor () -> PopoverTail? = { nil }
    var observers: [any NSObjectProtocol] = []

    init(owner: AnyObject, window: NSWindow, close: @escaping @MainActor () -> Void) {
      self.owner = owner
      self.window = window
      self.close = close
    }

    isolated deinit {
      for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }
  }

  /// A popover opened, moved, changed its size or closed. The object is its window.
  static let didChange = Notification.Name("OpenPopover.didChange")

  private static var entries: [ObjectIdentifier: Entry] = [:]

  /// Call before the popover takes the keyboard, so that what the old one gives back is what the new one notes.
  static func willOpen(_ owner: AnyObject, in window: NSWindow, close: @escaping @MainActor () -> Void) {
    let previous = entries[ObjectIdentifier(window)]
    entries[ObjectIdentifier(window)] = Entry(owner: owner, window: window, close: close)
    if let old = previous?.owner, old !== owner { previous?.close() }
  }

  /// Call when the popover is in place: `view` is its panel.
  static func didOpen(_ owner: AnyObject, view: NSView, tail: @escaping @MainActor () -> PopoverTail? = { nil }) {
    guard let entry = entries.values.first(where: { $0.owner === owner }), let window = entry.window else { return }
    entry.view = view
    entry.tail = tail
    let changed: @Sendable (Notification) -> Void = { [weak window] _ in
      MainActor.assumeIsolated { NotificationCenter.default.post(name: didChange, object: window) }
    }
    var watched: [(Notification.Name, AnyObject)] = [(NSView.frameDidChangeNotification, view)]
    if let own = view.window, own !== window {
      watched += [(NSWindow.didMoveNotification, own), (NSWindow.didResizeNotification, own)]
    }
    entry.observers = watched.map {
      NotificationCenter.default.addObserver(forName: $0.0, object: $0.1, queue: nil, using: changed)
    }
    NotificationCenter.default.post(name: didChange, object: window)
  }

  static func didClose(_ owner: AnyObject) {
    let closed = entries.values.filter { $0.owner === owner }
    entries = entries.filter { $0.value.owner != nil && $0.value.owner !== owner }
    for entry in closed { NotificationCenter.default.post(name: didChange, object: entry.window) }
  }

  /// Where the open popover of `window` is, once it is in place.
  static func shape(in window: NSWindow) -> Shape? {
    guard let entry = entries[ObjectIdentifier(window)], entry.owner != nil, let view = entry.view else { return nil }
    return Shape(view: view, tail: entry.tail())
  }

  /// Whether a popover is open in `window`.
  static func isOpen(in window: NSWindow) -> Bool { entries[ObjectIdentifier(window)]?.owner != nil }
}

// MARK: - A popover with a window of its own

/// The window of a popover that may reach out of its parent's content or must stay above the page: transparent, as
/// large as panel and tail, with the system's shadow around both. Inside, a view as large as the panel draws the
/// surface and clips the content to the panel's corner.
@MainActor
final class PopoverPanel {
  let panel: DialogWindow
  let content: NSView
  let body: PopoverBodyView
  private let root: NSView
  private(set) var placement: PopoverPlacement?
  private var resizeObserver: (any NSObjectProtocol)?

  init(content: NSView, label: String, identifier: String? = nil) {
    self.content = content
    body = PopoverBodyView(content: content)
    let bounds = NSRect(origin: .zero, size: content.frame.size)
    root = NSView(frame: bounds)
    root.wantsLayer = true
    root.addSubview(body)
    panel = DialogWindow(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                         defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.becomesKeyOnlyIfNeeded = true
    panel.setAccessibilitySubrole(.dialog)
    panel.setAccessibilityLabel(label)
    if let identifier { panel.setAccessibilityIdentifier(identifier) }
    panel.contentView = root
  }

  isolated deinit {
    if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
  }

  /// Calls `place` whenever `parent` changes its size: a child window moves along with its parent, but the control
  /// moves within it.
  func follow(_ parent: NSWindow, place: @escaping @MainActor () -> Void) {
    resizeObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didResizeNotification, object: parent, queue: nil
    ) { _ in MainActor.assumeIsolated { place() } }
  }

  /// The panel without its tail, on screen.
  var bodyFrame: NSRect { placement?.body ?? panel.frame }

  /// Moves the window to `placement` (screen coordinates) and lays the content out for it.
  func place(_ placement: PopoverPlacement, display: Bool = false) {
    self.placement = placement
    let frame = placement.tail.frame(around: placement.body, flipped: false)
    panel.setFrame(frame, display: false)
    root.frame = NSRect(origin: .zero, size: frame.size)
    body.tail = placement.tail
    body.frame = placement.body.offsetBy(dx: -frame.minX, dy: -frame.minY)
    body.layoutSubtreeIfNeeded()
    if display { panel.displayIfNeeded() }
    panel.invalidateShadow()
  }

  /// `placement` for the panel's content at `size` beside `control`, a rectangle of `parent`'s window coordinates.
  func place(_ size: CGSize, at control: NSRect, in parent: NSWindow, sides: [PopoverPlacement.Side],
             lead: CGFloat = PopoverMetrics.tailInset) {
    let next = PopoverPlacement.place(size, at: parent.convertToScreen(control), in: parent.frame, sides: sides,
                                      lead: lead, flipped: false)
    // The parent may have taken the panel along since.
    if next != placement || panel.frame != next.tail.frame(around: next.body, flipped: false) {
      place(next, display: panel.isVisible)
    }
  }

  func show(over parent: NSWindow, takesKey: Bool, reduceMotion: Bool) {
    if panel.appearance == nil { panel.appearance = parent.appearance }     // a child window does not inherit it
    parent.addChildWindow(panel, ordered: .above)
    panel.orderFront(nil)
    if takesKey { panel.makeKey() }
    guard let placement else { return }
    CATransaction.begin()
    // The shadow is the one of the shape drawn at that moment.
    CATransaction.setCompletionBlock { [weak panel] in MainActor.assumeIsolated { panel?.invalidateShadow() } }
    PopoverMotion.open(root, from: root.convert(placement.tail.tip(size: body.bounds.size), from: body),
                       reduceMotion: reduceMotion)
    CATransaction.commit()
  }

  /// Takes the window away: with a fade, or at once when a key closed it.
  func leave(atOnce: Bool) {
    let window = panel, body = body
    let remove = { @MainActor in
      body.removeFromSuperview()                          // a closed panel keeps no rows
      window.parent?.removeChildWindow(window)
      window.orderOut(nil)
    }
    guard !atOnce, window.parent != nil else { return remove() }
    NSAnimationContext.runAnimationGroup({ context in
      context.duration = PopoverMotion.closeDuration
      window.animator().alphaValue = 0
    }, completionHandler: { MainActor.assumeIsolated { remove() } })
  }

  /// The entrance animations, for tests.
  var entranceAnimations: [String: CABasicAnimation] {
    guard let layer = root.layer else { return [:] }
    return (layer.animationKeys() ?? []).reduce(into: [:]) { found, key in
      found[key] = layer.animation(forKey: key) as? CABasicAnimation
    }
  }
}

/// A panel without a tail inside its window.
@MainActor
class PanelView: NSView {
  private lazy var surface = PopoverSurface(in: layer, castsShadow: true)

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    needsLayout = true
  }

  override func layout() {
    super.layout()
    surface.update(size: bounds.size, tail: nil, flavor: archiveFlavor, scale: window?.backingScaleFactor ?? 2)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }
}

/// The panel itself: the surface under a clip with the content. Dialogs without a tail use it too.
@MainActor
final class PopoverBodyView: NSView {
  let clip = NSView()
  let content: NSView
  var tail: PopoverTail? { didSet { if tail != oldValue { needsLayout = true } } }
  /// How far the panel reaches above its content, out of its window: a dialog hung from an edge has no upper corners.
  var overhang: CGFloat = 0 { didSet { needsLayout = true } }
  private let corner: CGFloat
  private(set) lazy var surface = PopoverSurface(in: layer, castsShadow: false, corner: corner)

  /// A question dims the content, with `fade`: the tail goes along. Nil when the question is gone.
  func dimTail(_ fade: CABasicAnimation?) { surface.dimTail(fade) }

  init(content: NSView, corner: CGFloat = PopoverMetrics.corner) {
    self.content = content
    self.corner = corner
    super.init(frame: NSRect(origin: .zero, size: content.frame.size))
    wantsLayer = true
    clip.wantsLayer = true
    ControlStyle.round(clip.layer, corner: corner)
    clip.layer?.masksToBounds = true
    clip.frame = bounds
    content.frame = clip.bounds
    clip.addSubview(content)
    addSubview(clip)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    needsLayout = true
  }

  override func layout() {
    super.layout()
    clip.frame = bounds
    content.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - overhang))
    surface.update(size: bounds.size, tail: tail, flavor: archiveFlavor, scale: window?.backingScaleFactor ?? 2)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }
}
