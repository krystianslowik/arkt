import AppKit
import EngineAPI

/// The engine's view of a shell window (week-3 plan, Decisions 2 and 6): the window, the card as dialog fallback, and
/// the command and close seams. A separate object rather than a conformance on `ShellWindowController`, because
/// `NSWindowController.window` is optional and `EngineWindowHosting.window` is not.
///
/// The engine holds the host; the host holds its controller weakly, so a closed shell window is never kept alive by
/// an engine that has not released the host yet.
@MainActor
public final class ShellEngineHost: EngineWindowHosting {
  public let window: NSWindow
  public let cardView: NSView
  /// Set by the engine: validates and runs the commands the shell does not claim.
  public var forward: EngineCommandForwarding?
  /// Set by the engine; the close button and Close Window call it, and the shell never closes its window itself.
  public var onCloseRequested: (@MainActor () -> Void)?
  weak var controller: ShellWindowController?
  /// Whether the controller shows a page that is the engine's active tab too. The commands that need one are off
  /// without it (`PageCommands`), and so without a controller.
  private var hasPageInFront: Bool { hasPageInFrontForTesting ?? (controller?.commandPage != nil) }
  /// For a host without a controller.
  var hasPageInFrontForTesting: Bool?

  init(window: NSWindow, cardView: NSView) {
    self.window = window
    self.cardView = cardView
  }

  public func claim(_ command: EngineCommand) -> CommandClaim? { controller?.claim(command) }

  public func perform(_ command: EngineCommand, disposition: EngineDisposition) -> Bool {
    controller?.perform(command, disposition: disposition) ?? false
  }

  /// Opt-Cmd-click opens Little Arkt (#356), Open Link in Split View makes a pane (#907), and Peek decides the other
  /// user link clicks (#313). All answer without calling the engine.
  public func decideLinkActivation(_ activation: EngineLinkActivation) -> EngineLinkDecision {
    guard let controller else { return .navigate }
    if controller.opensLinkInLittleArkt(activation) { return .cancel }
    if controller.opensLinkInSplit(activation) { return .cancel }
    return controller.peek.decide(activation)
  }

  /// An Esc the page did not use closes an open Peek (Esc goes to the page first, decided 2026-10-25); otherwise it
  /// stops the page while it loads, unless another Esc owner is open (KB-055, #614). An F6 the page did not use puts the
  /// keyboard in the tab's docked Developer Tools (#996) or infobar strip (#478).
  public func handleUnhandledKeyDown(_ event: NSEvent, in tab: TabID?) -> Bool {
    guard let controller else { return false }
    if controller.moveKeyboardOnF6(event, in: tab) { return true }
    guard event.keyCode == 53 else { return ShortcutCatalog.runUnused(event, in: NSApp.mainMenu) }
    return controller.peek.handleEscape(in: tab) || controller.stopLoadingOnEscape(event, in: tab)
  }

  /// A page took a key that is also a command's: the toast that offers to change that (BH-195, #441).
  public func keyDownUsedByPage(_ event: NSEvent, in tab: TabID?) {
    guard let controller, let edit = controller.onEditShortcut,
          let (toast, id) = ShortcutCatalog.pageUsedToast(for: event, in: NSApp.mainMenu) else { return }
    controller.toasts.show(toast) { edit(id) }
  }

  /// A blank or incognito window keeps its pages out of the history (#631). So does a window whose controller is gone:
  /// nobody can say any more that it was a regular one.
  public var isPrivate: Bool { controller?.isPrivateWindow ?? true }

  /// A command from a menu item or key equivalent: the shell runs the commands it claims, the engine the rest.
  /// Nothing happens for an unclaimed command while no engine window exists yet, or while the page it needs is not
  /// shown.
  func dispatch(_ command: EngineCommand, disposition: EngineDisposition) {
    if claim(command) != nil {
      _ = perform(command, disposition: disposition)
    } else if !PageCommands.needsPage(command) || hasPageInFront {
      forward?.execute(command, disposition)
    }
  }

  /// The enabled state of `command`: the shell's claim, else the engine's answer; disabled with neither, and without
  /// the page it needs.
  func validate(_ command: EngineCommand) -> Bool {
    if let claim = claim(command) { return claim.isEnabled }
    guard !PageCommands.needsPage(command) || hasPageInFront else { return false }
    return forward?.validate(command) ?? false
  }
}
