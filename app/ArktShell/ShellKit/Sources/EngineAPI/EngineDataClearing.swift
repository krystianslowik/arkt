import Foundation

// Clearing browsing data (#637): what the Clear browsing data sheet asks an engine. A separate protocol, like
// `EngineSiteSettings`: an engine without it reports nil, and the shell then shows no way in to the sheet.
// It never touches what is the shell's own: Spaces, sidebar tabs, the Archive, page images.

/// A kind of data the user can clear. Not the import's `BrowserDataKind`, which names what another browser has.
public enum ClearableData: String, CaseIterable, Hashable, Sendable {
  /// Visited pages, imported ones included.
  case history
  /// Cookies and what sites store (local storage, databases, service workers). In Chromium cookies go by the date they
  /// were created and databases by their last change: clearing today leaves the old cookies of a site used today, but
  /// can take what it stores, and a sign-in with it.
  case cookies
  /// Cached images and files.
  case cache
  /// The list of downloads, without active ones. The downloaded files stay.
  case downloads
}

/// How much of each kind there is since a date. Nil: the engine cannot tell.
public struct ClearableDataEstimate: Equatable, Sendable {
  public var pages: Int?
  /// `pages` counts imported history too.
  public var includesImportedPages: Bool
  /// Sites with cookies or other stored data.
  public var sites: Int?
  /// Chromium may only know an upper limit for a range; there is no way to say so here yet.
  public var cacheBytes: Int64?
  public var downloads: Int?

  public init(pages: Int? = nil, includesImportedPages: Bool = false, sites: Int? = nil, cacheBytes: Int64? = nil,
              downloads: Int? = nil) {
    self.pages = pages
    self.includesImportedPages = includesImportedPages
    self.sites = sites
    self.cacheBytes = cacheBytes
    self.downloads = downloads
  }

  /// The engine looked, and there is nothing of `kind`.
  public func isEmpty(_ kind: ClearableData) -> Bool {
    switch kind {
    case .history: pages == 0
    case .cookies: sites == 0
    case .cache: cacheBytes == 0
    case .downloads: downloads == 0
    }
  }
}

/// Counts and clears one normal profile's browsing data (contract rule 30). Both calls take the same start date, so
/// what was counted is what goes: `since` nil is all time.
@MainActor
public protocol EngineDataClearing: AnyObject {
  func estimateClearableData(since: Date?) async -> ClearableDataEstimate
  /// Removes `kinds` and returns once they are gone, with the kinds that could not be removed completely (empty: all
  /// went). The clearing goes on when nobody waits for it. An active download stays in the list.
  func clear(_ kinds: Set<ClearableData>, since: Date?) async -> Set<ClearableData>
}

extension EngineClient {
  public var dataClearing: (any EngineDataClearing)? { nil }

  public func dataClearing(of profile: EngineProfileID) -> (any EngineDataClearing)? {
    profile.rawValue == "default" ? dataClearing : nil
  }
}
