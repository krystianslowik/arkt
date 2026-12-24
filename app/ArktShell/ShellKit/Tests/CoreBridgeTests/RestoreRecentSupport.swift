import Archive
import CoreBridge
import Foundation
import ShellUI
import SidebarModel

extension ArchiveCoordinator {
  /// One row, without its old place: where a restore puts it.
  @discardableResult
  func restoreRecent(_ id: UUID, fallbackSpace: UUID?) -> RestoredItem? {
    restoreRecent([ReturningRow(node: id)], fallbackSpace: fallbackSpace)[id]
  }
}
