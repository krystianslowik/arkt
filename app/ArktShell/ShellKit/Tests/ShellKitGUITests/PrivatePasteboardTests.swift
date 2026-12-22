import AppKit
import XCTest

/// GUI tests never touch the user's clipboard (#899): `PrivatePasteboard` swaps the general pasteboard of this test
/// process for a private one. These tests compare names before anything else, so they never read the real clipboard.
@MainActor
final class PrivatePasteboardTests: XCTestCase {
  func testTheGeneralPasteboardIsPrivateToTheTestProcess() throws {
    let board = NSPasteboard.general
    guard board.name != .general else { return XCTFail("the tests reach the user's clipboard") }
    XCTAssertTrue(NSPasteboard.general === board, "one board for the whole run")
    board.clearContents()
    board.setString("https://clip.example/x", forType: .string)
    XCTAssertEqual(NSPasteboard.general.string(forType: .string), "https://clip.example/x")
    board.clearContents()
  }
}
