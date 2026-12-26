import Foundation

/// View > Developer's commands on one tab (#630). "Site" is the page's registrable domain with every host under it, or
/// the host alone for localhost and addresses; the data is the one of the tab's own profile.
@MainActor
public protocol EngineDeveloperCommands: AnyObject {
  /// Removes the site's cookies, then reloads the tab if it still shows the site. Other stored data stays. Returns
  /// false, with nothing done, for a tab without an http or https page.
  func clearSiteCookiesAndReload(_ tab: TabID) async -> Bool
  /// The same with the site's cached files; the reload asks the server for everything.
  func clearSiteCacheAndReload(_ tab: TabID) async -> Bool
  /// Opens Developer Tools at the Network panel. Tools that are already open come forward and stay on their panel.
  func openNetworkInspector(_ tab: TabID)
}

extension EngineClient {
  public var developerCommands: (any EngineDeveloperCommands)? { nil }
}
