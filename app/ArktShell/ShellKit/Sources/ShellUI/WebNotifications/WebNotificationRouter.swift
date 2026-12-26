import AppKit
import EngineAPI

/// Shows the tab that sent a clicked web notification (#627, BH-194): in its window, Space and split. The engine draws
/// the notifications. This remembers where each one came from while it stands in Notification Center, because its page
/// can be closed, parked or archived before the click.
@MainActor
final class WebNotificationRouter: WebNotificationShell {
  /// Where a live tab is.
  private enum Place {
    case row(NodeID, ShellWindowController)
    /// `source` is the page under it.
    case peek(source: TabID, ShellWindowController)
    case privatePage(TabID, ShellWindowController)
    case littleArkt(LittleArktWindowController)
  }

  private struct Sender {
    var row: NodeID?
    var space: SpaceID?
    /// Only for a private page: the window its site may open in again.
    weak var privateWindow: ShellWindowController?
    var isPrivate = false
  }

  private let notifications: any EngineWebNotifications
  private weak var windows: ShellWindowSet?
  private var senders: [WebNotificationID: Sender] = [:]
  private var closeObserver: (any NSObjectProtocol)?

  /// Brings a window to the front of everything, also out of the Dock and from a hidden app. Tests replace it.
  var bringForward: @MainActor (NSWindow) -> Void = { window in
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
    NSApp.activate()
  }

  init(notifications: any EngineWebNotifications, windows: ShellWindowSet) {
    self.notifications = notifications
    self.windows = windows
    closeObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification, object: nil, queue: nil
    ) { [weak self] note in
      let window = note.object as? NSWindow
      MainActor.assumeIsolated { self?.windowWillClose(window) }
    }
    notifications.shown.forEach(notificationShown)
    notifications.shell = self                         // last: a click that waited comes now
  }

  isolated deinit {
    if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
  }

  /// How many notifications it remembers (tests).
  var rememberedCount: Int { senders.count }

  // MARK: The engine's reports

  func notificationShown(_ notification: WebNotification) {
    let place = notification.tab.flatMap(place(of:))
    // Its window closed while the page still asked: nothing of it may stay behind.
    if notification.isPrivate, place == nil { return notifications.close(notification.id) }
    var sender = Sender(isPrivate: notification.isPrivate)
    switch place {
    case .row(let node, _):
      sender.row = node
      sender.space = windows?.sidebar.spaceID(containing: node)
    case .peek(_, let window), .privatePage(_, let window):
      sender.isPrivate = sender.isPrivate || window.isPrivateWindow
      if sender.isPrivate { sender.privateWindow = window } else { sender.space = window.currentSpace }
    case .littleArkt(let little):
      sender.isPrivate = sender.isPrivate || little.isPrivate
    case nil:
      break
    }
    senders[notification.id] = sender
  }

  func notificationClosed(_ id: WebNotificationID) { senders[id] = nil }

  func notificationClicked(_ notification: WebNotification) -> Bool {
    if let place = notification.tab.flatMap(place(of:)) {
      show(place)
      return true
    }
    let sender = senders[notification.id]
    let url = Self.opens(notification.url) ? notification.url : nil
    if notification.isPrivate || sender?.isPrivate == true {
      // Its window or nothing: a private page never opens in another one.
      if let window = sender?.privateWindow, !window.isClosed, let url {
        window.openPrivately(url, inNewPage: true)
        front(window)
      }
      return true
    }
    // An unloaded, parked or pinned row loads its page again. After a restart only the address can name the row.
    if let row = sender?.row ?? url.flatMap(row(at:)), let window = windows?.showInRegularWindow(row) {
      window.revealInSidebar(row)
      front(window)
      return true
    }
    if let url { openInToday(url, space: sender?.space) }
    return true
  }

  // MARK: Finding the tab

  private func place(of tab: TabID) -> Place? {
    for window in windows?.controllers ?? [] {
      if let node = window.nodeByTab[tab] { return .row(node, window) }
      if window.privateTabs.contains(tab) { return .privatePage(tab, window) }
      if let source = window.peek.source(ofPeek: tab) { return .peek(source: source, window) }
    }
    return windows?.littleArkts.first { $0.shownTab == tab }.map(Place.littleArkt)
  }

  /// The row with exactly this address, a Favorite first, then in the order of the Spaces.
  private func row(at url: URL) -> NodeID? {
    guard let sidebar = windows?.sidebar else { return nil }
    func find(in location: SidebarLocation) -> NodeID? {
      for node in sidebar.children(of: location) {
        switch sidebar.node(node) {
        case .tab(_, url, _)?: return node
        case .folder?: if let found = find(in: .folder(node)) { return found }
        case .split?: if let found = find(in: .split(node)) { return found }
        case .tab?, nil: break
        }
      }
      return nil
    }
    let spaces = sidebar.spaceOrder
    var profiles: [String] = []
    for profile in spaces.compactMap({ sidebar.space($0)?.profile }) where !profiles.contains(profile) {
      profiles.append(profile)
    }
    let locations = profiles.map(SidebarLocation.favorites(profile:)) + spaces.flatMap { [.pinned($0), .today($0)] }
    return locations.lazy.compactMap(find).first
  }

  private static func opens(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") }

  // MARK: Showing it

  private func show(_ place: Place) {
    switch place {
    case .row(let node, let window):
      window.activateByKeyboard(node)
      front(window)
    case .peek(let source, let window):
      if let node = window.nodeByTab[source] {
        window.activateByKeyboard(node)                // its Peek comes back with it
      } else {
        window.selectPrivatePage(source)
      }
      front(window)
    case .privatePage(let tab, let window):
      window.selectPrivatePage(tab)
      front(window)
    case .littleArkt(let little):
      bringForward(little.window)
    }
  }

  /// The archived or closed page's site as a Today tab, in the Space it came from while that is there.
  private func openInToday(_ url: URL, space: SpaceID?) {
    guard let windows else { return }
    let window = windows.primaryRegular ?? windows.openWindow(opensFirstTab: false)
    if let space, windows.sidebar.space(space) != nil { window.sidebarController.showSpace(space) }
    window.openInNewTab(url)
    front(window)
  }

  private func front(_ controller: ShellWindowController) {
    if let window = controller.window { bringForward(window) }
  }

  // MARK: Private windows

  /// Nothing of a private window stays in Notification Center.
  private func windowWillClose(_ window: NSWindow?) {
    guard let window else { return }
    let left = senders.filter { $0.value.privateWindow?.window === window }.map(\.key)
    left.forEach(notifications.close)
  }
}
