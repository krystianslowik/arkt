import AppKit
import EngineAPI
import Motion

/// A row of the media tray: favicon, title, then the mute button (under the pointer, or while muted) and play or pause;
/// a page that records shows its sign there instead. A click goes to the page; a right-click has the same commands and
/// Picture in Picture. VoiceOver reads a button named by the title, its state as the value, with the buttons inside.
@MainActor
final class MediaTrayRowView: NSView {
  static let faviconX: CGFloat = 9
  static let titleX: CGFloat = 34
  static let trailing: CGFloat = 5
  /// The sign ends where the glyph of play or pause does.
  static let signTrailing = trailing + (ControlStyle.small.height - MediaUseSign.glyphSize) / 2
  static let titleGap: CGFloat = 4
  static let scrollKey = "mediaTitleScroll"
  /// Points a second of the long title under the pointer, after a pause at each end.
  static let scrollSpeed: CGFloat = 40
  static let scrollPause: CFTimeInterval = 0.6

  let tab: TabID
  let faviconView = NSImageView()
  let titleLabel = NSTextField(labelWithString: "")
  /// Cuts the title that is wider than the row while it scrolls.
  let titleClip = NSView()
  let muteButton = PrivatePageRowButton()
  let playButton = PrivatePageRowButton()
  let sign = MediaUseSign()
  private(set) var content: MediaTrayRowContent?
  private(set) var isHovered = false
  private var hoverArea: NSTrackingArea?
  var onPress: (@MainActor () -> Void)?
  var onMute: (@MainActor () -> Void)?
  var onPlayPause: (@MainActor () -> Void)?
  var menuProvider: (@MainActor () -> NSMenu?)?
  var reduceMotion: @MainActor () -> Bool = { ArchiveMotion.reduceMotion() }
  var flavor: ThemeFlavor = .light { didSet { if flavor != oldValue { applyColors() } } }

  init(tab: TabID) {
    self.tab = tab
    super.init(frame: .zero)
    wantsLayer = true
    faviconView.imageScaling = .scaleProportionallyUpOrDown
    faviconView.hideFromAccessibility()
    titleLabel.font = .systemFont(ofSize: SidebarBannerMetrics.labelFontSize, weight: .medium)
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.maximumNumberOfLines = 1
    titleLabel.cell?.truncatesLastVisibleLine = true
    titleLabel.wantsLayer = true
    titleLabel.hideFromAccessibility()
    titleClip.wantsLayer = true
    titleClip.layer?.masksToBounds = true
    titleClip.addSubview(titleLabel)
    muteButton.target = self
    muteButton.action = #selector(mute(_:))
    playButton.target = self
    playButton.action = #selector(playPause(_:))
    for view in [faviconView, titleClip, muteButton, playButton, sign] as [NSView] {
      view.autoresizingMask = []
      addSubview(view)
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityIdentifier(AXID.MediaTray.row)
    applyColors()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }

  func apply(_ content: MediaTrayRowContent, favicon: NSImage) {
    if faviconView.image !== favicon { faviconView.image = favicon }
    guard content != self.content else { return }
    let titleChanged = content.title != self.content?.title
    self.content = content
    if titleChanged {
      stopScroll()
      titleLabel.stringValue = content.title
      toolTip = content.title
      setAccessibilityLabel(content.title)
    }
    setAccessibilityValue(content.spoken)
    sign.use = content.use
    playButton.isHidden = content.isRecording
    playButton.symbolName = content.isPlaying ? "pause.fill" : "play.fill"
    playButton.toolTip = MediaCopy.playPause(isPlaying: content.isPlaying)
    playButton.setAccessibilityLabelWithCell("\(MediaCopy.playPause(isPlaying: content.isPlaying)) \(content.title)")
    let sound: TabAudio = content.isMuted ? .muted : .playing
    muteButton.symbolName = sound.symbolName
    muteButton.isLit = content.isMuted
    muteButton.toolTip = sound.tooltip
    muteButton.setAccessibilityLabelWithCell("\(sound.toggleTitle) \(content.title)")
    refreshMuteButton()
    applyColors()
    needsLayout = true
    if titleChanged, isHovered { layoutSubtreeIfNeeded(); startScroll() }
  }

  private func refreshMuteButton() {
    guard let content else { return }
    muteButton.isHidden = content.isRecording || !(content.isMuted || isHovered)
  }

  private func applyColors() {
    let paused = content.map { !$0.isPlaying && !$0.isRecording } ?? false
    titleLabel.textColor = (paused ? ShellTokens.secondaryText : ShellTokens.primaryText).resolve(flavor).nsColor()
    muteButton.iconFlavor = flavor
    playButton.iconFlavor = flavor
    sign.flavor = flavor
  }

  override func layout() {
    super.layout()
    let icon = SidebarMetrics.faviconSize
    faviconView.frame = NSRect(x: Self.faviconX, y: ((bounds.height - icon) / 2).rounded(), width: icon, height: icon)
    let size = ControlStyle.small.height
    let y = ((bounds.height - size) / 2).rounded()
    var end = bounds.width - Self.trailing
    if !sign.use.isEmpty {
      end = sign.place(inRowFrom: Self.titleX, maxX: bounds.width - Self.signTrailing, midY: bounds.midY)
    } else {
      playButton.frame = NSRect(x: end - size, y: y, width: size, height: size)
      end = playButton.frame.minX
      muteButton.frame = NSRect(x: end - size, y: y, width: size, height: size)
      if !muteButton.isHidden { end = muteButton.frame.minX }
      end -= Self.titleGap
    }
    let height = ceil(titleLabel.intrinsicContentSize.height)
    let clip = NSRect(x: Self.titleX, y: ((bounds.height - height) / 2).rounded(), width: max(0, end - Self.titleX),
                      height: height)
    guard titleClip.frame != clip || titleLabel.frame.height != height else { return }
    titleClip.frame = clip
    stopScroll()                                        // back to the cut title, at the new width
  }

  // MARK: The long title

  var isScrolling: Bool { titleLabel.layer?.animation(forKey: Self.scrollKey) != nil }

  /// A title that does not fit scrolls to its end and back, once; Reduce Motion leaves it to the tooltip.
  private func startScroll() {
    let full = ceil(titleLabel.intrinsicContentSize.width)
    let overflow = full - titleClip.bounds.width
    guard overflow > 1, titleClip.bounds.width > 0, !reduceMotion(), window != nil, let layer = titleLabel.layer else {
      return
    }
    titleLabel.frame = NSRect(x: 0, y: 0, width: full, height: titleClip.bounds.height)
    let travel = Double(overflow / Self.scrollSpeed)
    let total = 2 * travel + 2 * Self.scrollPause
    let scroll = CAKeyframeAnimation(keyPath: "transform.translation.x")
    scroll.values = [0, 0, -overflow, -overflow, 0]
    scroll.keyTimes = [0, Self.scrollPause / total, (Self.scrollPause + travel) / total,
                       (2 * Self.scrollPause + travel) / total, 1].map { NSNumber(value: $0) }
    scroll.duration = total
    CATransaction.begin()
    CATransaction.setCompletionBlock { [weak self] in
      MainActor.assumeIsolated { if self?.isScrolling == false { self?.stopScroll() } }
    }
    layer.add(scroll, forKey: Self.scrollKey)
    CATransaction.commit()
  }

  private func stopScroll() {
    titleLabel.layer?.removeAnimation(forKey: Self.scrollKey)
    let cut = NSRect(origin: .zero, size: titleClip.bounds.size)
    if titleLabel.frame != cut { titleLabel.frame = cut }
  }

  // MARK: Pointer

  func setHovered(_ hovered: Bool) {
    guard hovered != isHovered else { return }
    isHovered = hovered
    refreshMuteButton()
    if hovered, !muteButton.isHidden, content?.isMuted == false {
      PrivatePagesMotion.fadeIn(muteButton.layer, duration: PrivatePagesMotion.buttonFade)
    }
    needsLayout = true
    layoutSubtreeIfNeeded()
    if hovered { startScroll() } else { stopScroll() }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    guard hoverArea == nil else { return }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                              owner: self)
    addTrackingArea(area)
    hoverArea = area
  }

  override func mouseEntered(with event: NSEvent) { setHovered(true) }
  override func mouseExited(with event: NSEvent) { setHovered(false) }

  override func viewDidHide() {
    super.viewDidHide()
    setHovered(false)
  }

  override func mouseDown(with event: NSEvent) {}

  override func mouseUp(with event: NSEvent) {
    if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
  }

  override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

  // MARK: Accessibility

  override func accessibilityChildren() -> [Any]? {
    guard content?.isRecording == false else { return [] }
    return [muteButton, playButton].filter { !$0.isHidden }.flatMap(\.listedAccessibilityElements)
  }

  /// The mute button is on screen only under the pointer; VoiceOver has it here at all times.
  override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
    guard let content, !content.isRecording else { return nil }
    return [NSAccessibilityCustomAction(name: content.isMuted ? "Unmute" : "Mute") { [weak self] in
      MainActor.assumeIsolated { self?.onMute?() }
      return true
    }]
  }

  override func accessibilityPerformPress() -> Bool {
    onPress?()
    return true
  }

  override func accessibilityPerformShowMenu() -> Bool {
    guard let menu = menuProvider?() else { return false }
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
    return true
  }

  @objc private func mute(_ sender: Any?) { onMute?() }
  @objc private func playPause(_ sender: Any?) { onPlayPause?() }
}

/// The tray's last row: "3 more" lists every page, "Show Less" takes them away again.
@MainActor
final class MediaTrayMoreRow: NSView {
  let label = NSTextField(labelWithString: "")
  let chevron = NSImageView()
  static let chevronSize: CGFloat = 12
  var onPress: (@MainActor () -> Void)?
  var flavor: ThemeFlavor = .light { didSet { if flavor != oldValue { applyStyle() } } }
  private var isExpanded = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    label.font = .systemFont(ofSize: SidebarBannerMetrics.labelFontSize)
    label.lineBreakMode = .byTruncatingTail
    label.hideFromAccessibility()
    chevron.hideFromAccessibility()
    addSubview(label)
    addSubview(chevron)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityIdentifier(AXID.MediaTray.more)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }

  func apply(_ layout: MediaTrayLayout) {
    isExpanded = layout.isExpanded
    label.stringValue = layout.more.map(MediaCopy.more) ?? MediaCopy.less
    setAccessibilityLabel(label.stringValue)
    applyStyle()
    needsLayout = true
  }

  private func applyStyle() {
    let color = ShellTokens.secondaryText.resolve(flavor)
    label.textColor = color.nsColor()
    chevron.image = SymbolImageCache.shared.symbol(isExpanded ? "chevron.down" : "chevron.up", box: Self.chevronSize,
                                                   weight: .medium, color: color, scale: shellBackingScale)
  }

  override func layout() {
    super.layout()
    let size = Self.chevronSize
    chevron.frame = NSRect(x: bounds.width - MediaTrayRowView.signTrailing - size,
                           y: ((bounds.height - size) / 2).rounded(), width: size, height: size)
    let height = ceil(label.intrinsicContentSize.height)
    label.frame = NSRect(x: MediaTrayRowView.titleX, y: ((bounds.height - height) / 2).rounded(),
                         width: max(0, chevron.frame.minX - MediaTrayRowView.titleGap - MediaTrayRowView.titleX),
                         height: height)
  }

  override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }
  override func mouseDown(with event: NSEvent) {}

  override func mouseUp(with event: NSEvent) {
    if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
  }

  override func accessibilityPerformPress() -> Bool {
    onPress?()
    return true
  }
}
