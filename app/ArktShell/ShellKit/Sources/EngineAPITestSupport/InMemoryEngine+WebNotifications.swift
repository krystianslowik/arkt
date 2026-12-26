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
  /// The notifications whose click reached their page, in order.
  public private(set) var clicksInPage: [WebNotificationID] = []
  private weak var engine: InMemoryEngine?
  private var waiting: [WebNotification] = []
  private var lastID = 0
  private var tags: [String: WebNotificationID] = [:]

  public init(of engine: InMemoryEngine) { self.engine = engine }

  /// Test driver: the page of `tab` shows a notification. `title` is the page's own text, which goes nowhere but the
  /// notification itself.
  @discardableResult
  public func send(from tab: TabID, title: String, tag: String? = nil, isPrivate: Bool = false) -> WebNotificationID? {
    guard let url = engine?.snapshot(of: tab)?.url, let host = url.host() else { return nil }
    let key = tag.map { "\(host) \($0)" }
    lastID += 1
    let id = key.flatMap { tags[$0] } ?? WebNotificationID("\(lastID)")
    if let key { tags[key] = id }
    let notification = WebNotification(id: id, tab: tab, host: host, url: url, isPrivate: isPrivate)
    if let index = shown.firstIndex(where: { $0.id == id }) {
      shown[index] = notification
    } else {
      shown.append(notification)
    }
    shell?.notificationShown(notification)
    return id
  }

  /// Test driver: the user clicks it.
  public func click(_ id: WebNotificationID) {
    guard let notification = shown.first(where: { $0.id == id }) else { return }
    waiting.append(notification)
    deliverWaitingClicks()
  }

  /// Test driver: a click on a notification of the run before, whose tab ids mean nothing now.
  public func clickFromBefore(host: String, url: URL) {
    waiting.append(WebNotification(id: WebNotificationID("before"), tab: nil, host: host, url: url))
    deliverWaitingClicks()
  }

  public func close(_ id: WebNotificationID) {
    guard shown.contains(where: { $0.id == id }) else { return }
    shown.removeAll { $0.id == id }
    tags = tags.filter { $0.value != id }
    shell?.notificationClosed(id)
  }

  private func deliverWaitingClicks() {
    guard let shell, let engine else { return }
    let clicks = waiting
    waiting = []
    for click in clicks {
      let isTaken = shell.notificationClicked(click)
      if let tab = click.tab, engine.snapshot(of: tab) != nil {
        clicksInPage.append(click.id)
      } else if !isTaken {
        engine.createTab(url: click.url)
      }
      close(click.id)
    }
  }
}
