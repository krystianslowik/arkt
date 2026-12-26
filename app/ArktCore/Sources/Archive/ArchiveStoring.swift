import Foundation
import SidebarModel

/// What app code needs from the archive table. `Persistence.ArchiveStore` conforms; CoreBridge tests use fakes.
public protocol ArchiveStoring: Sendable {
  func add(_ items: [ArchivedItem], onConflict policy: ArchiveConflictPolicy) async throws -> Int
  func items(matching filter: ArchiveFilter, limit: Int?) async throws -> ArchivePage
  func remove(_ ids: [NodeID]) async throws
  /// How many stored rows match `filter`, readable or not.
  func count(matching filter: ArchiveFilter) async throws -> Int
  /// Clear Archive (BH-087): deletes every entry. The confirmation is the caller's.
  func removeAll() async throws
}

/// A copy of the data from before an update that did not load, kept until the user deletes it (#1087).
public struct KeptCopy: Hashable, Sendable {
  /// The file's name; `date` is read from it.
  public let name: String
  public let date: Date

  public init(name: String, date: Date) {
    self.name = name
    self.date = date
  }
}

/// Clear Archive names the kept copies and offers to delete them (#1087). `Persistence.ArchiveStore` conforms.
public protocol KeptCopyStoring: Sendable {
  /// Newest first.
  func keptCopies() async throws -> [KeptCopy]
  /// Deletes `copies` and nothing else; one that is already gone is fine. Throws when one could not be deleted, after
  /// trying them all.
  func deleteKeptCopies(_ copies: [KeptCopy]) async throws
}

/// The one-time auto-archive education banner (BH-089): `ArchiveState.educationBannerDismissed`.
/// `Persistence.SettingsStore` conforms.
public protocol ArchiveBannerStoring: Sendable {
  func isEducationBannerDismissed() async throws -> Bool
  func dismissEducationBanner(at date: Date) async throws
}

/// Auto-archive bookkeeping (`ArchiveState`) and the archive settings. `Persistence.SettingsStore` conforms.
public protocol ArchiveStateStoring: Sendable {
  func resolveAutoArchiveStart(now: Date) async throws -> Date
  /// Track D open question 6, decided in Track E: an Arc sidebar import restarts the auto-archive clock.
  func resetAutoArchiveStart(to date: Date) async throws
  func loadArchiveSettings() async throws -> ArchiveSettings
  /// Reads the stored settings (or the defaults), applies `change` and stores the result, in one transaction; returns
  /// what was stored. Settings rows change one field each, so a row never overwrites another row's value (#448).
  func updateArchiveSettings(
    at date: Date, _ change: @escaping @Sendable (inout ArchiveSettings) -> Void
  ) async throws -> ArchiveSettings
}
