import EngineAPI
import Foundation

/// Notifications without Notification Center (#627). Tests give it to an engine's `webNotifications`; no engine has one
/// by itself.
@MainActor
public final class InMemoryWebNotifications: EngineWebNotifications {
  public private(set) var shown: [WebNotification] = []
  public weak var shell: (any WebNotificationShell)? {
    didSet { deliverWaitingClicks() }
  }
  /// The notifications whose click reached their page or worker, in order.
  public private(set) var clicksInPage: [WebNotification] = []
  /// The notifications whose site the engine opened itself, in order. This engine has one profile, so the tab opens in
  /// that; a test reads here which one was asked for.
  public private(set) var sitesOpened: [WebNotification] = []
  /// True: the shell hears of a new notification only once this is false again, as when an engine tells it a turn late.
  public var holdsReports = false {
    didSet {
      guard !holdsReports else { return }
      let late = held
      held = []
      late.forEach { shell?.notificationShown($0) }
    }
  }
  private var held: [WebNotification] = []
  private weak var engine: InMemoryEngine?
  private var waiting: [WebNotification] = []
  private var lastID = 0
  private var tags: [[String]: WebNotificationID] = [:]

  public init(of engine: InMemoryEngine) { self.engine = engine }

  /// Test driver: the page of `tab` shows a notification. `title` is the page's own text, which goes nowhere but the
  /// notification itself. The private mark is the window's; `mark` replaces it with what a wrong engine would say.
  @discardableResult
  public func send(from tab: TabID, title: String, tag: String? = nil, profile: EngineProfileID? = nil,
                   source: WebNotificationSource = .page, mark: Bool?? = nil) -> WebNotificationID? {
    guard let engine, let snapshot = engine.snapshot(of: tab), let url = snapshot.url, let host = url.host() else {
      return nil
    }
    let window = snapshot.window.flatMap { engine.host(of: $0) }
    return show(tab: tab, host: host, url: url, tag: tag, profile: profile, source: source,
                isPrivate: mark ?? window?.isPrivate)
  }

  /// Test driver: a worker shows one by itself, or one still stands from the run before. Neither has a tab.
  @discardableResult
  public func show(url: URL, profile: EngineProfileID? = nil, source: WebNotificationSource = .page,
                   isPrivate: Bool?) -> WebNotificationID {
    show(tab: nil, host: url.host() ?? "", url: url, tag: nil, profile: profile, source: source, isPrivate: isPrivate)
  }

  private func show(tab: TabID?, host: String, url: URL, tag: String?, profile: EngineProfileID?,
                    source: WebNotificationSource, isPrivate: Bool?) -> WebNotificationID {
    let key = tag.map { [profile?.rawValue ?? "", host, $0] }
    lastID += 1
    let id = key.flatMap { tags[$0] } ?? WebNotificationID("\(lastID)")
    if let key { tags[key] = id }
    let notification = WebNotification(id: id, tab: tab, host: host, url: url, profile: profile, isPrivate: isPrivate,
                                       source: source)
    if let index = shown.firstIndex(where: { $0.id == id }) {
      shown[index] = notification
    } else {
      shown.append(notification)
    }
    if holdsReports { held.append(notification) } else { shell?.notificationShown(notification) }
    return id
  }

  /// Test driver: the user clicks it.
  public func click(_ id: WebNotificationID) {
    guard let notification = shown.first(where: { $0.id == id }) else { return }
    waiting.append(notification)
    deliverWaitingClicks()
  }

  public func close(_ id: WebNotificationID) {
    guard shown.contains(where: { $0.id == id }) else { return }
    shown.removeAll { $0.id == id }
    held.removeAll { $0.id == id }
    waiting.removeAll { $0.id == id }
    tags = tags.filter { $0.value != id }
    shell?.notificationClosed(id)
  }

  private func deliverWaitingClicks() {
    guard let shell, let engine else { return }
    let clicks = waiting
    waiting = []
    for click in clicks {
      let isTaken = shell.notificationClicked(click)
      if click.source == .serviceWorker {
        if !isTaken { clicksInPage.append(click) }
      } else if let tab = click.tab, engine.snapshot(of: tab) != nil {
        clicksInPage.append(click)
      } else if !isTaken {
        sitesOpened.append(click)
        engine.createTab(url: click.url)
      }
      close(click.id)
    }
  }
}
