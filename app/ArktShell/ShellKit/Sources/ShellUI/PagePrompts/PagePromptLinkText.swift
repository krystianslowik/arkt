import AppKit

/// A sentence of a page prompt with links in it. It lays the text out itself, so that a button can stand exactly over
/// each link: the pointer, the keyboard and VoiceOver then treat a link like every other control.
@MainActor
final class PagePromptLinkText: NSView {
  private(set) var links: [PagePromptLinkButton] = []
  var onOpen: (@MainActor (URL) -> Void)?
  private var sentence: PagePromptContent.Sentence?
  private let storage = NSTextStorage()
  private let textLayout = NSLayoutManager()
  private let container = NSTextContainer()

  init() {
    super.init(frame: .zero)
    storage.addLayoutManager(textLayout)
    textLayout.addTextContainer(container)
    container.lineFragmentPadding = 0
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  /// Shows `new`. A link that stays keeps its button, and with it the keyboard.
  func show(_ new: PagePromptContent.Sentence, attributes: [NSAttributedString.Key: Any]) {
    if links.map(\.link.title) != new.links.map(\.title) || links.map(\.link.url) != new.links.map(\.url) {
      for link in links { link.removeFromSuperview() }
      links = new.links.map(makeButton)
    }
    sentence = new
    let text = NSMutableAttributedString(string: new.text, attributes: attributes)
    for link in new.links {
      text.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: Self.range(link))
    }
    storage.setAttributedString(text)
    setAccessibilityLabel(new.text)
    needsDisplay = true
  }

  private static func range(_ link: PagePromptContent.Sentence.Link) -> NSRange {
    NSRange(location: link.range.lowerBound, length: link.range.count)
  }

  private func makeButton(_ link: PagePromptContent.Sentence.Link) -> PagePromptLinkButton {
    let button = PagePromptLinkButton(link)
    button.target = self
    button.action = #selector(linkPressed(_:))
    addSubview(button)
    return button
  }

  @objc private func linkPressed(_ sender: PagePromptLinkButton) { onOpen?(sender.link.url) }

  /// Lays the text and its links out for `width` and returns the height it takes.
  func layoutText(width: CGFloat) -> CGFloat {
    container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
    textLayout.ensureLayout(for: container)
    for (button, link) in zip(links, sentence?.links ?? []) {
      let glyphs = textLayout.glyphRange(forCharacterRange: Self.range(link), actualCharacterRange: nil)
      button.frame = textLayout.boundingRect(forGlyphRange: glyphs, in: container).integral
    }
    needsDisplay = true
    return ceil(textLayout.usedRect(for: container).maxY)
  }

  override func draw(_ dirtyRect: NSRect) {
    textLayout.drawGlyphs(forGlyphRange: textLayout.glyphRange(for: container), at: .zero)
  }
}

/// One link: the text under it is drawn by `PagePromptLinkText`.
@MainActor
final class PagePromptLinkButton: NSButton {
  let link: PagePromptContent.Sentence.Link
  private(set) lazy var keyboardFocusRing = KeyboardFocusRingView.attach(
    outside: self, radius: ControlStyle.smallCorner, gap: 0)

  init(_ link: PagePromptContent.Sentence.Link) {
    self.link = link
    super.init(frame: .zero)
    title = ""
    isBordered = false
    bezelStyle = .regularSquare
    isTransparent = true
    focusRingType = .none
    setAccessibilityRole(.link)
    cell?.setAccessibilityRole(.link)
    setAccessibilityLabelWithCell(link.title)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var mouseDownCanMoveWindow: Bool { false }
  override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

  override func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    if became {
      keyboardFocusRing.setFocused(true)
      scrollToVisible(bounds)
    }
    return became
  }

  override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned { keyboardFocusRing.setFocused(false) }
    return resigned
  }

  private static let pressing: Set<UInt16> = [KeyCode.returnKey, KeyCode.enter, KeyCode.space]

  override func keyDown(with event: NSEvent) {
    if Self.pressing.contains(event.keyCode) { performClick(nil) } else { super.keyDown(with: event) }
  }

  /// Return belongs to the link while the keyboard is on it, not to the sheet's main button.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
    guard window?.firstResponder === self, modifiers.isEmpty, Self.pressing.contains(event.keyCode) else {
      return super.performKeyEquivalent(with: event)
    }
    performClick(nil)
    return true
  }
}
