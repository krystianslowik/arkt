import EngineAPI
import ShellUI

/// The open Little Arkt pages in a quit (#1070, #1128). They have no sidebar row, so a quit archives them; this makes
/// the entries before the question of #1069, so that the question covers an entry that cannot be written, and clears
/// the recovery list only once the entries are in the store.
@MainActor
public final class LittleArktQuit {
  private let windows: ShellWindowSet
  private let archive: ArchiveCoordinator
  /// The quit can no longer be cancelled, and the recovery list waits for the entries to land.
  private var clearsRecoveryList = false

  public init(windows: ShellWindowSet, archive: ArchiveCoordinator) {
    self.windows = windows
    self.archive = archive
  }

  /// An archived entry is not in the store yet, or an open page would need one: only this process has it.
  public var hasUnsavedEntries: Bool { windows.hasPagesLostByQuit || !archive.pendingItems.isEmpty }

  /// Before the quit is decided: archives the open pages and tries to write every entry, bounded by the flush timeout.
  /// `ArchiveCoordinator.hasFailedSave` then tells whether to ask.
  public func saveBeforeQuestion() async {
    windows.archiveLittleArktsForTermination()
    await archive.flush()
  }

  /// The user declined the quit, or it was cancelled: the entries of the pages that are still open go.
  public func cancelled() { windows.takeBackLittleArktsAfterCancelledQuit() }

  /// A clean quit clears the recovery list, now or, when an entry is not in the store yet, in `entriesFlushed()`:
  /// until then the list is the only copy of the page on disk.
  public func finishSessionRecovery(cleanQuit: Bool) {
    let written = archive.pendingItems.isEmpty
    clearsRecoveryList = cleanQuit && !written
    windows.finishSessionRecovery(cleanQuit: cleanQuit, clearsPages: written)
  }

  /// The termination flush tried the entries again.
  public func entriesFlushed() {
    if clearsRecoveryList { finishSessionRecovery(cleanQuit: true) }
  }
}

extension ShellWindowSet {
  /// A Little Arkt window the user or the idle timer closed goes to `archive` under the Little Arkt source, with its
  /// profile (#355, BH-138, KB-080, #610); Reopen Closed Tab takes the entry back.
  public func archiveLittleArkt(in archive: ArchiveCoordinator) {
    onLittleArktArchive = { [weak archive] closed in
      archive?.archiveLittleArkt(url: closed.url, title: closed.title, reason: closed.isIdle ? .auto : .manual,
                                 profile: closed.profile.rawValue).id
    }
    onLittleArktTakeBack = { [weak archive] id in archive?.takeBackLittleArkt(id) ?? false }
  }
}
