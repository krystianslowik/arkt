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

    /// Its window, when that is a private one.
    @MainActor var privateWindow: NSWindow? {
      switch self {
      case .row(_, let shell), .peek(_, let shell), .privatePage(_, let shell):
        shell.isPrivateWindow ? shell.window : nil
      case .littleArkt(let little): little.isPrivate ? little.window : nil
      }
    }
  }

  private struct Sender {
    var row: NodeID?
    var space: SpaceID?
    var isPrivate = false
    /// Only for a private page: the window it leaves with. Nil for a worker's own, which leaves with the last one.
    weak var privateWindow: NSWindow?
  }

  private let notifications: any EngineWebNotifications
  private weak var windows: ShellWindowSet?
  private var senders: [WebNotificationID: Sender] = [:]
  /// Whether each tab of this run was ever in a private window. The shell's own word: a notification can be told after
  /// its tab or window went, and then no window is left to ask.
  private var wasPrivate: [TabID: Bool] = [:]
  private var tabs: EngineObservation?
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
    windows.engine.tabIDs.forEach { noteWindow(of: $0) }
    tabs = windows.engine.observe { [weak self] event in
      switch event {
      case .tabCreated(let tab), .urlChanged(let tab, _), .loadingChanged(let tab, _), .activeTabChanged(let tab):
        self?.noteWindow(of: tab)
      default: break
      }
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
    let id = notification.id
    guard let place = notification.tab.flatMap(place(of:)) else {
      if isProvenNormal(notification) {
        if senders[id] == nil { senders[id] = Sender() }        // else what its earlier version had, a private one too
      } else if notification.source == .serviceWorker, notification.tab == nil, notification.isPrivate == true,
                hasPrivateWindow() {
        senders[id] = Sender(isPrivate: true)
      } else {
        notifications.close(id)
      }
      return
    }
    if let window = place.privateWindow {
      senders[id] = Sender(isPrivate: true, privateWindow: window)
      return
    }
    var sender = Sender(isPrivate: notification.isPrivate == true)
    switch place {
    case .row(let node, _): (sender.row, sender.space) = (node, space(of: node))
    case .peek(let source, let window): sender.space = window.nodeByTab[source].flatMap(space(of:))
    case .privatePage, .littleArkt: break
    }
    senders[id] = sender
  }

  func notificationClosed(_ id: WebNotificationID) { senders[id] = nil }

  func notificationClicked(_ notification: WebNotification) -> Bool {
    let sender = senders[notification.id]
    let isPrivate = notification.isPrivate == true || sender?.isPrivate ?? !isProvenNormal(notification)
    if notification.source == .serviceWorker, !isPrivate { return false }        // the worker decides
    if let place = notification.tab.flatMap(place(of:)) {
      show(place)
      return true
    }
    let url = Self.opens(notification.url) ? notification.url : nil
    if isPrivate {
      // Its window or nothing: a private page never opens in another one.
      if let own = sender?.privateWindow, let url,
         let window = windows?.controllers.first(where: { $0.window === own }) {
        window.openPrivately(url, inNewPage: true)
        front(window)
      }
      return true
    }
    // An unloaded, parked or pinned row loads its page again. After a restart, or when the row is archived, only the
    // address can name one.
    let kept = sender?.row.flatMap { windows?.sidebar.node($0) == nil ? nil : $0 }
    if let row = kept ?? url.flatMap({ row(at: $0, in: notification.profile) }),
       let window = windows?.showInRegularWindow(row) {
      window.revealInSidebar(row)
      front(window)
      return true
    }
    guard let url else { return true }
    return openInToday(url, space: sender?.space, profile: notification.profile)
  }

  // MARK: Private or not

  /// Both have to say so: the engine's mark, and for a tab of this run what the shell saw itself.
  private func isProvenNormal(_ notification: WebNotification) -> Bool {
    notification.isPrivate == false && notification.tab.map { wasPrivate[$0] == false } ?? true
  }

  private func noteWindow(of tab: TabID) {
    guard wasPrivate[tab] != true, let windows, let id = windows.engine.snapshot(of: tab)?.window else { return }
    if let window = windows.controllers.first(where: { $0.engineWindow == id }) {
      wasPrivate[tab] = window.isPrivateWindow
    } else if let little = windows.littleArkts.first(where: { $0.engineWindow == id }) {
      wasPrivate[tab] = little.isPrivate
    }
  }

  private func hasPrivateWindow(besides closing: NSWindow? = nil) -> Bool {
    guard let windows else { return false }
    return windows.controllers.contains { $0.isPrivateWindow && $0.window !== closing }
      || windows.littleArkts.contains { $0.isPrivate && $0.window !== closing }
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

  private func space(of row: NodeID) -> SpaceID? { windows?.sidebar.spaceID(containing: row) }

  /// The row of the profile with exactly this address, a Favorite first, then in the order of the Spaces. Nil searches
  /// all: the engine has only one profile.
  private func row(at url: URL, in profile: EngineProfileID?) -> NodeID? {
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
    let spaces = sidebar.spaceOrder.filter { profile == nil || sidebar.space($0)?.profile == profile?.rawValue }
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

  /// The archived or closed page's site as a Today tab, in the Space it came from while that is there, else in one of
  /// its profile. False without a tab when the window cannot show a Space of that profile, as before #101: the engine
  /// then opens the site in the right profile, and the shell never in a wrong one.
  private func openInToday(_ url: URL, space: SpaceID?, profile: EngineProfileID?) -> Bool {
    guard let windows else { return false }
    let window = windows.primaryRegular ?? windows.openWindow(opensFirstTab: false)
    let sidebar = windows.sidebar
    if let space, sidebar.space(space) != nil {
      window.sidebarController.showSpace(space)
    } else if let profile, window.currentSpace.flatMap({ sidebar.space($0)?.profile }) != profile.rawValue,
              let own = sidebar.spaceOrder.first(where: { sidebar.space($0)?.profile == profile.rawValue }) {
      window.sidebarController.showSpace(own)
    }
    if let profile, window.currentSpace.flatMap({ sidebar.space($0)?.profile }) != profile.rawValue { return false }
    window.openInNewTab(url)
    front(window)
    return true
  }

  private func front(_ controller: ShellWindowController) {
    if let window = controller.window { bringForward(window) }
  }

  // MARK: Private windows

  /// Nothing of a private window stays in Notification Center.
  private func windowWillClose(_ window: NSWindow?) {
    guard let window else { return }
    let isLast = !hasPrivateWindow(besides: window)
    let left = senders.filter {
      $0.value.privateWindow === window || $0.value.isPrivate && $0.value.privateWindow == nil && isLast
    }.map(\.key)
    left.forEach(notifications.close)
  }
}
