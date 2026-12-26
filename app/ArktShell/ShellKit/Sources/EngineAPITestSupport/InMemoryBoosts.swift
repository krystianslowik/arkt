import CoreGraphics
import EngineAPI
import Foundation

/// Boosts without a page (#645): remembers what the shell asked for and lets a test play the pointer. An engine offers
/// it only with `InMemoryEngine.offersBoosts`, as no real engine applies Boosts yet.
@MainActor
public final class InMemoryBoosts: EngineBoosts {
  public var runsScripts = true
  /// Windows where no Boost runs.
  public private(set) var excludedWindows: Set<EngineWindowID> = []
  /// The Boosts in effect.
  public private(set) var applied: [BoostContent] = []
  /// Calls to `setBoosts(_:)`.
  public private(set) var applyCount = 0
  /// Weak, not unowned: a failed `#expect` reads every property to describe it, also after the engine has gone.
  private weak var engine: InMemoryEngine?
  private var picking: [TabID: @MainActor (BoostPickingEvent) -> Void] = [:]
  private var observation: EngineObservation?

  init(engine: InMemoryEngine) {
    self.engine = engine
    observation = engine.observe { [weak self] event in
      switch event {
      case .loadingChanged(let tab, isLoading: true), .tabClosed(let tab, _): self?.end(tab)
      default: break
      }
    }
  }

  public func site(of tab: TabID) -> String? {
    guard let url = page(of: tab), let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
    return url.port.map { "\(host):\($0)" } ?? host
  }

  public func scheme(of tab: TabID) -> String? { site(of: tab) == nil ? nil : page(of: tab)?.scheme?.lowercased() }

  private func page(of tab: TabID) -> URL? {
    guard let snapshot = engine?.snapshot(of: tab), !(snapshot.window.map(excludedWindows.contains) ?? false),
          let url = snapshot.url, let scheme = url.scheme?.lowercased(),
          ["http", "https", "arkt-test"].contains(scheme) else { return nil }
    return url
  }

  public func exclude(_ window: EngineWindowID) { excludedWindows.insert(window) }

  public func setBoosts(_ boosts: [BoostContent]) {
    applied = boosts
    applyCount += 1
  }

  public func startPicking(in tab: TabID, onEvent: @escaping @MainActor (BoostPickingEvent) -> Void) -> Bool {
    guard site(of: tab) != nil else { return false }
    picking[tab] = onEvent
    return true
  }

  public func stopPicking(in tab: TabID) { picking[tab] = nil }

  private func end(_ tab: TabID) { picking.removeValue(forKey: tab)?(.ended) }

  // MARK: Test drivers

  /// What the tab's page gets when it loads now; nil: nothing.
  public func content(for tab: TabID) -> BoostContent? {
    guard let site = site(of: tab), var content = applied.first(where: { $0.site == site }) else { return nil }
    if !content.scriptSchemes.contains(scheme(of: tab) ?? "") { content.script = "" }
    return content
  }

  public func isPicking(in tab: TabID) -> Bool { picking[tab] != nil }
  public func hover(_ element: BoostElement?, in tab: TabID) { picking[tab]?(.hovered(element)) }
  public func click(_ element: BoostElement, in tab: TabID) { picking[tab]?(.picked(element)) }
}

extension InMemoryEngine {
  public var boosts: (any EngineBoosts)? { offersBoosts ? inMemoryBoosts : nil }
}
