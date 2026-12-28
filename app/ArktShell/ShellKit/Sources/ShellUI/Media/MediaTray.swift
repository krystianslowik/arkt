import CoreGraphics
import EngineAPI
import Foundation

/// Which pages have a row in the media tray (#117, BH-184), without views. A page gets one while nobody sees it and it
/// plays or uses the camera, the microphone or a shared screen. Paused, it keeps its row only if it played while
/// hidden, so it can go on from there; shown again or done, the row goes. Pages in use come first, then in order of
/// appearance.
struct MediaTray {
  struct Page: Equatable {
    var tab: TabID
    /// On screen in this window: the page, a pane of the shown split, or the open Peek.
    var isShown: Bool
    var use: TabMediaUse
    var state: TabPlayback.State
  }

  private var order: [TabID] = []
  private var playedHidden: Set<TabID> = []

  /// The tabs with a row now, from the state of every page that has any media.
  mutating func update(_ pages: [Page]) -> [TabID] {
    let hidden = pages.filter { !$0.isShown }
    playedHidden.formIntersection(hidden.filter { $0.state != .none }.map(\.tab))
    playedHidden.formUnion(hidden.filter { $0.state == .playing }.map(\.tab))
    let shown = hidden.filter { !$0.use.isEmpty || playedHidden.contains($0.tab) }
    let tabs = Set(shown.map(\.tab))
    order = order.filter(tabs.contains) + shown.map(\.tab).filter { !order.contains($0) }
    let recording = Set(shown.filter { !$0.use.isEmpty }.map(\.tab))
    return order.filter(recording.contains) + order.filter { !recording.contains($0) }
  }
}

/// How many rows the tray draws, and its height.
struct MediaTrayLayout: Equatable {
  static let rowHeight: CGFloat = 34
  /// Between the tray and what is above it.
  static let gap: CGFloat = 6
  /// The tab rows a short sidebar keeps before the tray takes a third row.
  static let keptTabRows = 5

  /// Rows of pages; the rest are behind "3 more".
  var pages: Int
  /// Behind the last row; nil: the tray has no such row.
  var more: Int?
  /// Every page is listed and the last row takes them away again.
  var isExpanded: Bool
  /// The page rows in view; more of them scroll.
  var visiblePages: Int

  var height: CGFloat {
    pages == 0 ? 0 : CGFloat(visiblePages + (more != nil || isExpanded ? 1 : 0)) * Self.rowHeight
  }

  /// `room`: the height that the tab rows and the tray share.
  init(count: Int, expanded: Bool, room: CGFloat) {
    let kept = CGFloat(Self.keptTabRows) * SidebarMetrics.rowPitch
    let limit = room - 3 * Self.rowHeight >= kept ? 3 : 2
    guard count > limit else {
      self.init(pages: count, more: nil, isExpanded: false, visiblePages: count)
      return
    }
    guard expanded else {
      self.init(pages: limit - 1, more: count - limit + 1, isExpanded: false, visiblePages: limit - 1)
      return
    }
    let fitting = Int((room * 0.6 / Self.rowHeight).rounded(.down)) - 1
    self.init(pages: count, more: nil, isExpanded: true, visiblePages: min(count, max(limit - 1, fitting)))
  }

  private init(pages: Int, more: Int?, isExpanded: Bool, visiblePages: Int) {
    self.pages = pages; self.more = more; self.isExpanded = isExpanded; self.visiblePages = visiblePages
  }
}

/// What a tray row shows.
struct MediaTrayRowContent: Equatable {
  var tab: TabID
  var title: String
  var use: TabMediaUse
  var playback: TabPlayback
  var isMuted: Bool

  /// A page that records shows that instead of player buttons, also when it plays.
  var isRecording: Bool { !use.isEmpty }
  var isPlaying: Bool { playback.state == .playing }

  /// A page without a title goes by its host or address, as in the Pages list.
  static func shownTitle(_ title: String, at url: URL?) -> String {
    guard let url else { return title.isEmpty ? "Untitled" : title }
    return title.isEmpty ? HostDisplay.hostOrAddress(url) : HostDisplay.title(title, for: url)
  }

  /// "playing", "paused, muted", "camera in use".
  var spoken: String {
    [use.spoken, isRecording ? nil : isPlaying ? "playing" : "paused", isMuted ? "muted" : nil]
      .compactMap { $0 }.joined(separator: ", ")
  }
}

/// Names of the commands of a page's player, in the tray and the menus.
public enum MediaCopy {
  static let tray = "Media"
  static func playPause(isPlaying: Bool) -> String { isPlaying ? "Pause" : "Play" }
  public static func pictureInPicture(isActive: Bool) -> String {
    isActive ? "Exit Picture in Picture" : "Enter Picture in Picture"
  }
  static func more(_ count: Int) -> String { "\(count) more" }
  static let less = "Show Less"
}
