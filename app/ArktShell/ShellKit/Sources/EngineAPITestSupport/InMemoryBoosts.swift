import CoreGraphics
import EngineAPI
import Foundation

/// Boosts without a page (#645): remembers what the shell asked for and lets a test play the pointer. An engine offers
/// it only with `InMemoryEngine.offersBoosts`, as no real engine applies Boosts yet.
@MainActor
public final class InMemoryBoosts: EngineBoosts {
  public var runsScripts = true
  /// Test hook: tabs of an off-the-record profile, where no Boost runs.
  public var privateTabs: Set<TabID> = []
  /// The Boosts in effect.
  public private(set) var applied: [BoostContent] = []
  /// Calls to `setBoosts(_:)`.
  public private(set) var applyCount = 0
  private unowned let engine: InMemoryEngine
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
    guard !privateTabs.contains(tab), let url = engine.snapshot(of: tab)?.url,
          let scheme = url.scheme?.lowercased(), scheme != "file", !InMemoryEngine.internalSchemes.contains(scheme),
          let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return nil }
    return url.port.map { "\(host):\($0)" } ?? host
  }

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

  public func isPicking(in tab: TabID) -> Bool { picking[tab] != nil }
  public func hover(_ element: BoostElement?, in tab: TabID) { picking[tab]?(.hovered(element)) }
  public func click(_ element: BoostElement, in tab: TabID) { picking[tab]?(.picked(element)) }
}

extension InMemoryEngine {
  public var boosts: (any EngineBoosts)? { offersBoosts ? inMemoryBoosts : nil }
}
