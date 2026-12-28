import AppKit
@testable import CoreBridge
import EngineAPI
@testable import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// The board's Delete Space asks again where the window's does (#1271).
@MainActor
final class SpacesBoardAsksAgainTests: XCTestCase {
  private var set: ShellWindowSet!
  private var host: NSWindow!

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    host?.close()
    host = nil
    set?.closeAllForTesting()
    set = nil
  }

  /// The profile's other Space goes while the question is open: it is asked again, now naming the Favorites.
  func testDeleteAsksAgainWhenAProfileWouldNowClose() throws {
    var sidebar = SidebarModel.Sidebar()
    let profile = try sidebar.addProfile(name: "Work")
    _ = sidebar.addSpace(title: "Home")
    let office = sidebar.addSpace(title: "Office", profile: profile)
    let other = sidebar.addSpace(title: "Other", profile: profile)
    _ = try sidebar.addTab(url: EngineWorld.url("fav"), title: "Fav", in: .favorites(profile: profile), at: 0)
    let source = ModelSidebarSource(sidebar: sidebar, now: { EngineWorld.now })
    let engine = InMemoryEngine()
    engine.openProfiles.insert(EngineProfileID(profile))
    set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
    let window = set.openWindow(opensFirstTab: false)
    window.sidebarController.showSpace(office)
    window.activate(node: try XCTUnwrap(source.children(of: .favorites(profile: profile)).first))
    let section = set.makeSpacesSection()
    section.announce = { _ in }
    section.onRemoveSpace = { _ = source.removeSpace($0, at: EngineWorld.now) }
    host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600), styleMask: [.titled],
                    backing: .buffered, defer: false)
    host.isReleasedWhenClosed = false
    host.contentView = section.view

    section.perform(.delete, on: office)
    let first = try XCTUnwrap(section.spaceRemovalSheet)
    XCTAssertFalse("\(first.view.content)".contains("Favorites"), "fixture: the profile has another Space")
    _ = source.removeSpace(other, at: EngineWorld.now)
    first.view.primaryButton.performClick(nil)

    XCTAssertNotNil(source.space(office), "nothing is deleted on the answer to the old question")
    let second = try XCTUnwrap(section.spaceRemovalSheet)
    XCTAssertTrue("\(second.view.content)".contains("Favorites"))
    second.view.primaryButton.performClick(nil)
    XCTAssertNil(source.space(office))
    XCTAssertNil(section.spaceRemovalSheet)
  }
}
