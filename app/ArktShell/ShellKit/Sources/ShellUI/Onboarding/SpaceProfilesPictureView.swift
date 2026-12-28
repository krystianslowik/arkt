import AppKit

/// The picture of the "Spaces and profiles" step (design/onboarding, design/profiles): three Space sidebars, a
/// bracket under the two that share the Default profile and one under the Space with a second profile. A still
/// drawing with example names; VoiceOver hears `OnboardingCopy.profilesPicture` from the step's stage instead.
@MainActor
final class SpaceProfilesPictureView: NSView {
  /// The drawing's own size; a smaller frame scales it down as a whole.
  static let designSize = NSSize(width: 760, height: 332)

  var appearanceModel: OnboardingAppearance { didSet { needsDisplay = true } }

  init(appearance: OnboardingAppearance) {
    appearanceModel = appearance
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func isAccessibilityElement() -> Bool { false }
  override func accessibilityChildren() -> [Any]? { [] }

  /// The type sizes of the drawn sidebars: a miniature, smaller than any role of `ShellType`.
  private enum Miniature {
    static let name: CGFloat = 13, row: CGFloat = 12, badge: CGFloat = 11, mark: CGFloat = 8
  }

  private struct Card {
    var x: CGFloat
    var gradient: (light: (UInt32, UInt32), dark: (UInt32, UInt32))
    var symbol: String
    var name: String
    var favorites: [(String, UInt32)]
    var tabs: [String]
    var mail: String
    var avatar: UInt32
  }

  private static let mail: (String, UInt32) = ("M", 0xB4553F)
  private static let shared: [(String, UInt32)] = [mail, ("C", 0x3F5F9C), ("N", 0x4A6B52)]

  private static var cards: [Card] {
    typealias C = OnboardingCopy
    let names = C.profilesSpaceNames, tabs = C.profilesTabs
    return [
      Card(x: 12, gradient: ((0xF7EED2, 0xEBD592), (0x3D3420, 0x1E1A10)), symbol: "bell", name: names[0],
           favorites: shared, tabs: tabs[0], mail: C.profilesAddresses[0], avatar: 0x5F6E50),
      Card(x: 244, gradient: ((0xEEF1F4, 0xB0C4DA), (0x3A4158, 0x1C2030)), symbol: "book", name: names[1],
           favorites: shared, tabs: tabs[1], mail: C.profilesAddresses[0], avatar: 0x5F6E50),
      Card(x: 528, gradient: ((0xF8E3EC, 0xEDB2CB), (0x43263A, 0x24141F)), symbol: "briefcase", name: names[2],
           favorites: [mail, ("B", 0x6B5A8C), ("D", 0x2F6D73)], tabs: tabs[2], mail: C.profilesAddresses[1],
           avatar: 0x4A6A98),
    ]
  }

  private var isDark: Bool { appearanceModel.flavor == .dark }

  private static func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
  }

  private var ink: NSColor { isDark ? NSColor(white: 1, alpha: 0.86) : Self.color(0x0E0F10, 0.9) }
  private var ink2: NSColor { isDark ? NSColor(white: 1, alpha: 0.76) : NSColor(white: 0, alpha: 0.66) }
  private var page: NSColor { isDark ? Self.color(0x1A1C1E) : .white }
  private var fill: NSColor { isDark ? Self.color(0xFAFBFF, 0.13) : Self.color(0x0E0F10, 0.1) }
  private var line: NSColor {
    let alpha: CGFloat = appearanceModel.increaseContrast ? 0.6 : 0.11
    return isDark ? NSColor(white: 1, alpha: alpha) : Self.color(0x0E0F10, alpha)
  }

  override func draw(_ dirtyRect: NSRect) {
    guard bounds.width > 0, let context = NSGraphicsContext.current?.cgContext else { return }
    context.scaleBy(x: bounds.width / Self.designSize.width, y: bounds.height / Self.designSize.height)
    for card in Self.cards { draw(card) }
    bracket(from: 12, to: 464, title: OnboardingCopy.profilesSharedTitle, note: OnboardingCopy.profilesSharedNote)
    bracket(from: 528, to: 748, title: OnboardingCopy.profilesSecondTitle, note: OnboardingCopy.profilesSecondNote)
  }

  private func rounded(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath {
    ControlStyle.bezier(in: rect, corner: radius)
  }

  private func write(_ text: String, in rect: NSRect, font: NSFont, color: NSColor,
                     alignment: NSTextAlignment = .left) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = alignment
    paragraph.lineBreakMode = .byTruncatingTail
    (text as NSString).draw(in: rect, withAttributes: [.font: font, .foregroundColor: color,
                                                       .paragraphStyle: paragraph])
  }

  private func draw(_ card: Card) {
    let frame = NSRect(x: card.x, y: 1, width: 220, height: 264)
    let shape = rounded(frame, 14)
    let ends = isDark ? card.gradient.dark : card.gradient.light
    NSGradient(starting: Self.color(ends.0), ending: Self.color(ends.1))?.draw(in: shape, angle: 60)
    line.setStroke()
    shape.lineWidth = 1
    shape.stroke()
    let left = frame.minX + 10, width = frame.width - 20

    var y = frame.minY + 12
    if let symbol = NSImage(systemSymbolName: card.symbol, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 12, weight: .medium).applying(.init(paletteColors: [ink]))) {
      let size = symbol.size
      symbol.draw(in: NSRect(x: left + 4, y: y + (20 - size.height) / 2, width: size.width, height: size.height),
                  from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    write(card.name, in: NSRect(x: left + 26, y: y + 1, width: width - 30, height: 18),
          font: .systemFont(ofSize: Miniature.name, weight: .semibold), color: ink)
    y += 30

    var x = left
    for (letter, hex) in card.favorites {
      let tile = NSRect(x: x, y: y, width: 62, height: 34)
      page.setFill()
      rounded(tile, 9).fill()
      let badge = NSRect(x: tile.midX - 10, y: tile.midY - 10, width: 20, height: 20)
      Self.color(hex).setFill()
      rounded(badge, 6).fill()
      write(letter, in: badge.insetBy(dx: 0, dy: 3), font: .systemFont(ofSize: Miniature.badge, weight: .semibold),
            color: .white, alignment: .center)
      x += 69
    }
    y += 42

    for (index, title) in card.tabs.enumerated() {
      let row = NSRect(x: left, y: y, width: width, height: 28)
      if index == 0 {
        (isDark ? Self.color(0xFAFBFF, 0.18) : NSColor(white: 1, alpha: 0.85)).setFill()
        rounded(row, 9).fill()
      }
      let mark = NSRect(x: row.minX + 8, y: row.midY - 7, width: 14, height: 14)
      fill.setFill()
      rounded(mark, 4).fill()
      write(String(title.prefix(1)), in: mark.insetBy(dx: 0, dy: 2),
            font: .systemFont(ofSize: Miniature.mark, weight: .semibold), color: ink, alignment: .center)
      write(title, in: NSRect(x: row.minX + 30, y: row.minY + 6, width: width - 38, height: 16),
            font: .systemFont(ofSize: Miniature.row, weight: .medium), color: ink)
      y += 28
    }

    let chip = NSRect(x: left, y: frame.maxY - 54, width: width, height: 44)
    page.setFill()
    rounded(chip, 10).fill()
    let avatar = NSRect(x: chip.minX + 8, y: chip.midY - 12, width: 24, height: 24)
    Self.color(card.avatar).setFill()
    NSBezierPath(ovalIn: avatar).fill()
    write("S", in: avatar.insetBy(dx: 0, dy: 5), font: .systemFont(ofSize: Miniature.badge, weight: .semibold), color: .white,
          alignment: .center)
    write(OnboardingCopy.profilesMailLabel, in: NSRect(x: avatar.maxX + 8, y: chip.minY + 7, width: 150, height: 14),
          font: .systemFont(ofSize: Miniature.badge, weight: .semibold), color: ink)
    write(card.mail, in: NSRect(x: avatar.maxX + 8, y: chip.minY + 22, width: chip.width - 46, height: 14),
          font: .systemFont(ofSize: Miniature.badge), color: ink2)
  }

  private func bracket(from start: CGFloat, to end: CGFloat, title: String, note: String) {
    let top: CGFloat = 275, mid = (start + end) / 2
    let path = NSBezierPath()
    path.move(to: NSPoint(x: start + 1, y: top))
    path.line(to: NSPoint(x: start + 1, y: top + 4))
    path.curve(to: NSPoint(x: start + 7, y: top + 10), controlPoint1: NSPoint(x: start + 1, y: top + 7),
               controlPoint2: NSPoint(x: start + 4, y: top + 10))
    path.line(to: NSPoint(x: end - 7, y: top + 10))
    path.curve(to: NSPoint(x: end - 1, y: top + 4), controlPoint1: NSPoint(x: end - 4, y: top + 10),
               controlPoint2: NSPoint(x: end - 1, y: top + 7))
    path.line(to: NSPoint(x: end - 1, y: top))
    path.move(to: NSPoint(x: mid, y: top + 10))
    path.line(to: NSPoint(x: mid, y: top + 16))
    path.lineWidth = 1.5
    ink2.setStroke()
    path.stroke()
    let box = NSRect(x: start - 12, y: top + 20, width: end - start + 24, height: 19)
    write(title, in: box, font: BrandType.font(.demiBold, size: 14), color: ink, alignment: .center)
    write(note, in: box.offsetBy(dx: 0, dy: 19), font: BrandType.font(.regular, size: 13), color: ink2,
          alignment: .center)
  }
}
