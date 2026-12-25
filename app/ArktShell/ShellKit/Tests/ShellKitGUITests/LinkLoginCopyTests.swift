import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// Every command that copies or shares an address leaves out a name and password in it (#1172): Copy URL and its
/// Markdown and quote forms, a Peek, the link to selected text, the sidebar menus' Copy Link and Share, and Little
/// Arkt. The saved address and the page keep the login. Own pasteboards only; the share picker is replaced.
@MainActor
final class LinkLoginCopyTests: XCTestCase {
  private var engine = InMemoryEngine()
  private var sidebar = StubSidebar()
  private var controller: ShellWindowController?
  private var little: LittleArktWindowController?
  private var board = NSPasteboard.withUniqueName()
  private var shared: [[URL]] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    little?.window.close()
    little = nil
    controller?.close()
    controller = nil
    engine = InMemoryEngine()             // the used ones hold their windows (#805)
    sidebar = StubSidebar()
    board.releaseGlobally()
  }

  private static let withPassword = "https://user:pass@example.com/a?mail=x@example.org"
  private static let withName = "https://user@example.com/b"
  private static let plain = "https://example.com/@user/c?mail=x:y@example.org"

  /// A window with a Today tab per address.
  private func show(_ links: [String]) throws -> (ShellWindowController, [NodeID]) {
    let space = sidebar.addSpace(title: "Work")
    let nodes = try links.enumerated().map { index, link in
      sidebar.addTab(url: try XCTUnwrap(URL(string: link)), title: "T\(index)", in: .today(space))
    }
    let controller = ShellWindowController(engine: engine, sidebar: sidebar)
    controller.pasteboard = board
    controller.linkPasteboard = board
    controller.copyLinkEducation = .ephemeral()
    controller.showSharePicker = { [weak self] in self?.shared.append($0.links) }
    controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: false)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    self.controller = controller
    return (controller, nodes)
  }

  private var copied: String? { board.string(forType: .string) }

  private func savedAddress(_ node: NodeID) -> String? {
    guard case .tab(_, let url, _)? = sidebar.node(node) else { return nil }
    return url.absoluteString
  }

  // MARK: Edit menu and shortcuts

  /// The open page's address, in all three forms; the toast does not speak of trackers, for none was dropped.
  func testCopyURLAndItsFormsLeaveTheLoginOut() throws {
    let (controller, nodes) = try show([Self.withPassword])
    controller.activate(node: nodes[0])
    let tab = try XCTUnwrap(controller.engineTab(of: nodes[0]))

    controller.copyCurrentURL(nil)
    XCTAssertEqual(copied, "https://example.com/a?mail=x@example.org")
    XCTAssertEqual(controller.toasts.current?.text, "Copied Current URL")
    controller.copyCurrentURLAsMarkdown(nil)
    XCTAssertEqual(copied?.hasSuffix("](https://example.com/a?mail=x@example.org)"), true, copied ?? "nothing")
    controller.copyCurrentURLAsQuote(nil)
    XCTAssertEqual(copied?.hasSuffix("](https://example.com/a?mail=x@example.org)"), true, copied ?? "nothing")

    XCTAssertEqual(savedAddress(nodes[0]), Self.withPassword, "the saved address keeps the login")
    XCTAssertEqual(engine.snapshot(of: tab)?.url?.absoluteString, Self.withPassword, "and the page was opened with it")
  }

  func testCopyURLOfSeveralTabsLeavesEachLoginOut() throws {
    let (controller, nodes) = try show([Self.withPassword, Self.withName, Self.plain])
    controller.activate(node: nodes[0])
    let outline = try XCTUnwrap(controller.sidebarController.currentPage?.outlineController)
    outline.handleClick(row: outline.row(for: nodes[2]), modifiers: [.shift])

    controller.copyCurrentURL(nil)

    XCTAssertEqual(copied?.split(separator: "\n").map(String.init).sorted(),
                   [Self.plain, "https://example.com/a?mail=x@example.org", "https://example.com/b"])
  }

  func testTheLinkToSelectedTextLeavesTheLoginOut() throws {
    let (controller, nodes) = try show([Self.withName])
    controller.activate(node: nodes[0])
    engine.setSelectedText(try XCTUnwrap(controller.engineTab(of: nodes[0])), "quick brown fox")

    controller.copyCurrentURL(nil)
    controller.toasts.performActionForTesting()

    XCTAssertEqual(copied, "https://example.com/b#:~:text=quick%20brown%20fox")
  }

  func testCopyURLInAPeekLeavesTheLoginOut() throws {
    let (controller, nodes) = try show([Self.plain])
    controller.activate(node: nodes[0])
    controller.peek.open(try XCTUnwrap(URL(string: Self.withPassword)),
                         from: try XCTUnwrap(controller.engineTab(of: nodes[0])))
    XCTAssertTrue(controller.peek.isOpen)

    controller.copyCurrentURL(nil)

    XCTAssertEqual(copied, "https://example.com/a?mail=x@example.org")
  }

  /// Pasting opens a page, so the login in a pasted address is kept.
  func testPasteURLAsNewTabKeepsTheLogin() throws {
    let (controller, nodes) = try show([Self.plain])
    controller.activate(node: nodes[0])
    board.clearContents()
    board.setString(Self.withPassword, forType: .string)

    controller.pasteURLAsNewTab(nil)

    let node = try XCTUnwrap(controller.currentNode)
    XCTAssertNotEqual(node, nodes[0])
    XCTAssertEqual(savedAddress(node), Self.withPassword)
  }

  // MARK: Sidebar menus

  /// Saved addresses (no page is open) and an open page's address, plain and as Markdown.
  func testSidebarCopyLinksLeaveTheLoginOut() throws {
    let (controller, nodes) = try show([Self.withPassword, Self.withName, Self.plain])

    controller.copyLinks(nodes, markdown: false)
    XCTAssertEqual(copied, "https://example.com/a?mail=x@example.org\nhttps://example.com/b\n\(Self.plain)")
    controller.copyLinks(nodes, markdown: true)
    XCTAssertEqual(copied, "[T0](https://example.com/a?mail=x@example.org)\n[T1](https://example.com/b)\n[T2](\(Self.plain))")
    XCTAssertEqual(nodes.map(savedAddress), [Self.withPassword, Self.withName, Self.plain])

    controller.activate(node: nodes[2])
    let tab = try XCTUnwrap(controller.engineTab(of: nodes[2]))
    engine.navigate(tab, to: try XCTUnwrap(URL(string: "https://me:secret@example.com/now")))
    controller.copyLinks([nodes[2]], markdown: false)
    XCTAssertEqual(copied, "https://example.com/now")
  }

  func testShareLeavesTheLoginOut() throws {
    let (controller, nodes) = try show([Self.withPassword, Self.withName, Self.plain])
    controller.activate(node: nodes[2])
    let tab = try XCTUnwrap(controller.engineTab(of: nodes[2]))
    engine.navigate(tab, to: try XCTUnwrap(URL(string: "https://me:secret@example.com/now")))

    controller.share(nodes)

    XCTAssertEqual(shared.map { $0.map(\.absoluteString) },
                   [["https://example.com/a?mail=x@example.org", "https://example.com/b", "https://example.com/now"]])
    XCTAssertEqual(savedAddress(nodes[0]), Self.withPassword)
  }

  // MARK: Little Arkt

  func testLittleArktCopyLinkLeavesTheLoginOut() throws {
    let set = ShellWindowSet(engine: engine, sidebar: sidebar, hostLookup: { [engine] in engine.host(of: $0) })
    defer { set.closeAllForTesting() }
    set.littleArktReduceMotion = { true }
    engine.windowHostProvider = { [weak set] request in
      guard let set else { preconditionFailure("the set outlives the test") }
      return set.host(for: request)
    }
    let little = set.openLittleArkt(url: try XCTUnwrap(URL(string: Self.withPassword)))
    self.little = little
    little.finishMotion()
    little.pasteboard = board

    little.copyLink(nil)

    XCTAssertEqual(copied, "https://example.com/a?mail=x@example.org")
    let tab = try XCTUnwrap(little.shownTab)
    XCTAssertEqual(engine.snapshot(of: tab)?.url?.absoluteString, Self.withPassword, "the page keeps the login")
  }
}
