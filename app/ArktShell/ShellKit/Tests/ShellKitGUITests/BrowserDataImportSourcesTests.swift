import AppKit
import ArcImport
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
@testable import ShellUI
import XCTest

/// Readings the test answers, in any order it likes. Invented data only.
@MainActor
final class HeldReading {
  private(set) var origins: [BrowserDataOrigin] = []
  private var waiting: [CheckedContinuation<BrowserDataFound, any Error>] = []
  var count: Int { waiting.count }

  var read: OtherBrowserImportModel.Reading { { [self] origin in try await self.next(origin) } }

  private func next(_ origin: BrowserDataOrigin) async throws -> BrowserDataFound {
    origins.append(origin)
    return try await withCheckedThrowingContinuation { waiting.append($0) }
  }

  func answer(_ result: Result<BrowserDataFound, any Error>) {
    if !waiting.isEmpty { waiting.removeFirst().resume(with: result) }
  }
}

/// The From list, the file step and the notes of the rows on the real sheet (#654).
@MainActor
final class BrowserDataImportSourcesTests: XCTestCase {
  @MainActor private final class Rig {
    let window: NSWindow
    let engine = InMemoryEngine()
    let reading = HeldReading()
    let picker: BrowserDataImportPicker
    let sheet: BrowserDataImportSheet

    /// `showsSheet` false: for another view of the import. A source tells one view, so the sheet would not close.
    init(showsSheet: Bool) {
      let profiles = ["Personal", "Work"].map {
        BrowserProfile(browser: .chrome, name: $0, directory: URL(fileURLWithPath: "/nonexistent/chrome/\($0)"))
      }
      let sources = BrowserDataSources.list(profiles, hasSidebarBrowser: false, offersBookmarks: true)
      let choices = sources.map { [engine, reading] source in
        BrowserDataImportPicker.Choice(source) {
          let subject: OtherBrowserImportModel.Subject = switch source.kind {
          case .safari: .safari
          case .bookmarksFile: .bookmarksFile
          case .browser: .profile(profiles.first { BrowserDataSources.id(of: $0) == source.id } ?? profiles[0])
          }
          return OtherBrowserImportModel(engine: engine, subject: subject, offersBookmarks: true, read: reading.read)
        }
      }
      picker = BrowserDataImportPicker(locale: Locale(identifier: "en_US")) { .init(choices, preferred: sources[1].id) }
      window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled],
                        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      sheet = BrowserDataImportSheet(source: picker, reduceMotion: true)
      if showsSheet { sheet.begin(on: window) } else { picker.start() }
    }

    var content: ImportContentView { sheet.content }
    var list: ShellPopUpButton { content.sourceRow.list }

    func choose(_ title: String) {
      list.selectItem(withTitle: title)
      list.sendAction(list.action, to: list.target)
    }

    /// Nothing is cut: every shown row, the file step and the buttons are inside the sheet, one under the other.
    func assertFits(file: StaticString = #filePath, line: UInt = #line) {
      content.layoutSubtreeIfNeeded()
      XCTAssertEqual(content.bounds.height, content.layoutContent(width: BrowserDataImportSheet.width), accuracy: 0.5,
                     file: file, line: line)
      for row in content.groupViews.flatMap(\.rows) where row.row?.detail != nil {
        let words = (row.detailText.text as NSString).size(withAttributes: [.font: ShellType.caption.font]).width
        let lines = (row.detailText.frame.height / 14).rounded(.down)
        XCTAssertGreaterThanOrEqual(row.detailText.frame.width * lines, words,
                                    "no word of the note is cut", file: file, line: line)
        XCTAssertLessThanOrEqual(row.detailText.frame.maxY, row.bounds.height, "the note fits its row",
                                 file: file, line: line)
      }
      for view in content.subviews where !view.isHidden && view.frame.height > 0 {
        XCTAssertLessThanOrEqual(view.frame.maxY, content.bounds.height, "\(view)", file: file, line: line)
      }
    }
  }

  private var rigs: [Rig] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let find = ImportSourceIcon.find, ask = ImportFilePanel.ask
    addTeardownBlock { @MainActor in
      ImportSourceIcon.find = find
      ImportFilePanel.ask = ask
    }
    ImportSourceIcon.find = { _ in nil }
    ImportFilePanel.ask = { _, _, _ in XCTFail("no test opens the system's panel") }
  }

  override func tearDown() async throws {
    for rig in rigs {
      rig.picker.cancel()
      rig.picker.finish()
      while rig.reading.count > 0 { rig.reading.answer(.failure(CancellationError())) }
      rig.window.close()
    }
    rigs = []
  }

  private func open(showsSheet: Bool = true) async -> Rig {
    let rig = Rig(showsSheet: showsSheet)
    rigs.append(rig)
    await browserDataImportUntil("the reading") { rig.reading.count == 1 }
    return rig
  }

  private static func found(bookmarks: Int = 248, visits: Int = 2) -> BrowserDataFound {
    let time = Date()
    return BrowserDataFound(
      bookmarks: .init((0..<bookmarks).map {
        BookmarkRecord(root: "other", folderPath: [], title: "\($0)", url: "https://b\($0).example/",
                       guid: nil, dateAdded: nil)
      }),
      history: .init([(0..<visits).map {
        ImportedHistoryEntry(url: "https://h\($0).example/", title: "", visitCount: 1, typedCount: 0, lastVisit: time,
                             visits: [HistoryVisit(time: time, transition: .link)])
      }]), visits: visits, histories: 1)
  }

  /// The first run's consent: short content in the middle, long content from the top.
  func testTheFirstRunsImportStandsInTheMiddle() async throws {
    let rig = await open(showsSheet: false)
    let hero = ImportHeroView(source: rig.picker, appearance: OnboardingAppearance(flavor: .light, reduceMotion: true),
                              compact: false)
    hero.frame = NSRect(x: 0, y: 0, width: 1120, height: 2000)
    hero.layoutSubtreeIfNeeded()
    let content = try XCTUnwrap(hero.content.enclosingScrollView)
    let above = content.frame.minY - 58
    let below = hero.bounds.height - 28 - ControlStyle.Size.firstRunFooter.height - hero.primaryButton.frame.maxY
    XCTAssertGreaterThan(above, 100)
    XCTAssertEqual(above, below, accuracy: 1)
    hero.setFrameSize(NSSize(width: 1120, height: 300))
    hero.layoutSubtreeIfNeeded()
    XCTAssertEqual(content.frame.minY, 46, "no room to spare in a low window")
  }

  /// Finding an app's icon reads the disk: the list is there first, and the icons follow.
  func testTheIconsFollowTheList() async throws {
    let icon = NSImage(size: NSSize(width: 18, height: 18))
    let gate = AsyncStream<Void>.makeStream()
    ImportSourceIcon.find = { _ in
      for await _ in gate.stream { break }
      return icon
    }
    let rig = await open()
    let item = try XCTUnwrap(rig.list.item(at: 0))
    XCTAssertTrue(item.image?.isTemplate == true, "a symbol until the icon is there")
    gate.continuation.finish()
    await browserDataImportUntil("the icon") { item.image === icon }
  }

  func testTheListNamesTheChosenProfileAndAnotherChoiceReadsThatOne() async throws {
    let rig = await open()
    XCTAssertFalse(rig.content.sourceRow.isHidden)
    XCTAssertEqual(rig.list.shownTitle, "Google Chrome, Work")
    XCTAssertEqual(rig.list.itemTitles.filter { !$0.isEmpty },
                   ["Google Chrome, Personal", "Google Chrome, Work", "Safari...", "Bookmarks file..."])
    XCTAssertEqual(rig.list.cell?.accessibilityLabel(), "From")
    XCTAssertTrue(rig.content.primaryButton.isEnabled, "Import need not wait for the counts")
    rig.assertFits()
    let checkbox = try XCTUnwrap(rig.content.rowViews[.bookmarks]).checkbox
    XCTAssertTrue(rig.sheet.window?.firstResponder === checkbox, "the focus starts on what to import")
    XCTAssertTrue(rig.content.keyViews.first === rig.list, "Tab reaches the list first")

    rig.choose("Google Chrome, Personal")
    await browserDataImportUntil("the other reading") { rig.reading.origins.count == 2 }
    XCTAssertEqual(rig.list.shownTitle, "Google Chrome, Personal")
    guard case .profile(let profile)? = rig.reading.origins.last else { return XCTFail("a profile") }
    XCTAssertEqual(profile.name, "Personal")
  }

  func testImportWritesTheChosenBrowsersDataAndTheListGoes() async throws {
    let rig = await open()
    rig.reading.answer(.success(Self.found()))
    await browserDataImportUntil("the counts") { !rig.picker.state.isReading }
    XCTAssertEqual(rig.content.rowViews[.bookmarks]?.valueText.text, "248")
    rig.content.primaryButton.performClick(nil)
    await browserDataImportUntil("the result") { rig.picker.state.phase == .result }
    XCTAssertTrue(rig.content.sourceRow.isHidden)
    XCTAssertEqual(rig.engine.imports.bookmarks.count, 248)
    XCTAssertEqual(rig.engine.imports.visits.count, 2)
    XCTAssertEqual(rig.content.title.text, "Import finished")
    rig.assertFits()
    rig.content.primaryButton.performClick(nil)
    XCTAssertNil(rig.window.attachedSheet)
  }

  func testAReasonIsShownWholeAndTryAgainReadsAgain() async throws {
    let rig = await open()
    var found = Self.found(bookmarks: 0)
    for (problem, offersAgain) in [(BrowserReadProblem.encrypted, false), (.keptChanging, true)] {
      found.bookmarks.problem = problem
      rig.reading.answer(.success(found))
      await browserDataImportUntil("the reason") { !rig.picker.state.isReading }
      let row = try XCTUnwrap(rig.content.rowViews[.bookmarks])
      XCTAssertEqual(row.actionButton.isHidden, !offersAgain)
      XCTAssertEqual(row.detailText.alphaValue, 1, "a reason is not faded")
      rig.assertFits()
      if offersAgain { row.actionButton.performClick(nil) } else { rig.picker.readAgain() }
      await browserDataImportUntil("another reading") { rig.reading.count == 1 }
    }
    XCTAssertEqual(rig.reading.origins.count, 3)
  }

  func testSafariAsksForItsFileAndAWrongOneSaysSo() async throws {
    let rig = await open()
    rig.choose("Safari...")
    XCTAssertEqual(rig.content.title.text, "Import from Safari")
    XCTAssertEqual(rig.list.shownTitle, "Safari", "the list stays, so the way back is another choice")
    XCTAssertFalse(rig.content.fileView.isHidden)
    XCTAssertEqual(rig.content.primaryButton.title, "Choose File...")
    XCTAssertTrue(rig.sheet.window?.firstResponder === rig.content.primaryButton)
    rig.assertFits()

    let file = URL(fileURLWithPath: "/nonexistent/export.zip")
    var asked: [BrowserDataFileStep] = []
    ImportFilePanel.ask = { step, window, chosen in
      asked.append(step)
      XCTAssertTrue(window === rig.sheet.window)
      chosen(file)
    }
    rig.content.primaryButton.performClick(nil)
    XCTAssertEqual(asked.map(\.fileExtensions), [["zip"]])
    await browserDataImportUntil("the file being read") { rig.reading.count == 2 }
    XCTAssertFalse(rig.content.primaryButton.isEnabled)
    rig.reading.answer(.failure(CancellationError()))             // the browser shown before
    rig.reading.answer(.failure(BrowserReadProblem.unknownFormat))
    await browserDataImportUntil("the reason") { rig.picker.state.file?.problem == .wrongFile }
    XCTAssertEqual(rig.content.fileView.problem.text,
                   "This isn't a file from Safari's export, or it has no bookmarks and no history.")
    rig.assertFits()
  }

  func testOnlyOneFileOfTheRightKindCanBeDropped() async throws {
    let rig = await open()
    rig.choose("Bookmarks file...")
    let view = rig.content.fileView
    func url(_ name: String) -> URL { URL(fileURLWithPath: "/nonexistent/\(name)") }
    XCTAssertEqual(view.accepted([url("Bookmarks.HTML")]), url("Bookmarks.HTML"))
    XCTAssertNil(view.accepted([url("export.zip")]))
    XCTAssertNil(view.accepted([url("a.html"), url("b.html")]))
    XCTAssertNil(view.accepted([]))
    view.onDrop?(url("a.html"))
    await browserDataImportUntil("the file being read") { rig.reading.count == 2 }
    XCTAssertNil(view.accepted([url("b.html")]), "one file at a time")
  }

  func testEscapeClosesTheFileStep() async throws {
    let rig = await open()
    rig.choose("Safari...")
    _ = (rig.sheet.window as? DialogWindow)?.onEscape?()
    XCTAssertNil(rig.window.attachedSheet)
  }
}
