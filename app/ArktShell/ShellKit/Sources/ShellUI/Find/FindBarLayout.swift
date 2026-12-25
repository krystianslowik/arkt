import CoreGraphics

/// The find bar's geometry, direction A (design/find-in-page/prototype.html `.fa`): a 372 x 36 pill 12 points from the
/// top and trailing edges of the page, 12 points of padding before the glyph and 4 after the close button of 28, 8
/// points between the parts, and a 1 x 14 hairline with 2 points of margin before the step buttons. Y points up.
enum FindBarLayout {
  static let preferredWidth: CGFloat = 372
  static let height = ControlStyle.barHeight
  static let cornerRadius = ShellRadius.bar
  /// From the top and trailing edges of the page.
  static let edgeInset: CGFloat = 12
  static let leadingPadding = ControlStyle.barPadding
  static let trailingPadding = ControlStyle.barButtonPadding
  static let gap: CGFloat = 8
  static let glyphSize: CGFloat = 14
  static let button = ControlStyle.normal
  static let buttonSize = button.height
  static let buttonGap = ControlStyle.iconGap
  static let separatorMargin: CGFloat = 2
  static let separatorHeight: CGFloat = 14
  /// The field and the count are one text line, 20 points high.
  static let textHeight: CGFloat = 20
  static let minimumCountWidth: CGFloat = 56

  struct Parts: Equatable {
    var glyph: CGRect
    var field: CGRect
    var count: CGRect
    var separator: CGRect
    var previous: CGRect
    var next: CGRect
    var close: CGRect
  }

  /// The bar's frame in `content`, the page's area below the Toolbar: 372 wide, or the width minus 24 when that is less.
  static func frame(in content: CGRect) -> CGRect {
    let width = min(preferredWidth, max(0, content.width - 2 * edgeInset))
    return CGRect(x: content.maxX - edgeInset - width, y: content.maxY - edgeInset - height, width: width, height: height)
  }

  /// The count is at least 56 wide and as wide as its text.
  static func countWidth(textWidth: CGFloat) -> CGFloat {
    max(minimumCountWidth, textWidth.rounded(.up))
  }

  /// The baseline that puts capitals and digits `capHeight` high on the middle of a pill (#1193), on a whole pixel of a
  /// display of `scale`. The texts of one pill share it, whatever their sizes.
  static func baseline(capHeight: CGFloat, scale: CGFloat) -> CGFloat {
    ((height - capHeight) / 2 * scale).rounded() / scale
  }

  /// `slot` moved so that the text in it has its baseline at `baseline`; a field draws its baseline `offset` below its
  /// top. It keeps the slot's height, the room of a taller script.
  static func place(_ slot: CGRect, baseline: CGFloat, offset: CGFloat) -> CGRect {
    CGRect(x: slot.minX, y: baseline + offset - slot.height, width: slot.width, height: slot.height)
  }

  /// The parts of a bar `width` wide: laid out from the trailing edge, the field takes what is left.
  static func parts(width: CGFloat, countWidth: CGFloat) -> Parts {
    let buttonY = (height - buttonSize) / 2
    let textY = (height - textHeight) / 2
    func button(_ x: CGFloat) -> CGRect { CGRect(x: x, y: buttonY, width: buttonSize, height: buttonSize) }
    let close = button(width - trailingPadding - buttonSize)
    let next = button(close.minX - buttonGap - buttonSize)
    let previous = button(next.minX - buttonGap - buttonSize)
    let separator = CGRect(x: previous.minX - gap - separatorMargin - 1, y: (height - separatorHeight) / 2,
                           width: 1, height: separatorHeight)
    let count = CGRect(x: separator.minX - separatorMargin - gap - countWidth, y: textY, width: countWidth,
                       height: textHeight)
    let glyph = CGRect(x: leadingPadding, y: (height - glyphSize) / 2, width: glyphSize, height: glyphSize)
    let fieldX = glyph.maxX + gap
    let field = CGRect(x: fieldX, y: textY, width: max(0, count.minX - gap - fieldX), height: textHeight)
    return Parts(glyph: glyph, field: field, count: count, separator: separator, previous: previous, next: next,
                 close: close)
  }
}
