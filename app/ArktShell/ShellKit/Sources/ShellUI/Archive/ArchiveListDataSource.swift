import Foundation

// MARK: - Query

/// The Space filter of the Archive (BH-088): one Space, or Little Arkt. Nil in `ArchiveQuery` is "Everywhere".
public enum ArchiveSpaceFilter: Hashable, Sendable {
  case space(UUID)
  case littleArkt
}

/// The close-type filter (BH-088). Nil in `ArchiveQuery` is "Closed and Auto Archived".
public enum ArchiveCloseType: Hashable, Sendable, CaseIterable {
  case closed
  case autoArchived

  public var title: String {
    switch self {
    case .closed: "Closed"
    case .autoArchived: "Auto Archived"
    }
  }
}

/// What the Archive asks for: search text and the two filters, combined (AND). ShellUI's own spelling of the
/// store's `ArchiveFilter`, which CoreBridge maps it to.
public struct ArchiveQuery: Hashable, Sendable {
  public var text: String
  public var space: ArchiveSpaceFilter?
  public var closeType: ArchiveCloseType?

  public init(text: String = "", space: ArchiveSpaceFilter? = nil, closeType: ArchiveCloseType? = nil) {
    self.text = text
    self.space = space
    self.closeType = closeType
  }

  /// Search text with something in it besides whitespace.
  public var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  /// A Space or close-type filter is on (the chip strip shows).
  public var hasFilters: Bool { space != nil || closeType != nil }
}

/// One Space in the filter menu and its chip: the Space's title and theme color (nil: the default theme, drawn in
/// `sidebarForeground`).
public struct ArchiveSpaceOption: Equatable, Sendable {
  public var id: UUID
  public var title: String
  public var color: RGBA?

  public init(id: UUID, title: String, color: RGBA?) {
    self.id = id
    self.title = title
    self.color = color
  }
}

// MARK: - Rows

/// What an archived item is: a tab (its URL, for the letter tile), a folder (with the number of tabs inside), or a
/// Split View.
public enum ArchiveRowKind: Equatable, Sendable {
  case tab(URL?)
  case folder(tabCount: Int)
  case split
}

/// A tab inside a folder or split that matched the search while the folder itself did not (design section 4): shown
/// indented under the opened folder, not selectable on its own.
public struct ArchiveChildRow: Equatable, Sendable {
  public var id: UUID
  public var title: String
  public var url: URL?

  public init(id: UUID, title: String, url: URL?) {
    self.id = id
    self.title = title
    self.url = url
  }
}

/// One row of the Archive, already worded for display (ShellUI knows no archive types).
public struct ArchiveRow: Equatable, Sendable {
  /// The archived root node's id.
  public var id: UUID
  public var title: String
  /// The second line: the site or the number of tabs, and the Space ("fieldguide.example, from Work").
  public var origin: String
  /// Host (or "Folder" / "Split View"), Space and relative date: read by VoiceOver, not printed.
  public var detail: String
  /// "Closed" or "Auto archived".
  public var reason: String
  public var isAutoArchived: Bool
  public var archivedAt: Date
  public var kind: ArchiveRowKind
  /// Tabs inside that matched the search when the item itself did not; the row shows open with them under it.
  public var matchedChildren: [ArchiveChildRow]

  public init(
    id: UUID, title: String, origin: String, detail: String, reason: String, isAutoArchived: Bool = false,
    archivedAt: Date, kind: ArchiveRowKind = .tab(nil), matchedChildren: [ArchiveChildRow] = []
  ) {
    self.id = id
    self.title = title
    self.origin = origin
    self.detail = detail
    self.reason = reason
    self.isAutoArchived = isAutoArchived
    self.archivedAt = archivedAt
    self.kind = kind
    self.matchedChildren = matchedChildren
  }

  /// The second line as printed.
  var line: String { isAutoArchived ? "\(origin), auto archived" : origin }
}

/// A copy from before an update that was kept (#1087): Clear Archive names it and can delete it.
public struct ArchiveKeptCopy: Hashable, Sendable {
  public let id: String
  public let date: Date

  public init(id: String, date: Date) {
    self.id = id
    self.date = date
  }
}

/// Everything the Archive shows after a load.
public struct ArchiveListPage: Equatable, Sendable {
  /// Every row loaded so far, newest first.
  public var rows: [ArchiveRow]
  /// Stored items that could not be read back; counted, never shown (BH-087).
  public var unreadable: Int
  /// More items may exist beyond `rows`; the window loads the next page as the list nears its end.
  public var mayHaveMore: Bool
  /// The last load failed; `rows` are what was loaded before it.
  public var failed: Bool
  /// Every archived item, unfiltered (the footer's "42 items"); nil when unknown.
  public var total: Int?
  /// The items matching the query, every page included ("3 results", "3 of 42 items"); nil when unknown.
  public var matching: Int?
  /// Newest first; nil when they could not be listed (#1087).
  public var keptCopies: [ArchiveKeptCopy]?

  public init(rows: [ArchiveRow], unreadable: Int, mayHaveMore: Bool, failed: Bool = false, total: Int? = nil,
              matching: Int? = nil, keptCopies: [ArchiveKeptCopy]? = []) {
    self.rows = rows
    self.unreadable = unreadable
    self.mayHaveMore = mayHaveMore
    self.failed = failed
    self.total = total
    self.matching = matching
    self.keptCopies = keptCopies
  }
}

/// The one-time auto-archive education banner (BH-089): a headline and a secondary line.
public struct ArchiveBanner: Equatable, Sendable {
  public var headline: String
  public var detail: String

  public init(headline: String, detail: String) {
    self.headline = headline
    self.detail = detail
  }
}

// MARK: - Data source

/// What the Archive reads and restores through. The app's implementation is CoreBridge's `ArchiveListModel`.
/// Loads may overlap; the window drops the pages of a list it has since replaced and applies every other one, so a
/// load that returns after a newer one started must report the newer state, never its own older rows.
@MainActor
public protocol ArchiveListDataSource: AnyObject {
  /// Called when the list or `canRestore` may have changed outside the window (an entry archived, its archive write
  /// landed, or the Space list changed); the window sets it and refreshes while on screen.
  var onChange: (@MainActor () -> Void)? { get set }
  /// False while there is no Space to restore into.
  var canRestore: Bool { get }
  /// The first page, starting over.
  func loadPage() async -> ArchiveListPage
  /// The loaded rows plus the next page.
  func loadMore() async -> ArchiveListPage
  /// The rows again, as many as are loaded (at least the first page).
  func refresh() async -> ArchiveListPage
  /// Restores the row's item. True when it was restored and the row is gone from the list.
  func restore(_ id: UUID) -> Bool
  /// Restores several rows with one confirmation. Returns the ones that were restored; the others stay in the list.
  func restore(_ ids: [UUID]) -> Set<UUID>
  /// Every archived item, for the Library's rail while another section shows; nil when unknown.
  func count() async -> Int?

  /// The search text and filters later loads apply (#111); the window follows with `loadPage()`.
  func setQuery(_ query: ArchiveQuery)
  /// The Spaces the filter menu lists, in sidebar order.
  var spaceOptions: [ArchiveSpaceOption] { get }
  /// Clear Archive (BH-087): empties the whole archive, filters notwithstanding. True when it was emptied.
  func clearArchive() async -> Bool
  /// Deletes these kept copies and no other (#1087). True when they are gone.
  func deleteKeptCopies(_ copies: [ArchiveKeptCopy]) async -> Bool
  /// The education banner when it is due (BH-089): an auto-archived item exists and it was never dismissed.
  func educationBanner() async -> ArchiveBanner?
  /// Got It or Open Settings: the banner is never shown again.
  func dismissEducationBanner()
  /// Stored favicon images (PNG or similar data) of the given archived node ids; missing ones are left out.
  func favicons(for ids: Set<UUID>) async -> [UUID: Data]
}

extension ArchiveListDataSource {
  public func restore(_ ids: [UUID]) -> Set<UUID> { Set(ids.filter { restore($0) }) }
  public func count() async -> Int? { nil }
  public func setQuery(_ query: ArchiveQuery) {}
  public var spaceOptions: [ArchiveSpaceOption] { [] }
  public func clearArchive() async -> Bool { false }
  public func deleteKeptCopies(_ copies: [ArchiveKeptCopy]) async -> Bool { false }
  public func educationBanner() async -> ArchiveBanner? { nil }
  public func dismissEducationBanner() {}
  public func favicons(for ids: Set<UUID>) async -> [UUID: Data] { [:] }
}
