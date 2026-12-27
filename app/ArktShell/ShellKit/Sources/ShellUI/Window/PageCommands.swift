import EngineAPI

/// The one check of the commands that act on a page, from the menu and from keys, in a browser window and in Little
/// Arkt. The engine runs them on its active tab, and it keeps its last tab active where the shell shows no page, as in
/// an empty Space: without this check Reload, Print or Zoom would reach a page the user cannot see.
enum PageCommands {
  /// The commands that work without a page. Every other one needs it, an id the shell has no name for too: a command
  /// that is off in an empty Space does less harm than one that runs on a hidden page.
  static let withoutPage: Set<EngineCommand> = [
    .newTab, .closeTab, .closeWindow, .exit, .history, .downloads, PendingEngineCommands.newWindow,
  ]

  static func needsPage(_ command: EngineCommand) -> Bool { !withoutPage.contains(command) }

  /// The page the commands act on: `shown`, the page in front, while the engine has it active in `window` too. Nil
  /// when the shell shows none or the engine would run the command on another one.
  @MainActor
  static func page(shown: TabID?, in window: EngineWindowID?, of engine: any EngineClient) -> TabID? {
    guard let shown, let window, engine.latestActiveTab(in: window) == shown else { return nil }
    return shown
  }
}

extension ShellWindowController {
  /// An open Peek's page, else the current tab's. A closing Peek no longer counts, though the engine still has it
  /// active until it is gone.
  var commandPage: TabID? {
    PageCommands.page(shown: peek.tabInFront ?? currentTab, in: engineWindow, of: engine)
  }
}

extension LittleArktWindowController {
  var commandPage: TabID? { PageCommands.page(shown: shownTab, in: engineWindow, of: engine) }
}
