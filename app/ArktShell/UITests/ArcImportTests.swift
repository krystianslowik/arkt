import XCTest

/// Import from Arc from the empty state and the File menu (plan U13). Counts only: archive assertions never read
/// row titles. Every test checks the Arc copy it launched against: a rendered copy's SHA-256, or the empty
/// directory when the menu must stay disabled.
final class ArcImportTests: ArktUITestCase {
  private static let importMenuTitle = "Import Browser Data..."

  func test_E_importFromEmptyState() async throws {
    let server = try await fixtureServer()
    let sandbox = try Sandbox()
    let checksums = try ArcFixture.render(into: sandbox.arcDirectory, base: server.base)
    let app = try launch(sandbox)

    let importButton = app.buttons[AXID.EmptyState.importFromArc]
    XCTAssertTrue(waitFor(importButton))
    importButton.click()
    completeImportSheet(in: app)

    let dots = Shell.spaceDots(app)
    XCTAssertTrue(Waits.until("2 Space dots") { dots.count == ArcFixture.expected.spaces })
    let tiles = favoriteTiles(app)
    XCTAssertTrue(Waits.until("2 favorite tiles") { tiles.count == ArcFixture.expected.favorites })

    showArchive(in: app)
    XCTAssertTrue(waitForArchiveRows(ArcFixture.expected.archive, in: app))
    try assertArcCopyUnchanged(checksums, in: sandbox)
  }

  func test_E_importFromFileMenu() async throws {
    let server = try await fixtureServer()
    let sandbox = try Sandbox()
    let checksums = try ArcFixture.render(into: sandbox.arcDirectory, base: server.base)
    let app = try launch(sandbox)
    // The empty state shows Import from Arc once the availability check found Arc's sidebar file, so the menu
    // validates against that answer, not the launch default.
    XCTAssertTrue(waitFor(app.buttons[AXID.EmptyState.importFromArc]))
    try createFirstSpace(in: app)

    let item = openImportMenuItem(in: app)
    XCTAssertTrue(item.isEnabled, "Import from Arc... is disabled with Arc data present")
    item.click()
    completeImportSheet(in: app)

    let dots = Shell.spaceDots(app)
    XCTAssertTrue(Waits.until("3 Space dots") { dots.count == ArcFixture.expected.spaces + 1 })
    try assertArcCopyUnchanged(checksums, in: sandbox)
  }

  /// The second import writes nothing: its result reports 0 tabs and Favorites added (the coordinator's count of what
  /// it wrote), and the sidebar and the Archive still hold the first import's
  /// counts. The Archive window is first opened after the re-import, so the first page it applies is the count
  /// after both imports; a stale page from before the re-import cannot satisfy the wait.
  func test_E_reimportIsIdempotent() async throws {
    let server = try await fixtureServer()
    let sandbox = try Sandbox()
    let checksums = try ArcFixture.render(into: sandbox.arcDirectory, base: server.base)
    let app = try launch(sandbox)

    let importButton = app.buttons[AXID.EmptyState.importFromArc]
    XCTAssertTrue(waitFor(importButton))
    importButton.click()
    completeImportSheet(in: app)

    let dots = Shell.spaceDots(app)
    XCTAssertTrue(Waits.until("2 Space dots") { dots.count == ArcFixture.expected.spaces })
    let tiles = favoriteTiles(app)
    XCTAssertTrue(Waits.until("2 favorite tiles") { tiles.count == ArcFixture.expected.favorites })

    let item = openImportMenuItem(in: app)
    XCTAssertTrue(item.isEnabled, "Import from Arc... is disabled after the first import finished")
    item.click()
    // The result shows after the import applied, so the counts read after it are the final ones.
    completeImportSheet(in: app, expectsNothingNew: true)

    Waits.stays("no Space or favorite added") {
      dots.count == ArcFixture.expected.spaces && tiles.count == ArcFixture.expected.favorites
    }
    XCTAssertEqual(dots.count, ArcFixture.expected.spaces)
    XCTAssertEqual(tiles.count, ArcFixture.expected.favorites)
    showArchive(in: app)
    XCTAssertTrue(waitForArchiveRows(ArcFixture.expected.archive, in: app))
    try assertArcCopyUnchanged(checksums, in: sandbox)
  }

  func test_E_launchRemovesTheCopyOfAnImportThatWasCutShort() throws {
    let sandbox = try Sandbox()
    let scratch = sandbox.root.appendingPathComponent("scratch", isDirectory: true)
    // Named as the app names it (`ArcProfileSnapshot`), by a process number that nobody has.
    let leftover = scratch
      .appendingPathComponent("arkt-arc-snapshot-\(Int32.max)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: leftover.appendingPathComponent("History"))
    _ = try launch(sandbox, extraEnv: ["ARKT_SCRATCH_DIR": scratch.path])
    XCTAssertTrue(Waits.until("the leftover copy to go") { !FileManager.default.fileExists(atPath: leftover.path) })
  }

  /// Without a browser on this Mac the empty state offers no import, but the menu does: Safari's exported file
  /// can always be chosen (#654). The sheet opens on the step that asks for the file; no panel opens.
  func test_E_importMenuAsksForAFileWithoutAnotherBrowser() throws {
    let sandbox = try Sandbox()
    let app = try launch(sandbox)
    XCTAssertTrue(waitFor(app.buttons[AXID.EmptyState.newSpace]))
    Waits.stays("no import button") { !app.buttons[AXID.EmptyState.importFromArc].exists }
    XCTAssertFalse(app.buttons[AXID.EmptyState.importFromArc].exists, "an import button without a browser")

    let item = openImportMenuItem(in: app)
    XCTAssertTrue(item.isEnabled)
    item.click()
    let primary = app.buttons[AXID.BrowserDataImport.primary]
    XCTAssertTrue(waitFor(primary))
    XCTAssertTrue(Waits.until("the file step") { primary.label == "Choose File..." })
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(Waits.until("the sheet closed") { !primary.exists })
    try assertArcCopyUnchanged(nil, in: sandbox)
  }

  /// BH-045: Spaces on one profile show the same Favorites. BH-034: Favorites belong to the profile, so switching
  /// Space does not change them. The second dot must become selected, or a no-op Ctrl-2 would still match.
  func test_BH045_BH034_importedSpacesShareFavorites() async throws {
    let server = try await fixtureServer()
    let sandbox = try Sandbox()
    let checksums = try ArcFixture.render(into: sandbox.arcDirectory, base: server.base)
    let app = try launch(sandbox)

    let importButton = app.buttons[AXID.EmptyState.importFromArc]
    XCTAssertTrue(waitFor(importButton))
    importButton.click()
    completeImportSheet(in: app)

    let tiles = favoriteTiles(app)
    XCTAssertTrue(Waits.until("2 favorite tiles") { tiles.count == ArcFixture.expected.favorites })
    let labels = tileLabels(tiles)
    XCTAssertEqual(labels.count, ArcFixture.expected.favorites)
    XCTAssertTrue(labels.allSatisfy { !$0.isEmpty })

    app.activate()
    app.typeKey("2", modifierFlags: .control)
    XCTAssertTrue(Waits.until("Space 2 selected") { self.selectedSpaceIndex(in: app) == 1 })
    XCTAssertEqual(tileLabels(tiles), labels)
    try assertArcCopyUnchanged(checksums, in: sandbox)
  }

  // MARK: - Import sheet and menu

  /// Opens File once and returns "Import from Arc..." when the open menu shows it. AppKit validated the item as the
  /// menu opened, so its enabled state is the app's answer at that moment. Callers act on it (click, or Escape).
  func openImportMenuItem(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
    app.activate()
    app.menuBars.menuBarItems["File"].click()
    let item = app.menuBars.menuItems[Self.importMenuTitle]
    // `exists` can be true while the menu is closed; a hittable item is on screen in the open menu.
    XCTAssertTrue(Waits.until("File menu shows \(Self.importMenuTitle)", file: file, line: line) { item.isHittable },
                  file: file, line: line)
    return item
  }

  /// The import sheet (#514): waits for its consent, presses Import (the fixture has the sidebar part only, so that is
  /// the one ticked row), waits for the result, checks the Spaces and tabs and Archive rows and closes it with Done. A
  /// first import adds every item, a second adds none; both report the fixture's items that cannot be imported.
  func completeImportSheet(
    in app: XCUIApplication, expectsNothingNew: Bool = false, file: StaticString = #filePath, line: UInt = #line
  ) {
    let primary = app.buttons[AXID.BrowserDataImport.primary]
    XCTAssertTrue(waitForEnabled(primary, title: "Import", file: file, line: line), file: file, line: line)
    primary.click()
    let root = Shell.element(app, AXID.BrowserDataImport.root)
    XCTAssertTrue(Waits.until("the result", file: file, line: line) { root.exists && root.label == "Import finished" },
                  file: file, line: line)
    let row = Shell.element(app, AXID.BrowserDataImport.row("spaces"))
    XCTAssertTrue(waitFor(row, file: file, line: line), file: file, line: line)
    let added = expectsNothingNew ? 0 : ArcFixture.expected.tabs
    let skipped = ArcFixture.expected.skipped
    XCTAssertEqual(row.label, "Spaces and tabs, \(added), imported, \(skipped) couldn't be imported",
                   file: file, line: line)
    let archive = Shell.element(app, AXID.BrowserDataImport.row("archive"))
    XCTAssertTrue(waitFor(archive, file: file, line: line), file: file, line: line)
    let archived = expectsNothingNew ? 0 : ArcFixture.expected.archive
    XCTAssertEqual(archive.label, "Archive, \(archived), imported, \(ArcFixture.expected.archiveSkipped) couldn't be imported",
                   file: file, line: line)
    let done = app.buttons[AXID.BrowserDataImport.primary]
    XCTAssertEqual(done.title, "Done", file: file, line: line)
    done.click()
    XCTAssertTrue(waitUntilGone(root, file: file, line: line), file: file, line: line)
  }

  // MARK: - Counts

  /// Tiles in the Favorites grid. Scoped to `favorites.grid`: a whole-app `descendants` query also walks the web
  /// view and can stall a wait (#289).
  func favoriteTiles(_ app: XCUIApplication) -> XCUIElementQuery {
    app.groups[AXID.Favorites.grid].buttons.matching(identifier: AXID.Favorites.tile)
  }

  func tileLabels(_ tiles: XCUIElementQuery) -> [String] {
    tiles.allElementsBoundByIndex.map(\.label)
  }

  /// Zero-based index of the selected Space dot, left to right. Nil when none is selected.
  func selectedSpaceIndex(in app: XCUIApplication) -> Int? {
    let dots = Shell.spaceDots(app).allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
    return dots.firstIndex { $0.isSelected }
  }

  /// Window > Show Archive: one click on the menu, one on the item once the open menu shows it.
  func showArchive(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    app.menuBars.menuBarItems["Window"].click()
    let item = app.menuBars.menuItems["Show Archive"]
    XCTAssertTrue(Waits.until("Window menu shows Show Archive", file: file, line: line) { item.isHittable },
                  file: file, line: line)
    item.click()
    XCTAssertTrue(waitFor(app.windows[AXID.Downloads.libraryWindow], file: file, line: line), file: file, line: line)
  }

  /// The Archive's rows (`archive.row`), scoped to its table. The table publishes one proxy row per loaded item
  /// from the page it applied, so the count is the number of items listed; titles are never read.
  func archiveRows(_ app: XCUIApplication) -> XCUIElementQuery {
    app.windows[AXID.Downloads.libraryWindow].tables[AXID.Archive.table].tableRows
      .matching(identifier: AXID.Archive.row)
  }

  /// Waits until the Archive lists `count` rows. Returns whether it did; a timeout fails the test.
  func waitForArchiveRows(
    _ count: Int, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
  ) -> Bool {
    let rows = archiveRows(app)
    var observed = 0
    return Waits.until("\(count) archive rows (saw \(observed))", file: file, line: line) {
      observed = rows.count
      return observed == count
    }
  }

  /// `checksums` is the rendered copy. Nil means the test launched against an empty Arc directory, which must stay
  /// empty: rendering a copy would enable Import from Arc.
  func assertArcCopyUnchanged(
    _ checksums: ArcFixture.Checksums?, in sandbox: Sandbox,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    if let checksums {
      XCTAssertTrue(try checksums.unchanged(in: sandbox.arcDirectory),
                    "rendered Arc copy must stay untouched", file: file, line: line)
      return
    }
    let names = try FileManager.default.contentsOfDirectory(atPath: sandbox.arcDirectory.path)
    XCTAssertEqual(names, [], "empty Arc directory must stay empty", file: file, line: line)
  }
}
