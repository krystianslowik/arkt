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

// MARK: - Rule 42 (#101, #610, #631): each profile's own history, extensions and site permissions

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

  public static func extensionsAreThoseOfTheirProfile(_ h: EngineHarness) async throws {
    let engine = try profilesEngine(h)
    guard let ofDefault = engine.extensions(of: .default) else {
      throw ContractNotApplicable(driver: "EngineExtensions")
    }
    try require(ofDefault === (engine as? any EngineExtensions), "Default's are the engine's own")
    let profile = EngineProfileID("contract-\(UUID().uuidString.lowercased())")
    try require(engine.extensions(of: profile) == nil, "none while the profile is not open")
    try require(!engine.isProfileOpen(profile), "asking does not open it")
    try require(await engine.openProfile(profile), "a new profile opens")
    let extensions = try requireValue(engine.extensions(of: profile), "the extensions of an open profile")
    try require(extensions !== ofDefault, "an object of its own")
    try require(engine.extensions(of: profile) === extensions, "the same one each time")

    let before = ofDefault.isExtensionDeveloperModeEnabled
    let other = extensions.isExtensionDeveloperModeEnabled
    extensions.setExtensionDeveloperModeEnabled(!other)
    try require(extensions.isExtensionDeveloperModeEnabled == !other, "developer mode changes in its profile")
    try require(ofDefault.isExtensionDeveloperModeEnabled == before, "and in no other")

    let window = try requireValue(engine.createWindow(host: h.makeWindowHost(), profile: profile),
                                  "a window of an open profile")
    if let removableExtension = h.removableExtension {
      let normal = engine.createWindow(host: h.makeWindowHost())
      let id = try await removableExtension(engine, [normal])
      let isListed: @MainActor @Sendable () -> Bool = {
        ofDefault.extensionActions(in: normal).contains { $0.extensionID == id }
      }
      try await wait("the window of Default to list \(id)", isListed)
      let listed = extensions.extensionActions(in: window)
      try require(!listed.contains { $0.extensionID == id }, "not in the other profile")
      extensions.uninstallExtension(id, reportAbuse: false, in: window)
      ofDefault.uninstallExtension(id, reportAbuse: false, in: window)
      try await settleEvents(engine)
      try require(isListed(), "neither the other profile nor a window of it takes the extension away")
      ofDefault.uninstallExtension(id, reportAbuse: false, in: normal)
      try await wait("\(id) to leave") { !isListed() }
    }
    engine.closeWindow(window)
    try await waitUntil(timeout: .seconds(5)) { !engine.windowIDs.contains(window) }
    try require(engine.extensions(of: profile) === extensions, "the same one without a window")
    try require(await engine.deleteProfile(profile), "deleted once its windows are closed")
    try require(engine.extensions(of: profile) == nil, "none of a deleted profile")
  }

  public static func sitePermissionsAreThoseOfTheirProfile(_ h: EngineHarness) async throws {
    let engine = try profilesEngine(h)
    let ofDefault = try siteSettingsWithoutTab(engine)
    let profile = EngineProfileID("contract-\(UUID().uuidString.lowercased())")
    try require(engine.siteSettings(of: .default) === ofDefault, "Default's are the ones of siteSettings")
    try require(engine.siteSettings(of: profile) == nil, "none while the profile is not open")
    try require(await engine.openProfile(profile), "a new profile opens")
    let site = try requireValue(engine.siteSettings(of: profile), "the site permissions of an open profile")
    try require(site !== ofDefault, "an object of its own")

    let origin = "https://profile.example"
    defer { ofDefault.resetPermissions(forOrigin: origin) }
    let lists = { (site: any EngineSiteSettings) in site.sitesWithPermissions().contains { $0.origin == origin } }
    site.setPermission(.camera, to: .block, forOrigin: origin)
    try require(lists(site) && !lists(ofDefault), "a choice is listed only in its profile")
    ofDefault.setPermission(.camera, to: .block, forOrigin: origin)
    site.resetPermissions(forOrigin: origin)
    try require(!lists(site) && lists(ofDefault), "a reset leaves the other profile's choice")
    try require(await engine.deleteProfile(profile), "the profile goes again")
    try require(engine.siteSettings(of: profile) == nil, "none of a deleted profile")
  }
}
