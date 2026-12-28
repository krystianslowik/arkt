import AppKit
import EngineAPI
@testable import EngineAPITestSupport
import Testing

/// The extensions and site permissions of each profile (#610, contract rule 42).
@MainActor
struct ProfileObjectsTests {
  private let work = EngineProfileID("work")

  private func make() -> InMemoryEngine {
    let engine = InMemoryEngine()
    engine.offersProfiles = true
    engine.openProfiles.insert(work)
    return engine
  }

  private func info(_ id: String, _ name: String) -> InstalledExtensionInfo {
    InstalledExtensionInfo(id: id, name: name, version: "1.0", isEnabled: true)
  }

  @Test func eachReportsOnlyItsOwnEvents() throws {
    let engine = make()
    let ofWork = try #require(engine.extensions(of: work))
    engine.setInstalledExtensions([info("a", "Notes")])
    engine.inProfile(work) { engine.setInstalledExtensions([info("a", "Notes")]) }
    var heard: [String] = []
    let first = engine.observeExtensions { _ in heard.append("default") }
    let second = ofWork.observeExtensions { _ in heard.append("work") }
    _ = engine.setExtensionEnabled("a", enabled: false)
    #expect(!heard.isEmpty && !heard.contains("work"))
    heard = []
    _ = ofWork.setExtensionEnabled("a", enabled: false)
    #expect(!heard.isEmpty && !heard.contains("default"))
    first.cancel()
    second.cancel()
  }

  /// A handler may read the engine while another profile changes: it gets Default's, as everywhere else.
  @Test func anObserverOfAnotherProfileReadsDefaultFromTheEngine() throws {
    let engine = make()
    let ofWork = try #require(engine.extensions(of: work))
    engine.inProfile(work) { engine.setInstalledExtensions([info("a", "Notes")]) }
    var read: [[String]] = []
    let observation = ofWork.observeExtensions { [weak engine, weak ofWork] _ in
      read.append((engine?.installedExtensions ?? []).map(\.id) + ["-"] + (ofWork?.installedExtensions ?? []).map(\.id))
    }
    _ = ofWork.setExtensionEnabled("a", enabled: false)
    #expect(!read.isEmpty && read.allSatisfy { $0 == ["-", "a"] })
    observation.cancel()
  }

  @Test func pinsAndTheInstalledListAreApart() throws {
    let engine = make()
    engine.setInstalledExtensions([info("a", "Notes")])
    engine.inProfile(work) { engine.setInstalledExtensions([info("b", "Mail")]) }
    let ofWork = try #require(engine.extensions(of: work))
    ofWork.setExtensionPinned("b", pinned: true)
    #expect(engine.installedExtensions.map(\.id) == ["a"])
    #expect(ofWork.installedExtensions.map(\.id) == ["b"])
    #expect(engine.pinnedExtensionIDs.isEmpty)
    #expect(ofWork.pinnedExtensionIDs == ["b"])
  }

  @Test func aPermissionFromATabGoesToTheProfileOfItsWindow() throws {
    let engine = make()
    let window = try #require(engine.createWindow(host: StubWindowHost(), profile: work))
    let tab = engine.createTab(url: URL(string: "https://a.example/")!, in: window)
    engine.setPermission(.camera, to: .block, forOrigin: "https://a.example", from: tab)
    #expect(engine.sitesWithPermissions().isEmpty)
    #expect(engine.siteSettings(of: work)?.sitesWithPermissions().map(\.origin) == ["https://a.example"])
  }

  /// An engine without the second half: Default as today, nothing for another profile.
  @Test func anEngineWithoutProfilesAnswersForDefaultOnly() {
    let engine = InMemoryEngine()
    #expect(engine.extensions(of: .default) === engine)
    #expect(engine.siteSettings(of: .default) === engine)
    #expect(engine.extensions(of: work) == nil)
    #expect(engine.siteSettings(of: work) == nil)
  }
}
