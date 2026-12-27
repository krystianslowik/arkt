import AppKit
import EngineAPI

/// Holds the docked tools of a card's page, behind that page: a group of its own for VoiceOver, next to the page's.
@MainActor
final class DockedToolsView: NSView {
  static let label = "Developer Tools"

  var tools: any DockedTools {
    didSet { side = tools.side }
  }
  /// The side at the engine's last word, kept: the tools may be at another one already when their change is announced.
  private(set) var side: DockedToolsSide
  /// The tools' view, kept: once the engine closed the tools, they are not asked for it again.
  let toolsView: NSView

  init(tools: any DockedTools) {
    self.tools = tools
    side = tools.side
    toolsView = tools.view
    super.init(frame: .zero)
    autoresizingMask = []
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(Self.label)
    setAccessibilityIdentifier(AXID.Content.dockedTools)
    toolsView.translatesAutoresizingMaskIntoConstraints = true
    toolsView.autoresizingMask = [.width, .height]
    toolsView.frame = bounds
    addSubview(toolsView)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// False once the engine took the tools' view out: they are closed, and nothing may be asked of them.
  var hasTools: Bool { toolsView.superview === self }

  /// The tools themselves are here, not only the bar of device mode: they get the keyboard when they come, by F6 and
  /// from a page they hide, and the page gets it when they go.
  var isMainPart: Bool { side != .deviceBarOnly }

  /// Whether the tools have the keyboard.
  var holdsKeyboard: Bool { (window?.firstResponder as? NSView)?.isDescendant(of: self) == true }

  /// Whether `responder` is in the docked tools of any card.
  static func contains(_ responder: NSResponder?) -> Bool {
    var view = responder as? NSView
    while let current = view {
      if current is DockedToolsView { return true }
      view = current.superview
    }
    return false
  }

  /// Lets go of the tools' view, unless the engine took it out or another card has it already.
  func release() {
    if hasTools { toolsView.removeFromSuperview() }
    removeFromSuperview()
  }
}

/// Marks the whole page area of a card with docked tools: the infobar strip lies on it, and so does what lies over the
/// page while the page has no room for it. Takes no clicks: the tools below it stay in reach.
@MainActor
final class PageAreaAnchor: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
