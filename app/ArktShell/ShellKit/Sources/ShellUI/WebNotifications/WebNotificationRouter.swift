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
    // Its own profile, whichever a window shows: the window goes to a Space of it and opens it when its page needs it
    // (#101). Without a Space, or while it is being deleted, the engine opens the site.
    let shown = shownProfile, profile = notification.profile?.rawValue ?? shown
    guard profile == shown || !spaces(of: profile).isEmpty && windows?.profilesBeingDeleted.contains(profile) == false
    else { return url == nil }
    // An unloaded, parked or pinned row loads its page again, unless it moved to another profile. After a restart, or
    // when the row is archived, only the address can name one.
    let kept = sender?.row.flatMap { self.profile(of: $0) == profile ? $0 : nil }
    if let row = kept ?? url.flatMap({ row(at: $0, in: profile) }),
       let window = windows?.showInRegularWindow(row) {
      window.revealInSidebar(row)
      front(window)
      return true
    }
    guard let url else { return true }
    openInToday(url, space: sender?.space, profile: profile)
    return true
  }

  // MARK: Private or not

  /// Both have to say so: the engine's mark, and for a tab of this run what the shell saw itself.
  private func isProvenNormal(_ notification: WebNotification) -> Bool {
    notification.isPrivate == false && notification.tab.map { wasPrivate[$0] == false } ?? true
  }

  private func noteWindow(of tab: TabID) {
    guard wasPrivate[tab] != true, let windows, let id = windows.engine.snapshot(of: tab)?.window else { return }
    if let window = windows.controllers.first(where: { $0.engineWindows.contains(id) }) {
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

  /// The profile of the window a click would use, for an engine that names none: the most recent regular one's.
  private var shownProfile: String { windows?.primaryRegular?.sidebarController.profile ?? "default" }

  /// The profile whose Space or Favorites hold the row; nil for a row that is gone.
  private func profile(of row: NodeID) -> String? {
    guard let sidebar = windows?.sidebar, sidebar.node(row) != nil else { return nil }
    if case .favorites(let profile)? = sidebar.section(containing: row) { return profile }
    return sidebar.spaceID(containing: row).flatMap { sidebar.space($0)?.profile }
  }

  /// The Spaces of the profile, in sidebar order.
  private func spaces(of profile: String) -> [SpaceID] {
    guard let sidebar = windows?.sidebar else { return [] }
    return sidebar.spaceOrder.filter { sidebar.space($0)?.profile == profile }
  }

  /// The row of the profile with exactly this address, a Favorite first, then in the order of the Spaces.
  private func row(at url: URL, in profile: String) -> NodeID? {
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
    var locations = [SidebarLocation.favorites(profile: profile)]
    for space in spaces(of: profile) { locations += [.pinned(space), .today(space)] }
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

  /// The archived or closed page's site as a Today tab, in the Space it came from while that is there and still of
  /// this profile, else in the one shown, or the one this profile showed last.
  private func openInToday(_ url: URL, space: SpaceID?, profile: String) {
    guard let windows else { return }
    let window = windows.primaryRegular ?? windows.openWindow(opensFirstTab: false)
    let sidebar = window.sidebarController
    if let space, spaces(of: profile).contains(space) {
      sidebar.showSpace(space)
    } else if sidebar.profile != profile, let home = sidebar.space(for: profile) {
      sidebar.showSpace(home)
    }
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
    let isLast = !hasPrivateWindow(besides: window)
    let left = senders.filter {
      $0.value.privateWindow === window || $0.value.isPrivate && $0.value.privateWindow == nil && isLast
    }.map(\.key)
    left.forEach(notifications.close)
  }
}
