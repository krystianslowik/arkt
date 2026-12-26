import Foundation

/// The back and forward list of a sidebar tab as it is stored (#612): addresses and titles only. No scroll position and
/// no form text, which would be a new kind of private data on disk.
public struct SavedTabHistory: Codable, Equatable, Sendable {
  public struct Entry: Codable, Equatable, Sendable {
    public var url: URL
    public var title: String
    public init(url: URL, title: String = "") { self.url = url; self.title = title }
  }

  /// As many as Chromium keeps for a tab.
  public static let maximumEntries = 50
  /// Of the encoded entries of one tab.
  public static let maximumBytes = 32 * 1024

  /// Oldest first.
  public private(set) var entries: [Entry]
  /// The index of the entry the tab shows.
  public private(set) var current: Int
  /// When the list last changed; Clear browsing data goes by it.
  public private(set) var changed: Date

  /// Keeps what may be stored: web pages and files, without user names and passwords, and nothing in `leavingOut`. When
  /// the page shown is not kept, the list ends before it. Nil when nothing but the page shown is left, as the sidebar
  /// has its address, and for an index outside the list.
  public init?(entries all: [Entry], current shown: Int, changed: Date, leavingOut: Set<URL> = []) {
    guard all.indices.contains(shown) else { return nil }
    func kept(_ entry: Entry) -> Entry? {
      guard let url = Self.storable(entry.url), !leavingOut.contains(url) else { return nil }
      return Entry(url: url, title: entry.title)
    }
    let back = all[..<shown].compactMap(kept)
    if let page = kept(all[shown]) {
      entries = back + [page] + all[(shown + 1)...].compactMap(kept)
      current = back.count
      guard entries.count > 1 else { return nil }
    } else {
      guard !back.isEmpty else { return nil }
      entries = back
      current = back.count - 1
    }
    self.changed = changed
  }

  /// The address as it is stored: without user name and password. Nil for one that is not stored, such as `data:` and
  /// the browser's own pages.
  public static func storable(_ url: URL) -> URL? {
    guard let scheme = url.scheme?.lowercased(), ["http", "https", "file"].contains(scheme) else { return nil }
    return url.withoutUserAndPassword
  }

  /// The list without `addresses` (as `storable` gives them); nil when nothing worth keeping is left. The time stays.
  public func removing(_ addresses: Set<URL>) -> SavedTabHistory? {
    SavedTabHistory(entries: entries, current: current, changed: changed, leavingOut: addresses)
  }

  /// The list for a tab that opens at `address`, the one its row has. A pinned tab opens at its pinned page wherever it
  /// was left, so the nearest entry with that address becomes the current one; without one the address follows the
  /// current entry, as if the user had gone there. Nil when the tab would have no other entry.
  public func opening(_ address: URL) -> SavedTabHistory? {
    var list = self
    let page = Self.storable(address)
    let matches = entries.indices.filter { entries[$0].url == page }
    if let nearest = matches.min(by: { abs($0 - current) < abs($1 - current) }) {
      list.entries[nearest].url = address
      list.current = nearest
    } else {
      list.entries = entries[...current] + [Entry(url: address)]
      list.current += 1
    }
    return list.entries.count > 1 ? list : nil
  }

  /// The entries around the current one that fit the limits; the ones farthest from it go first. Nil when the current
  /// one alone is too long.
  public func limited(entries most: Int = maximumEntries, bytes: Int = maximumBytes) throws -> SavedTabHistory? {
    let encoder = SidebarStorageFormat.makeEncoder()
    let sizes = try entries.map { try encoder.encode($0).count + 1 }
    var used = sizes[current]
    guard used <= bytes, most > 0 else { return nil }
    var (first, last) = (current, current)
    var (growsBack, growsForward) = (true, true)
    while last - first + 1 < most, growsBack || growsForward {
      if growsBack {
        growsBack = first > 0 && used + sizes[first - 1] <= bytes
        if growsBack { first -= 1; used += sizes[first] }
      }
      if growsForward, last - first + 1 < most {
        growsForward = last + 1 < entries.count && used + sizes[last + 1] <= bytes
        if growsForward { last += 1; used += sizes[last] }
      }
    }
    var list = self
    list.entries = Array(entries[first...last])
    list.current = current - first
    return list
  }

  private enum CodingKeys: String, CodingKey { case entries, current, changed }

  /// Refuses an index outside the list, so no damaged row reaches the engine.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    entries = try values.decode([Entry].self, forKey: .entries)
    current = try values.decode(Int.self, forKey: .current)
    changed = try values.decode(Date.self, forKey: .changed)
    guard entries.indices.contains(current) else {
      throw DecodingError.dataCorruptedError(forKey: .current, in: values, debugDescription: "outside the list")
    }
  }
}

/// Stores the lists (#612): `TabHistoryStore` in the app, a recording fake in tests.
public protocol TabHistorySaving: Sendable {
  /// Writes the list of each tab, or deletes it for nil; all or nothing.
  func save(_ changes: [NodeID: SavedTabHistory?]) async throws
}

extension URL {
  /// The address without the user name and password in it (`https://name:password@example.com/`), which are never
  /// written to disk (#612). Every other address stays as it is.
  public var withoutUserAndPassword: URL {
    guard user != nil || password != nil,
      var parts = URLComponents(url: self, resolvingAgainstBaseURL: true)
    else { return self }
    parts.user = nil
    parts.password = nil
    return parts.url ?? self
  }
}
