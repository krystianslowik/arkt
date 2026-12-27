import ArcImport
import CoreBridge
import EngineAPI
import Foundation
import ShellUI

/// Which browsers the import offers on this Mac (#654). The list reads the names of their profiles and
/// nothing else; bookmarks and history are read for the one that is shown.
extension AppSession {
  /// The other browsers' profiles; none in a development build without its own folder for them.
  @concurrent
  static func otherBrowserProfiles() async -> [BrowserProfile] {
    guard let root = AppEnvironment.otherBrowsersDirectory else { return [] }
    return BrowserFinder.profiles(in: root, scratchParent: AppEnvironment.scratchDirectory)
  }

  /// Whether a browser to import from is on this Mac: existence only, for what is checked without being asked.
  @concurrent
  static func hasBrowser(_ sidebarBrowser: ArcSourceFiles) async -> Bool {
    if await sidebarBrowser.isAvailable() { return true }
    return AppEnvironment.otherBrowsersDirectory.map { BrowserFinder.hasBrowser(in: $0) } ?? false
  }

  struct FoundBrowsers {
    var profiles: [BrowserProfile]
    var hasSidebarBrowser: Bool
    /// The default browser's bundle identifier.
    var defaultBrowser: String?
    var isEmpty: Bool { profiles.isEmpty && !hasSidebarBrowser }

    /// The profile the import shows first; nil: the browser with Spaces, or none.
    var preferredProfile: BrowserProfile? {
      // Safari and a bookmarks file have nothing to show before a file is chosen.
      let sources = BrowserDataSources.list(profiles, hasSidebarBrowser: hasSidebarBrowser)
        .filter { $0.kind == .browser }
      let id = BrowserDataSources.preferred(in: sources, defaultBrowser: defaultBrowser)
      return profiles.first { BrowserDataSources.id(of: $0) == id }
    }
  }

  func findBrowsers() async -> FoundBrowsers {
    async let sidebar = arcFiles.isAvailable()
    async let defaultBrowser = DefaultBrowser.bundleIdentifier()
    return await FoundBrowsers(
      profiles: Self.otherBrowserProfiles(), hasSidebarBrowser: sidebar, defaultBrowser: defaultBrowser)
  }

  /// The import with its From list. `knownSidebar` and `known` are what the first run has counted already, so nothing
  /// is read twice. `isFirstRun`: the list starts at what the step counted, never at Safari's file.
  func makeBrowserDataImport(
    knownSidebar: SpacesAndTabsCount? = nil, known: KnownBrowserData? = nil, isFirstRun: Bool = false
  ) -> BrowserDataImportPicker {
    BrowserDataImportPicker { [weak self] in
      guard let self else { return .init([]) }
      let browsers = await findBrowsers()
      let sources = BrowserDataSources.list(browsers.profiles, hasSidebarBrowser: browsers.hasSidebarBrowser)
      let preferred = isFirstRun
        ? browsers.preferredProfile.map(BrowserDataSources.id(of:))
          ?? (browsers.hasSidebarBrowser ? BrowserDataSources.sidebarBrowser.id : nil)
        : BrowserDataSources.preferred(in: sources, defaultBrowser: browsers.defaultBrowser)
      return .init(sources.map { source in
        .init(source) { [weak self] in
          self?.importFlow(of: source, in: browsers.profiles, knownSidebar: knownSidebar, known: known)
            ?? OtherBrowserImportModel(engine: nil, subject: .bookmarksFile, read: OtherBrowserImportModel.reading(
              scratchParent: AppEnvironment.scratchDirectory))
        }
      }, preferred: preferred)
    }
  }

  private func importFlow(
    of source: BrowserDataSource, in profiles: [BrowserProfile], knownSidebar: SpacesAndTabsCount?,
    known: KnownBrowserData?
  ) -> any BrowserDataImportSource {
    let subject: OtherBrowserImportModel.Subject
    switch source.kind {
    case .safari: subject = .safari
    case .bookmarksFile: subject = .bookmarksFile
    case .browser:
      guard let profile = profiles.first(where: { BrowserDataSources.id(of: $0) == source.id }) else {
        return makeSidebarBrowserImport(knownSidebar: knownSidebar)
      }
      subject = .profile(profile)
    }
    let read = OtherBrowserImportModel.reading(scratchParent: AppEnvironment.scratchDirectory)
    return OtherBrowserImportModel(engine: engine as? any EngineImporting, subject: subject) { origin in
      if let found = await known?.take(origin) { return found }
      return try await read(origin)
    }
  }
}

/// What the first run read to count it, handed to the import once: Try Again reads again.
actor KnownBrowserData {
  private let origin: BrowserDataOrigin
  private var found: BrowserDataFound?

  init(origin: BrowserDataOrigin, found: BrowserDataFound) {
    self.origin = origin
    self.found = found
  }

  func take(_ asked: BrowserDataOrigin) -> BrowserDataFound? {
    guard asked == origin else { return nil }
    defer { found = nil }
    return found
  }
}
