import XCTest

/// The board of Spaces in the Library (#635) with a real pointer: a tab dragged from one Space's column to another's
/// and Undo, and one dragged to a Space the board has to scroll to. What a drop does in every other place is
/// covered by ShellKit's own tests.
final class LibrarySpacesTests: ArktUITestCase {
  func test_dragATabToAnotherSpaceAndUndo() async throws {
    let app = try await launchWithATab(spaces: 2)
    let library = try openBoard(app)
    let old = column(library, "Space 1, 1 tab"), new = column(library, "Space 2, 0 tabs")
    XCTAssertTrue(waitFor(old))
    XCTAssertTrue(waitFor(new))
    let tab = row(in: old, title)
    XCTAssertTrue(Waits.until("the tab's row to be hittable") { tab.exists && tab.isHittable })
    tab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      .click(forDuration: 0.3, thenDragTo: new.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))

    let filled = column(library, "Space 2, 1 tab")
    XCTAssertTrue(waitFor(filled))
    XCTAssertTrue(waitForOutlineRows("the tab in the other column") { self.row(in: filled, self.title).exists })
    XCTAssertTrue(waitFor(column(library, "Space 1, 0 tabs")))

    app.typeKey("z", modifierFlags: .command)
    XCTAssertTrue(waitFor(old))
    XCTAssertTrue(waitForOutlineRows("the tab back in its column") { self.row(in: old, self.title).exists })
    XCTAssertTrue(waitFor(new))
  }

  /// Six Spaces are wider than the window. The drag rests at the right edge: the board scrolls under it, over columns
  /// and the gaps between them, until the last column is there, and takes the drop.
  func test_dragATabToASpaceThatScrollsIn() async throws {
    let app = try await launchWithATab(spaces: 6)
    let library = try openBoard(app)
    let board = library.descendants(matching: .any)[AXID.LibrarySpaces.root]
    let old = column(library, "Space 1, 1 tab"), last = column(library, "Space 6, 0 tabs")
    XCTAssertTrue(waitFor(old))
    XCTAssertTrue(waitFor(last))
    XCTAssertGreaterThan(last.frame.maxX, board.frame.maxX, "the case under test: the last column is not in sight")
    let tab = row(in: old, title)
    XCTAssertTrue(Waits.until("the tab's row to be hittable") { tab.exists && tab.isHittable })
    // In the band that scrolls, and inside the last column once the board is at its end.
    let edge = board.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.3)).withOffset(CGVector(dx: -18, dy: 0))
    tab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      .click(forDuration: 0.3, thenDragTo: edge, withVelocity: .default, thenHoldForDuration: 15)

    let filled = column(library, "Space 6, 1 tab")
    XCTAssertTrue(waitFor(filled))
    XCTAssertTrue(waitForOutlineRows("the tab in the last column") { self.row(in: filled, self.title).exists })
    XCTAssertLessThanOrEqual(filled.frame.maxX, board.frame.maxX)
  }

  private var title: String { FixtureServer.title(ofPage: "alpha") }

  /// The app with one tab in "Space 1" and empty Spaces after it.
  private func launchWithATab(spaces count: Int) async throws -> XCUIApplication {
    let server = try await fixtureServer()
    let app = try launch(try Sandbox())
    try createFirstSpace(in: app)
    XCTAssertTrue(Shell.openInNewTab(server.page("alpha"), in: app))
    XCTAssertTrue(waitForOutlineRows("the tab in the sidebar") { Shell.todayRow(app, label: self.title).exists })
    for number in 2...count {
      app.menuBars.menuBarItems["Spaces"].click()
      let newSpace = app.menuBars.menuItems["New Space"]
      XCTAssertTrue(waitFor(newSpace))
      newSpace.click()
      XCTAssertTrue(Waits.until("\(number) Space dots") { Shell.spaceDots(app).count == number })
      app.typeKey(.return, modifierFlags: [])        // ends the naming of the new Space
    }
    return app
  }

  private func openBoard(_ app: XCUIApplication) throws -> XCUIElement {
    app.typeKey("l", modifierFlags: [.command, .shift])
    let library = app.windows[AXID.Downloads.libraryWindow]
    XCTAssertTrue(waitFor(library))
    let section = library.descendants(matching: .any)[AXID.Downloads.railItem("spaces")]
    XCTAssertTrue(waitFor(section))
    section.click()
    return library
  }

  /// A column by its label, "Work, 6 tabs".
  private func column(_ library: XCUIElement, _ label: String) -> XCUIElement {
    library.descendants(matching: .any).matching(identifier: AXID.LibrarySpaces.column)
      .element(matching: NSPredicate(format: "label == %@", label))
  }

  private func row(in column: XCUIElement, _ title: String) -> XCUIElement {
    column.descendants(matching: .any).matching(identifier: AXID.LibrarySpaces.row)
      .element(matching: NSPredicate(format: "label == %@", title))
  }
}
