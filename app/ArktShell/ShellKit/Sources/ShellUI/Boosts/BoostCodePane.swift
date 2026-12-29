import AppKit

enum BoostLanguage: Int, CaseIterable {
  case css, script

  var title: String { self == .css ? "CSS" : "JavaScript" }
}

/// The code pane (#645, design/boosts/README.md, "Code pane"): the site's CSS and JavaScript at the trailing edge of
/// the card, with the page beside it. CSS applies as it is typed. A script never does: half of one could do harm, so
/// what is typed is kept, and runs once the user presses Run and Reload (Command-Return), on pages with the scheme of
/// the one beside it.
@MainActor
final class BoostCodePane: NSView, NSTextViewDelegate {
  static let width: CGFloat = 300
  /// In a narrow card the page keeps two fifths.
  static func width(in card: CGFloat) -> CGFloat { min(width, (card * 0.6).rounded()) }

  let site: String
  private let center: BoostsCenter
  /// The scheme of the page beside it.
  var scheme: String? { didSet { if scheme != oldValue { refreshStatus() } } }
  private(set) var language = BoostLanguage.css
  private let tile = BoostTile(symbolName: "chevron.left.forwardslash.chevron.right")
  private let titleLabel = TokenLabel(labelWithString: "Code")
  let siteLabel = TokenLabel(labelWithString: "")
  /// Nil when the engine runs no scripts.
  let languagePicker: SettingsSegmentedControl?
  let statusLabel = TokenLabel(labelWithString: "")
  private let well = NSView()
  let scrollView = NSScrollView()
  let editor = BoostEditor(usingTextLayoutManager: false)
  let gutter = BoostGutter()
  private let noteLabel: NSTextField
  let runButton = ArchivePillButton(style: .neutral, title: "Run and Reload")
  let doneButton = ArchivePillButton(style: .primary, title: "Done")
  private let edge = NSView()
  private var observation: BoostsCenter.Observation?
  private var scrollObserver: (any NSObjectProtocol)?
  /// Each text's own undo steps: the pane shows both in one editor.
  private let undoManagers = BoostLanguage.allCases.map { _ in UndoManager() }
  /// Each text as this pane showed it last: the undo steps belong to it.
  private var shown: [BoostLanguage: String] = [:]
  private var isShowingText = false

  var onDone: (@MainActor () -> Void)?
  /// The script was let run: the page has it after a reload.
  var onRun: (@MainActor () -> Void)?

  init(site: String, center: BoostsCenter) {
    self.site = site
    self.center = center
    let runs = center.runsScripts, shown = SiteBoost.shown(site)
    languagePicker = runs ? SettingsSegmentedControl(segments: BoostLanguage.allCases.map(\.title), selected: 0) : nil
    noteLabel = TokenLabel(wrappingLabelWithString: "Runs only on \(shown)."
      + (runs ? " JavaScript runs apart from the page's own scripts." : ""))
    super.init(frame: .zero)
    wantsLayer = true
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("Code for \(shown)")
    setAccessibilityIdentifier(AXID.Boosts.codePane)
    titleLabel.font = ShellType.bodyEmphasis.font
    siteLabel.stringValue = shown
    siteLabel.toolTip = shown
    siteLabel.font = ShellType.caption.font
    siteLabel.lineBreakMode = .byTruncatingMiddle
    siteLabel.baseWritingDirection = .leftToRight
    statusLabel.font = ShellType.caption.font
    statusLabel.alignment = .right
    statusLabel.lineBreakMode = .byTruncatingTail
    noteLabel.font = ShellType.footnote.font
    noteLabel.isSelectable = false
    languagePicker?.setAccessibilityLabelWithCell("Language")
    languagePicker?.onChange = { [weak self] in self?.show(BoostLanguage(rawValue: $0) ?? .css) }
    well.wantsLayer = true
    ControlStyle.round(well.layer, corner: ShellRadius.field)
    well.layer?.masksToBounds = true
    edge.wantsLayer = true
    editor.setUp()
    editor.delegate = self
    editor.onDone = { [weak self] in self?.onDone?() }
    editor.onRun = { [weak self] in self?.run() }
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.scrollerStyle = .overlay
    scrollView.documentView = editor
    gutter.editor = editor
    well.addSubview(gutter)
    well.addSubview(scrollView)
    runButton.target = self
    runButton.action = #selector(runPressed(_:))
    runButton.setAccessibilityIdentifierWithCell(AXID.Boosts.run)
    doneButton.target = self
    doneButton.action = #selector(donePressed(_:))
    doneButton.setAccessibilityIdentifierWithCell(AXID.Boosts.codeDone)
    for view in [tile, titleLabel, siteLabel, languagePicker, statusLabel, well, noteLabel, runButton, doneButton,
                 edge].compactMap({ $0 }) as [NSView] { addSubview(view) }
    scrollView.contentView.postsBoundsChangedNotifications = true
    scrollObserver = NotificationCenter.default.addObserver(
      forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: nil
    ) { [weak self] _ in MainActor.assumeIsolated { self?.gutter.needsDisplay = true } }
    observation = center.observe { [weak self] changed in if changed == self?.site { self?.boostChanged() } }
    show(.css)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  isolated deinit {
    if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
  }

  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }

  @objc private func runPressed(_ sender: Any?) { run() }
  @objc private func donePressed(_ sender: Any?) { onDone?() }

  // MARK: Text

  private var boost: SiteBoost { center.boost(of: site) ?? SiteBoost(site: site) }
  private var storedText: String { storedText(language) }
  private func storedText(_ language: BoostLanguage) -> String { language == .css ? boost.css : boost.shownScript }

  /// Undo steps of a text that another place changed since would reach past its end.
  private func dropStaleSteps(of language: BoostLanguage) {
    let stored = storedText(language)
    guard let last = shown[language], last != stored else { return }
    undoManagers[language.rawValue].removeAllActions()
    shown[language] = stored
  }

  func show(_ language: BoostLanguage) {
    self.language = language
    languagePicker?.select(language.rawValue)
    editor.breakUndoCoalescing()
    dropStaleSteps(of: language)
    shown[language] = storedText
    setText(storedText)
    editor.setAccessibilityLabel("\(language.title) for \(SiteBoost.shown(site))")
    refreshStatus()
  }

  private func setText(_ text: String) {
    isShowingText = true
    editor.string = text
    isShowingText = false
    gutter.needsDisplay = true
  }

  func undoManager(for view: NSTextView) -> UndoManager? { undoManagers[language.rawValue] }

  func textDidChange(_ notification: Notification) {
    guard !isShowingText else { return }
    let text = editor.string, language = language
    shown[language] = text
    center.change(site) { boost in
      if language == .css { boost.css = text } else { boost.typeScript(text) }
    }
    gutter.needsDisplay = true
    refreshStatus()
  }

  /// Also after this pane's own changes; those are what the editor shows already.
  private func boostChanged() {
    let stored = storedText
    // A text of spaces alone is no Boost, so the center has none: what is being typed stays.
    if stored != editor.string, !(stored.isEmpty && editor.string.isBlank) {
      dropStaleSteps(of: language)
      setText(stored)
    }
    for other in BoostLanguage.allCases where other != language { dropStaleSteps(of: other) }
    refreshStatus()
  }

  private func run() {
    guard language == .script, runButton.isEnabled, let scheme else { return }
    center.runScript(of: site, on: scheme)
    onRun?()
  }

  /// "Applied" only when it is.
  var status: String {
    let boost = boost
    if storedText.isBlank { return "" }
    if language == .script, boost.scriptWaits(on: scheme) {
      let isNew = boost.scriptDraft != nil || boost.scriptSchemes.isEmpty
      return isNew ? "Not run yet" : "Not run on \(scheme ?? "this page")"
    }
    return boost.isOn ? "Applied" : "Boost is off"
  }

  private func refreshStatus() {
    statusLabel.stringValue = status
    runButton.isHidden = language != .script
    runButton.isEnabled = scheme != nil && !boost.shownScript.isBlank && boost.scriptWaits(on: scheme)
    needsLayout = true
  }

  // MARK: Layout

  override func layout() {
    super.layout()
    let flavor = archiveFlavor, inset = BoostMetrics.inset, width = max(0, bounds.width - 2 * inset)
    ArchiveMotion.set {
      layer?.backgroundColor = ShellTokens.panelSurface.resolve(flavor).cgColor
      edge.layer?.backgroundColor = ShellTokens.sidebarDivider.resolve(flavor).cgColor
      well.layer?.backgroundColor = ArchiveTokens.listField.resolve(flavor).cgColor
      well.layer?.borderWidth = ControlStyle.increaseContrast() ? 1 : 0
      well.layer?.borderColor = ShellTokens.increasedContrastEdge.resolve(flavor).cgColor
    }
    titleLabel.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    for label in [siteLabel, statusLabel, noteLabel] {
      label.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    }
    editor.recolor(flavor)
    gutter.color = ShellTokens.secondaryText.resolve(flavor)
    let isMirrored = userInterfaceLayoutDirection == .rightToLeft
    edge.frame = NSRect(x: isMirrored ? bounds.width - 1 : 0, y: 0, width: 1, height: bounds.height)
    // As the panel's header.
    tile.frame.origin = NSPoint(x: inset, y: (BoostMetrics.headerHeight - BoostMetrics.tile) / 2)
    let titleX = tile.frame.maxX + 10, titleWidth = max(0, bounds.width - inset - titleX)
    titleLabel.frame = NSRect(x: titleX, y: 11, width: titleWidth, height: 17)
    siteLabel.frame = NSRect(x: titleX, y: 28, width: titleWidth, height: 16)
    if let site = siteLabel.toolTip, let font = siteLabel.font {
      siteLabel.stringValue = SiteText(hostOrAddress: site).fitted(width: titleWidth, font: font)
    }
    var y = BoostMetrics.headerHeight + 4
    var statusX = inset
    if let languagePicker {
      languagePicker.frame = NSRect(origin: NSPoint(x: inset, y: y), size: languagePicker.intrinsicContentSize)
      statusX = languagePicker.frame.maxX + 8
    }
    // Under the picker where there is no room beside it.
    if bounds.width - inset - statusX < 64 { statusX = inset; y += languagePicker == nil ? 0 : 30 }
    // A label's text ends and starts at the margin, not its frame.
    let labelInset = BoostMetrics.labelInset
    statusLabel.frame = NSRect(x: statusX, y: y + 6, width: max(0, bounds.width - inset - statusX) + labelInset,
                               height: 16)
    y += 38

    let buttons = NSRect(x: inset, y: bounds.height - inset - ControlStyle.normal.height, width: width,
                         height: ControlStyle.normal.height)
    ButtonGroup(extra: [runButton], action: doneButton).placeRow(in: buttons, at: .trailing)
    let noteRoom = NSRect(x: 0, y: 0, width: width + 2 * labelInset, height: 200)
    let noteHeight = ceil(noteLabel.cell?.cellSize(forBounds: noteRoom).height ?? 28)
    noteLabel.frame = NSRect(x: inset - labelInset, y: buttons.minY - 12 - noteHeight, width: noteRoom.width,
                             height: noteHeight)
    well.frame = NSRect(x: inset, y: y, width: width, height: max(0, noteLabel.frame.minY - 10 - y))
    gutter.frame = NSRect(x: 0, y: 0, width: BoostGutter.width, height: well.bounds.height)
    scrollView.frame = NSRect(x: BoostGutter.width, y: 0, width: max(0, well.bounds.width - BoostGutter.width),
                              height: well.bounds.height)
    editor.minSize = scrollView.contentSize
    if editor.frame.height < scrollView.contentSize.height || editor.frame.width < scrollView.contentSize.width {
      editor.sizeToFit()
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  // MARK: Motion

  static let motionDuration = PopoverMotion.openDuration
  static let reducedDuration: CFTimeInterval = 0.15
  static let motionOffset: CGFloat = 12

  /// Comes in from the edge it stands at; the page made room at once.
  func animateIn(reduceMotion: Bool) {
    guard let layer else { return }
    func add(_ keyPath: String, from: CGFloat, to: CGFloat) {
      let animation = CABasicAnimation(keyPath: keyPath)
      animation.fromValue = from
      animation.toValue = to
      animation.duration = reduceMotion ? Self.reducedDuration : Self.motionDuration
      animation.timingFunction = PopoverMotion.curve.timingFunction
      layer.add(animation, forKey: keyPath)
    }
    add("opacity", from: 0, to: 1)
    let offset = userInterfaceLayoutDirection == .rightToLeft ? -Self.motionOffset : Self.motionOffset
    if !reduceMotion { add("transform.translation.x", from: offset, to: 0) }
  }
}

/// A plain text editor for code: nothing the system would correct, and lines that never wrap.
@MainActor
final class BoostEditor: NSTextView {
  static let codeFont = NSFont.monospacedSystemFont(ofSize: ShellType.caption.size, weight: .regular)
  static let inset = NSSize(width: 4, height: 10)
  var onDone: (@MainActor () -> Void)?
  var onRun: (@MainActor () -> Void)?

  func setUp() {
    font = Self.codeFont
    isRichText = false
    importsGraphics = false
    usesFontPanel = false
    allowsUndo = true
    drawsBackground = false
    isAutomaticQuoteSubstitutionEnabled = false
    isAutomaticDashSubstitutionEnabled = false
    isAutomaticTextReplacementEnabled = false
    isAutomaticSpellingCorrectionEnabled = false
    isAutomaticLinkDetectionEnabled = false
    isAutomaticDataDetectionEnabled = false
    isContinuousSpellCheckingEnabled = false
    isGrammarCheckingEnabled = false
    smartInsertDeleteEnabled = false
    baseWritingDirection = .leftToRight                     // code, in every language
    textContainerInset = Self.inset
    isVerticallyResizable = true
    isHorizontallyResizable = true
    let endless = CGFloat.greatestFiniteMagnitude
    maxSize = NSSize(width: endless, height: endless)
    textContainer?.widthTracksTextView = false
    textContainer?.size = NSSize(width: endless, height: endless)
    setAccessibilityIdentifier(AXID.Boosts.editor)
  }

  func recolor(_ flavor: ThemeFlavor) {
    let color = ShellTokens.primaryText.resolve(flavor).nsColor()
    if textColor != color { textColor = color }
    if insertionPointColor != color { insertionPointColor = color }
  }

  var lineHeight: CGFloat { layoutManager?.defaultLineHeight(for: Self.codeFont) ?? 15 }

  /// Escape closes the pane instead of offering words.
  override func cancelOperation(_ sender: Any?) { onDone?() }
  override func complete(_ sender: Any?) { onDone?() }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
    if flags == .command, event.specialKey == .carriageReturn || event.specialKey == .enter,
       window?.firstResponder === self {
      onRun?()
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
}

/// The line numbers beside the editor. Its lines never wrap, so each is as high as the next.
@MainActor
final class BoostGutter: NSView {
  static let width: CGFloat = 30
  weak var editor: BoostEditor?
  var color = RGBA.black(1) { didSet { if color != oldValue { needsDisplay = true } } }

  override var isFlipped: Bool { true }

  /// The numbers in view, and where the first one's line starts.
  func visibleLines() -> (numbers: Range<Int>, top: CGFloat) {
    guard let editor, let clip = editor.enclosingScrollView?.contentView else { return (0..<0, 0) }
    let count = editor.string.utf8.reduce(1) { $1 == UInt8(ascii: "\n") ? $0 + 1 : $0 }
    let height = editor.lineHeight, scrolled = clip.bounds.minY - BoostEditor.inset.height
    let first = min(count, max(0, Int(scrolled / height)))
    let last = min(count, max(first, Int(((scrolled + bounds.height) / height).rounded(.up))))
    return (first + 1..<last + 1, CGFloat(first) * height - scrolled)
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let editor else { return }
    let (numbers, top) = visibleLines()
    let attributes: [NSAttributedString.Key: Any] = [.font: BoostEditor.codeFont, .foregroundColor: color.nsColor()]
    for (index, number) in numbers.enumerated() {
      let text = NSAttributedString(string: "\(number)", attributes: attributes)
      text.draw(at: NSPoint(x: bounds.width - 6 - ceil(text.size().width), y: top + CGFloat(index) * editor.lineHeight))
    }
  }

  override func isAccessibilityElement() -> Bool { false }
}
