import EngineAPI
import Foundation

// MARK: - Rule 41 (#101, #611): deleting a profile, and the profile of a download

extension EngineContract {
  private static func profilesEngine(_ h: EngineHarness) throws -> any EngineClient {
    let engine = h.makeEngine()
    guard engine.offersProfiles else { throw ContractNotApplicable(driver: "profiles (only Default is offered)") }
    return engine
  }

  public static func profileIsDeletedOnceItsWindowsAreClosed(_ h: EngineHarness) async throws {
    let engine = try profilesEngine(h)
    let profile = EngineProfileID("contract-\(UUID().uuidString.lowercased())")
    try require(await !engine.deleteProfile(.default), "Default is never deleted")
    try require(engine.isProfileOpen(.default), "Default stays open")
    try require(await engine.openProfile(profile), "a new profile opens")
    let window = try requireValue(engine.createWindow(host: h.makeWindowHost(), profile: profile),
                                  "a window of an open profile")
    try require(await !engine.deleteProfile(profile), "refused while a window of it is open")
    try require(engine.isProfileOpen(profile) && engine.windowIDs.contains(window),
                "a refused deletion changes nothing")

    engine.closeWindow(window)
    try await waitUntil(timeout: .seconds(5)) { !engine.windowIDs.contains(window) }
    try require(await engine.deleteProfile(profile), "deleted once its windows are closed")
    try require(!engine.isProfileOpen(profile), "gone afterwards")
    try require(engine.createWindow(host: h.makeWindowHost(), profile: profile) == nil,
                "no window of a deleted profile")
  }

  public static func downloadNamesTheProfileOfItsPage(_ h: EngineHarness) async throws {
    let engine = try profilesEngine(h)
    let startIn = try driver(driver(h.downloads, "downloads").startIn, "startIn")
    guard let downloads = engine as? any EngineDownloads else {
      throw ContractViolation(description: "an engine that offers profiles reports downloads")
    }
    let profile = EngineProfileID("contract-\(UUID().uuidString.lowercased())")
    try require(await engine.openProfile(profile), "a new profile opens")
    let window = try requireValue(engine.createWindow(host: h.makeWindowHost(), profile: profile),
                                  "a window of an open profile")
    let normal = engine.createWindow(host: h.makeWindowHost())
    for (window, expected) in [(window, profile), (normal, .default)] {
      let id = try await startIn(engine, window, "Profile.bin")
      try require(downloads.download(id)?.profile == expected, "a download names the profile of its page")
      downloads.perform(.cancel, on: id)
    }
  }
}

// MARK: - Rule 42 (#101, #631): each profile's own history

extension EngineContract {
  public static func historyOfAProfileIsThereWhileItIsOpen(_ h: EngineHarness) async throws {
    let engine = try profilesEngine(h)
    let ofDefault = try browsingHistory(engine)
    let profile = EngineProfileID("contract-\(UUID().uuidString.lowercased())")
    try require(engine.browsingHistory(of: .default) === ofDefault, "Default's is the one of browsingHistory")
    try require(engine.browsingHistory(of: profile) == nil, "none while the profile is not open")
    try require(!engine.isProfileOpen(profile), "asking does not open it")
    try require(await engine.openProfile(profile), "a new profile opens")
    let history = try requireValue(engine.browsingHistory(of: profile), "the history of an open profile")
    try require(history !== ofDefault, "a history of its own")

    let window = try requireValue(engine.createWindow(host: h.makeWindowHost(), profile: profile),
                                  "a window of an open profile")
    try require(await !engine.deleteProfile(profile), "refused while a window of it is open")
    try require(engine.browsingHistory(of: profile) === history, "the same one after a refused deletion")
    engine.closeWindow(window)
    try await waitUntil(timeout: .seconds(5)) { !engine.windowIDs.contains(window) }
    try require(engine.browsingHistory(of: profile) === history, "and without a window")
    try require(await engine.deleteProfile(profile), "deleted once its windows are closed")
    try require(engine.browsingHistory(of: profile) == nil, "none of a deleted profile")
  }

  public static func visitIsListedOnlyInItsProfile(_ h: EngineHarness) async throws {
    let engine = try profilesEngine(h)
    let ofDefault = try await emptyHistory(engine)
    let profile = EngineProfileID("contract-\(UUID().uuidString.lowercased())")
    try require(await engine.openProfile(profile), "a new profile opens")
    let history = try requireValue(engine.browsingHistory(of: profile), "the history of an open profile")
    let window = try requireValue(engine.createWindow(host: h.makeWindowHost(), profile: profile),
                                  "a window of an open profile")
    let normal = engine.createWindow(host: h.makeWindowHost())
    let (first, second) = try h.pagesOnTwoHosts()
    for (url, window) in [(first, window), (second, window), (second, normal)] {
      try await h.settle(engine, engine.createTab(url: url, in: window))
    }
    try await waitForVisits(2, in: history)
    try await waitForVisits(1, in: ofDefault)
    let listed = try await ofDefault.visits(matching: BrowsingHistoryQuery(), after: nil, limit: 10).visits
    try require(listed.map(\.url) == [second], "Default lists its own page: \(listed.map(\.url))")

    try await history.delete(matching: BrowsingHistoryQuery(), listedAt: nil)       // the page both have seen, too
    try await waitForVisits(0, in: history)
    try await waitForVisits(1, in: ofDefault)
  }
}
