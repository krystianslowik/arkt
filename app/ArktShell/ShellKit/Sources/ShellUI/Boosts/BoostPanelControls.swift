import AppKit

enum BoostMetrics {
  static let panelWidth: CGFloat = 300
  static let inset = PopoverMetrics.formPadding
  static let headerHeight: CGFloat = 56
  static let tile: CGFloat = 28
  static let swatch: CGFloat = 24
  static let swatchGap: CGFloat = 8
  /// The ring around the chosen swatch: its distance and its line.
  static let swatchRingGap: CGFloat = 4
  static let swatchRing: CGFloat = 2
  /// Its distance while the keyboard is on the swatch: the focus ring then stands around it.
  static let swatchRingGapFocused: CGFloat = 1
  static let cellHeight: CGFloat = 48
  static let cellCorner = ShellRadius.panelRow
  static let cellEdge: CGFloat = 1.5
  static let hiddenRow: CGFloat = 30
  static let label: CGFloat = 16
  /// What a label's cell keeps free before its text.
  static let labelInset: CGFloat = 2
  static let sectionGap: CGFloat = 16
  static let footerHeight: CGFloat = 57
  static let fade: CGFloat = 28
}

/// One choice of a radio group. Only the chosen one, else the first, is a stop of the Tab key; the arrow keys move the
/// choice, as in the system's radio groups.
@MainActor
class BoostChoiceButton: NSButton {
  /// The arrow keys: the choice before or after this one.
  var onStep: (@MainActor (Int) -> Void)?
  var isChosen = false {
    didSet {
      guard isChosen != oldValue else { return }
      setAccessibilityValueWithCell(NSNumber(value: isChosen))
      needsLayout = true
    }
  }
  /// The group's one stop of the Tab key.
  var isTabStop = false
  private(set) var hasKeyboardFocus = false
  fileprivate(set) lazy var keyboardFocusRing = KeyboardFocusRingView.attach(outside: self, radius: ringRadius,
                                                                             gap: ringGap)
  fileprivate var ringRadius: CGFloat { BoostMetrics.cellCorner }
  fileprivate var ringGap: CGFloat { ControlStyle.ringGap }

  init(label: String) {
    super.init(frame: .zero)
    let cell = SettingsBlankCell()
    self.cell = cell
    title = ""
    isBordered = false
    bezelStyle = .regularSquare
    setButtonType(.momentaryChange)
    focusRingType = .none
    wantsLayer = true
    layer?.masksToBounds = false
    toolTip = label
    setAccessibilityRole(.radioButton)
    cell.setAccessibilityRole(.radioButton)
    setAccessibilityLabelWithCell(label)
    setAccessibilityValueWithCell(NSNumber(value: false))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var mouseDownCanMoveWindow: Bool { false }
  override var acceptsFirstResponder: Bool { isTabStop && isEnabled }

  override func keyDown(with event: NSEvent) {
    switch event.specialKey {
    case .leftArrow, .upArrow: onStep?(-1)
    case .rightArrow, .downArrow: onStep?(1)
    default:
      if event.charactersIgnoringModifiers == " " { performClick(nil) } else { super.keyDown(with: event) }
    }
  }

  override func becomeFirstResponder() -> Bool { focus(super.becomeFirstResponder(), true) }
  override func resignFirstResponder() -> Bool { focus(super.resignFirstResponder(), false) }

  private func focus(_ done: Bool, _ focused: Bool) -> Bool {
    if done {
      hasKeyboardFocus = focused
      keyboardFocusRing.setFocused(focused)
      needsLayout = true
    }
    return done
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}

/// A page color as a circle; nil: the site's own colors, an empty circle with a stroke across.
@MainActor
final class BoostSwatch: BoostChoiceButton {
  let color: BoostPageColor?
  let disc = CAShapeLayer()
  let ring = CAShapeLayer()

  init(color: BoostPageColor?) {
    self.color = color
    super.init(label: color?.title ?? "Site colors")
    ring.fillColor = nil
    layer?.addSublayer(disc)
    layer?.addSublayer(ring)
  }

  fileprivate override var ringRadius: CGFloat { BoostMetrics.swatch / 2 }
  /// As far away as the ring of the chosen swatch, which moves in to make room.
  fileprivate override var ringGap: CGFloat { BoostMetrics.swatchRingGap }

  override func layout() {
    super.layout()
    let flavor = archiveFlavor, circle = CGPath(ellipseIn: bounds.insetBy(dx: 0.25, dy: 0.25), transform: nil)
    ArchiveMotion.set {
      if color == nil {
        let path = CGMutablePath()
        path.addPath(circle)
        let reach = bounds.width * 0.146                       // where the diagonal meets the circle
        path.move(to: CGPoint(x: bounds.minX + reach, y: bounds.maxY - reach))
        path.addLine(to: CGPoint(x: bounds.maxX - reach, y: bounds.minY + reach))
        disc.path = path
      } else {
        disc.path = circle
      }
      disc.fillColor = color?.swatch.resolve(flavor).cgColor
      disc.strokeColor = (color == nil ? ShellTokens.controlIcon : BoostTokens.swatchEdge).resolve(flavor).cgColor
      disc.lineWidth = color == nil ? 1 : 0.5
      let gap = hasKeyboardFocus ? BoostMetrics.swatchRingGapFocused : BoostMetrics.swatchRingGap
      let reach = gap + BoostMetrics.swatchRing / 2
      ring.path = CGPath(ellipseIn: bounds.insetBy(dx: -reach, dy: -reach), transform: nil)
      ring.lineWidth = BoostMetrics.swatchRing
      ring.strokeColor = ShellTokens.primaryText.resolve(flavor).cgColor
      ring.isHidden = !isChosen
    }
  }
}

/// A font, shown in its own face; nil: the site's.
@MainActor
final class BoostFontCell: BoostChoiceButton {
  let pageFont: BoostFont?
  private let sample = TokenLabel(labelWithString: "Aa")
  private let name = TokenLabel(labelWithString: "")

  init(font: BoostFont?) {
    pageFont = font
    super.init(label: font?.title ?? "Site font")
    ControlStyle.round(layer, corner: BoostMetrics.cellCorner)
    sample.font = Self.face(font)
    name.stringValue = font?.title ?? "Site"
    name.font = ShellType.footnote.font
    for label in [sample, name] {
      label.alignment = .center
      label.passesMouseThrough = true
      label.hideFromAccessibility()
      addSubview(label)
    }
  }

  static func face(_ font: BoostFont?) -> NSFont {
    let base = ShellType.commandInput.font
    let design: NSFontDescriptor.SystemDesign = switch font {
    case .serif: .serif
    case .mono: .monospaced
    case .sans, nil: .default
    }
    return base.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: base.pointSize) } ?? base
  }

  override func layout() {
    super.layout()
    let flavor = archiveFlavor
    ArchiveMotion.set {
      layer?.backgroundColor = (isChosen ? ShellTokens.tabCurrent : ShellTokens.controlFill0).resolve(flavor).cgColor
      layer?.borderColor = ShellTokens.primaryText.resolve(flavor).cgColor
      layer?.borderWidth = isChosen ? BoostMetrics.cellEdge : 0
    }
    sample.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    name.textColor = (isChosen ? ShellTokens.primaryText : ShellTokens.secondaryText).resolve(flavor).nsColor()
    sample.frame = NSRect(x: 0, y: 6, width: bounds.width, height: 21)
    name.frame = NSRect(x: 0, y: 28, width: bounds.width, height: 14)
  }
}

/// A radio group of choices in one row.
@MainActor
final class BoostChoiceGroup<Choice: BoostChoiceButton>: NSView {
  let choices: [Choice]
  /// The user chose the choice at an index.
  var onChoose: (@MainActor (Int) -> Void)?
  private let gap: CGFloat
  /// Nil: the choices share the width.
  private let choiceWidth: CGFloat?

  init(label: String, choices: [Choice], gap: CGFloat, choiceWidth: CGFloat? = nil) {
    self.choices = choices
    self.gap = gap
    self.choiceWidth = choiceWidth
    super.init(frame: .zero)
    setAccessibilityElement(true)
    setAccessibilityRole(.radioGroup)
    setAccessibilityLabel(label)
    for (index, choice) in choices.enumerated() {
      choice.target = self
      choice.action = #selector(pressed(_:))
      choice.onStep = { [weak self] step in self?.step(from: index, by: step) }
      addSubview(choice)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  var chosen: Int? { choices.firstIndex(where: \.isChosen) }

  func show(_ index: Int?) {
    for (at, choice) in choices.enumerated() {
      choice.isChosen = at == index
      choice.isTabStop = at == index ?? 0
    }
  }

  @objc private func pressed(_ sender: NSButton) {
    if let index = choices.firstIndex(where: { $0 === sender }) { choose(index) }
  }

  private func step(from index: Int, by step: Int) {
    let mirrored = userInterfaceLayoutDirection == .rightToLeft ? -step : step
    let next = (index + mirrored + choices.count) % choices.count
    choose(next)
    window?.makeFirstResponder(choices[next])
  }

  private func choose(_ index: Int) {
    guard index != chosen else { return }
    show(index)
    onChoose?(index)
  }

  override func layout() {
    super.layout()
    let count = CGFloat(choices.count)
    let width = choiceWidth ?? ((bounds.width - (count - 1) * gap) / count)
    let mirrored = userInterfaceLayoutDirection == .rightToLeft
    for (index, choice) in choices.enumerated() {
      let start = CGFloat(index) * (width + gap)
      choice.frame = NSRect(x: mirrored ? bounds.width - start - width : start, y: 0, width: width,
                            height: bounds.height)
    }
  }
}

/// A hidden element: its name and Show, which brings it back.
@MainActor
final class BoostHiddenRow: NSView {
  let item: SiteBoost.Hidden
  let showButton = ArchivePillButton(style: .quiet, title: "Show", metrics: .small)
  let label = TokenLabel(labelWithString: "")
  private let glyph = NSImageView()
  var onShow: (@MainActor (String) -> Void)?

  init(_ item: SiteBoost.Hidden) {
    self.item = item
    super.init(frame: .zero)
    label.stringValue = item.name
    label.font = ShellType.body.font
    label.lineBreakMode = .byTruncatingTail
    label.toolTip = item.selector
    glyph.imageScaling = .scaleNone
    glyph.hideFromAccessibility()
    showButton.setAccessibilityLabelWithCell("Show \(item.name)")
    showButton.target = self
    showButton.action = #selector(show(_:))
    for view in [glyph, label, showButton] as [NSView] { addSubview(view) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  @objc private func show(_ sender: Any?) { onShow?(item.selector) }

  override func layout() {
    super.layout()
    let flavor = archiveFlavor
    label.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    glyph.image = SymbolImageCache.shared.symbol("eye.slash", box: 14, color: ShellTokens.controlIcon.resolve(flavor),
                                                 scale: shellBackingScale)
    // A quiet button: its text keeps the margin.
    ButtonGroup(extra: [showButton]).placeRow(in: bounds.offsetBy(dx: showButton.metrics.padding, dy: 0),
                                              at: .trailing)
    glyph.frame = NSRect(x: 0, y: (bounds.height - 16) / 2, width: 16, height: 16)
    label.frame = NSRect(x: 24, y: ((bounds.height - 17) / 2).rounded(), width: max(0, showButton.frame.minX - 28),
                         height: 17)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}

/// A symbol on its tile, in the headers of the panel and the code pane.
@MainActor
final class BoostTile: NSView {
  private let glyph = NSImageView()
  private let symbolName: String

  init(symbolName: String = LibrarySection.boosts.symbolName) {
    self.symbolName = symbolName
    super.init(frame: NSRect(x: 0, y: 0, width: BoostMetrics.tile, height: BoostMetrics.tile))
    wantsLayer = true
    ControlStyle.round(layer, corner: ControlStyle.normal.corner)
    glyph.imageScaling = .scaleNone
    glyph.autoresizingMask = [.width, .height]
    glyph.frame = bounds
    addSubview(glyph)
    hideFromAccessibility()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func layout() {
    super.layout()
    let flavor = archiveFlavor
    ArchiveMotion.set { layer?.backgroundColor = ShellTokens.controlFill1.resolve(flavor).cgColor }
    glyph.image = SymbolImageCache.shared.symbol(symbolName, box: 15,
                                                 color: ShellTokens.primaryText.resolve(flavor),
                                                 scale: shellBackingScale)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}
