import CoreGraphics
import EngineAPI

/// Where docked Developer Tools and their page go in a card (design/docked-tools). The engine draws the divider and
/// says where the page belongs; this only fits its answer into the card, so whatever it sends, the page never leaves
/// the card's page area. Rectangles have their origin at the bottom left, as the card has.
enum DockedToolsGeometry {
  /// What the tools keep for themselves beside the page, and what they always leave for it.
  static let minimumTools: CGFloat = 250
  static let reservedPage: CGFloat = 150
  /// Tools beside the page are never made narrower than this; in a narrower card they are cut off on the page's side.
  static let minimumWidthBeside: CGFloat = minimumTools + reservedPage
  /// A split pane with tools beside its page: room for them and for the smallest pane's page.
  static let minimumPaneBeside: CGFloat = minimumTools + SplitLayout.minimumPaneLength
  /// A page narrower or lower than this has no room for what lies over it, which then uses the whole card.
  static let minimumForMessages: CGFloat = 240

  struct Frames: Equatable {
    /// Under the page; may reach past the card on the page's side.
    var tools: CGRect
    /// Inside the page area; nil: not shown.
    var page: CGRect?
    /// Where what belongs to the page goes: the page's part, or the whole page area.
    var messages: CGRect
  }

  /// `strip` is the height of the infobar strip over the top of `area`, above the page and the tools. A page that
  /// starts right below it reaches up behind it, because the engine leaves that height free at the top of the page.
  static func frames(in area: CGRect, below strip: CGFloat = 0, side: DockedToolsSide,
                     layout: (CGSize) -> DockedToolsLayout) -> Frames {
    guard strip > 0 else { return frames(open: area, side: side, layout: layout) }
    var open = area
    open.size.height = max(0, area.height - strip)
    var fitted = frames(open: open, side: side, layout: layout)
    let usesArea = fitted.messages == open
    if let page = fitted.page, abs(page.maxY - open.maxY) < 0.5 {
      fitted.page = CGRect(x: page.minX, y: page.minY, width: page.width, height: area.maxY - page.minY)
    }
    fitted.messages = usesArea ? area : fitted.page ?? area
    return fitted
  }

  private static func frames(open area: CGRect, side: DockedToolsSide,
                             layout: (CGSize) -> DockedToolsLayout) -> Frames {
    guard area.width > 0, area.height > 0 else { return Frames(tools: area, page: area, messages: area) }
    var tools = area
    if side.isBeside, area.width < minimumWidthBeside {
      tools.size.width = minimumWidthBeside
      if side == .right { tools.origin.x = area.maxX - minimumWidthBeside }
    }
    let page = page(of: layout(tools.size), tools: tools, area: area)
    let hasRoom = page.map { $0.width >= minimumForMessages && $0.height >= minimumForMessages } ?? false
    return Frames(tools: tools, page: page, messages: hasRoom ? page ?? area : area)
  }

  /// The engine's rectangle, turned over and cut to the page area. One that is no rectangle at all shows the page
  /// everywhere: better a page without its tools than neither.
  private static func page(of layout: DockedToolsLayout, tools: CGRect, area: CGRect) -> CGRect? {
    if layout.hidesPage { return nil }
    let (origin, size) = (layout.page.origin, layout.page.size)
    guard [origin.x, origin.y, size.width, size.height].allSatisfy(\.isFinite) else { return area }
    guard size.width > 0, size.height > 0 else { return nil }
    let left: CGFloat = tools.minX + origin.x
    let bottom: CGFloat = tools.maxY - origin.y - size.height
    let page = CGRect(x: left, y: bottom, width: size.width, height: size.height).intersection(area)
    return page.isNull || page.width < 1 || page.height < 1 ? nil : page
  }
}
