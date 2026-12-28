import Foundation

/// View > Developer's commands on one tab (#630, contract rule 44). "Site" is the page's registrable domain with every
/// host under it, or the host alone for localhost and addresses; the data is that of the tab's own profile, or of
/// its private windows.
@MainActor
public protocol EngineDeveloperCommands: AnyObject {
  /// Removes the site's cookies, then reloads the tab if it still shows the site. Other stored data stays. Returns
  /// false, with nothing done, for a tab without an http or https page. False as well when the engine reports a failure
  /// or the profile goes first; a part may be gone then. It always answers, once. The data is gone before the reload: a
  /// page that asks before it is left may stay as it is. Open Developer Tools stay open.
  func clearSiteCookiesAndReload(_ tab: TabID) async -> Bool
  /// The same with the site's cached files; the reload asks the server for everything.
  func clearSiteCacheAndReload(_ tab: TabID) async -> Bool
  /// Opens the tab's Developer Tools at the Network panel, docked or not as the tools always open there, with the
  /// keyboard in them. Tools that are already open come forward and stay on their panel. Nothing for a closed tab.
  func openNetworkInspector(_ tab: TabID)
}

extension EngineClient {
  public var developerCommands: (any EngineDeveloperCommands)? { nil }
}
