import AppKit
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// Boosts as a section of the Library window (#645).
@MainActor
final class BoostsInLibraryTests: XCTestCase {
  private var engine: InMemoryEngine!
  private var settings: AppSettings!
  private var center: BoostsCenter!
  private var library: LibraryWindowController?

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    engine = InMemoryEngine()
    engine.offersBoosts = true
    settings = .ephemeral()
    center = try XCTUnwrap(BoostsCenter(engine: engine, boosts: [
      boost("news.example") { $0.pageColor = .paper },
      boost("atlas.example") { $0.font = .serif; $0.css = "a {}" },
      boost("mail.example") { $0.hidden = [.init(selector: "#ad", name: "Ad")]; $0.isOn = false },
    ]))
  }

  override func tearDown() async throws {
    library?.window?.close()
    library = nil
    center = nil
    engine = nil
  }

  private func boost(_ site: String, _ edit: (inout SiteBoost) -> Void) -> SiteBoost {
    var boost = SiteBoost(site: site)
    edit(&boost)
    return boost
  }

  private func show(_ size: NSSize? = nil) throws -> BoostsSectionController {
    let library = LibraryWindowController(model: DownloadsModel(engine: engine, settings: settings), settings: settings,
                                          boosts: BoostsSectionController(center: center))
    self.library = library
    if let size { library.window?.setContentSize(size) }
    library.show(section: .boosts)
    library.window?.contentView?.layoutSubtreeIfNeeded()
    return try XCTUnwrap(library.boosts)
  }

  private func rail(_ library: LibraryWindowController) -> [LibraryRailItem] {
    library.window?.contentView?.subviews.compactMap { $0 as? LibraryRailItem } ?? []
  }

  func testTheListIsInTheRailWithItsCountAndStandsBySite() throws {
    let section = try show()
    let items = rail(library!)
    XCTAssertEqual(items.map(\.section), [.downloads, .history, .boosts])
    XCTAssertEqual(items.last?.count, 3)
    XCTAssertEqual(section.board.rows.map(\.boost.site), ["atlas.example", "mail.example", "news.example"])
    XCTAssertEqual(section.board.rows.map(\.summaryLabel.stringValue), ["Serif font, CSS", "1 hidden", "Paper color"])
    XCTAssertTrue(library?.window?.firstResponder === section.board.rows[0].onSwitch)
  }

  func testALibraryWithoutBoostsLeavesThemOut() {
    settings.libraryLastSection = .boosts
    let library = LibraryWindowController(model: DownloadsModel(engine: engine, settings: settings), settings: settings)
    self.library = library
    XCTAssertEqual(library.section, .downloads)
    XCTAssertFalse(rail(library).contains { $0.section == .boosts })
  }

  func testTheSwitchTurnsOneOffAndKeepsIt() throws {
    let section = try show()
    let row = section.board.rows[0]
    row.onSwitched?(row.boost.site, false)
    XCTAssertEqual(center.boost(of: "atlas.example")?.isOn, false)
    XCTAssertTrue(section.board.rows[0] === row, "the row stays")
    XCTAssertEqual(row.siteLabel.alphaValue, BoostRowView.dimmed)
    XCTAssertEqual(row.accessibilityLabel(), "atlas.example, Serif font, CSS, off")
    XCTAssertEqual(engine.inMemoryBoosts.applied.map(\.site), ["news.example"])
  }

  func testDeleteAsksAndTheNextRowTakesTheKeyboard() throws {
    let section = try show()
    let item = try XCTUnwrap(section.board.rows[0].makeMenu().items.last)
    XCTAssertEqual(item.title, "Delete Boost...")
    XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
    let sheet = try XCTUnwrap(section.deleteSheet)
    XCTAssertEqual(center.boosts.count, 3)
    sheet.onAnswer?(.primary)
    XCTAssertEqual(section.board.rows.map(\.boost.site), ["mail.example", "news.example"])
    XCTAssertEqual(rail(library!).last?.count, 2)
    XCTAssertTrue(library?.window?.firstResponder === section.board.rows[0].onSwitch)
    library?.window?.endSheet(try XCTUnwrap(sheet.window))
  }

  func testOpenSiteGivesTheAddress() throws {
    let section = try show()
    var opened: [URL] = []
    section.onOpenSite = { opened.append($0) }
    let item = try XCTUnwrap(section.board.rows[2].makeMenu().items.first)
    XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
    XCTAssertEqual(opened.map { $0.host() }, ["news.example"])
  }

  func testOpenSiteTakesAHostOfOneWord() throws {
    for site in center.boosts.map(\.site) { center.remove(site) }
    for site in ["router", "intranet:8080"] { center.change(site) { $0.css = "a {}" } }
    let section = try show()
    var opened: [String] = []
    section.onOpenSite = { opened.append($0.absoluteString) }
    for row in section.board.rows { row.onOpen?(row.boost.site) }
    XCTAssertEqual(opened, ["http://intranet:8080", "http://router"])
  }

  func testTheWholeRailKeepsItsOrder() throws {
    let library = LibraryWindowController(
      model: DownloadsModel(engine: engine, settings: settings), settings: settings,
      archive: ArchiveSectionController(dataSource: ArchiveRowsStub(count: 0)), spaces: Self.spaces(),
      boosts: BoostsSectionController(center: center))
    self.library = library
    library.show(section: .boosts)
    XCTAssertEqual(rail(library).map(\.section), [.archive, .downloads, .history, .spaces, .boosts])
  }

  static func spaces() -> SpacesSectionController {
    let source = StubSidebar.sample()
    return SpacesSectionController(source: source, mover: SpacesMover(source: source) { [] })
  }

  func testSearchFindsTheSiteAndWhatIsChangedAndEscapeClearsIt() throws {
    let section = try show()
    section.setSearchText("news")
    XCTAssertEqual(section.board.rows.map(\.boost.site), ["news.example"])
    section.setSearchText("serif")
    XCTAssertEqual(section.board.rows.map(\.boost.site), ["atlas.example"])
    section.setSearchText("nothing")
    XCTAssertEqual(section.board.emptyState.titleField.stringValue, "No results")
    XCTAssertEqual(section.board.emptyState.detailField.stringValue,
                   "Nothing in Boosts matches \u{201C}nothing\u{201D}.")
    XCTAssertFalse(section.board.emptyState.isHidden)
    library?.cancelOperation(nil)
    XCTAssertEqual(section.board.rows.count, 3)
    XCTAssertTrue(section.board.emptyState.isHidden)
    XCTAssertEqual(library?.window?.isVisible, true)
  }

  func testASearchSaysHowManyItFoundWhileTheSectionShows() throws {
    let section = try show()
    var said: [String] = []
    section.announce = { said.append($0) }
    section.setSearchText("example")
    section.setSearchText("example ")
    section.setSearchText("news")
    section.setSearchText("nothing")
    section.setSearchText("")
    XCTAssertEqual(said, ["3 results", "1 result", "No results"], "not twice for the same text, not for none")
    library?.show(section: .downloads)
    section.setSearchText("news")
    XCTAssertEqual(said.count, 3)
  }

  /// The row says the site and what is changed; its labels would say them again.
  func testARowIsSaidOnce() throws {
    for row in try show().board.rows {
      XCTAssertEqual(row.accessibilityLabel()?.hasPrefix("\(row.boost.shownSite), \(row.boost.summary)"), true)
      for label in [row.siteLabel, row.summaryLabel] {
        XCTAssertFalse(label.isAccessibilityElement())
        XCTAssertEqual(label.cell?.isAccessibilityElement(), false)
      }
    }
  }

  func testWithoutBoostsItSaysHowToMakeOne() throws {
    for site in center.boosts.map(\.site) { center.remove(site) }
    let section = try show()
    XCTAssertEqual(section.board.emptyState.titleField.stringValue, "No Boosts yet")
    XCTAssertTrue(section.board.scrollView.isHidden)
  }

  func testLongSitesFitTheSmallestWindow() throws {
    center.change(String(repeating: "very-long-name.", count: 12) + "example") { $0.css = "a {}" }
    let section = try show(DownloadsMetrics.libraryMinimum)
    for row in section.board.rows {
      row.layoutSubtreeIfNeeded()
      XCTAssertLessThanOrEqual(row.siteLabel.frame.maxX, row.onSwitch.frame.minX)
      XCTAssertLessThanOrEqual(row.moreButton.frame.maxX, row.bounds.maxX)
    }
  }

  func testTheSectionIsMadeWithTheLibraryOnly() throws {
    var made = 0
    let downloads = try XCTUnwrap(DownloadsCenter(engine: engine, settings: settings, boosts: { [center] in
      made += 1
      return BoostsSectionController(center: center!)
    }))
    XCTAssertEqual(made, 0)
    downloads.showLibrary(section: .boosts)
    XCTAssertEqual(made, 1)
    library = downloads.library
  }
}
