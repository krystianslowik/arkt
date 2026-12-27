import CoreGraphics

/// Frames of a page without a page (design/look-2027/README.md, group 6), top-down in the page's own area. Pure, so
/// the rules are tested at any size.
struct PageNoticeLayout: Equatable {
  static let sideInset: CGFloat = 30
  static let narrowSideInset: CGFloat = 24
  /// Below this width the sides have the narrow inset.
  static let narrowWidth: CGFloat = 480
  static let bottomInset: CGFloat = 28
  static let maxTextWidth: CGFloat = 440
  static let titleToSentence: CGFloat = 6
  static let sentenceToButtons: CGFloat = 16
  /// Kept free between the picture and the title.
  static let pictureToTitle: CGFloat = 24
  /// A smaller picture is left out.
  static let minPicture: CGFloat = 200
  static let maxSymbol: CGFloat = 540
  static let maxMark: CGFloat = 320
  /// The drawn part of the mark, height over width.
  static let markRatio: CGFloat = 310.0 / 327

  /// The first page's list needs this much width, and its title stays this far from the top (#1050).
  static let minStepsWidth: CGFloat = 290
  static let minTitleTop: CGFloat = 24

  enum Picture { case symbol, mark, none }

  var title: CGRect
  var sentence: CGRect
  /// The row of buttons, as wide as the page allows.
  var buttons: CGRect
  /// The square the symbol's outline is fitted to, or the mark's drawn part; nil: no room for one.
  var picture: CGRect?

  static func inset(width: CGFloat) -> CGFloat { width < narrowWidth ? narrowSideInset : sideInset }
  static func textWidth(width: CGFloat) -> CGFloat { max(0, min(maxTextWidth, width - 2 * inset(width: width))) }

  static func fitsSteps(size: CGSize, titleHeight: CGFloat, sentenceHeight: CGFloat, listHeight: CGFloat) -> Bool {
    let below = titleToSentence + sentenceHeight + sentenceToButtons + listHeight + bottomInset
    return textWidth(width: size.width) >= minStepsWidth && size.height - below - titleHeight >= minTitleTop
  }

  /// The least width, in whole points, at which a text is no higher than at `width`: its lines are about equally long.
  static func balancedWidth(_ width: CGFloat, height: (CGFloat) -> CGFloat) -> CGFloat {
    let least = height(width)
    var low = 0, high = Int(width)
    while high - low > 1 {
      let middle = (low + high) / 2
      if height(CGFloat(middle)) <= least { high = middle } else { low = middle }
    }
    return CGFloat(high)
  }

  static func compute(size: CGSize, titleHeight: CGFloat, sentenceHeight: CGFloat, buttonHeight: CGFloat,
                      picture: Picture, mirrored: Bool) -> PageNoticeLayout {
    let inset = inset(width: size.width)
    let textWidth = textWidth(width: size.width)
    let textX = mirrored ? size.width - inset - textWidth : inset
    let buttonsY = size.height - bottomInset - buttonHeight
    let sentenceY = buttonsY - sentenceToButtons - sentenceHeight
    let titleY = sentenceY - titleToSentence - titleHeight
    let frame = pictureFrame(picture, width: size.width, room: titleY - pictureToTitle)
    return PageNoticeLayout(
      title: CGRect(x: textX, y: titleY, width: textWidth, height: titleHeight),
      sentence: CGRect(x: textX, y: sentenceY, width: textWidth, height: sentenceHeight),
      buttons: CGRect(x: inset, y: buttonsY, width: max(0, size.width - 2 * inset), height: buttonHeight),
      picture: frame.map { mirrored ? $0.offsetBy(dx: size.width - $0.minX - $0.maxX, dy: 0) : $0 })
  }

  /// The symbol's square has 20 % past the right edge and 22 % above the top; the mark stands a quarter of its width
  /// from both. Either ends at or above `room`.
  private static func pictureFrame(_ picture: Picture, width: CGFloat, room: CGFloat) -> CGRect? {
    switch picture {
    case .none: return nil
    case .symbol:
      let side = min(maxSymbol, 0.65 * width, room / 0.78)
      guard side >= minPicture else { return nil }
      return CGRect(x: width - 0.8 * side, y: -0.22 * side, width: side, height: side)
    case .mark:
      let side = min(maxMark, 0.5 * width, room / 1.2)
      guard side >= minPicture else { return nil }
      return CGRect(x: width - side / 4 - side, y: side / 4, width: side, height: side * markRatio)
    }
  }
}
