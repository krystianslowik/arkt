import XCTest

/// "Restore pages?" after Arkt was killed (#580, design/restore-pages): the panel lists the Peek and the Little Arkt
/// window that were open, brings them back, and asks again only while nobody answered. How the Chromium engine notices
/// the kill is checked in the engine's own runs (#577); here FakeEngine notices it (`FakeSessionRecovery`).
final class RestorePagesTests: ArktUITestCase {
  private static let peekTitle = FixtureServer.title(ofPage: "alpha-next")
  private static let littleArktTitle = FixtureServer.title(ofPage: "gamma")

  /// The panel. It has no identifier; its label is what VoiceOver reads.
  private func offer(_ app: XCUIApplication) -> XCUIElement { app.dialogs["Restore pages?"] }

  private func littleArkt(_ app: XCUIApplication) -> XCUIElement { app.windows[AXID.LittleArkt.window] }

  private func activate(_ app: XCUIApplication) {
    app.activate()
    XCTAssertTrue(waitFor(app, .runningForeground), "the app is frontmost before any key")
  }

  /// Opens a Peek over a pinned tab, then a Little Arkt window from the lookup bar (Opt-Cmd-N).
  private func openPeekAndLittleArkt(_ server: FixtureServer, _ sandbox: Sandbox) throws -> XCUIApplication {
    let app = try launch(sandbox)
    activate(app)
    try createFirstSpace(in: app)
    XCTAssertTrue(Shell.openInNewTab(server.crossSitePage("alpha"), in: app))
    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(waitFor(pinnedAlpha(app)), "the page is a pinned tab")
    let link = shellWindow(of: app).webViews.firstMatch.links["Next"]
    XCTAssertTrue(Waits.until("the fixture link to be interactive") { link.exists && link.isHittable })
    link.click()
    expectPeek(app)

    app.typeKey("n", modifierFlags: [.option, .command])
    let field = app.textFields[AXID.LittleArktLookup.field]
    XCTAssertTrue(waitFor(field))
    field.typeText(server.page("gamma"))
    field.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(waitFor(littleArkt(app)))
    return app
  }

  private func pinnedAlpha(_ app: XCUIApplication) -> XCUIElement {
    app.outlineRows.matching(identifier: AXID.Sidebar.rowPinned)
      .element(matching: NSPredicate(format: "label == %@", FixtureServer.title(ofPage: "alpha")))
  }

  private func expectPeek(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    let card = app.dialogs[AXID.Peek.card]
    XCTAssertTrue(Waits.until("the Peek with its page", file: file, line: line) {
      card.exists && card.label.contains(Self.peekTitle)
    }, file: file, line: line)
  }

  /// Kills the app once both pages are on disk under their titles; a kill before that loses them.
  private func kill(_ app: XCUIApplication, _ sandbox: Sandbox) {
    let database = sandbox.dataDirectory.appendingPathComponent("Arkt.sqlite")
    XCTAssertTrue(Waits.until("both pages in the database") {
      guard let data = try? Data(contentsOf: database) else { return false }
      return [Self.peekTitle, Self.littleArktTitle].allSatisfy { data.range(of: Data($0.utf8)) != nil }
    })
    app.terminate()
    XCTAssertTrue(waitFor(app, .notRunning))
  }

  /// The panel with both pages and its two buttons.
  private func expectOffer(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    let offer = offer(app)
    XCTAssertTrue(waitFor(offer, file: file, line: line), "the panel", file: file, line: line)
    for text in [Self.peekTitle, "Peek", Self.littleArktTitle, "Little Arkt window"] {
      let row = offer.staticTexts.matching(NSPredicate(format: "value == %@", text)).firstMatch
      XCTAssertTrue(row.exists, "the panel lists \(text)", file: file, line: line)
    }
    XCTAssertTrue(offer.buttons["Restore 2 pages"].exists, file: file, line: line)
    XCTAssertTrue(offer.buttons["Dismiss"].exists, file: file, line: line)
  }

  /// The panel comes with the launch window, so once the pinned row shows it would be there.
  private func expectNoOffer(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(waitFor(pinnedAlpha(app), file: file, line: line), "the sidebar is back", file: file, line: line)
    let toast = Shell.element(app, AXID.Toast.root)
    Waits.stays("no panel and no quit toast", file: file, line: line) {
      !self.offer(app).exists && !(toast.exists && toast.label.hasPrefix("Arkt quit unexpectedly"))
    }
    XCTAssertFalse(offer(app).exists, "no panel", file: file, line: line)
    XCTAssertFalse(toast.exists && toast.label.hasPrefix("Arkt quit unexpectedly"), file: file, line: line)
  }

  /// Restore brings both pages back, and the crash is answered: the next launch does not ask.
  func test_E_restoreAfterAKillBringsThePeekAndLittleArktBack() async throws {
    let server = try await fixtureServer()
    let sandbox = try Sandbox()
    kill(try openPeekAndLittleArkt(server, sandbox), sandbox)

    let relaunched = try launch(sandbox)
    activate(relaunched)
    expectOffer(relaunched)
    Waits.stays("nothing opened before the answer") {
      !self.littleArkt(relaunched).exists && !relaunched.dialogs[AXID.Peek.card].exists
    }
    XCTAssertFalse(littleArkt(relaunched).exists, "nothing opens before the answer")
    offer(relaunched).buttons["Restore 2 pages"].click()
    XCTAssertTrue(waitUntilGone(offer(relaunched)))
    XCTAssertTrue(waitFor(littleArkt(relaunched)))
    expectPeek(relaunched)
    quit(relaunched)

    expectNoOffer(try launch(sandbox))
  }

  /// An offer left open comes back after a clean quit. Dismiss opens nothing and ends it.
  func test_E_anUnansweredOfferComesBackUntilItIsDismissed() async throws {
    let server = try await fixtureServer()
    let sandbox = try Sandbox()
    kill(try openPeekAndLittleArkt(server, sandbox), sandbox)

    let unanswered = try launch(sandbox)
    activate(unanswered)
    expectOffer(unanswered)
    quit(unanswered)

    let dismissed = try launch(sandbox)
    activate(dismissed)
    expectOffer(dismissed)
    offer(dismissed).buttons["Dismiss"].click()
    XCTAssertTrue(waitUntilGone(offer(dismissed)))
    Waits.stays("nothing opened after Dismiss") {
      !self.littleArkt(dismissed).exists && !dismissed.dialogs[AXID.Peek.card].exists
    }
    XCTAssertFalse(littleArkt(dismissed).exists)
    XCTAssertFalse(dismissed.dialogs[AXID.Peek.card].exists)
    quit(dismissed)

    expectNoOffer(try launch(sandbox))
  }

  /// A clean quit with the same pages open asks nothing.
  func test_E_aCleanQuitOffersNothing() async throws {
    let server = try await fixtureServer()
    let sandbox = try Sandbox()
    quit(try openPeekAndLittleArkt(server, sandbox))
    expectNoOffer(try launch(sandbox))
  }
}
