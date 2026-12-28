import AppKit
import Motion

// MARK: - Motion

/// The Settings window's motion values (docs/design/settings.md, section 5). Transform and opacity only.
@MainActor
enum SettingsMotion {
  /// Test seam and Reduce Motion: AppKit's setting unless overridden.
  static var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  /// The on fill of a switch and the Appearance preview's URL pill cross-fade this long.
  static let crossFade: CFTimeInterval = 0.15
  /// The selected pane item's plate fades in this long after a click.
  static let plateFade: CFTimeInterval = 0.12
  /// A pane item scales to this while the pointer is down.
  static let paneItemPressScale: CGFloat = 0.96

  /// Animates `keyPath` of `layer` to `value` on `preset`, from the value on screen (interruptible), unless Reduce
  /// Motion is on (then it jumps).
  static func spring(_ layer: CALayer, _ keyPath: String, to value: Double, preset: SpringPreset,
                     reduceMotion: Bool) {
    let from = (layer.presentation()?.value(forKeyPath: keyPath) as? NSNumber)?.doubleValue
      ?? (layer.value(forKeyPath: keyPath) as? NSNumber)?.doubleValue ?? value
    ArchiveMotion.set { layer.setValue(value, forKeyPath: keyPath) }
    guard !reduceMotion, from != value else {
      layer.removeAnimation(forKey: keyPath)
      return
    }
    let animation = SpringAnimationFactory.make(keyPath: keyPath, from: from, to: value, parameters: preset.parameters)
    layer.add(animation, forKey: keyPath)
  }

  /// A plain fade of `layer`'s opacity to `value` from the value on screen.
  static func fade(_ layer: CALayer, to value: Float, duration: CFTimeInterval) {
    ArchiveMotion.animate(layer, "opacity", to: value, duration: duration)
  }
}

// MARK: - Switch

/// The settings switch (section 4): 32 x 20, a 16 pt knob. Off: `sidebarItemHovered` track, white knob. On: the
/// graphite `switchOn` fill (porcelain in dark) with the opposite knob. The knob moves on `springyFast`, the on fill
/// cross-fades 0.15 s, and the knob stretches to 1.12 from its leading edge while the pointer is down. A real
/// `NSButton`, so the key view loop, Space and VoiceOver's press work; VoiceOver reads it as a switch.
@MainActor
public final class SettingsSwitch: NSButton {
  /// Called after a click or Space changed the state.
  var onChange: (@MainActor (Bool) -> Void)?

  private let track = CALayer()
  private let onFill = CALayer()
  private let knob = ShadowPathLayer()
  fileprivate private(set) var pressing = false
  /// `ShellTokens.focusRing` around the track while the switch has keyboard focus (#642).
  private(set) lazy var keyboardFocusRing = KeyboardFocusRingView.attach(
    outside: self, radius: SettingsMetrics.switchSize.height / 2)

  public var isOn: Bool { state == .on }

  override init(frame frameRect: NSRect) {
    super.init(frame: NSRect(origin: frameRect.origin, size: SettingsMetrics.switchSize))
    let cell = SettingsSwitchCell()
    cell.owner = self
    self.cell = cell
    setButtonType(.switch)
    title = ""
    isBordered = false
    focusRingType = .none
    target = self
    action = #selector(toggled(_:))
    wantsLayer = true
    for layer in [track, onFill] {
      layer.cornerRadius = SettingsMetrics.switchSize.height / 2
      layer.cornerCurve = .continuous
    }
    knob.cornerRadius = SettingsMetrics.knob / 2
    knob.anchorPoint = CGPoint(x: 0, y: 0.5)          // stretches from its leading edge
    knob.shadowOffset = SettingsTokens.switchKnobShadow.flippedOffset   // NSButton is flipped
    knob.shadowRadius = SettingsTokens.switchKnobShadow.radius
    track.addSublayer(onFill)
    track.addSublayer(knob)
    layer?.addSublayer(track)
    setAccessibilityRole(.checkBox)
    setAccessibilitySubrole(.switch)
    restyle(animated: false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override public var intrinsicContentSize: NSSize { SettingsMetrics.switchSize }
  override public var mouseDownCanMoveWindow: Bool { false }
  override public var wantsUpdateLayer: Bool { true }
  override public func updateLayer() { restyle(animated: false) }

  /// Sets the state from the model (another window, the View menu): animated like a click.
  func setOn(_ on: Bool, animated: Bool) {
    guard on != isOn else { return }
    state = on ? .on : .off
    restyle(animated: animated)
  }

  @objc private func toggled(_ sender: Any?) {
    restyle(animated: true)
    onChange?(isOn)
  }

  override public func keyDown(with event: NSEvent) {
    if event.charactersIgnoringModifiers == " " {
      performClick(nil)
      return
    }
    super.keyDown(with: event)
  }

  override public func accessibilityValue() -> Any? { NSNumber(value: isOn ? 1 : 0) }

  override public func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    if became { keyboardFocusRing.setFocused(true) }
    return became
  }

  override public func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned { keyboardFocusRing.setFocused(false) }
    return resigned
  }

  fileprivate func setPressed(_ pressed: Bool) {
    guard isEnabled, pressed != pressing else { return }
    pressing = pressed
    restyle(animated: true)
  }

  private var knobX: CGFloat {
    let travel = SettingsMetrics.switchSize.width - SettingsMetrics.knob - 4
    let stretch = pressing ? SettingsMetrics.knob * 0.12 : 0
    return 2 + (isOn ? travel - stretch : 0)
  }

  private func restyle(animated: Bool) {
    let flavor = archiveFlavor
    let reduce = SettingsMotion.reduceMotion()
    ArchiveMotion.set {
      track.frame = CGRect(origin: .zero, size: SettingsMetrics.switchSize)
      onFill.frame = track.bounds
      track.backgroundColor = ShellTokens.sidebarItemHovered.resolve(flavor).cgColor
      onFill.backgroundColor = SettingsTokens.switchOn.resolve(flavor).cgColor
      knob.bounds = CGRect(x: 0, y: 0, width: SettingsMetrics.knob, height: SettingsMetrics.knob)
      knob.backgroundColor = (isOn ? SettingsTokens.switchKnobOn : SettingsTokens.switchKnobOff)
        .resolve(flavor).cgColor
      knob.shadowColor = SettingsTokens.switchKnobShadow.color.resolve(flavor).cgColor
      knob.shadowOpacity = isOn && flavor == .dark ? 0 : 1
      knob.position.y = SettingsMetrics.switchSize.height / 2
    }
    let fill: Float = isOn ? 1 : 0
    if animated, onFill.opacity != fill {
      SettingsMotion.fade(onFill, to: fill, duration: SettingsMotion.crossFade)
    } else {
      ArchiveMotion.set { onFill.opacity = fill }
    }
    SettingsMotion.spring(knob, "position.x", to: Double(knobX), preset: .springyFast,
                          reduceMotion: reduce || !animated)
    SettingsMotion.spring(knob, "transform.scale.x", to: pressing ? 1.12 : 1, preset: .springyExtraFast,
                          reduceMotion: reduce || !animated)
  }

  override public func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle(animated: false)
  }

}

/// A button cell that draws nothing: layers draw the control, and `KeyboardFocusRingView` its focus ring.
@MainActor
class SettingsBlankCell: NSButtonCell {
  override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {}
}

/// Reports the pointer-down highlight.
@MainActor
final class SettingsHighlightCell: SettingsBlankCell {
  var onHighlight: (@MainActor (Bool) -> Void)?

  override var isHighlighted: Bool {
    didSet { if isHighlighted != oldValue { onHighlight?(isHighlighted) } }
  }

  /// AppKit's own tracking and `NSButton.highlight(_:)` go past the property.
  override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView) {
    super.highlight(flag, withFrame: cellFrame, in: controlView)
    onHighlight?(flag)
  }
}

/// Reports the pointer-down highlight to the switch.
@MainActor
final class SettingsSwitchCell: SettingsBlankCell {
  weak var owner: SettingsSwitch?

  override var isHighlighted: Bool {
    didSet { owner?.setPressed(isHighlighted) }
  }

  /// AppKit's own tracking and `NSButton.highlight(_:)` go past the property.
  override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView) {
    super.highlight(flag, withFrame: cellFrame, in: controlView)
    owner?.setPressed(flag)
  }
}

// MARK: - Pop-up button

/// The picker of the Settings rows (`PickerFace`). Clicking shows a native menu.
@MainActor
public final class SettingsPopUpButton: NSButton {
  public private(set) var items: [String]
  public private(set) var selectedTitle: String { didSet { cell?.setAccessibilityValue(selectedTitle) } }
  var onChange: (@MainActor (String) -> Void)?
  /// Items that cannot be chosen now, each with the reason its menu shows.
  var unavailable: [String: String] = [:]
  /// A longer title ends in an ellipsis; the owner sets a tooltip then.
  var maximumWidth = CGFloat.greatestFiniteMagnitude
  private let size: ControlStyle.Size
  private let face = PickerFace()
  private var hovering = false
  private var tracking: NSTrackingArea?
  /// `ShellTokens.focusRing` around the button while it has keyboard focus (#642).
  private(set) lazy var keyboardFocusRing = KeyboardFocusRingView.attach(outside: self, radius: size.corner)

  init(items: [String], selected: String, size: ControlStyle.Size = ControlStyle.normal) {
    self.items = items
    self.size = size
    selectedTitle = selected
    super.init(frame: .zero)
    let cell = SettingsHighlightCell()
    cell.onHighlight = { [weak self] pressed in
      self?.restyle()
      self?.face.setPressed(pressed)
    }
    self.cell = cell
    title = ""
    isBordered = false
    setButtonType(.momentaryChange)
    focusRingType = .none
    wantsLayer = true
    layer?.masksToBounds = false
    target = self
    action = #selector(pressed(_:))
    layer?.addSublayer(face)
    setAccessibilityRole(.popUpButton)
    cell.setAccessibilityRole(.popUpButton)
    cell.setAccessibilityValue(selected)
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override public var mouseDownCanMoveWindow: Bool { false }
  override public var wantsUpdateLayer: Bool { true }
  override public func updateLayer() { restyle() }
  override public func accessibilityValue() -> Any? { selectedTitle }

  override public func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    if became { keyboardFocusRing.setFocused(true) }
    return became
  }

  override public func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned { keyboardFocusRing.setFocused(false) }
    return resigned
  }

  override public var intrinsicContentSize: NSSize {
    NSSize(width: min(maximumWidth, PickerFace.width(of: selectedTitle, size: size)), height: size.height)
  }

  @objc private func pressed(_ sender: Any?) {
    let menu = NSMenu()
    for title in items {
      let item = NSMenuItem(title: title, action: #selector(chose(_:)), keyEquivalent: "")
      item.target = self
      item.state = title == selectedTitle ? .on : .off
      if let reason = unavailable[title] {
        item.action = nil                                    // the menu turns it off
        item.subtitle = reason
      }
      menu.addItem(item)
    }
    menu.popUp(positioning: menu.items.first { $0.state == .on }, at: NSPoint(x: 0, y: bounds.height - 3), in: self)
  }

  @objc private func chose(_ sender: NSMenuItem) { select(sender.title) }

  /// Chooses `title` as the menu does: a different title restyles and reports it; the current one does nothing.
  func select(_ title: String) {
    guard unavailable[title] == nil, show(title) else { return }
    onChange?(selectedTitle)
  }

  /// Offers `titles` instead, without reporting it (the sites' permission filter, #629).
  func setItems(_ titles: [String], selected: String) {
    items = titles
    show(selected)
  }

  /// Shows `title` without reporting it: the value changed elsewhere (Reset all settings). True when it changed.
  @discardableResult
  func show(_ title: String) -> Bool {
    items.contains(title) && showCurrent(title)
  }

  /// As `show`, also for a value that is not among the choices ("Paused", or a stored Allow, #629): the menu then marks
  /// none.
  @discardableResult
  func showCurrent(_ title: String) -> Bool {
    guard title != selectedTitle else { return false }
    selectedTitle = title
    restyle()
    invalidateIntrinsicContentSize()
    return true
  }

  /// The row dims a control that is off, so its fill only stays at rest.
  private func restyle(fading: Bool = false) {
    face.show(selectedTitle, size: size, in: bounds, hovering: hovering, pressing: isHighlighted,
              enabled: isEnabled, fading: fading && window != nil, flavor: archiveFlavor, scale: shellBackingScale)
  }

  override public func layout() {
    super.layout()
    restyle()
  }

  override public func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  override public func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    restyle()
  }

  override public func updateTrackingAreas() {
    super.updateTrackingAreas()
    guard tracking == nil else { return }       // `.inVisibleRect` follows the frame; added once
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                              owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override public func mouseEntered(with event: NSEvent) { setHovering(true) }
  override public func mouseExited(with event: NSEvent) { setHovering(false) }

  func setHovering(_ now: Bool) {
    guard now != hovering else { return }
    hovering = now
    restyle(fading: true)
  }
}

// MARK: - Segmented control

/// "Websites use": a recessed track of 28 (`sidebarItemHovered`) whose selected 80 x 24 segment lifts on a `tabCurrent`
/// plate (white 18 % in dark), 2 inside it and with a corner 2 smaller; the plate slides on `firm`.
@MainActor
final class SettingsSegmentedControl: NSControl {
  let segments: [String]
  private(set) var selectedIndex: Int
  var onChange: (@MainActor (Int) -> Void)?
  private let plate = ShadowPathLayer()
  private let labels: [CATextLayer]
  static let segmentSize = NSSize(width: 80, height: 24)
  /// A segment's width: 80 pt, or wider for longer titles (Downloads' "Ask Where to Save").
  let segmentWidth: CGFloat

  init(segments: [String], selected: Int, segmentWidth: CGFloat = SettingsSegmentedControl.segmentSize.width) {
    self.segmentWidth = segmentWidth
    self.segments = segments
    selectedIndex = selected
    labels = segments.map { _ in CATextLayer() }
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = SettingsMetrics.segmentedRadius
    layer?.cornerCurve = .continuous
    plate.cornerRadius = SettingsMetrics.segmentedPlateRadius
    plate.cornerCurve = .continuous
    plate.anchorPoint = .zero
    plate.shadowOffset = SettingsTokens.segmentPlateShadow.flippedOffset   // a sublayer of this flipped view
    plate.shadowRadius = SettingsTokens.segmentPlateShadow.radius
    layer?.addSublayer(plate)
    labels.forEach {
      $0.alignmentMode = .center
      layer?.addSublayer($0)
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.radioGroup)
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var intrinsicContentSize: NSSize {
    NSSize(width: segmentWidth * CGFloat(segments.count) + 2 * SettingsMetrics.segmentedInset,
           height: Self.segmentSize.height + 2 * SettingsMetrics.segmentedInset)
  }

  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
  override func accessibilityValue() -> Any? { segments[selectedIndex] }

  /// Selects `index` as a click does (tests and the pane's own updates); no `onChange` call.
  func select(_ index: Int) {
    guard segments.indices.contains(index), index != selectedIndex else { return }
    selectedIndex = index
    restyle()
  }

  override func mouseDown(with event: NSEvent) {
    guard isEnabled else { return }
    let x = convert(event.locationInWindow, from: nil).x - 2
    let index = min(max(Int(x / segmentWidth), 0), segments.count - 1)
    guard index != selectedIndex else { return }
    selectedIndex = index
    restyle()
    onChange?(index)
  }

  private func restyle() {
    let flavor = archiveFlavor
    let scale = window?.backingScaleFactor ?? 2
    ArchiveMotion.set {
      layer?.backgroundColor = ShellTokens.sidebarItemHovered.resolve(flavor).cgColor
      plate.bounds = CGRect(origin: .zero, size: NSSize(width: segmentWidth, height: Self.segmentSize.height))
      plate.position.y = 2
      plate.backgroundColor = (flavor == .dark ? RGBA.white(0.18) : ShellTokens.tabCurrent.light).cgColor
      let plateShadow = SettingsTokens.segmentPlateShadow.color.resolve(flavor)
      plate.shadowColor = plateShadow.cgColor
      plate.shadowOpacity = plateShadow.alpha > 0 ? 1 : 0
      for (index, label) in labels.enumerated() {
        let selected = index == selectedIndex
        label.string = NSAttributedString(string: segments[index], attributes: [
          .font: ShellType.caption.weight(selected ? .semibold : .regular).font,
          .foregroundColor: (selected ? ShellTokens.primaryText : ShellTokens.secondaryText).resolve(flavor).nsColor(),
        ])
        label.contentsScale = scale
        label.frame = CGRect(x: 2 + CGFloat(index) * segmentWidth, y: 2 + 4, width: segmentWidth,
                             height: 16)
      }
    }
    SettingsMotion.spring(plate, "position.x", to: Double(2 + CGFloat(selectedIndex) * segmentWidth),
                          preset: .firm, reduceMotion: SettingsMotion.reduceMotion() || window == nil)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }
}

// MARK: - Keycaps

/// A shortcut as key caps (`KeyCapLayer`), 3 apart. VoiceOver reads the keys as words ("Shift Command D").
@MainActor
final class SettingsKeycapsView: NSView {
  let keys: [String]
  private let caps: [KeyCapLayer]

  init(keys: [String], spoken: String) {
    self.keys = keys
    caps = keys.map { _ in KeyCapLayer() }
    super.init(frame: .zero)
    wantsLayer = true
    for cap in caps { layer?.addSublayer(cap) }
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
    setAccessibilityLabel(spoken)
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  override var intrinsicContentSize: NSSize {
    NSSize(width: keys.reduce(0) { $0 + KeyCapLayer.size(of: $1).width }
             + CGFloat(max(0, keys.count - 1)) * ControlStyle.keyCapGap,
           height: ControlStyle.keyCapHeight)
  }

  private func restyle() {
    let flavor = archiveFlavor
    let edge = ControlStyle.increaseContrast() ? AlertTokens.increasedContrastEdge.resolve(flavor) : nil
    var x: CGFloat = 0
    for (cap, key) in zip(caps, keys) {
      cap.show(key, at: CGPoint(x: x, y: 0), fill: ShellTokens.controlFill1.resolve(flavor),
               text: ShellTokens.primaryText.resolve(flavor), edge: edge, scale: shellBackingScale)
      x += KeyCapLayer.size(of: key).width + ControlStyle.keyCapGap
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    restyle()
  }
}

// MARK: - Default tag

/// "Default": the status shown instead of Make Default once Arkt is the default browser. Neutral (a status is not an
/// action): a tag of 24 with a 12 pt check and 12 semibold `primaryText`.
@MainActor
final class SettingsDefaultTag: NSView {
  private let check = NSImageView()
  private let label = TokenLabel(labelWithString: "Default")

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    ControlStyle.round(layer, corner: SettingsMetrics.tagRadius)
    label.font = ShellType.captionEmphasis.font
    addSubview(check)
    addSubview(label)
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
    setAccessibilityLabel("Default browser")
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  override var intrinsicContentSize: NSSize {
    NSSize(width: 7 + 12 + 6 + ceil(label.intrinsicContentSize.width) + 10, height: SettingsMetrics.tagHeight)
  }

  override func layout() {
    super.layout()
    check.frame = NSRect(x: 7, y: 6, width: 12, height: 12)
    let size = label.intrinsicContentSize
    label.frame = NSRect(x: 25, y: ((bounds.height - size.height) / 2).rounded(), width: ceil(size.width),
                         height: size.height)
  }

  private func restyle() {
    let flavor = archiveFlavor
    layer?.backgroundColor = ShellTokens.sidebarItemHovered.resolve(flavor).cgColor
    label.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    check.image = SymbolImageCache.shared.symbol("checkmark", box: 12, weight: .semibold,
                                                 color: ShellTokens.primaryText.resolve(flavor),
                                                 scale: window?.backingScaleFactor ?? 2)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }
}
