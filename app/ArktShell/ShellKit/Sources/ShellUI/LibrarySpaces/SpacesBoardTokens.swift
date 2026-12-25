import AppKit
import Motion

/// Measures of the Library's board in points (#635): design/library-spaces, with the rows and corners of
/// design/look-2027. The views are flipped.
enum SpacesMetrics {
  static let boardLeading: CGFloat = 8
  static let boardTrailing: CGFloat = 12
  static let boardTop: CGFloat = 4
  static let boardBottom: CGFloat = 12

  static let columnWidth: CGFloat = 146
  static let columnGap: CGFloat = 8
  static let columnPadding: CGFloat = 6
  /// The rows' corner plus the padding around them, so the two curves run parallel.
  static let columnCorner = ControlStyle.rowCorner + columnPadding

  static let headerTop: CGFloat = 8
  static let headerHeight: CGFloat = 25
  static let swatch: CGFloat = 14
  static let swatchCorner = ControlStyle.smallestCorner
  static let headerPadding: CGFloat = 8                // one left edge with headings and icons
  static let headerGap: CGFloat = 8

  static let headingHeight: CGFloat = 25
  static let headingToRow: CGFloat = 3
  /// The fill of a row; 1 pt separates two.
  static let rowHeight: CGFloat = 32
  static let rowPitch: CGFloat = 33
  static let rowPadding: CGFloat = 8
  static let icon: CGFloat = 14
  static let iconToTitle: CGFloat = 8
  static let levelIndent: CGFloat = 14

  static let wellHeight: CGFloat = 76
  static let wellTop: CGFloat = 8

  /// The trailing edge fades over this share of the board while more columns follow.
  static let fadeShare: CGFloat = 0.08
  static let dropLine: CGFloat = 2
  /// A drag this close to an edge scrolls, this many points a second.
  static let scrollBand: CGFloat = 24
  static let scrollSpeed: CGFloat = 480

  /// Where a scroll from `offset` goes while a drag rests at `position` of `edges`; nil: nowhere.
  static func scrolled(_ offset: CGFloat, by step: CGFloat, dragAt position: CGFloat, edges: Range<CGFloat>,
                       limit: CGFloat) -> CGFloat? {
    guard edges.contains(position) else { return nil }
    let change = position < edges.lowerBound + scrollBand ? -step
      : (position > edges.upperBound - scrollBand ? step : 0)
    let next = min(max(offset + change, 0), max(0, limit))
    return change == 0 || next == offset ? nil : next
  }

  static let liftScale: CGFloat = 1.03
  static let draggedOpacity: CGFloat = 0.3
  /// The rows of a drag that get a picture; the others are under these in the pile.
  static let mostLiftedRows = 5
  static let toastBottom: CGFloat = 16

  /// The board's width with `count` columns.
  static func boardWidth(_ count: Int) -> CGFloat {
    boardLeading + boardTrailing + CGFloat(count) * columnWidth + CGFloat(max(0, count - 1)) * columnGap
  }
  static func columnX(_ index: Int) -> CGFloat { boardLeading + CGFloat(index) * (columnWidth + columnGap) }
}

/// The board's motion (design/library-spaces, "Motion").
enum SpacesMotion {
  static let firm = MotionCurve(0.25, 1, 0.5, 1)
  static let highlight: CFTimeInterval = 0.12
  static let settle: CFTimeInterval = 0.24
  static let reducedSettle: CFTimeInterval = 0.15
  /// More changed lines than this show at once: a search or an import is not one move.
  static let mostAnimatedLines = 60
}

enum SpacesTokens {
  static let column = ArchiveTokens.listField
  static let columnTarget = ShellTokens.controlFill1
  static let well = ShellTokens.controlFill0
  static let wellTarget = ShellTokens.tabCurrent
  static let selectedRow = ShellTokens.controlFill1
  static let hoveredRow = ShellTokens.controlFill0
  static let dropLine = ShellTokens.primaryText
}
