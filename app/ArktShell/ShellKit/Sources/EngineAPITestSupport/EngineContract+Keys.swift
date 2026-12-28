import AppKit
import EngineAPI

// MARK: - Rule 40 (#441): shortcuts a page took or left

extension EngineContract {
  @MainActor
  private final class KeyHost: EngineWindowHosting {
    let stub = StubWindowHost()
    var used: [TabID?] = [], unused: [TabID?] = []
    var window: NSWindow { stub.window }
    var cardView: NSView { stub.cardView }
    let isPrivate = false
    var forward: EngineCommandForwarding?
    var onCloseRequested: (@MainActor () -> Void)?
    func claim(_ command: EngineCommand) -> CommandClaim? { nil }
    func perform(_ command: EngineCommand, disposition: EngineDisposition) -> Bool { false }
    func keyDownUsedByPage(_ event: NSEvent, in tab: TabID?) { used.append(tab) }
    func handleUnhandledKeyDown(_ event: NSEvent, in tab: TabID?) -> Bool {
      unused.append(tab)
      return true
    }
  }

  private static func keyDown(_ key: String, code: UInt16, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
    try requireValue(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                      windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: key,
                                      isARepeat: false, keyCode: code), "key event")
  }

  public static func pageShortcutIsReportedOnce(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    guard engine.reportsPageKeys else { throw ContractNotApplicable(driver: "reportsPageKeys") }
    guard let press = h.pressPageKey else { throw ContractNotApplicable(driver: "pressPageKey") }
    let host = KeyHost()
    let window = engine.createWindow(host: host)
    let tab = engine.createTab(url: try h.pageURL("Keys"), in: window)
    try await h.settle(engine, tab)

    let digit = try keyDown("1", code: 18, .control)
    try await press(engine, tab, digit, false)
    try await wait("the key the page left") { host.unused == [tab] }
    try await press(engine, tab, digit, true)
    try await wait("the key the page used") { host.used == [tab] }
    try await press(engine, tab, try keyDown("s", code: 1, .command), true)
    try await wait("the Command key the page used") { host.used == [tab, tab] }
    // Typing is the page's own affair, and a Command key it left goes to the main menu.
    try await press(engine, tab, try keyDown("a", code: 0, []), true)
    try await press(engine, tab, try keyDown("a", code: 0, []), false)
    try await press(engine, tab, try keyDown("s", code: 1, .command), false)
    try await Task.sleep(for: .milliseconds(50))
    try require(host.used.count == 2 && host.unused == [tab], "each press is reported once, typing never")
  }
}
