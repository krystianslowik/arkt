import AppKit
import EngineAPI

/// What the card shows where there is no page (design/look-2027/README.md, group 6): a large title and one sentence at
/// the bottom of a card in the Space's color, one or two buttons, and one large symbol. One view for all of them: no
/// Space yet, a page that quit, a tab shown in another window, an empty Space, a private window without a page, and the
/// first page after setup (#1050), which has a list of steps in place of the buttons.
@MainActor
final class PageNoticeView: NSView {
  enum Kind: Equatable {
    /// `canImport`: another browser's data was found.
    case welcome(canImport: Bool)
    case crashed(host: String?)
    case movedAway
    case emptySpace(name: String)
    /// A blank or incognito window. `profile`: the one an incognito window uses, while there are several (#610).
    case privateWindow(SidebarPresentation, profile: String? = nil)
    /// The profile of the current row did not open (#101).
    case profileFailed(name: String)
    /// After setup: the steps left (`showSteps`). A card too small for them shows the empty Space's page.
    case firstPage(space: String, isFinished: Bool)
  }

  enum Action: Equatable {
    case importData, newSpace, reload, closeTab, moveHere, newTab, tryAgain

    var title: String {
      switch self {
      case .importData: "Import"
      case .newSpace: "New Space"
      case .reload: "Reload"
      case .closeTab: "Close Tab"
      case .moveHere: "Move Here"
      case .newTab: "New Tab"
      case .tryAgain: "Try Again"
      }
    }

    var identifier: String {
      switch self {
      case .importData: AXID.EmptyState.importFromArc
      case .newSpace: AXID.EmptyState.newSpace
      case .reload: AXID.CrashedTab.reload
      case .closeTab: AXID.CrashedTab.closeTab
      case .moveHere: AXID.Handoff.moveHere
      case .newTab: AXID.EmptyPage.newTab
      case .tryAgain: AXID.EmptyPage.tryAgain
      }
    }
  }

  static let titleSize: CGFloat = 24
  static let titleFont = NSFont.systemFont(ofSize: titleSize, weight: .semibold)
  static let titleLineHeight: CGFloat = 29
  static let titleTracking: CGFloat = -0.24

  var kind: Kind { didSet { if kind != oldValue { applyKind() } } }
  /// The Space's theme as the sidebar draws it (`ThemeContrast.drawn`); nil in Little Arkt, which has no Space: its
  /// frame's own surface, and no main button, because "Open in" is that window's.
  private(set) var theme: SpaceThemeInfo?
  var onAction: (@MainActor (Action) -> Void)?
  /// A button on the first page's list.
  var onStep: (@MainActor (FirstPageState.Step) -> Void)?
  /// The tab whose page quit.
  var tab: TabID?
  /// The row whose page is in another window.
  var node: NodeID?

  let background: ThemeBackgroundView?
  let symbolView = PageSymbolView(frame: .zero)
  /// Made for the welcome page only.
  private(set) var markView: ArktMarkView?
  let titleLabel = TokenLabel(wrappingLabelWithString: "")
  let sentenceLabel = TokenLabel(wrappingLabelWithString: "")
  let mainButton: ArchivePillButton
  /// Made for the pages that have one.
  private(set) lazy var secondButton = makeSecondButton()
  /// Made for the first page only.
  private(set) var stepList: FirstPageListView?
  /// The first page's list has the room it needs.
  private var fitsSteps = true
  /// Increase Contrast; tests replace it.
  var increaseContrast: @MainActor () -> Bool = { IncreasedContrast.systemSetting } { didSet { contrastChanged() } }

  /// Return (or Enter) presses the main button while the window's focus is on this view's card (`focusIsOnPage`). Not
  /// a key equivalent on the button, which would take Return from whatever has the focus.
  var isDefault = false
  /// Something over the card answers the keyboard now (a Peek, the first run). The window sets it.
  var keyboardIsElsewhere: @MainActor () -> Bool = { false }

  /// The text is styled once, at the end of `init`, not for each thing set in it.
  private var isSetUp = false

  init(_ kind: Kind, theme: SpaceThemeInfo?) {
    self.kind = kind
    self.theme = theme
    background = theme == nil ? nil : ThemeBackgroundView(frame: .zero)
    mainButton = ArchivePillButton(style: theme == nil ? .neutral : .primary, title: "")
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true                       // the symbol reaches past the top trailing corner
    background?.hideFromAccessibility()
    titleLabel.font = Self.titleFont
    sentenceLabel.font = ShellType.body.font
    for view in [background, symbolView, titleLabel, sentenceLabel, mainButton] as [NSView?] {
      view.map(addSubview)
    }
    mainButton.target = self
    mainButton.action = #selector(pressed(_:))
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    IncreasedContrast.observe(self, selector: #selector(displayOptionsChanged(_:)))
    applyKind()
    applyTheme(crossfade: false)
    isSetUp = true
    applyText()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  // MARK: What it says

  static func title(of kind: Kind) -> String {
    switch kind {
    case .welcome: "Welcome to Arkt"
    case .crashed: "This page quit unexpectedly"
    case .movedAway: "This tab is open in another window"
    case .emptySpace(let name): "Nothing open in \(name)"
    case .privateWindow: "Nothing open in this window"
    case .profileFailed(let name): "The \(name) profile didn't open"
    case .firstPage(_, let isFinished): isFinished ? FirstPageCopy.finishedTitle : FirstPageCopy.title
    }
  }

  static func sentence(of kind: Kind) -> String {
    switch kind {
    case .welcome(let canImport):
      canImport ? "Bring your Spaces, pinned tabs and Archive over, or start fresh." : "Make a Space to start browsing."
    case .crashed(let host):
      "Something went wrong while showing \(host.flatMap { $0.isEmpty ? nil : $0 } ?? "this page")."
    case .movedAway: "Move it here to keep reading."
    case .privateWindow(_, let profile?):
      "Open a page and it shows up here. Incognito windows use the \(profile) profile."
    case .emptySpace, .privateWindow: "Open a page and it shows up here."
    case .profileFailed: "Its pages need it for their sign-ins and cookies."
    case .firstPage(_, let isFinished): isFinished ? FirstPageCopy.finishedSentence : FirstPageCopy.sentence
    }
  }

  static func actions(of kind: Kind) -> (main: Action, second: Action?) {
    switch kind {
    case .welcome(let canImport): canImport ? (.importData, .newSpace) : (.newSpace, nil)
    case .crashed: (.reload, .closeTab)
    case .movedAway: (.moveHere, nil)
    case .emptySpace, .privateWindow, .firstPage: (.newTab, nil)
    case .profileFailed: (.tryAgain, nil)
    }
  }

  static func symbol(of kind: Kind) -> PageSymbolView.Symbol? {
    switch kind {
    case .welcome: nil                                // the Arkt mark
    case .firstPage: nil                              // no picture: the list is the page
    case .crashed, .profileFailed: .init(name: "bandage", weight: .light)
    case .movedAway: .init(name: "macwindow.on.rectangle", weight: .regular)
    case .privateWindow(.incognito, _): .init(name: "eyeglasses", weight: .medium)
    case .emptySpace, .privateWindow: .init(name: "square.dashed", weight: .light)
    }
  }

  private static func identifier(of kind: Kind) -> String {
    switch kind {
    case .welcome: AXID.EmptyState.root
    case .crashed: AXID.CrashedTab.root
    case .movedAway: AXID.Handoff.placeholder
    case .emptySpace, .privateWindow, .profileFailed: AXID.EmptyPage.root
    case .firstPage: AXID.FirstPage.root
    }
  }

  /// `kind`, or what a card shows that is too small for the steps.
  var shownKind: Kind {
    guard case .firstPage(let space, _) = kind, !fitsSteps else { return kind }
    return .emptySpace(name: space)
  }

  private var showsSteps: Bool { if case .firstPage = shownKind { true } else { false } }

  /// The first page's rows, after `kind`. `animated`: rows that are on screen change with their fade.
  func showSteps(_ state: FirstPageState, canImport: Bool, animated: Bool) {
    let list = stepList ?? makeStepList()
    list.show(state, canImport: canImport, animated: animated)
    needsLayout = true
  }

  private func makeStepList() -> FirstPageListView {
    let list = FirstPageListView(frame: .zero)
    list.onPress = { [weak self] step in self?.onStep?(step) }
    list.tone = tone
    list.increaseContrast = increaseContrast()
    list.isHidden = !showsSteps
    addSubview(list, positioned: .below, relativeTo: mainButton)
    stepList = list
    return list
  }

  private func applyKind() {
    let kind = shownKind
    let actions = Self.actions(of: kind)
    show(actions.main, on: mainButton)
    if let second = actions.second {
      show(second, on: secondButton)
      secondButton.isHidden = false
    } else if hasSecondButton {
      secondButton.isHidden = true
    }
    if case .firstPage = self.kind {} else {
      stepList?.removeFromSuperview()
      stepList = nil
    }
    stepList?.isHidden = !showsSteps
    mainButton.isHidden = showsSteps
    symbolView.symbol = Self.symbol(of: kind)
    if case .welcome = kind {
      if markView == nil {
        let mark = ArktMarkView(frame: .zero)
        addSubview(mark, positioned: .above, relativeTo: symbolView)
        markView = mark
      }
    } else {
      markView?.removeFromSuperview()
      markView = nil
    }
    setAccessibilityLabel(Self.title(of: kind))
    setAccessibilityHelp(Self.sentence(of: kind))
    setAccessibilityIdentifier(Self.identifier(of: kind))
    applyText()
    needsLayout = true
  }

  private var hasSecondButton = false

  private func makeSecondButton() -> ArchivePillButton {
    let button = ArchivePillButton(style: theme == nil ? .neutral : .plate, title: "")
    button.target = self
    button.action = #selector(pressed(_:))
    button.isHidden = true
    addSubview(button, positioned: .below, relativeTo: mainButton)
    hasSecondButton = true
    return button
  }

  private func show(_ action: Action, on button: ArchivePillButton) {
    button.title = action.title
    button.setAccessibilityLabelWithCell(action.title)
    button.setAccessibilityIdentifierWithCell(action.identifier)
  }

  // MARK: Look

  /// The Space's color or the window's appearance changed.
  func show(theme: SpaceThemeInfo, crossfade: Bool = false) {
    guard self.theme != nil, theme != self.theme else { return }
    self.theme = theme
    applyTheme(crossfade: crossfade)
  }

  /// The tone of text and buttons: the theme's, or the window's without one.
  var tone: ThemeFlavor { theme?.flavor ?? ThemeFlavor(appearance: effectiveAppearance) }

  private func applyTheme(crossfade: Bool) {
    if let theme {
      let shown = Self.readable(theme, increaseContrast: increaseContrast())
      if shown != background?.themes.first { background?.replaceThemes([shown], crossfade: crossfade) }
      appearance = NSAppearance(named: theme.flavor == .dark ? .darkAqua : .aqua)
    }
    applyText()
  }

  private func applyText() {
    guard isSetUp else { return }
    let color = ShellTokens.primaryText.resolve(tone).nsColor()
    titleLabel.attributedStringValue = Self.styledTitle(of: shownKind, color: color)
    sentenceLabel.stringValue = Self.sentence(of: shownKind)
    sentenceLabel.textColor = color
    symbolView.tone = tone
    stepList?.tone = tone
    if theme == nil {
      ArchiveMotion.set { layer?.backgroundColor = BrandTokens.surfaceBrand.resolve(tone).cgColor }
    }
  }

  private static func styledTitle(of kind: Kind, color: NSColor) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = titleLineHeight
    paragraph.maximumLineHeight = titleLineHeight
    return NSAttributedString(string: title(of: kind), attributes: [
      .font: titleFont, .kern: titleTracking, .foregroundColor: color, .paragraphStyle: paragraph,
    ])
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    applyText()
  }

  @objc private func displayOptionsChanged(_ notification: Notification) { contrastChanged() }

  private func contrastChanged() {
    applyTheme(crossfade: false)
    stepList?.increaseContrast = increaseContrast()
    needsLayout = true
  }

  // MARK: Texture

  /// `theme` with its texture as strong as the text allows. `ThemeContrast` measures the colors without the texture,
  /// which darkens them; dark text can fall short then. Only this page weakens the texture, in steps of 1 %: its text
  /// stands on it at 13 points, and the sidebar draws what the user chose.
  static func readable(_ theme: SpaceThemeInfo, increaseContrast: Bool) -> SpaceThemeInfo {
    guard theme.textureKind != nil, theme.noiseFactor > 0 else { return theme }
    func weakened(_ percent: Int) -> SpaceThemeInfo {
      var shown = theme
      shown.noiseFactor = theme.noiseFactor * Double(percent) / 100
      return shown
    }
    func holds(_ percent: Int) -> Bool {
      textContrast(on: weakened(percent)) >= ThemeContrast.target(increaseContrast: increaseContrast)
    }
    if holds(100) { return theme }
    // Too low without a texture too: it stays only where it helps, under light text.
    guard holds(0) else { return theme.flavor == .dark ? theme : weakened(0) }
    var low = 0, high = 100
    while high - low > 1 {
      let middle = (low + high) / 2
      if holds(middle) { low = middle } else { high = middle }
    }
    return weakened(low)
  }

  /// The lowest contrast of the text along the gradient, with its overlay and the texture's mean.
  static func textContrast(on theme: SpaceThemeInfo) -> Double {
    let factor = theme.meanTextureFactor
    return (0...20).map { step in
      let position = Double(step) / 20
      var color = ThemeGradient.sample(theme.baseColors, at: position)
      if !theme.overlayColors.isEmpty {
        color = BrandTokens.composite(ThemeGradient.sample(theme.overlayColors, at: position), over: color)
      }
      color = RGBA(red: color.red * factor, green: color.green * factor, blue: color.blue * factor, alpha: 1,
                   space: color.space)
      return Contrast.ratio(BrandTokens.composite(ShellTokens.primaryText.resolve(theme.flavor), over: color), color)
    }.min() ?? .infinity
  }

  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }

  /// The background drags the window in the sidebar; here only the buttons take clicks.
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let hit = super.hitTest(point) else { return nil }
    return hit is NSButton ? hit : self
  }

  /// Whether the steps fit now. Switches between them and the empty Space's page when that changed.
  private func fitSteps(textWidth: CGFloat) {
    guard case .firstPage = kind, let stepList else { return }
    // Not on the label itself: it may show the other title now, and a new text asks for one more layout.
    let title = NSTextField(wrappingLabelWithString: "")
    title.attributedStringValue = Self.styledTitle(of: kind, color: .labelColor)
    let fits = PageNoticeLayout.fitsSteps(
      size: bounds.size, titleHeight: Self.height(of: title, width: textWidth),
      sentenceHeight: Self.height(of: sentenceLabel, width: textWidth),
      listHeight: FirstPageListView.height(rows: stepList.rowViews.count))
    guard fits != fitsSteps else { return }
    fitsSteps = fits
    applyKind()
  }

  override func layout() {
    super.layout()
    let mirrored = userInterfaceLayoutDirection == .rightToLeft
    let textWidth = PageNoticeLayout.textWidth(width: bounds.width)
    fitSteps(textWidth: textWidth)
    let steps = showsSteps ? stepList : nil
    let titleHeight = Self.height(of: titleLabel, width: textWidth)
    let placed = PageNoticeLayout.compute(
      size: bounds.size, titleHeight: titleHeight,
      sentenceHeight: Self.height(of: sentenceLabel, width: textWidth),
      buttonHeight: steps.map { FirstPageListView.height(rows: $0.rowViews.count) } ?? mainButton.metrics.height,
      picture: markView.map { _ in .mark } ?? (steps != nil || increaseContrast() ? .none : .symbol),
      mirrored: mirrored)
    background?.frame = bounds
    var title = placed.title
    titleLabel.alignment = steps == nil ? .natural : mirrored ? .right : .left
    sentenceLabel.alignment = titleLabel.alignment
    if steps != nil {
      title.size.width = PageNoticeLayout.balancedWidth(textWidth) { Self.height(of: titleLabel, width: $0) }
      if mirrored { title.origin.x = placed.title.maxX - title.width }
      stepList?.frame = NSRect(x: placed.title.minX, y: placed.buttons.minY, width: textWidth,
                               height: placed.buttons.height)
    }
    titleLabel.frame = title.insetBy(dx: -Self.labelInset, dy: 0)
    sentenceLabel.frame = placed.sentence.insetBy(dx: -Self.labelInset, dy: 0)
    ButtonGroup(extra: hasSecondButton ? [secondButton] : [], action: mainButton)
      .placeRow(in: placed.buttons, at: .leading)
    symbolView.isMirrored = mirrored
    let picture: NSView = markView ?? symbolView
    symbolView.isHidden = picture !== symbolView || placed.picture == nil
    markView?.isHidden = placed.picture == nil
    if let frame = placed.picture { picture.frame = frame }
  }

  /// `NSTextField` starts its text this far inside its frame.
  private static let labelInset: CGFloat = 2

  private static func height(of label: NSTextField, width: CGFloat) -> CGFloat {
    let bounds = NSRect(x: 0, y: 0, width: width + 2 * labelInset, height: .greatestFiniteMagnitude)
    return ceil(label.cell?.cellSize(forBounds: bounds).height ?? 0)
  }

  // MARK: Keys and clicks

  /// The window's focus is on `card`'s page or on nothing in particular: no responder, the window itself, or a view
  /// inside the card that is not text. Anything else (the sidebar, the Favorites grid, a field, docked Developer Tools)
  /// keeps its keys.
  static func focusIsOnPage(of card: NSView, in window: NSWindow) -> Bool {
    switch window.firstResponder {
    case nil: return true
    case let responder? where responder === window: return true
    case is NSText: return false                          // the view has no text: typing is elsewhere
    case let view as NSView: return view.isDescendant(of: card) && !DockedToolsView.contains(view)
    default: return false
    }
  }

  /// The card this view is on.
  private var card: NSView? { superview?.superview }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
    guard isDefault, !showsSteps, event.type == .keyDown, modifiers.isEmpty,
          event.charactersIgnoringModifiers == "\r" || event.charactersIgnoringModifiers == "\u{3}",
          !isHiddenOrHasHiddenAncestor, !keyboardIsElsewhere(), let window, let card,
          Self.focusIsOnPage(of: card, in: window) else {
      return super.performKeyEquivalent(with: event)
    }
    mainButton.performClick(nil)
    return true
  }

  @objc private func pressed(_ sender: NSButton) {
    let actions = Self.actions(of: shownKind)
    guard let action = sender === mainButton ? actions.main : actions.second else { return }
    onAction?(action)
  }
}
