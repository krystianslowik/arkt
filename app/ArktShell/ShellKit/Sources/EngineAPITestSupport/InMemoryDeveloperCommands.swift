import EngineAPI
import Foundation

/// The developer commands over made-up site data (#630), so clearing deletes nothing real. Tests give it to an engine's
/// `developerCommands`; no engine has one by itself.
@MainActor
public final class InMemoryDeveloperCommands: EngineDeveloperCommands {
  public enum Call: Equatable, Sendable {
    case clearCookies(TabID)
    case clearCache(TabID)
    case networkInspector(TabID)
  }

  private weak var engine: InMemoryEngine?
  /// Hosts with cookies and with cached files.
  public var hostsWithCookies: Set<String> = []
  public var hostsWithCache: Set<String> = []
  public private(set) var calls: [Call] = []
  /// Runs before a clear removes anything: a test moves or closes the tab here.
  public var beforeClear: (@MainActor () async -> Void)?

  public init(engine: InMemoryEngine) { self.engine = engine }

  public func clearSiteCookiesAndReload(_ tab: TabID) async -> Bool {
    calls.append(.clearCookies(tab))
    return await clear(tab) { site in hostsWithCookies = hostsWithCookies.filter { Self.site(ofHost: $0) != site } }
  }

  public func clearSiteCacheAndReload(_ tab: TabID) async -> Bool {
    calls.append(.clearCache(tab))
    return await clear(tab) { site in hostsWithCache = hostsWithCache.filter { Self.site(ofHost: $0) != site } }
  }

  public func openNetworkInspector(_ tab: TabID) { calls.append(.networkInspector(tab)) }

  private func clear(_ tab: TabID, remove: @MainActor (String) -> Void) async -> Bool {
    guard let site = self.site(of: tab) else { return false }
    await beforeClear?()
    remove(site)
    if self.site(of: tab) == site { engine?.reload(tab) }
    return true
  }

  private func site(of tab: TabID) -> String? {
    guard let url = engine?.snapshot(of: tab)?.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
          let host = url.host(percentEncoded: false) else { return nil }
    return Self.site(ofHost: host.lowercased())
  }

  /// The last two labels: enough for made-up hosts. An address is its own site.
  static func site(ofHost host: String) -> String {
    let labels = host.split(separator: ".")
    if host.contains(":") || labels.allSatisfy({ Int($0) != nil }) { return host }
    return labels.suffix(2).joined(separator: ".")
  }
}
