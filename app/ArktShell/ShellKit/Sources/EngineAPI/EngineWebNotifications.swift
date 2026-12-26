import Foundation

/// One notification for as long as it stands in Notification Center. A page that shows another with the same tag
/// replaces it: the id stays.
public struct WebNotificationID: Hashable, Sendable {
  public let rawValue: String
  public init(_ rawValue: String) { self.rawValue = rawValue }
}

/// A notification a page asked the engine to show (#627). The engine draws it, with the site's name as its own line;
/// the shell only finds the tab again. Nothing here is the page's text, so no page can pass for another site.
public struct WebNotification: Equatable, Sendable {
  public let id: WebNotificationID
  /// The tab whose page asked. It may be gone by now, and is nil after a restart.
  public let tab: TabID?
  /// The site that asked, from the origin the engine checked, never from the page.
  public let host: String
  /// What to open when the tab is gone: the page's address when the engine still knows it, else its site.
  public let url: URL
  /// The page is off the record.
  public let isPrivate: Bool

  public init(id: WebNotificationID, tab: TabID?, host: String, url: URL, isPrivate: Bool = false) {
    self.id = id
    self.tab = tab
    self.host = host
    self.url = url
    self.isPrivate = isPrivate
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
  /// the shell did what there is to do, and the engine must not open the site itself.
  func notificationClicked(_ notification: WebNotification) -> Bool
}

/// Notifications of pages (`EngineClient.webNotifications`). A service worker's notification is not one of these: the
/// worker decides what its click does, and what it opens arrives as any tab.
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
