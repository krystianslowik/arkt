import EngineAPI
import Foundation

/// Makes pages show notifications and the user click them (rule 38, #627).
@MainActor
public struct NotificationDrivers {
  /// The page of the tab shows a notification with this title and tag; returns its id once it is shown.
  public let send: @MainActor (_ engine: any EngineClient, _ tab: TabID, _ title: String, _ tag: String?) async throws
    -> WebNotificationID
  public let click: @MainActor (_ engine: any EngineClient, _ id: WebNotificationID) async throws -> Void
  /// How many clicks the page of the tab got so far.
  public let pageClicks: @MainActor (_ engine: any EngineClient, _ tab: TabID) -> Int

  public init(send: @escaping @MainActor (any EngineClient, TabID, String, String?) async throws -> WebNotificationID,
              click: @escaping @MainActor (any EngineClient, WebNotificationID) async throws -> Void,
              pageClicks: @escaping @MainActor (any EngineClient, TabID) -> Int) {
    self.send = send
    self.click = click
    self.pageClicks = pageClicks
  }
}

// MARK: - Rule 38 (#627): web notifications

extension EngineContract {
  @MainActor
  private final class Shell: WebNotificationShell {
    var shown: [WebNotification] = []
    var closed: [WebNotificationID] = []
    var clicked: [WebNotification] = []
    var takesClicks = true
    var onClick: (@MainActor () -> Void)?
    func notificationShown(_ notification: WebNotification) { shown.append(notification) }
    func notificationClosed(_ id: WebNotificationID) { closed.append(id) }
    func notificationClicked(_ notification: WebNotification) -> Bool {
      clicked.append(notification)
      onClick?()
      return takesClicks
    }
  }

  /// The engine's notifications without those of earlier checks: they outlive their tabs and the engine object, and the
  /// app's runner has one profile for all checks.
  private static func notifications(
    _ h: EngineHarness, _ engine: any EngineClient
  ) async throws -> (any EngineWebNotifications, NotificationDrivers) {
    guard let notifications = engine.webNotifications else { throw ContractNotApplicable(driver: "webNotifications") }
    guard let drivers = h.notifications else { throw ContractNotApplicable(driver: "notifications") }
    let old = notifications.shown.map(\.id)
    if !old.isEmpty {
      let shell = Shell()                        // hears them go, or a check takes these reports for its own
      notifications.shell = shell
      old.forEach(notifications.close)
      try await wait("the earlier notifications to be gone") {
        notifications.shown.isEmpty && Set(shell.closed).isSuperset(of: old)
      }
      notifications.shell = nil
    }
    return (notifications, drivers)
  }

  public static func notificationNamesItsSiteAndLeavesOnce(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let (notifications, drivers) = try await notifications(h, engine)
    let shell = Shell()
    notifications.shell = shell
    let (first, second) = try h.pagesOnTwoHosts()
    let window = engine.createWindow(host: h.makeWindowHost())
    let tabs = [engine.createTab(url: first, in: window), engine.createTab(url: second, in: window)]
    for tab in tabs { try await h.settle(engine, tab) }

    // A page that writes another site's name in its title is still named by its own.
    let a = try await drivers.send(engine, tabs[0], second.host() ?? "", "same")
    let b = try await drivers.send(engine, tabs[1], "Arkt", "same")
    try require(a != b, "two sites with one tag are two notifications")
    try require(notifications.shown.map(\.id) == [a, b], "both are listed, the oldest first")
    try require(notifications.shown.map(\.host) == [first.host(), second.host()], "each names the site that asked")
    try require(notifications.shown.map(\.tab) == tabs, "each names its tab")
    try require(shell.shown == notifications.shown, "each was reported: \(shell.shown)")
    let again = try await drivers.send(engine, tabs[0], "Again", "same")
    try require(again == a && notifications.shown.count == 2, "the same tag on one site replaces")

    notifications.close(a)
    try await wait("\(a) to be gone") { shell.closed == [a] }
    try require(notifications.shown.map(\.id) == [b], "only that one left")
    notifications.close(a)
    try await Task.sleep(for: .milliseconds(50))
    try require(shell.closed == [a], "an id that is not shown reports nothing")
  }

  public static func notificationClickIsTheShellsFirst(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let (notifications, drivers) = try await notifications(h, engine)
    let window = engine.createWindow(host: h.makeWindowHost())
    let tab = engine.createTab(url: try h.pageURL("Sender"), in: window)
    let stays = engine.createTab(url: try h.pageURL("Stays"), in: window)
    for id in [tab, stays] { try await h.settle(engine, id) }

    // The click that starts the app comes before the shell is there.
    let early = try await drivers.send(engine, tab, "Early", nil)
    try await drivers.click(engine, early)
    let shell = Shell()
    var clicksBefore: [Int] = []
    shell.onClick = { clicksBefore.append(drivers.pageClicks(engine, tab)) }
    notifications.shell = shell
    try await wait("the click that waited") { shell.clicked.map(\.id) == [early] }
    try require(shell.clicked.last?.tab == tab, "the click names the tab that asked")
    try await wait("the clicked one to be gone") { notifications.shown.isEmpty }
    try await wait("the page's click") { drivers.pageClicks(engine, tab) == 1 }
    try require(clicksBefore == [0], "the shell is asked before the page gets the click")

    // Its page is gone: the engine opens the site only when the shell does not, and in the notification's profile (not
    // checked: the harness has one).
    let ids = [try await drivers.send(engine, tab, "One", nil), try await drivers.send(engine, tab, "Two", nil)]
    engine.closeTab(tab, mode: .skipUnloadHandlers)
    try await wait("the close of \(tab)") { !engine.tabIDs.contains(tab) }
    try await drivers.click(engine, ids[0])
    try await wait("the first click") { shell.clicked.count == 2 }
    try await Task.sleep(for: .milliseconds(50))
    try require(engine.tabIDs == [stays], "the shell took it: the engine opens nothing")
    shell.takesClicks = false
    try await drivers.click(engine, ids[1])
    try await wait("the engine's own tab") { engine.tabIDs.count == 2 }
  }

  public static func notificationKeepsItsPrivateMark(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let (notifications, drivers) = try await notifications(h, engine)
    let shell = Shell()
    notifications.shell = shell
    guard let host = h.makeWindowHost() as? StubWindowHost else { throw ContractNotApplicable(driver: "StubWindowHost") }
    host.isPrivate = true
    let hidden = engine.createWindow(host: host), window = engine.createWindow(host: h.makeWindowHost())
    let tabs = [engine.createTab(url: try h.pageURL("Hidden"), in: hidden),
                engine.createTab(url: try h.pageURL("Regular"), in: window)]
    for tab in tabs { try await h.settle(engine, tab) }
    let secret = try await drivers.send(engine, tabs[0], "Hello", nil)
    _ = try await drivers.send(engine, tabs[1], "Hello", nil)
    try require(shell.shown.map(\.isPrivate) == [true, false], "each has its window's mark: \(shell.shown)")
    engine.closeWindow(hidden)
    try await wait("the close of \(hidden)") { !engine.windowIDs.contains(hidden) }
    try require(notifications.shown.first { $0.id == secret }?.isPrivate == true, "the mark outlives the window")
  }
}
