import AppKit

/// The one set of measures of the command bar and Little Arkt's lookup (design/look-2027/README.md, group 7), and the
/// panel's frame math. Pure, so it is unit-tested.
///
/// Four numbers make all the spaces: 6 around the list, 10 inside a row and between its parts, 16 = 6 + 10 from the
/// panel's edge to any text or icon and above a header, 8 below a header.
public enum CommandBarGeometry {
  // MARK: Panel

  public static let width: CGFloat = 560
  public static let sideMargin: CGFloat = 24
  /// Kept free below the bar.
  public static let bottomMargin: CGFloat = 24
  public static let minTop: CGFloat = 48
  /// The bar's height with a typical list, which sits in the middle of the window.
  public static let typicalHeight: CGFloat = 520
  /// The longest lookup, which sits in the middle of the screen.
  public static let lookupTypicalHeight: CGFloat = 330
  public static let cornerRadius = ShellRadius.popover

  // MARK: Field

  public static let inputHeight: CGFloat = 48
  /// From the panel's edge to any text or icon: `listInset` + `partGap`.
  public static let edgeInset: CGFloat = 16
  public static let iconSize: CGFloat = 16
  /// Titles, and the text in the command bar's field, start here from the panel's edge.
  public static let textStart = edgeInset + iconSize + partGap
  public static let dividerHeight: CGFloat = 1

  // MARK: List

  /// Left, right and below the list, and above a list that starts with a row.
  public static let listInset: CGFloat = 6
  public static let rowHeight: CGFloat = 34
  public static let rowRadius = ShellRadius.panelRow
  /// Row padding, icon to text, title to address, verb to key cap, tag to field.
  public static let partGap: CGFloat = 10
  /// At least this is free before the time, the verb and the key cap.
  public static let trailingGap: CGFloat = 16
  /// 16 above the capitals, capitals 8, 8 below. The first header is the same.
  public static let groupHeaderHeight: CGFloat = 32
  public static let groupHeaderBaseline: CGFloat = 24
  public static let faviconRadius = ControlStyle.faviconCorner
  public static let returnKeyCap = CGSize(width: 22, height: ControlStyle.keyCapHeight)
  public static let returnGlyphSize: CGFloat = 12
  /// The remove mark's glyph of 10 and the click area centered on it.
  public static let removeGlyphSize: CGFloat = 10
  public static let removeClickArea: CGFloat = 20
  /// A bookmark's folders end here, so a deep path leaves the row to the title and the address (#639).
  public static let maximumFolderPathWidth: CGFloat = 160
  /// The secondary text is dropped when less than this is left for it.
  public static let minimumURLWidth: CGFloat = 48
  /// `NSTextField` starts its text this far inside its frame.
  public static let labelInset: CGFloat = 2
  /// Page Up and Page Down move by this many rows.
  public static let pageRows = 5

  // MARK: Scroller

  public static let scrollerWidth: CGFloat = 4
  /// Free on each side of the scroller, inside `listInset`.
  public static let scrollerMargin: CGFloat = 1
  public static let scrollerMinLength: CGFloat = 24

  // MARK: Heights

  static func rowHeight(hasHeader: Bool) -> CGFloat {
    hasHeader ? groupHeaderHeight + rowHeight : rowHeight
  }

  /// From the panel's top to the list: a list that starts with a header has the header's own space.
  static func listTop(startsWithHeader: Bool) -> CGFloat {
    inputHeight + dividerHeight + (startsWithHeader ? 0 : listInset)
  }

  /// The panel's height for `rowCount` rows, of which those in `headers` start a group: all of them, or as many whole
  /// rows as `limit` has room for.
  static func height(rowCount: Int, headers: Set<Int>, limit: CGFloat = .infinity) -> CGFloat {
    guard rowCount > 0 else { return inputHeight }
    let top = listTop(startsWithHeader: headers.contains(0))
    var end = top + rowHeight(hasHeader: headers.contains(0))
    for row in 1..<max(rowCount, 1) {
      let next = end + rowHeight(hasHeader: headers.contains(row))
      guard next + listInset <= limit else { break }
      end = next
    }
    return end + listInset
  }

  // MARK: Direction

  /// `rect`, measured from the left edge of something `width` wide, or its mirror image in a right-to-left interface
  /// (#1001).
  static func placed(_ rect: CGRect, in width: CGFloat, direction: NSUserInterfaceLayoutDirection) -> CGRect {
    guard direction == .rightToLeft else { return rect }
    return CGRect(x: width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
  }

  // MARK: Position

  /// From the top of a window or screen of `height`: the typical panel in the middle, at least 48, at most a third.
  /// It never depends on the results.
  static func top(in height: CGFloat, typicalHeight: CGFloat) -> CGFloat {
    max(minTop, min((height - typicalHeight) / 2, height / 3)).rounded()
  }

  /// The panel's frame in `bounds` (a window, or a screen's visible area; origin bottom-left). `pageArea`, in the same
  /// coordinates, is where the command bar is centered while it has room for the bar.
  static func frame(in bounds: CGRect, pageArea: CGRect? = nil, typicalHeight: CGFloat = typicalHeight,
                    rowCount: Int, headers: Set<Int>) -> CGRect {
    let width = min(Self.width, bounds.width - 2 * sideMargin)
    let area = pageArea.flatMap { $0.width >= Self.width + 2 * sideMargin ? $0 : nil } ?? bounds
    let top = Self.top(in: bounds.height, typicalHeight: typicalHeight)
    let height = Self.height(rowCount: rowCount, headers: headers, limit: bounds.height - top - bottomMargin)
    return CGRect(x: (area.midX - width / 2).rounded(), y: bounds.maxY - top - height, width: width, height: height)
  }

  // MARK: Scroller

  /// The scroller in a panel of `panel` (top-down) over a list of `contentHeight`, of which `visibleHeight` shows from
  /// `offset` on; nil while the whole list shows.
  static func scroller(panel: CGSize, contentHeight: CGFloat, visibleHeight: CGFloat, offset: CGFloat) -> CGRect? {
    let hidden = contentHeight - visibleHeight
    guard hidden > 0.5, visibleHeight > 0 else { return nil }
    let trackTop = inputHeight + dividerHeight + listInset
    let track = panel.height - listInset - trackTop
    let length = min(track, max(scrollerMinLength, track * visibleHeight / contentHeight))
    let y = trackTop + (track - length) * min(max(offset / hidden, 0), 1)
    return CGRect(x: panel.width - scrollerMargin - scrollerWidth, y: y, width: scrollerWidth, height: length)
  }
}
