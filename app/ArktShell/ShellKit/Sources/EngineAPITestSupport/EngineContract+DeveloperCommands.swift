import EngineAPI
import Foundation

// MARK: - Rule 44 (#630): clearing one site's data and the Network panel

/// Makes and reads made-up site data (rule 44), so a clear has something to leave alone.
@MainActor
public struct SiteDataDrivers {
  public enum Kind: String, CaseIterable, Sendable {
    case cookies, cache
  }

  /// Whose data a window uses.
  public enum Owner: String, CaseIterable, Sendable {
    case profile, otherProfile, privateWindow
  }

  /// Opens a window that uses `owner`'s data; nil when the engine has no such window.
  public let openWindow: @MainActor (_ engine: any EngineClient, _ owner: Owner) async throws -> EngineWindowID?
  /// An http or https page on `host`, one of `EngineContract.siteHosts`. It sets no cookie and is served with
  /// `Cache-Control: no-store`: the clear reloads it, and it must not store anything again before `hosts` is read.
  public let page: @MainActor (_ host: String) throws -> URL
  /// Gives each of `hosts` data of `kind`, where `window` keeps it.
  public let store: @MainActor (_ engine: any EngineClient, _ kind: Kind, _ hosts: Set<String>,
                                _ window: EngineWindowID) async throws -> Void
  /// The hosts out of `EngineContract.siteHosts` that have data of `kind` there; a profile may hold others.
  public let hosts: @MainActor (_ engine: any EngineClient, _ kind: Kind, _ window: EngineWindowID) async throws
    -> Set<String>
  /// Runs `action` while the next clear is under way, before it ends. Nil: the check that needs it is not applicable.
  public let duringNextClear: (@MainActor (_ engine: any EngineClient, _ action: @escaping @MainActor () async -> Void)
    throws -> Void)?

  public init(openWindow: @escaping @MainActor (any EngineClient, Owner) async throws -> EngineWindowID?,
              page: @escaping @MainActor (String) throws -> URL,
              store: @escaping @MainActor (any EngineClient, Kind, Set<String>, EngineWindowID) async throws -> Void,
              hosts: @escaping @MainActor (any EngineClient, Kind, EngineWindowID) async throws -> Set<String>,
              duringNextClear: (@MainActor (any EngineClient, @escaping @MainActor () async -> Void) throws
                -> Void)? = nil) {
    self.openWindow = openWindow; self.page = page; self.store = store; self.hosts = hosts
    self.duringNextClear = duringNextClear
  }

  public static func inMemory() -> SiteDataDrivers {
    func commands(_ engine: any EngineClient) throws -> InMemoryDeveloperCommands {
      guard let commands = engine.developerCommands as? InMemoryDeveloperCommands else {
        throw ContractViolation(description: "the engine has no InMemoryDeveloperCommands")
      }
      return commands
    }
    return SiteDataDrivers(
      openWindow: { engine, owner in
        guard let engine = engine as? InMemoryEngine else { return nil }
        if engine.windowHostProvider == nil { engine.windowHostProvider = { _ in StubWindowHost() } }
        let profile = owner == .otherProfile ? EngineProfileID("other") : InMemoryDataOwner.normal.profile
        // A window of a profile that is not open is none, or one of Default.
        guard await engine.openProfile(profile) else { return nil }
        let window = engine.openEngineWindow(EngineWindowRequest(kind: .page, profile: profile,
                                                                 isOffTheRecord: owner == .privateWindow))
        if let window, engine.profile(of: window) != profile {
          throw ContractViolation(description: "the window for \(owner) is not in the profile \(profile.rawValue)")
        }
        return window
      },
      page: { host in URL(string: "https://\(host)/")! },
      store: { engine, kind, hosts, window in try commands(engine).setHosts(hosts, with: kind, in: window) },
      hosts: { engine, kind, window in try commands(engine).hosts(with: kind, in: window) },
      duringNextClear: { engine, action in try commands(engine).beforeClear = action }
    )
  }
}

extension EngineContract {
  /// A site, a second host under it, and another site.
  public static let siteHosts: Set<String> = ["contract-one.test", "shop.contract-one.test", "contract-two.test"]
  private static let clearedSite = "contract-one.test"
  private static let otherSite = "contract-two.test"

  // MARK: Clearing one site

  public static func clearTakesOneKindOfOneSite(_ h: EngineHarness) async throws {
    for kind in SiteDataDrivers.Kind.allCases {
      let (engine, commands, data) = try siteDataEngine(h)
      let window = try requireValue(try await data.openWindow(engine, .profile), "a window of the profile")
      let tab = try await openSite(clearedSite, in: window, engine, h, data)
      try await fill(window, engine, data)
      let recorder = EventRecorder(engine)
      try require(await clear(kind, commands, tab), "\(kind): a website is cleared")
      try await require(data, engine, kind, window, has: [otherSite], "\(kind): the whole site goes and no other")
      for other in SiteDataDrivers.Kind.allCases where other != kind {
        try await require(data, engine, other, window, has: siteHosts, "clearing \(kind) leaves \(other)")
      }
      try await wait("the reload after clearing \(kind)") {
        recorder.events(for: tab).contains(.loadingChanged(tab, isLoading: true))
      }
    }
  }

  public static func clearKeepsPrivateAndNormalDataApart(_ h: EngineHarness) async throws {
    try await clearStaysWithItsOwner(h, .privateWindow)
  }

  public static func clearKeepsProfilesApart(_ h: EngineHarness) async throws {
    try await clearStaysWithItsOwner(h, .otherProfile)
  }

  public static func clearDoesNotReloadATabThatMovedOn(_ h: EngineHarness) async throws {
    for kind in SiteDataDrivers.Kind.allCases {
      let (engine, commands, data) = try siteDataEngine(h)
      guard let duringNextClear = data.duringNextClear else { throw ContractNotApplicable(driver: "duringNextClear") }
      let window = try requireValue(try await data.openWindow(engine, .profile), "a window of the profile")
      let tab = try await openSite(clearedSite, in: window, engine, h, data)
      try await fill(window, engine, data)
      let elsewhere = try data.page(otherSite)
      // Loaded before the clear ends: a reload in the middle of a load could go unreported.
      try duringNextClear(engine) {
        engine.navigate(tab, to: elsewhere)
        try? await h.settle(engine, tab)
      }
      let recorder = EventRecorder(engine)
      try require(await clear(kind, commands, tab), "\(kind): the clear goes on")
      try await require(data, engine, kind, window, has: [otherSite], "\(kind): the site it was asked for goes")
      // An engine may start a reload a turn after the clear answered; its harness's `settle` has to outlast that turn.
      try await h.settle(engine, tab)
      let starts = recorder.events(for: tab).count { $0 == .loadingChanged(tab, isLoading: true) }
      try require(starts == 1, "only the page's own navigation loads, got \(starts) loads")
    }
  }

  public static func clearRefusesAPageThatIsNoWebsite(_ h: EngineHarness) async throws {
    let (engine, commands, data) = try siteDataEngine(h)
    let window = try requireValue(try await data.openWindow(engine, .profile), "a window of the profile")
    let tab = engine.createTab(url: nil, in: window)
    try await fill(window, engine, data)
    for kind in SiteDataDrivers.Kind.allCases {
      try require(await !clear(kind, commands, tab), "\(kind): an empty tab is refused")
      try await require(data, engine, kind, window, has: siteHosts, "\(kind): nothing goes")
    }
  }

  // MARK: The Network panel

  /// Opens the tools of that tab only; open ones stay as they are, where they are; a closed tab has none.
  public static func networkInspectorOpensTheTabsTools(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    guard let commands = engine.developerCommands else { throw ContractNotApplicable(driver: "developerCommands") }
    guard let service = engine.dockedTools else { throw ContractNotApplicable(driver: "dockedTools") }
    let window = engine.createWindow(host: h.makeWindowHost())
    let other = engine.createTab(url: try h.pageURL("Other"), in: window)
    try await h.settle(engine, other)
    // Created last, so the active one: the shell asks for no other.
    let id = engine.createTab(url: try h.pageURL("Inspected"), in: window)
    try await h.settle(engine, id)
    commands.openNetworkInspector(id)
    try await wait("the tools") { service.hasOpenTools(id) }
    try require(!service.hasOpenTools(other), "another tab gets no tools")
    let tools = service.dockedTools(of: id), view = tools?.view, side = tools?.side
    commands.openNetworkInspector(id)
    try await h.settle(engine, id)
    try require(service.hasOpenTools(id), "asked again, the tools stay open")
    let now = service.dockedTools(of: id)
    try require(now?.view === view && now?.side == side, "asked again, the tools stay where they are")
    engine.closeTab(id, mode: .skipUnloadHandlers)
    try await wait("the closed tab") { engine.snapshot(of: id) == nil }
    commands.openNetworkInspector(id)
    try await h.settle(engine, other)
    try require(!service.hasOpenTools(id) && !service.hasOpenTools(other), "a closed tab opens nothing")
  }

  /// Where docking is refused (a Peek, Little Arkt) the tools open in a window of their own.
  public static func networkInspectorFollowsRefusedDocking(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    guard let commands = engine.developerCommands else { throw ContractNotApplicable(driver: "developerCommands") }
    guard let service = engine.dockedTools else { throw ContractNotApplicable(driver: "dockedTools") }
    let window = engine.createWindow(host: h.makeWindowHost())
    let id = engine.createTab(url: try h.pageURL("Refused"), in: window)
    try await h.settle(engine, id)
    service.setDockingAllowed(false, in: id)
    commands.openNetworkInspector(id)
    try await wait("the tools in their own window") { service.hasOpenTools(id) }
    try require(service.dockedTools(of: id) == nil, "refused tools do not dock")
    engine.closeTab(id, mode: .skipUnloadHandlers)
  }

  // MARK: Helpers

  /// Clears once in the profile's own window and once in `owner`'s: the data of the other one stays each time.
  private static func clearStaysWithItsOwner(_ h: EngineHarness, _ owner: SiteDataDrivers.Owner) async throws {
    for kind in SiteDataDrivers.Kind.allCases {
      let (engine, commands, data) = try siteDataEngine(h)
      let normal = try requireValue(try await data.openWindow(engine, .profile), "a window of the profile")
      guard let other = try await data.openWindow(engine, owner) else {
        throw ContractNotApplicable(driver: "\(owner) window")
      }
      for (cleared, kept) in [(normal, other), (other, normal)] {
        try await fill(normal, engine, data)
        try await fill(other, engine, data)
        let tab = try await openSite(clearedSite, in: cleared, engine, h, data)
        let place = cleared == normal ? "the normal profile" : "\(owner)"
        try require(await clear(kind, commands, tab), "\(kind): a website is cleared in \(place)")
        try await require(data, engine, kind, cleared, has: [otherSite], "\(kind) goes in \(place)")
        try await require(data, engine, kind, kept, has: siteHosts, "\(kind) cleared in \(place) stays elsewhere")
      }
    }
  }

  private static func siteDataEngine(_ h: EngineHarness) throws
    -> (engine: any EngineClient, commands: any EngineDeveloperCommands, data: SiteDataDrivers) {
    let engine = h.makeEngine()
    guard let commands = engine.developerCommands else { throw ContractNotApplicable(driver: "developerCommands") }
    guard let data = h.siteData else { throw ContractNotApplicable(driver: "siteData") }
    return (engine, commands, data)
  }

  private static func openSite(_ host: String, in window: EngineWindowID, _ engine: any EngineClient,
                               _ h: EngineHarness, _ data: SiteDataDrivers) async throws -> TabID {
    let tab = engine.createTab(url: try data.page(host), in: window)
    try await h.settle(engine, tab)
    return tab
  }

  private static func fill(_ window: EngineWindowID, _ engine: any EngineClient, _ data: SiteDataDrivers) async throws {
    for kind in SiteDataDrivers.Kind.allCases {
      try await data.store(engine, kind, siteHosts, window)
      try await require(data, engine, kind, window, has: siteHosts, "the harness stores \(kind)")
    }
  }

  private static func clear(_ kind: SiteDataDrivers.Kind, _ commands: any EngineDeveloperCommands,
                            _ tab: TabID) async -> Bool {
    switch kind {
    case .cookies: await commands.clearSiteCookiesAndReload(tab)
    case .cache: await commands.clearSiteCacheAndReload(tab)
    }
  }

  private static func require(_ data: SiteDataDrivers, _ engine: any EngineClient, _ kind: SiteDataDrivers.Kind,
                              _ window: EngineWindowID, has expected: Set<String>, _ message: String) async throws {
    let found = try await data.hosts(engine, kind, window)
    try require(found == expected, "\(message), got \(found.sorted())")
  }
}
