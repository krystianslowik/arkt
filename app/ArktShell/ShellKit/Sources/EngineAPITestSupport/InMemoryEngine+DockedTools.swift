import AppKit
import EngineAPI

/// Docked tools with a placeholder for the tools' page. The divider follows Chromium's limits: 250 points of width or
/// 72 of height stay for the tools, and 150 of width for the page.
@MainActor
public final class InMemoryDockedTools: DockedTools {
  /// Fills the tools, records the keys it takes, and can hold the keyboard.
  public final class Placeholder: NSView {
    public private(set) var takenKeys: [String] = []
    /// The key codes that reached the tools as plain typing (Tab, Esc).
    public private(set) var typedKeyCodes: [UInt16] = []
    /// The keys, without modifiers, that the tools use while they have the keyboard.
    public var usedKeys: Set<String> = []

    public override var acceptsFirstResponder: Bool { true }
    public override func draw(_ dirtyRect: NSRect) {
      NSColor.controlBackgroundColor.setFill()
      dirtyRect.fill()
    }

    public override func keyDown(with event: NSEvent) { typedKeyCodes.append(event.keyCode) }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
      guard window?.firstResponder === self, let key = event.charactersIgnoringModifiers?.lowercased(),
            usedKeys.contains(key) else { return false }
      takenKeys.append(key)
      return true
    }
  }

  public static let minimumWidth: CGFloat = 250
  public static let minimumHeight: CGFloat = 72
  public static let minimumPageWidth: CGFloat = 150

  public let placeholder = Placeholder()
  public var view: NSView { placeholder }
  public internal(set) var side: DockedToolsSide
  /// The tools' width beside the page, or their height below it.
  public internal(set) var length: CGFloat
  public internal(set) var hidesPage = false
  /// What the engine sends instead of the layout above, for a test of a bad one.
  public internal(set) var sentLayout: DockedToolsLayout?
  public private(set) var focusCount = 0
  /// How often the shell asked for the layout.
  public private(set) var layoutCount = 0

  init(side: DockedToolsSide, length: CGFloat) {
    self.side = side
    self.length = length
  }

  public func layout(in size: CGSize) -> DockedToolsLayout {
    layoutCount += 1
    if let sentLayout { return sentLayout }
    let width = min(max(length, Self.minimumWidth), max(Self.minimumWidth, size.width - Self.minimumPageWidth))
    let height = min(max(length, Self.minimumHeight), size.height)
    let page = switch side {
    case .right: CGRect(x: 0, y: 0, width: max(0, size.width - width), height: size.height)
    case .left: CGRect(x: width, y: 0, width: max(0, size.width - width), height: size.height)
    case .bottom: CGRect(x: 0, y: 0, width: size.width, height: max(0, size.height - height))
    // `length` is the bar's height; 0: device mode is off, and the page covers all of it.
    case .deviceBarOnly: CGRect(x: 0, y: length, width: size.width, height: max(0, size.height - length))
    }
    return DockedToolsLayout(page: page, hidesPage: hidesPage)
  }

  public func focus() {
    focusCount += 1
    view.window?.makeFirstResponder(view)
  }
}

extension InMemoryEngine: EngineDockedTools {
  public var dockedTools: (any EngineDockedTools)? { offersDockedTools ? self : nil }

  public func dockedTools(of tab: TabID) -> (any DockedTools)? { dockedToolsByTab[tab] }

  public func hasOpenTools(_ tab: TabID) -> Bool {
    dockedToolsByTab[tab] != nil || toolsInOwnWindow.contains(tab)
  }

  public func setDockingAllowed(_ allowed: Bool, in tab: TabID) {
    guard snapshots[tab] != nil else { return }
    if allowed {
      dockingRefused.remove(tab)
    } else {
      dockingRefused.insert(tab)
      if dockedToolsByTab[tab] != nil { moveToolsToOwnWindow(of: tab) }
    }
  }

  // MARK: Test drivers

  /// The tools as the shell sees them, with what a test can read from them.
  public func inMemoryTools(of tab: TabID) -> InMemoryDockedTools? { dockedToolsByTab[tab] }

  /// The user opens the tab's tools at `side`, moves them there or drags their divider. Where docking is refused they
  /// open in their own window. The bar of device mode is a view of its own, as in Chromium.
  public func dockTools(of tab: TabID, _ side: DockedToolsSide, length: CGFloat = 300) {
    guard snapshots[tab] != nil else { return }
    guard !dockingRefused.contains(tab) else {
      toolsInOwnWindow.insert(tab)
      return
    }
    if let tools = dockedToolsByTab[tab], (tools.side == .deviceBarOnly) != (side == .deviceBarOnly) {
      tools.view.removeFromSuperview()
      dockedToolsByTab[tab] = nil
    }
    if side == .deviceBarOnly { toolsInOwnWindow.insert(tab) } else { toolsInOwnWindow.remove(tab) }
    if let tools = dockedToolsByTab[tab] {
      tools.side = side
      tools.length = length
    } else {
      dockedToolsByTab[tab] = InMemoryDockedTools(side: side, length: length)
    }
    hub.emit(.dockedToolsChanged(tab))
  }

  /// The tools ask for all the room, or give it back.
  public func setToolsHidePage(_ hides: Bool, in tab: TabID) {
    guard let tools = dockedToolsByTab[tab] else { return }
    tools.hidesPage = hides
    hub.emit(.dockedToolsChanged(tab))
  }

  /// The engine sends `layout` whatever the size; nil: its own again.
  public func sendToolsLayout(_ layout: DockedToolsLayout?, in tab: TabID) {
    guard let tools = dockedToolsByTab[tab] else { return }
    tools.sentLayout = layout
    hub.emit(.dockedToolsChanged(tab))
  }

  /// The tools are in their own window. As in Chromium they leave a view in the card, which the page covers while
  /// device mode is off; where docking is refused there is none.
  public func moveToolsToOwnWindow(of tab: TabID) {
    guard snapshots[tab] != nil else { return }
    guard dockingRefused.contains(tab) else {
      dockTools(of: tab, .deviceBarOnly, length: 0)
      return
    }
    undockTools(of: tab) { toolsInOwnWindow.insert(tab) }              // open all the time, also while the event runs
    toolsInOwnWindow.insert(tab)
  }

  /// The user closes the tools. Their view leaves the shell's before the event, as an engine that deletes it must do.
  /// `beforeEvent` is what else happens until the shell hears of it.
  public func undockTools(of tab: TabID, beforeEvent: () -> Void = {}) {
    toolsInOwnWindow.remove(tab)
    guard let tools = dockedToolsByTab.removeValue(forKey: tab) else { return }
    tools.view.removeFromSuperview()
    beforeEvent()
    hub.emit(.dockedToolsChanged(tab))
  }

  /// The tab closed: its tools go with it, before its `.tabClosed`, which is the only event about it.
  func dropDockedTools(of tab: TabID) {
    dockingRefused.remove(tab)
    toolsInOwnWindow.remove(tab)
    dockedToolsByTab.removeValue(forKey: tab)?.view.removeFromSuperview()
  }
}
