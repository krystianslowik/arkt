import XCTest

/// The board of Spaces in the Library (#635) with a real pointer: a tab dragged from one Space's column to another's,
/// and Undo. What a drop does in every other place is covered by ShellKit's own tests.
final class LibrarySpacesTests: ArktUITestCase {
  func test_dragATabToAnotherSpaceAndUndo() async throws {
    let server = try await fixtureServer()
    let app = try launch(try Sandbox())
    try createFirstSpace(in: app)
    XCTAssertTrue(Shell.openInNewTab(server.page("alpha"), in: app))
    let title = FixtureServer.title(ofPage: "alpha")
    XCTAssertTrue(waitForOutlineRows("the tab in the sidebar") { Shell.todayRow(app, label: title).exists })

    app.menuBars.menuBarItems["Spaces"].click()
    let newSpace = app.menuBars.menuItems["New Space"]
    XCTAssertTrue(waitFor(newSpace))
    newSpace.click()
    XCTAssertTrue(Waits.until("two Space dots") { Shell.spaceDots(app).count == 2 })
    app.typeKey(.return, modifierFlags: [])          // ends the naming of the new Space

    app.typeKey("l", modifierFlags: [.command, .shift])
    let library = app.windows[AXID.Downloads.libraryWindow]
    XCTAssertTrue(waitFor(library))
    let section = library.descendants(matching: .any)[AXID.Downloads.railItem("spaces")]
    XCTAssertTrue(waitFor(section))
    section.click()

    let old = column(library, "Space 1, 1 tab"), new = column(library, "Space 2, 0 tabs")
    XCTAssertTrue(waitFor(old))
    XCTAssertTrue(waitFor(new))
    let tab = row(in: old, title)
    XCTAssertTrue(Waits.until("the tab's row to be hittable") { tab.exists && tab.isHittable })
    tab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      .click(forDuration: 0.3, thenDragTo: new.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))

    let filled = column(library, "Space 2, 1 tab")
    XCTAssertTrue(waitFor(filled))
    XCTAssertTrue(waitForOutlineRows("the tab in the other column") { self.row(in: filled, title).exists })
    XCTAssertTrue(waitFor(column(library, "Space 1, 0 tabs")))

    app.typeKey("z", modifierFlags: .command)
    XCTAssertTrue(waitFor(old))
    XCTAssertTrue(waitForOutlineRows("the tab back in its column") { self.row(in: old, title).exists })
    XCTAssertTrue(waitFor(new))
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
