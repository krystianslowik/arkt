import AppKit
import EngineAPI

/// Holds the docked tools of a card's page, behind that page: a group of its own for VoiceOver, next to the page's.
@MainActor
final class DockedToolsView: NSView {
  static let label = "Developer Tools"

  var tools: any DockedTools

  init(tools: any DockedTools) {
    self.tools = tools
    super.init(frame: .zero)
    autoresizingMask = []
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(Self.label)
    setAccessibilityIdentifier(AXID.Content.dockedTools)
    let view = tools.view
    view.translatesAutoresizingMaskIntoConstraints = true
    view.autoresizingMask = [.width, .height]
    view.frame = bounds
    addSubview(view)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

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

  /// Cmd-Shift-D, which the tools use themselves.
  static func isDockShortcut(_ event: NSEvent) -> Bool {
    event.type == .keyDown && event.charactersIgnoringModifiers?.lowercased() == "d"
      && event.modifierFlags.intersection([.command, .control, .option, .shift]) == [.command, .shift]
  }

  /// Lets go of the tools' view, unless the engine took it out or another card has it already.
  func release() {
    if tools.view.superview === self { tools.view.removeFromSuperview() }
    removeFromSuperview()
  }
}

/// Marks the place of what lies over the page while the page has no room for it. Takes no clicks: the tools below it
/// stay in reach.
@MainActor
final class PageMessageAnchor: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
