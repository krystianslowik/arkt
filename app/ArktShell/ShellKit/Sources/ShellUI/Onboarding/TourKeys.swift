import AppKit

/// The keys the tour's first two tips name and draw (#1021): the commands' current ones, nil for a command without one.
struct TourKeys: Equatable, Sendable {
  var newTab: ShortcutKeyText?
  var openCommandBar: ShortcutKeyText?
  var archiveTab: ShortcutKeyText?

  /// Read when a tip is shown; a tip on screen keeps the keys it came with.
  @MainActor
  static func current(in menu: NSMenu? = NSApp?.mainMenu) -> TourKeys {
    TourKeys(newTab: ShortcutCatalog.keyText(for: ShortcutCommands.newTab, in: menu),
             openCommandBar: ShortcutCatalog.keyText(for: ShortcutCommands.openLocation, in: menu),
             archiveTab: ShortcutCatalog.keyText(for: ShortcutCommands.closeTab, in: menu))
  }
}

/// Where a tip's keycaps sit, for both stages. x is from the stage's centre. Caps are 72 pt; a row that would not fit
/// is scaled down as a whole.
struct TourCapLayout: Equatable, Sendable {
  static let capSize: CGFloat = 72
  static let corner = capSize * 2 / 9

  struct Cap: Equatable, Sendable {
    var glyph: String
    var centre: CGFloat
  }

  private(set) var caps: [Cap] = []
  private(set) var scale: CGFloat = 1
  /// The middle of the space between two shortcuts, or beside a single one; the stage's centre without any.
  private(set) var sparkCentre: CGFloat = 0

  var minX: CGFloat { (caps.first?.centre ?? 0) - Self.capSize * scale / 2 }
  var maxX: CGFloat { (caps.last?.centre ?? 0) + Self.capSize * scale / 2 }

  /// Tip 1: New Tab and Open Command Bar, centred.
  static func tip1(_ keys: TourKeys, gap: CGFloat, groupGap: CGFloat, stageWidth: CGFloat) -> TourCapLayout {
    TourCapLayout([keys.newTab, keys.openCommandBar], gap: gap, groupGap: groupGap, trailing: nil,
                  stageWidth: stageWidth)
  }

  /// Tip 2: Archive Tab, ending at `trailing`, where the stream to the tray starts.
  static func tip2(_ keys: TourKeys, gap: CGFloat, trailing: CGFloat, stageWidth: CGFloat) -> TourCapLayout {
    TourCapLayout([keys.archiveTab], gap: gap, groupGap: 0, trailing: trailing, stageWidth: stageWidth)
  }

  private init(_ shortcuts: [ShortcutKeyText?], gap: CGFloat, groupGap: CGFloat, trailing: CGFloat?,
               stageWidth: CGFloat) {
    let groups = shortcuts.compactMap { $0?.keys }
    guard !groups.isEmpty else { return }
    let capCount = groups.reduce(0) { $0 + $1.count }
    let natural = CGFloat(capCount) * Self.capSize + CGFloat(capCount - groups.count) * gap
      + CGFloat(groups.count - 1) * groupGap
    let available = trailing.map { $0 + stageWidth / 2 } ?? stageWidth
    scale = min(1, available / natural)
    let width = natural * scale
    var x = (trailing ?? width / 2) - width
    for (index, group) in groups.enumerated() {
      if index > 0 {
        sparkCentre = x + groupGap * scale / 2
        x += groupGap * scale
      }
      for (position, glyph) in group.enumerated() {
        if position > 0 { x += gap * scale }
        caps.append(Cap(glyph: glyph, centre: x + Self.capSize * scale / 2))
        x += Self.capSize * scale
      }
    }
    if groups.count == 1 { sparkCentre = x + groupGap * scale / 2 }
  }

  /// Modifiers and arrows come from the system font, letters from Avenir Next.
  static func usesSystemFont(_ glyph: String) -> Bool { !glyph.unicodeScalars.allSatisfy(\.isASCII) }

  /// What a cap's text is scaled by to fit the cap: a name ("Space", "F12") is longer than a letter.
  static func textScale(_ glyph: String) -> CGFloat { min(1, 2.6 / CGFloat(max(1, glyph.count))) }
}
