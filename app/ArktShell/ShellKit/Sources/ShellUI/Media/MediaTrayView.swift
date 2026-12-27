import AppKit
import EngineAPI
import Motion

/// The media tray (#117, BH-184, layout A): a soft box above the sidebar's bottom bar with a row for each page out of
/// sight that plays or records. `SidebarContainerView+MediaTray` places it and gives it its height; the window hands it
/// the rows. Hidden, and without cost, while there is none.
@MainActor
final class MediaTrayView: NSView {
  private(set) var rows: [MediaTrayRowView] = []
  private(set) var isExpanded = false
  let moreRow = MediaTrayMoreRow(frame: .zero)
  let scrollView = MediaTrayScrollView(frame: .zero)
  private let list = MediaTrayList(frame: .zero)
  private(set) var shownLayout = MediaTrayLayout(count: 0, expanded: false, room: 0)
  /// Rows of a tray that is fading out; gone when the fade ends or the tray comes back.
  private var leaving: [MediaTrayRowView] = []
  private(set) var isUp = false
  /// Bumped when the tray shows or leaves; a fade's end applies only while it is the latest.
  private var generation = 0

  var onPress: (@MainActor (TabID) -> Void)?
  var onMute: (@MainActor (TabID) -> Void)?
  var onPlayPause: (@MainActor (TabID) -> Void)?
  var menuProvider: (@MainActor (TabID) -> NSMenu?)?
  /// "3 more" or "Show Less" was pressed; the container lays out again.
  var onHeightChanged: (@MainActor () -> Void)?
  var reduceMotion: @MainActor () -> Bool = { ArchiveMotion.reduceMotion() }
  var increaseContrast: @MainActor () -> Bool = { IncreasedContrast.systemSetting }

  var flavor: ThemeFlavor = .light { didSet { if flavor != oldValue { applyColors() } } }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    isHidden = true
    autoresizingMask = []
    layer?.masksToBounds = true
    layer?.cornerCurve = .continuous
    scrollView.drawsBackground = false
    scrollView.contentView.drawsBackground = false
    scrollView.borderType = .noBorder
    scrollView.automaticallyAdjustsContentInsets = false
    scrollView.contentInsets = NSEdgeInsetsZero
    scrollView.hasVerticalScroller = true
    scrollView.scrollerStyle = .overlay
    scrollView.autohidesScrollers = true
    scrollView.documentView = list
    addSubview(scrollView)
    moreRow.onPress = { [weak self] in
      guard let self else { return }
      self.isExpanded.toggle()
      self.onHeightChanged?()
    }
    addSubview(moreRow)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(MediaCopy.tray)
    setAccessibilityIdentifier(AXID.MediaTray.root)
    IncreasedContrast.observe(self, selector: #selector(displayOptionsChanged(_:)))
    applyColors()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
  override func mouseDown(with event: NSEvent) {}

  /// Rows are reused by page. True when the number or the order of rows changed, so the container lays out.
  func setContents(_ contents: [(row: MediaTrayRowContent, favicon: NSImage)]) -> Bool {
    dropLeavingRows()
    let before = rows.map(\.tab)
    let known = Dictionary(uniqueKeysWithValues: rows.map { ($0.tab, $0) })
    let kept = Set(contents.map(\.row.tab))
    for row in rows where !kept.contains(row.tab) { row.removeFromSuperview() }
    rows = contents.map { content, favicon in
      let row = known[content.tab] ?? makeRow(content.tab)
      row.flavor = flavor
      row.apply(content, favicon: favicon)
      return row
    }
    return rows.map(\.tab) != before
  }

  /// No page has a row any more; the rows stay drawn until the fade ends.
  func clear() {
    dropLeavingRows()
    leaving = rows
    rows = []
    isExpanded = false
    shownLayout = MediaTrayLayout(count: 0, expanded: false, room: 0)
    if isHidden { dropLeavingRows() }
  }

  private func dropLeavingRows() {
    for row in leaving { row.removeFromSuperview() }
    leaving = []
  }

  private func makeRow(_ tab: TabID) -> MediaTrayRowView {
    let row = MediaTrayRowView(tab: tab)
    row.reduceMotion = { [weak self] in self?.reduceMotion() ?? true }
    row.onPress = { [weak self] in self?.onPress?(tab) }
    row.onMute = { [weak self] in self?.onMute?(tab) }
    row.onPlayPause = { [weak self] in self?.onPlayPause?(tab) }
    row.menuProvider = { [weak self] in self?.menuProvider?(tab) }
    list.addSubview(row)
    return row
  }

  /// The tray's shape in a sidebar with `room` for tab rows and tray.
  func fit(room: CGFloat) -> MediaTrayLayout {
    let layout = MediaTrayLayout(count: rows.count, expanded: isExpanded, room: room)
    if isExpanded, !layout.isExpanded { isExpanded = false }        // the rest fit again
    guard layout != shownLayout else { return layout }
    shownLayout = layout
    for (index, row) in rows.enumerated() { row.isHidden = index >= layout.pages }
    moreRow.isHidden = layout.more == nil && !layout.isExpanded
    moreRow.apply(layout)
    needsLayout = true
    return layout
  }

  override func layout() {
    super.layout()
    guard !rows.isEmpty else { return }                             // leaving: as it was
    let height = MediaTrayLayout.rowHeight
    let width = bounds.width
    scrollView.frame = NSRect(x: 0, y: 0, width: width, height: CGFloat(shownLayout.visiblePages) * height)
    list.frame.size = NSSize(width: width, height: CGFloat(shownLayout.pages) * height)
    for (index, row) in rows.enumerated() {
      row.isHidden = index >= shownLayout.pages
      row.frame = NSRect(x: 0, y: CGFloat(index) * height, width: width, height: height)
    }
    moreRow.frame = NSRect(x: 0, y: scrollView.frame.maxY, width: width, height: height)
  }

  // MARK: Motion

  /// Shows the tray or takes it away, with a fade (Reduce Motion keeps it: nothing moves).
  func setShown(_ shown: Bool, animated: Bool) {
    guard shown != isUp else { return }
    isUp = shown
    generation &+= 1
    let current = generation
    guard animated, window != nil, let layer else {
      self.layer?.removeAnimation(forKey: "opacity")
      isHidden = !shown
      return
    }
    isHidden = false
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = shown ? 0 : 1
    fade.toValue = shown ? 1 : 0
    fade.duration = FadeDuration.standard
    fade.timingFunction = ArchiveMotion.easeOut
    guard !shown else {
      layer.add(fade, forKey: "opacity")
      return
    }
    fade.fillMode = .forwards
    fade.isRemovedOnCompletion = false
    CATransaction.begin()
    CATransaction.setCompletionBlock { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.generation == current else { return }
        self.isHidden = true
        self.dropLeavingRows()
        self.layer?.removeAnimation(forKey: "opacity")
      }
    }
    layer.add(fade, forKey: "opacity")
    CATransaction.commit()
  }

  /// Where each row is on screen, in the sidebar.
  func rowPositions(in container: NSView) -> [TabID: CGFloat] {
    rows.filter { !$0.isHidden }.reduce(into: [:]) { result, row in
      let moving = row.layer.map { ($0.presentation()?.position.y ?? $0.position.y) - $0.position.y } ?? 0
      result[row.tab] = row.convert(NSPoint.zero, to: container).y + moving
    }
  }

  /// After a layout: rows that moved slide from `before`, new ones fade in. Reduce Motion: they jump.
  func animateRows(from before: [TabID: CGFloat], in container: NSView) {
    let step = PrivatePagesMotion.rows(reduceMotion: reduceMotion())
    for row in rows where !row.isHidden {
      guard let old = before[row.tab] else {
        PrivatePagesMotion.fadeIn(row.layer, duration: step.fadeDuration)
        continue
      }
      let delta = old - row.convert(NSPoint.zero, to: container).y
      guard step.movesRows, abs(delta) > 0.5, let layer = row.layer else { continue }
      let move = CABasicAnimation(keyPath: "position.y")
      move.fromValue = layer.position.y + delta
      move.toValue = layer.position.y
      move.duration = step.duration
      move.timingFunction = step.curve.timingFunction
      layer.add(move, forKey: PrivatePagesMotion.moveKey)
    }
  }

  // MARK: Look

  @objc private func displayOptionsChanged(_ note: Notification) { applyColors() }

  private func applyColors() {
    guard let layer else { return }
    ArchiveMotion.set {
      ControlStyle.round(layer, corner: SidebarMetrics.rowCornerRadius)
      layer.backgroundColor = ShellTokens.sidebarItemBackground.resolve(flavor).cgColor
      IncreasedContrast.setEdge(on: layer, increased: increaseContrast(), flavor: flavor)
    }
    for row in rows { row.flavor = flavor }
    moreRow.flavor = flavor
  }
}

@MainActor
private final class MediaTrayList: NSView {
  override var isFlipped: Bool { true }
}

/// Scrolls only what does not fit. Every other gesture goes on to the sidebar, whose sideways swipe changes the Space.
@MainActor
final class MediaTrayScrollView: NSScrollView {
  private var passesOn = true

  override func scrollWheel(with event: NSEvent) {
    if event.phase == .began || event.phase == .mayBegin || event.phase == [] && event.momentumPhase == [] {
      let fits = (documentView?.frame.height ?? 0) <= contentView.bounds.height + 0.5
      passesOn = fits || abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
    }
    if passesOn { nextResponder?.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
  }
}
