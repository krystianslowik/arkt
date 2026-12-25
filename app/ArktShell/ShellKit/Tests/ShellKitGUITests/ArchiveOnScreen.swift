import AppKit
import EngineAPITestSupport
import XCTest
@testable import ShellUI

extension XCTestCase {
  /// The Archive over `dataSource` in a Library window, which is not on screen yet and holds the Archive until the test
  /// ends. Its days are read at `now` in GMT and written in American English. Every test opens the Archive here.
  @MainActor
  func openArchive(_ dataSource: any ArchiveListDataSource, now: Date = ArchiveRow.sampleNow,
                   settings: AppSettings = .ephemeral(), engine: InMemoryEngine = InMemoryEngine())
    -> ArchiveSectionController {
    settings.libraryLastSection = .archive
    let archive = ArchiveSectionController(dataSource: dataSource)
    archive.now = { now }
    archive.calendar = { .sample }
    let library = LibraryWindowController(model: DownloadsModel(engine: engine, settings: settings), settings: settings,
                                          archive: archive)
    addTeardownBlock { @MainActor in
      guard let window = library.window else { return }
      // A window closed with its sheet still attached stays alive, and so does the sheet.
      for sheet in window.sheets { window.endSheet(sheet) }
      window.close()
    }
    return archive
  }
}

extension Calendar {
  static var sample: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "GMT") ?? .gmt
    calendar.locale = Locale(identifier: "en_US")
    return calendar
  }
}

extension ArchiveRow {
  /// Monday 9 July 2029, 16:00 GMT.
  static let sampleNow = Date(timeIntervalSinceReferenceDate: 900_000_000)

  /// A tab closed an hour before `sampleNow`.
  static func sample(_ title: String, origin: String = "a.example, from Work",
                     detail: String = "a.example - Work - 1 hour ago", reason: String = "Closed", auto: Bool = false,
                     ago: TimeInterval = 3600, kind: ArchiveRowKind = .tab(URL(string: "https://a.example")),
                     children: [ArchiveChildRow] = []) -> ArchiveRow {
    ArchiveRow(id: UUID(), title: title, origin: origin, detail: detail, reason: reason, isAutoArchived: auto,
               archivedAt: sampleNow.addingTimeInterval(-ago), kind: kind, matchedChildren: children)
  }
}

/// The Archive as its tests speak of it: items by their place among the items, without the headings between them.
extension ArchiveSectionController {
  var library: LibraryWindowController? { window?.windowController as? LibraryWindowController }
  func show() { library?.show(section: .archive) }
  func close() { window?.close() }
  func cancelOperation(_ sender: Any?) { library?.cancelOperation(sender) }
  func focusSearch() { library?.focusSearch() }

  /// The table's lines without the day headings.
  var lines: [ArchiveListEntry] {
    entries.filter { if case .day = $0 { false } else { true } }
  }
  var days: [ArchiveDay] {
    entries.compactMap { if case .day(let day) = $0 { day } else { nil } }
  }
  /// How many lines the table shows, less the headings.
  var shownLines: Int { tableView.numberOfRows - days.count }
  func row(ofItem item: Int) -> Int { entries.firstIndex(of: .item(item)) ?? -1 }
  func select(_ items: Int...) {
    tableView.selectRowIndexes(IndexSet(items.map(row(ofItem:))), byExtendingSelection: false)
  }
  var selectedItems: [Int] { tableView.selectedRowIndexes.compactMap { entries[$0].itemIndex } }
  func cell(ofItem item: Int) -> ArchiveRowCellView? {
    let view = tableView.view(atColumn: 0, row: row(ofItem: item), makeIfNecessary: true) as? ArchiveRowCellView
    view?.superview?.layoutSubtreeIfNeeded()
    return view
  }
}
