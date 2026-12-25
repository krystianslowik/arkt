import AppKit
import XCTest
@testable import ShellUI

extension XCTestCase {
  /// The Archive over `dataSource`, in its window, which is not on screen yet. Every test opens it here.
  @MainActor
  func openArchive(_ dataSource: any ArchiveListDataSource) -> ArchiveWindowController {
    ArchiveWindowController(dataSource: dataSource)
  }
}
