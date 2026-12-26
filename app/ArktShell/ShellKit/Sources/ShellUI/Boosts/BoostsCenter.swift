import EngineAPI
import Foundation

/// The app's Boosts (#645): what every window and the Library show, and what the engine applies. Made only for an
/// engine that applies Boosts, and only once the stored ones were read; without it no window shows a way to make one.
///
/// Boosts come from the user alone. Each one starts with a change the user makes in the panel, in the picker or in the
/// code pane; none is imported, and a script runs only after `runScript(of:on:)`.
@MainActor
public final class BoostsCenter {
  let engine: any EngineBoosts
  /// By site.
  public private(set) var boosts: [SiteBoost]
  /// A change to store; nil: the Boost of the site is gone.
  public var onChange: (@MainActor (_ site: String, SiteBoost?) -> Void)?
  private var observers: [UUID: @MainActor (_ site: String) -> Void] = [:]
  private var applied: [BoostContent] = []

  public init?(engine: any EngineClient, boosts: [SiteBoost]) {
    guard let engine = engine.boosts else { return nil }
    self.engine = engine
    self.boosts = boosts.sorted { $0.site < $1.site }
    apply()
  }

  var runsScripts: Bool { engine.runsScripts }

  func boost(of site: String) -> SiteBoost? { boosts.first { $0.site == site } }

  /// Changes the Boost of `site`, a new one when it has none. One without any change left is not kept.
  func change(_ site: String, _ edit: (inout SiteBoost) -> Void) {
    let old = boost(of: site)
    var new = old ?? SiteBoost(site: site)
    edit(&new)
    set(new.isEmpty ? nil : new, at: site)
  }

  /// Hides an element. One the engine named with something other than a selector is not hidden; false then.
  @discardableResult
  func hide(_ element: BoostElement, on site: String) -> Bool {
    guard BoostStyle.isSelector(element.selector) else { return false }
    change(site) { boost in
      guard !boost.hidden.contains(where: { $0.selector == element.selector }) else { return }
      boost.hidden.append(.init(selector: element.selector, name: element.name))
    }
    return true
  }

  func show(_ selector: String, on site: String) {
    guard boost(of: site) != nil else { return }
    change(site) { $0.hidden.removeAll { $0.selector == selector } }
  }

  /// The user lets the typed script run on the site's pages with `scheme`; they have it once they load again.
  func runScript(of site: String, on scheme: String) {
    guard boost(of: site)?.shownScript.isBlank == false else { return }
    change(site) { $0.runScript(on: scheme) }
  }

  /// The user is about to hide elements, which is of no use on a Boost that is off. Its script does not come back with
  /// it: that waits for Run and Reload.
  func turnOnToHide(on site: String) {
    guard boost(of: site)?.isOn == false else { return }
    change(site) { boost in
      boost.isOn = true
      boost.scriptSchemes = []
    }
  }

  func setOn(_ on: Bool, for site: String) {
    guard boost(of: site) != nil else { return }
    change(site) { $0.isOn = on }
  }

  func remove(_ site: String) { set(nil, at: site) }

  private func set(_ new: SiteBoost?, at site: String) {
    let index = boosts.firstIndex { $0.site == site }
    guard index.map({ boosts[$0] }) != new else { return }
    if let index { boosts.remove(at: index) }
    if let new { boosts.insert(new, at: boosts.firstIndex { $0.site > site } ?? boosts.endIndex) }
    apply()
    onChange?(site, new)
    for observer in Array(observers.values) { observer(site) }
  }

  /// The engine hears only what changes a page.
  private func apply() {
    let next = boosts.filter(\.isOn).map { BoostStyle.content(of: $0, runsScripts: runsScripts) }
      .filter { !$0.generatedCSS.isEmpty || !$0.css.isEmpty || !$0.script.isEmpty }
    guard next != applied else { return }
    applied = next
    engine.setBoosts(next)
  }

  // MARK: Observing

  /// Ends when it is released.
  @MainActor
  final class Observation {
    private weak var center: BoostsCenter?
    private let id: UUID

    init(center: BoostsCenter, id: UUID) {
      self.center = center
      self.id = id
    }

    isolated deinit { center?.observers[id] = nil }
  }

  /// `handler` hears the site of each change.
  func observe(_ handler: @escaping @MainActor (_ site: String) -> Void) -> Observation {
    let id = UUID()
    observers[id] = handler
    return Observation(center: self, id: id)
  }
}
