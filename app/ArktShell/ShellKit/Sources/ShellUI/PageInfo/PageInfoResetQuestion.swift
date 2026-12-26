import AppKit

/// Reset Site's question (#651, `design/site-control-center`, state `reset`): the shared dialog on a panel of its own
/// over the dimmed page info panel, which stays where it is. It fades in, under Reduce Motion too, and leaves at once.
/// The panel under it takes no click meanwhile. It covers the panel's content; `PopoverBodyView.dimTail` does the tail.
@MainActor
final class PageInfoResetQuestion: NSView {
  static let fadeKey = "questionFade"
  let sheet: DialogSheetView
  let card = PanelView(frame: .zero)
  var onAnswer: (@MainActor (DialogContent.Answer) -> Void)? {
    get { sheet.onAnswer }
    set { sheet.onAnswer = newValue }
  }

  init(content: DialogContent) {
    sheet = DialogSheetView(content: content)
    super.init(frame: .zero)
    wantsLayer = true
    card.addSubview(sheet)
    addSubview(card)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilitySubrole(.dialog)
    setAccessibilityLabel(content.title)
    setAccessibilityHelp(content.accessibilityDescription)
    sheet.setAccessibilityElement(false)                    // this view is the dialog: the title is read once
    setAccessibilityIdentifier(AXID.PageInfo.resetQuestion)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    layer?.backgroundColor = AlertTokens.pageDim.resolve(archiveFlavor).cgColor
  }

  override func layout() {
    super.layout()
    let m = PageInfoMetrics.self
    let width = min(m.questionWidth, bounds.width - 2 * m.questionMargin)
    let height = sheet.layoutContent(width: width)
    let y = max(m.questionMargin, min(m.questionTop, bounds.height - m.questionMargin - height))
    card.frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: y, width: width, height: height)
    sheet.frame = card.bounds
  }

  /// The question's fade, for the panel's tail too.
  static func fade() -> CABasicAnimation {
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 0
    fade.toValue = 1
    fade.duration = PageInfoMetrics.questionFade
    fade.timingFunction = DialogMotion.easeOut
    return fade
  }

  /// Fades in, and VoiceOver hears the question.
  func appear() {
    layoutSubtreeIfNeeded()
    layer?.add(Self.fade(), forKey: Self.fadeKey)
    NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
      .announcement: sheet.content.title, .priority: NSAccessibilityPriorityLevel.high.rawValue,
    ])
  }

  // The dimmed panel under the question takes no click and does not scroll.
  override func mouseDown(with event: NSEvent) {}
  override func rightMouseDown(with event: NSEvent) {}
  override func scrollWheel(with event: NSEvent) {}
}
