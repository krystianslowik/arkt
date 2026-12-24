import AppKit
import ApplicationServices
import Testing
@testable import ShellUI

/// Get-URL Apple events in front of Chromium's handler (#353). The events are sent within the test process to handlers
/// the test installs; no other app and no engine takes part.
@MainActor
@Suite(.serialized)
struct LinkEventsTests {
  /// Stands for the handler AppKit installed: counts the events that reach it, with their addresses.
  @MainActor private final class Chromium {
    static var received: [[String?]] = []

    static func install() {
      received = []
      let handler: AEEventHandlerUPP = { event, _, context in
        guard let event, context == UnsafeMutableRawPointer(bitPattern: 0x353) else { return OSErr(errAEEventFailed) }
        var copy = AppleEvent()
        AEDuplicateDesc(event, &copy)
        let addresses = LinkEventDecision.addresses(in: NSAppleEventDescriptor(aeDescNoCopy: &copy))
        MainActor.assumeIsolated { Chromium.received.append(addresses) }
        return OSErr(noErr)
      }
      AEInstallEventHandler(AEEventClass(kInternetEventClass), AEEventID(kAEGetURL), handler,
                            UnsafeMutableRawPointer(bitPattern: 0x353), false)
    }

    static func remove() {
      AERemoveEventHandler(AEEventClass(kInternetEventClass), AEEventID(kAEGetURL), nil, false)
    }
  }

  private func send(_ direct: NSAppleEventDescriptor?) throws {
    let event = NSAppleEventDescriptor(eventClass: AEEventClass(kInternetEventClass), eventID: AEEventID(kAEGetURL),
                                       targetDescriptor: .currentProcess(), returnID: AEReturnID(kAutoGenerateReturnID),
                                       transactionID: AETransactionID(kAnyTransactionID))
    if let direct { event.setParam(direct, forKeyword: keyDirectObject) }
    _ = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 5)
  }

  private func list(_ items: [String]) -> NSAppleEventDescriptor {
    let list = NSAppleEventDescriptor.list()
    for (index, item) in items.enumerated() { list.insert(NSAppleEventDescriptor(string: item), at: index + 1) }
    return list
  }

  @Test func webLinksAreTakenAndEverythingElseIsPassedOnOnce() throws {
    Chromium.install()
    defer { Chromium.remove() }
    var opened: [[String]] = []
    let setting = AppSettings.ephemeral()
    let events = LinkEvents(shell: { .ready },
                            takes: { setting.opensLinksInLittleArkt && LittleArktRouting.isWebLink($0) },
                            open: { opened.append($0.map(\.absoluteString)) })
    #expect(events.install())
    defer { events.uninstall() }

    try send(NSAppleEventDescriptor(string: "https://example.com/a"))
    try send(list(["https://example.com/a", "http://example.com/b"]))
    #expect(opened == [["https://example.com/a"], ["https://example.com/a", "http://example.com/b"]])
    #expect(Chromium.received.isEmpty, "a taken link is not opened twice")

    try send(NSAppleEventDescriptor(string: "file:///tmp/a.html"))
    try send(list(["https://example.com/a", "file:///tmp/a.html"]))
    try send(nil)
    setting.opensLinksInLittleArkt = false
    try send(NSAppleEventDescriptor(string: "https://example.com/off"))
    #expect(opened.count == 2)
    #expect(Chromium.received == [["file:///tmp/a.html"], ["https://example.com/a", "file:///tmp/a.html"], [],
                                  ["https://example.com/off"]])
  }

  @Test func installingTwiceStillPassesOnOnceAndUninstallPutsTheHandlerBack() throws {
    Chromium.install()
    defer { Chromium.remove() }
    var opened = 0
    let events = LinkEvents(shell: { .ready }, takes: { _ in true }, open: { _ in opened += 1 })
    #expect(events.install())
    #expect(events.install())
    try send(NSAppleEventDescriptor(string: "https://example.com/a"))
    #expect(opened == 1)

    events.uninstall()
    try send(NSAppleEventDescriptor(string: "https://example.com/b"))
    #expect(opened == 1)
    #expect(Chromium.received == [["https://example.com/b"]])
  }

  @Test func withoutAHandlerToPassOnToNothingIsInstalled() {
    Chromium.remove()
    let events = LinkEvents(shell: { .ready }, takes: { _ in true }, open: { _ in })
    #expect(!events.install())
    var handler: AEEventHandlerUPP?
    var context: UnsafeMutableRawPointer?
    #expect(AEGetEventHandler(AEEventClass(kInternetEventClass), AEEventID(kAEGetURL), &handler, &context, false)
            != noErr)
  }

  @Test func anAddressThatCannotBeReadIsPassedOn() {
    let all: @MainActor (URL) -> Bool = { _ in true }
    #expect(LinkEventDecision.decide(addresses: [], shell: .ready, takes: all) == .passOn)
    #expect(LinkEventDecision.decide(addresses: [nil], shell: .ready, takes: all) == .passOn)
    #expect(LinkEventDecision.decide(addresses: [""], shell: .ready, takes: all) == .passOn)
    #expect(LinkEventDecision.decide(addresses: ["https://example.com/", nil], shell: .ready, takes: all) == .passOn)
  }

  /// The app's handler is set through `NSAppleEventManager` (AppKit, Chromium), not with the C call the tests
  /// above use.
  @MainActor private final class AppHandler: NSObject {
    var received: [String?] = []
    var hadCurrentEvent: [Bool] = []

    @objc func getURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
      received += LinkEventDecision.addresses(in: event)
      hadCurrentEvent.append(NSAppleEventManager.shared().currentAppleEvent != nil)
    }
  }

  @Test func aHandlerSetThroughTheEventManagerIsFoundAndGetsWhatIsPassedOn() throws {
    let manager = NSAppleEventManager.shared()
    let app = AppHandler()
    manager.setEventHandler(app, andSelector: #selector(AppHandler.getURL(_:reply:)),
                            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    defer { manager.removeEventHandler(forEventClass: AEEventClass(kInternetEventClass),
                                       andEventID: AEEventID(kAEGetURL)) }
    try send(NSAppleEventDescriptor(string: "https://example.com/before"))
    try #require(app.received == ["https://example.com/before"], "the handler works without LinkEvents")

    var opened: [String] = []
    let events = LinkEvents(shell: { .ready }, takes: { LittleArktRouting.isWebLink($0) },
                            open: { opened += $0.map(\.absoluteString) })
    #expect(events.install())
    try send(NSAppleEventDescriptor(string: "https://example.com/taken"))
    #expect(opened == ["https://example.com/taken"])
    #expect(app.received == ["https://example.com/before"])
    try send(NSAppleEventDescriptor(string: "file:///tmp/a.html"))
    #expect(app.received == ["https://example.com/before", "file:///tmp/a.html"])

    events.uninstall()
    try send(NSAppleEventDescriptor(string: "https://example.com/after"))
    #expect(app.received == ["https://example.com/before", "file:///tmp/a.html", "https://example.com/after"])
    #expect(opened.count == 1)
    #expect(app.hadCurrentEvent == [true, true, true], "Chromium's side reads the current event")
  }

  @Test func beforeTheShellIsReadyAndDuringAQuitEventsArePassedOn() throws {
    Chromium.install()
    defer { Chromium.remove() }
    var state = [LinkEvents.Shell.notReady, .ready, .quitting]
    var opened: [String] = []
    let events = LinkEvents(shell: { state.removeFirst() }, takes: { _ in true },
                            open: { opened += $0.map(\.absoluteString) })
    #expect(events.install())
    defer { events.uninstall() }
    for name in ["early", "ready", "quit"] { try send(NSAppleEventDescriptor(string: "https://example.com/\(name)")) }
    #expect(opened == ["https://example.com/ready"])
    #expect(Chromium.received == [["https://example.com/early"], ["https://example.com/quit"]])
  }

  @Test func onlyWebLinksCount() throws {
    for address in ["mailto:a@example.com", "arkt://settings", "chrome://settings", "javascript:alert(1)",
                    "example.com"] {
      let decision = LinkEventDecision.decide(addresses: [address], shell: .ready,
                                              takes: { LittleArktRouting.isWebLink($0) })
      #expect(decision == .passOn, "\(address)")
    }
  }
}
