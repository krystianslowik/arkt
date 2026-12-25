import AppKit

/// Sizes of the About window (`design/about/README.md`).
enum AboutMetrics {
  static let content = NSSize(width: 480, height: 300)
  /// The text column, from the left and the bottom edge.
  static let margin: CGFloat = 28
  static let columnWidth: CGFloat = 216
  /// The mark's drawn part. The room around it stays free: its motions reach past it.
  static let mark = NSSize(width: 176, height: 167)
  static let markMargin: CGFloat = 44
  static let wordmarkHeight: CGFloat = 34
  static let lineHeight: CGFloat = 19
  /// Between the wordmark, the lines and the button.
  static let gap: CGFloat = 18
}

/// Arkt > About Arkt (#71): the mark, the wordmark, the versions and one button to the website. There is one window;
/// asking again brings it forward. Escape and Cmd-W close it.
@MainActor
public final class AboutWindowController: NSWindowController, NSWindowDelegate {
  /// The website's address, shown without its scheme.
  public static let website = DefaultHomepage.url

  let content: AboutView
  /// Whether there is a browser window to open the website in: not before the data folder has loaded.
  private let canOpenWebsite: @MainActor () -> Bool

  public init(info: AboutInfo, canOpenWebsite: @escaping @MainActor () -> Bool,
              openWebsite: @escaping @MainActor (URL) -> Void) {
    self.canOpenWebsite = canOpenWebsite
    content = AboutView(info: info)
    let window = AboutWindow(contentRect: NSRect(origin: .zero, size: AboutMetrics.content),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
    window.title = "About Arkt"
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isMovableByWindowBackground = true
    window.isReleasedWhenClosed = false
    window.isExcludedFromWindowsMenu = true
    window.isRestorable = false
    window.tabbingMode = .disallowed
    window.collectionBehavior.insert(.fullScreenNone)
    for kind in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] {
      window.standardWindowButton(kind)?.isHidden = true
    }
    window.setAccessibilityIdentifier(AXID.About.window)
    super.init(window: window)
    window.delegate = self
    window.contentView = content
    content.onOpenWebsite = { openWebsite(Self.website) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// Opens the window in the middle of the key window's screen, or brings it forward where it is.
  public func show() {
    guard let window else { return }
    updateButton()
    let wasVisible = window.isVisible
    if !wasVisible, let screen = NSApp.keyWindow?.screen ?? NSScreen.main {
      let visible = screen.visibleFrame, size = window.frame.size
      window.setFrameOrigin(NSPoint(x: (visible.midX - size.width / 2).rounded(),
                                    y: (visible.midY - size.height / 2).rounded()))
    }
    if !wasVisible {
      content.layoutSubtreeIfNeeded()
      content.markView.playClose()
    }
    showWindow(nil)
    window.makeKeyAndOrderFront(nil)
    // No control takes the focus on opening; Tab starts the key view loop.
    if !wasVisible { window.makeFirstResponder(nil) }
  }

  public func windowDidBecomeKey(_ notification: Notification) { updateButton() }

  private func updateButton() { content.websiteButton.isEnabled = canOpenWebsite() }
}

/// Takes Escape and Cmd-W, which File > Archive Tab has in a browser window.
@MainActor
final class AboutWindow: NSWindow {
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    if flags == .command, event.type == .keyDown, event.charactersIgnoringModifiers == "w" {
      performClose(nil)
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

  override func keyDown(with event: NSEvent) {
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    if event.keyCode == 53, flags.isEmpty { cancelOperation(nil) } else { super.keyDown(with: event) }
  }

  override func cancelOperation(_ sender: Any?) { performClose(sender) }
}

/// The window's content: the mark at the top right, and at the bottom left the wordmark, the versions and the button.
/// Right to left, the two change sides.
@MainActor
final class AboutView: NSView {
  /// Plays Close when the window opens and Press when it is clicked.
  let markView = ArktMarkMotionView(frame: .zero)
  let wordmarkView = NSImageView(frame: .zero)
  let versionLabel: TokenLabel
  let chromiumLabel: TokenLabel
  let websiteButton: ArchivePillButton
  var onOpenWebsite: (@MainActor () -> Void)?

  /// The letters inside the wordmark's artwork, which has empty space around them.
  static let wordmarkArtwork = NSSize(width: 180, height: 76)
  static let wordmarkLetters = NSRect(x: 18.05, y: 12.15, width: 145.8, height: 51.8)

  init(info: AboutInfo) {
    versionLabel = TokenLabel(wrappingLabelWithString: info.version ?? "")
    chromiumLabel = TokenLabel(wrappingLabelWithString: info.chromium ?? "")
    websiteButton = ArchivePillButton(style: .primary, title: HostDisplay.hostOrAddress(AboutWindowController.website))
    super.init(frame: NSRect(origin: .zero, size: AboutMetrics.content))
    wantsLayer = true
    markView.playsPressOnClick = true
    wordmarkView.image = Self.wordmark
    wordmarkView.imageScaling = .scaleAxesIndependently
    wordmarkView.setAccessibilityLabelWithCell("Arkt")
    wordmarkView.setAccessibilityIdentifierWithCell(AXID.About.wordmark)
    for (label, id) in [(versionLabel, AXID.About.version), (chromiumLabel, AXID.About.chromium)] {
      label.isSelectable = true                      // to copy it into a report
      label.allowsEditingTextAttributes = true       // or a click takes the style away
      label.isHidden = label.stringValue.isEmpty
      label.setAccessibilityIdentifierWithCell(id)
    }
    websiteButton.target = self
    websiteButton.action = #selector(openWebsite(_:))
    websiteButton.setAccessibilityIdentifierWithCell(AXID.About.website)
    websiteButton.setAccessibilityHelpWithCell("Opens in a new tab")
    websiteButton.keyEquivalent = "\r"
    for view in [markView, wordmarkView, versionLabel, chromiumLabel, websiteButton] as [NSView] { addSubview(view) }
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  /// The drawn wordmark (`design/brand/vector/wordmarks`), as a shape that takes the text color.
  static let wordmark: NSImage? = {
    guard let url = Bundle.module.url(forResource: "arkt-graphite", withExtension: "svg"),
          let image = NSImage(contentsOf: url) else { return nil }
    image.isTemplate = true
    return image
  }()

  @objc private func openWebsite(_ sender: Any?) { onOpenWebsite?() }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
    didSet {
      restyle()
      needsLayout = true
    }
  }

  private var mirrored: Bool { userInterfaceLayoutDirection == .rightToLeft }

  private func restyle() {
    let flavor = archiveFlavor
    layer?.backgroundColor = BrandTokens.surfaceBrand.resolve(flavor).cgColor
    wordmarkView.contentTintColor = BrandTokens.brandTextPrimary.resolve(flavor).nsColor()
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = AboutMetrics.lineHeight
    paragraph.maximumLineHeight = AboutMetrics.lineHeight
    paragraph.alignment = mirrored ? .right : .left
    let font = NSFont.monospacedDigitSystemFont(ofSize: ShellType.body.size, weight: ShellType.body.weight)
    for (label, color) in [(versionLabel, ShellTokens.primaryText), (chromiumLabel, ShellTokens.secondaryText)] {
      label.attributedStringValue = NSAttributedString(string: label.stringValue, attributes: [
        .font: font, .foregroundColor: color.resolve(flavor).nsColor(), .paragraphStyle: paragraph,
        .baselineOffset: 1.5,                        // a fixed line height puts its extra space over the text only
      ])
    }
  }

  /// From the bottom up: a line that is left out leaves no hole, and one that wraps makes the column grow upward.
  override func layout() {
    super.layout()
    let mark = AboutMetrics.mark, column = AboutMetrics.columnWidth
    let left = mirrored ? bounds.width - AboutMetrics.margin - column : AboutMetrics.margin
    let markX = mirrored ? AboutMetrics.markMargin : bounds.width - AboutMetrics.markMargin - mark.width
    markView.frame = NSRect(origin: NSPoint(x: markX, y: AboutMetrics.markMargin), size: mark)
    /// Where a part of the column starts: at the column's leading edge.
    func x(_ width: CGFloat) -> CGFloat { mirrored ? left + column - width : left }

    let button = websiteButton.intrinsicContentSize
    var y = bounds.height - AboutMetrics.margin - button.height
    websiteButton.frame = NSRect(origin: NSPoint(x: x(button.width), y: y), size: button)
    y -= AboutMetrics.gap
    for label in [chromiumLabel, versionLabel] where !label.isHidden {
      // A label draws its text 2 pt inside its frame.
      let box = NSRect(x: 0, y: 0, width: column + 4, height: .greatestFiniteMagnitude)
      let height = ceil(label.cell?.cellSize(forBounds: box).height ?? AboutMetrics.lineHeight)
      y -= height
      label.frame = NSRect(x: left - 2, y: y, width: column + 4, height: height)
    }
    y -= AboutMetrics.gap + AboutMetrics.wordmarkHeight
    let letters = Self.wordmarkLetters, scale = AboutMetrics.wordmarkHeight / letters.height
    wordmarkView.frame = NSRect(x: x(letters.width * scale) - letters.minX * scale, y: y - letters.minY * scale,
                                width: Self.wordmarkArtwork.width * scale, height: Self.wordmarkArtwork.height * scale)
  }
}
