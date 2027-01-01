import Archive
import Foundation
import SidebarModel

/// What is on disk when Arkt starts, for the two tests of its start: `StartSpeedTests` in ArktCore (the files) and in
/// ShellKit (the window). Invented data only.
public enum StartData: String, CaseIterable, Sendable {
  /// Someone who moved over from another browser and used Arkt for months.
  case realistic
  /// The first days: one Space.
  case small

  /// Tabs of each Space.
  private var tabs: [Int] {
    switch self {
    case .realistic: [400, 300, 250, 200, 200, 150, 150, 100, 100, 50, 50, 50]
    case .small: [10]
    }
  }

  /// Favorites of each profile; the Spaces take turns with the profiles.
  private var favorites: [Int] {
    switch self {
    case .realistic: [12, 12, 10, 6]
    case .small: [4]
    }
  }

  public var tabCount: Int { tabs.reduce(0, +) }
  public var favoriteCount: Int { favorites.reduce(0, +) }
  public var archivedCount: Int { self == .realistic ? 500 : 5 }
  /// Tabs with a back and forward list of ten pages.
  public var listCount: Int { self == .realistic ? 600 : 4 }

  private static let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

  private static func url(_ index: Int) -> URL {
    URL(string: "https://www.site\(index % 97).example.com/articles/2026/\(index)/a-page-with-a-usual-address?ref=1")!
  }

  private static func title(_ index: Int) -> String {
    "Page \(index) with a title of a usual length - Site \(index % 97)"
  }

  /// Four of ten tabs are pinned, in folders of ten with every fifth inside another one; the others are in Today.
  public func sidebar() throws -> Sidebar {
    var sidebar = Sidebar()
    var index = 0
    func add(_ location: Location) throws {
      index += 1
      try sidebar.addTab(url: Self.url(index), title: Self.title(index), lastActiveAt: Self.start, in: location,
                         createdAt: Self.start)
    }
    let profiles = try favorites.indices.map {
      try $0 == 0 ? Profile.defaultID : sidebar.addProfile(name: "Profile \($0)")
    }
    for (number, count) in tabs.enumerated() {
      let hue = Double(number) / 12
      let colors = [RGBA(red: hue, green: 0.5, blue: 1 - hue), RGBA(red: 0.9, green: hue, blue: 0.4)]
      let space = sidebar.addSpace(title: "Space \(number)", profile: profiles[number % profiles.count],
                                   theme: SpaceTheme(baseColors: colors))
      let pinned = count * 4 / 10
      var folder: NodeID?
      for tab in 0..<pinned {
        if tab % 10 == 0 {
          let parent = tab % 50 == 40 ? folder.map(Location.folder) : nil
          folder = try sidebar.addFolder(title: "Folder \(tab / 10)", in: parent ?? .pinned(space),
                                         createdAt: Self.start)
        }
        try add(folder.map(Location.folder) ?? .pinned(space))
      }
      for _ in pinned..<count { try add(.today(space)) }
    }
    for (profile, count) in zip(profiles, favorites) {
      for _ in 0..<count { try add(.favorites(profile: profile)) }
    }
    return sidebar
  }

  public func archive() -> [ArchivedItem] {
    (0..<archivedCount).map { index in
      let tab = TabItem(url: Self.url(10_000 + index), title: Self.title(10_000 + index), lastActiveAt: Self.start)
      return ArchivedItem(reason: .auto, archivedAt: Self.start + Double(index), source: .littleArc, section: .today,
                          snapshot: NodeSnapshot(id: NodeID(), kind: .tab(tab), createdAt: Self.start, children: []))
    }
  }

  public func tabLists(of sidebar: Sidebar) -> [NodeID: SavedTabHistory] {
    let nodes = sidebar.nodes.values.filter { if case .tab = $0.kind { true } else { false } }.prefix(listCount)
    return Dictionary(uniqueKeysWithValues: nodes.enumerated().compactMap { number, node in
      let entries = (0..<10).map { page in
        SavedTabHistory.Entry(url: Self.url(number * 10 + page), title: Self.title(number * 10 + page))
      }
      return SavedTabHistory(entries: entries, current: 9, changed: Self.start).map { (node.id, $0) }
    })
  }
}
