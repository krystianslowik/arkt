import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// #101: with one profile, a window asks the engine for the same things in the same order as before it could hold an
/// engine window per profile. Written against the code from before; the lists must not change.
@MainActor
final class EngineCallOrderTests: XCTestCase {
  private var sets: [ShellWindowSet] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    for set in sets { for controller in set.controllers { controller.close() } }
    for set in sets { set.closeAllForTesting() }
    sets = []
  }

  func testOneProfileKeepsItsCallsAndEvents() throws {
    var world = try EngineWorld.make()
    let second = world.sidebar.addSpace(title: "Second")
    let other = try world.sidebar.addTab(url: EngineWorld.url("s"), title: "S", in: .today(second))
    let engine = InMemoryEngine()
    engine.reportsLeaveSiteDialogs = true
    let log = EngineLog(engine)
    let source = ModelSidebarSource(sidebar: world.sidebar, now: { EngineWorld.now })
    let set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
    sets.append(set)
    let window = set.openWindow(opensFirstTab: false)
    let away = set.openWindow(opensFirstTab: false)
    XCTAssertEqual(log.take(), [], "a window without a page asks for nothing")

    for node in [world.today[0], world.today[1], world.pinned] { window.activate(node: node) }
    XCTAssertEqual(log.take(), [
      "create a window in default", "window 1 opened",
      "create /t0 in window 1", "tab 1 created", "tab 1 active", "activate tab 1",
      "create /t1 in window 1", "tab 2 created", "activate tab 2", "tab 2 active",
      "create /p in window 1", "tab 3 created", "activate tab 3", "tab 3 active",
    ])

    window.activate(node: other)
    window.activate(node: world.pinned)
    XCTAssertEqual(log.take(), [
      "create /s in window 1", "tab 4 created", "activate tab 4", "tab 4 active",
      "activate tab 3", "tab 3 active",
    ], "another Space of the same profile uses the same engine window")

    away.activate(node: world.today[0])
    XCTAssertEqual(log.take(), [
      "create a window in default", "window 2 opened", "move tab 1 to window 2", "tab 1 active", "activate tab 1",
    ])
    window.activate(node: world.today[0])
    XCTAssertEqual(log.take(), [
      "move tab 1 to window 1", "tab 1 active", "window 2 closed: lastTabClosed",
      "activate tab 3", "tab 3 active", "activate tab 1", "tab 1 active",
    ])

    let held = try XCTUnwrap(window.engineTab(of: world.today[0]))
    engine.holdClose(held)
    window.window?.performClose(nil)
    XCTAssertTrue(engine.answerDialog(held, accept: false))
    XCTAssertEqual(log.take(), ["close window 1", "tab 1 asks", "tab 1 stays"])

    window.window?.performClose(nil)
    XCTAssertTrue(engine.answerDialog(held, accept: true))
    XCTAssertEqual(log.take(), [
      "close window 1", "tab 1 asks",
      "tab 2 closed: windowClosing", "tab 3 closed: windowClosing", "tab 4 closed: windowClosing",
      "tab 1 closed: windowClosing", "window 1 closed: userClose",
    ])
    XCTAssertTrue(window.isClosed)
  }
}

/// The client's calls and the engine's answers in one list, windows and tabs named by the order they appear in.
@MainActor
final class EngineLog {
  private var lines: [String] = []
  private var windows: [EngineWindowID] = []
  private var tabs: [TabID] = []
  private var observations: [EngineObservation] = []

  init(_ engine: InMemoryEngine) {
    engine.onClientCall = { [weak self] in self?.add($0) }
    observations = [engine.observe { [weak self] in self?.add($0) },
                    engine.observeWindows { [weak self] in self?.add($0) }]
  }

  /// The lines since the last call.
  func take() -> [String] {
    defer { lines = [] }
    return lines
  }

  private func add(_ call: InMemoryEngine.ClientCall) {
    let line = switch call {
    case .createWindow(let profile): "create a window in \(profile.rawValue)"
    case .closeWindow(let window): "close \(name(window))"
    case .createTab(let url, let window): "create \(url?.path() ?? "a page") in \(window.map(name) ?? "no window")"
    case .duplicateTab(let tab): "duplicate \(name(tab))"
    case .moveTab(let tab, let window): "move \(name(tab)) to \(name(window))"
    case .activateTab(let tab): "activate \(name(tab))"
    case .closeTab(let tab, let mode): "close \(name(tab)): \(mode)"
    case .openProfile(let profile): "open the profile \(profile.rawValue)"
    case .bringToFront(let window): "\(name(window)) to the front"
    case .sendToBack(let window): "\(name(window)) to the back"
    }
    lines.append(line)
  }

  private func add(_ event: EngineEvent) {
    switch event {
    case .tabCreated(let tab): lines.append("\(name(tab)) created")
    case .activeTabChanged(let tab): lines.append("\(name(tab)) active")
    case .tabClosed(let tab, let reason): lines.append("\(name(tab)) closed: \(reason)")
    case .closeCancelled(let tab): lines.append("\(name(tab)) stays")
    case .dialogRequested(let dialog): lines.append("\(name(dialog.tab)) asks")
    default: break
    }
  }

  private func add(_ event: EngineWindowEvent) {
    switch event {
    case .windowOpened(let window): lines.append("\(name(window)) opened")
    case .windowClosed(let window, let reason): lines.append("\(name(window)) closed: \(reason)")
    case .extensionActionsChanged, .exclusiveAccessChanged: break
    }
  }

  private func name(_ window: EngineWindowID) -> String { "window \(Self.number(of: window, in: &windows))" }
  private func name(_ tab: TabID) -> String { "tab \(Self.number(of: tab, in: &tabs))" }

  private static func number<ID: Equatable>(of id: ID, in known: inout [ID]) -> Int {
    if let index = known.firstIndex(of: id) { return index + 1 }
    known.append(id)
    return known.count
  }
}
