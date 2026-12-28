import EngineAPI
import Foundation

/// Who keeps the site data of a window: a profile, or its private windows together.
public struct InMemoryDataOwner: Hashable, Sendable {
  public var profile: EngineProfileID
  public var isPrivate: Bool

  public init(profile: EngineProfileID, isPrivate: Bool = false) {
    self.profile = profile
    self.isPrivate = isPrivate
  }

  public static let normal = InMemoryDataOwner(profile: EngineProfileID("default"))
}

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
  private var data: [InMemoryDataOwner: [SiteDataDrivers.Kind: Set<String>]] = [:]
  /// The normal profile's hosts with cookies and with cached files.
  public var hostsWithCookies: Set<String> {
    get { data[.normal]?[.cookies] ?? [] }
    set { data[.normal, default: [:]][.cookies] = newValue }
  }
  public var hostsWithCache: Set<String> {
    get { data[.normal]?[.cache] ?? [] }
    set { data[.normal, default: [:]][.cache] = newValue }
  }
  public private(set) var calls: [Call] = []
  /// Runs before a clear removes anything: a test moves or closes the tab here.
  public var beforeClear: (@MainActor () async -> Void)?

  public init(engine: InMemoryEngine) { self.engine = engine }

  /// The hosts with data of `kind` where `window` keeps it.
  public func hosts(with kind: SiteDataDrivers.Kind, in window: EngineWindowID) -> Set<String> {
    engine.flatMap { data[$0.dataOwner(of: window)]?[kind] } ?? []
  }

  public func setHosts(_ hosts: Set<String>, with kind: SiteDataDrivers.Kind, in window: EngineWindowID) {
    guard let engine else { return }
    data[engine.dataOwner(of: window), default: [:]][kind] = hosts
  }

  public func clearSiteCookiesAndReload(_ tab: TabID) async -> Bool {
    calls.append(.clearCookies(tab))
    return await clear(.cookies, tab)
  }

  public func clearSiteCacheAndReload(_ tab: TabID) async -> Bool {
    calls.append(.clearCache(tab))
    return await clear(.cache, tab)
  }

  /// Opens the tools at the right, or in their own window where docking is refused. Open ones stay as they are.
  public func openNetworkInspector(_ tab: TabID) {
    calls.append(.networkInspector(tab))
    guard let engine, engine.dockedTools != nil else { return }
    if !engine.hasOpenTools(tab) { engine.dockTools(of: tab, .right) }
    if let tools = engine.dockedTools(of: tab), tools.side != .deviceBarOnly { tools.focus() }
  }

  private func clear(_ kind: SiteDataDrivers.Kind, _ tab: TabID) async -> Bool {
    guard let engine, let site = self.site(of: tab) else { return false }
    let owner = engine.snapshot(of: tab)?.window.map(engine.dataOwner) ?? .normal
    await beforeClear?()
    let kept = data[owner]?[kind]?.filter { Self.site(ofHost: $0) != site }
    data[owner]?[kind] = kept
    if self.site(of: tab) == site { engine.reload(tab) }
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
