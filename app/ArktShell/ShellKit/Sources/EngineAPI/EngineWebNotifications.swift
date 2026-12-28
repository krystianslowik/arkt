import Foundation

/// One notification for as long as it stands in Notification Center. A page that shows another with the same tag
/// replaces it: the id stays.
public struct WebNotificationID: Hashable, Sendable {
  public let rawValue: String
  public init(_ rawValue: String) { self.rawValue = rawValue }
}

/// Who shows a notification: a page, or a service worker by itself (a push message, with or without an open page). One
/// a page shows through its worker (`registration.showNotification`) is a worker's too, with the page's tab.
public enum WebNotificationSource: Equatable, Sendable { case page, serviceWorker }

/// A notification a page asked the engine to show (#627). The engine draws it, with the site's name as its own line;
/// the shell only finds the tab again. Nothing here is the page's text, so no page can pass for another site.
public struct WebNotification: Equatable, Sendable {
  public let id: WebNotificationID
  /// The tab whose page asked. It may be gone by now. Nil after a restart, and for a worker without one.
  public let tab: TabID?
  /// The site that asked, from the origin the engine checked, never from the page.
  public let host: String
  /// What to open when the tab is gone: the page's address when the engine still knows it, else its site.
  public let url: URL
  /// The engine profile it came from; nil from an engine with only one. Two profiles never replace each other's.
  public let profile: EngineProfileID?
  /// The shell's word for the window the page was made in (`EngineWindowHosting.isPrivate`), or true off the record.
  /// The engine takes it when the tab is made and stores it with the notification, so it outlives the tab, the window and
  /// a crash. Nil when nobody told: the shell takes that for private.
  public let isPrivate: Bool?
  public let source: WebNotificationSource

  public init(id: WebNotificationID, tab: TabID?, host: String, url: URL, profile: EngineProfileID? = nil,
              isPrivate: Bool?, source: WebNotificationSource = .page) {
    self.id = id
    self.tab = tab
    self.host = host
    self.url = url
    self.profile = profile
    self.isPrivate = isPrivate
    self.source = source
  }
}

/// The shell's side: it is told what stands in Notification Center, and shows the tab a click belongs to.
@MainActor
public protocol WebNotificationShell: AnyObject {
  /// Shown, or replaced under the same id.
  func notificationShown(_ notification: WebNotification)
  /// Gone: clicked, dismissed, or withdrawn by the page or `close(_:)`.
  func notificationClosed(_ id: WebNotificationID)
  /// The user clicked it. The page gets the click only after this returns, so a tab it opens then stays in front. True:
  /// the shell did what there is to do, and the engine must not open the site itself. False for a page that is gone:
  /// the engine opens the site in the notification's `profile`, never in another one. A worker's click with true does
  /// not go to the worker; with false the worker decides, and what it opens arrives as any tab.
  func notificationClicked(_ notification: WebNotification) -> Bool
}

/// Notifications of pages and service workers (`EngineClient.webNotifications`).
@MainActor
public protocol EngineWebNotifications: AnyObject {
  /// What stands in Notification Center now, the oldest first.
  var shown: [WebNotification] { get }
  /// Held weakly. A click without one, as when it started the app, waits and is delivered once there is one.
  var shell: (any WebNotificationShell)? { get set }
  /// Takes it out of Notification Center. Nothing for an id that is not shown.
  func close(_ id: WebNotificationID)
}

extension EngineClient {
  public var webNotifications: (any EngineWebNotifications)? { nil }
}
